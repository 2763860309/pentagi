-- name: GetFlowSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE t.flow_id = $1 AND f.deleted_at IS NULL
ORDER BY s.created_at ASC;

-- name: GetFlowTaskSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE s.task_id = $1 AND t.flow_id = $2 AND f.deleted_at IS NULL
ORDER BY s.created_at ASC;

-- name: GetUserFlowSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
INNER JOIN users u ON f.user_id = u.id
WHERE t.flow_id = $1 AND f.user_id = $2 AND f.deleted_at IS NULL
ORDER BY s.created_at ASC;

-- name: GetUserFlowTaskSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
INNER JOIN users u ON f.user_id = u.id
WHERE s.task_id = $1 AND t.flow_id = $2 AND f.user_id = $3 AND f.deleted_at IS NULL
ORDER BY s.created_at ASC;

-- name: GetTaskSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE s.task_id = $1 AND f.deleted_at IS NULL
ORDER BY s.created_at DESC;

-- name: GetTaskPlannedSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE s.task_id = $1 AND (s.status = 'created' OR s.status = 'waiting') AND f.deleted_at IS NULL
ORDER BY s.id ASC;

-- name: GetTaskCompletedSubtasks :many
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE s.task_id = $1 AND (s.status != 'created' AND s.status != 'waiting') AND f.deleted_at IS NULL
ORDER BY s.id ASC;

-- name: GetSubtask :one
SELECT
  s.*
FROM subtasks s
WHERE s.id = $1;

-- name: GetFlowSubtask :one
SELECT
  s.*
FROM subtasks s
INNER JOIN tasks t ON s.task_id = t.id
INNER JOIN flows f ON t.flow_id = f.id
WHERE s.id = $1 AND t.flow_id = $2 AND f.deleted_at IS NULL;

-- name: CreateSubtask :one
INSERT INTO subtasks (
  status,
  title,
  description,
  task_id,
  parallel_safe,
  depends_on
) VALUES (
  $1, $2, $3, $4, $5, $6
)
RETURNING *;

-- name: RequeueExpiredSubtaskLeases :execrows
UPDATE subtasks
SET status = 'created',
    lease_owner = NULL,
    lease_token = NULL,
    lease_heartbeat_at = NULL,
    lease_expires_at = NULL,
    updated_at = CURRENT_TIMESTAMP
WHERE task_id = sqlc.arg(task_id)::bigint
  AND status = 'running'
  AND (lease_expires_at IS NULL OR lease_expires_at <= CURRENT_TIMESTAMP);

-- name: ClaimSubtaskLease :one
WITH claimed AS (
  UPDATE subtasks
  SET status = 'running',
      lease_owner = sqlc.arg(lease_owner)::text,
      lease_token = sqlc.arg(lease_token)::text,
      lease_heartbeat_at = CURRENT_TIMESTAMP,
      lease_expires_at = CURRENT_TIMESTAMP + sqlc.arg(lease_seconds)::int * INTERVAL '1 second',
      attempt_count = attempt_count + 1,
      updated_at = CURRENT_TIMESTAMP
  WHERE id = sqlc.arg(id)::bigint
    AND (
      status IN ('created', 'waiting')
      OR (status = 'running' AND (lease_expires_at IS NULL OR lease_expires_at <= CURRENT_TIMESTAMP))
    )
  RETURNING *
), telemetry AS (
  INSERT INTO subtask_execution_telemetry (subtask_id, task_id, flow_id, queued_at, started_at)
  SELECT c.id, c.task_id, t.flow_id, COALESCE(c.created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP
  FROM claimed c INNER JOIN tasks t ON t.id = c.task_id
  ON CONFLICT (subtask_id) DO UPDATE SET
    started_at = COALESCE(subtask_execution_telemetry.started_at, CURRENT_TIMESTAMP)
)
SELECT * FROM claimed;

-- name: RenewSubtaskLease :one
UPDATE subtasks
SET lease_heartbeat_at = CURRENT_TIMESTAMP,
    lease_expires_at = CURRENT_TIMESTAMP + sqlc.arg(lease_seconds)::int * INTERVAL '1 second',
    updated_at = CURRENT_TIMESTAMP
WHERE id = sqlc.arg(id)::bigint
  AND status = 'running'
  AND lease_owner = sqlc.arg(lease_owner)::text
  AND lease_token = sqlc.arg(lease_token)::text
  AND lease_expires_at > CURRENT_TIMESTAMP
RETURNING lease_expires_at;

-- name: UpdateSubtaskStatusWithLease :one
WITH updated AS (
  UPDATE subtasks
  SET status = sqlc.arg(status)::subtask_status,
      lease_owner = NULL,
      lease_token = NULL,
      lease_heartbeat_at = NULL,
      lease_expires_at = NULL,
      updated_at = CURRENT_TIMESTAMP
  WHERE id = sqlc.arg(id)::bigint
    AND status = 'running'
    AND lease_owner = sqlc.arg(lease_owner)::text
    AND lease_token = sqlc.arg(lease_token)::text
    AND lease_expires_at > CURRENT_TIMESTAMP
    AND sqlc.arg(status)::subtask_status IN ('waiting', 'finished', 'failed')
  RETURNING *
), telemetry AS (
  INSERT INTO subtask_execution_telemetry (subtask_id, task_id, flow_id, queued_at, finished_at)
  SELECT u.id, u.task_id, t.flow_id, COALESCE(u.created_at, CURRENT_TIMESTAMP),
    CASE WHEN u.status IN ('finished', 'failed') THEN CURRENT_TIMESTAMP END
  FROM updated u INNER JOIN tasks t ON t.id = u.task_id
  ON CONFLICT (subtask_id) DO UPDATE SET
    finished_at = CASE WHEN EXCLUDED.finished_at IS NOT NULL
      THEN COALESCE(subtask_execution_telemetry.finished_at, EXCLUDED.finished_at)
      ELSE subtask_execution_telemetry.finished_at END
)
SELECT * FROM updated;

-- name: UpdateSubtaskResult :one
UPDATE subtasks
SET result = $1
WHERE id = $2
RETURNING *;

-- name: UpdateSubtaskFinishedResult :one
WITH telemetry AS (
  INSERT INTO subtask_execution_telemetry (subtask_id, task_id, flow_id, queued_at, finished_at)
  SELECT s.id, s.task_id, t.flow_id, COALESCE(s.created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP
  FROM subtasks s INNER JOIN tasks t ON t.id = s.task_id
  WHERE s.id = $2
  ON CONFLICT (subtask_id) DO UPDATE SET
    finished_at = COALESCE(subtask_execution_telemetry.finished_at, CURRENT_TIMESTAMP)
)
UPDATE subtasks
SET status = 'finished', result = $1,
    updated_at = CURRENT_TIMESTAMP
WHERE id = $2
RETURNING *;

-- name: UpdateSubtaskFailedResult :one
WITH telemetry AS (
  INSERT INTO subtask_execution_telemetry (subtask_id, task_id, flow_id, queued_at, finished_at)
  SELECT s.id, s.task_id, t.flow_id, COALESCE(s.created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP
  FROM subtasks s INNER JOIN tasks t ON t.id = s.task_id
  WHERE s.id = $2
  ON CONFLICT (subtask_id) DO UPDATE SET
    finished_at = COALESCE(subtask_execution_telemetry.finished_at, CURRENT_TIMESTAMP)
)
UPDATE subtasks
SET status = 'failed', result = $1,
    updated_at = CURRENT_TIMESTAMP
WHERE id = $2
RETURNING *;

-- name: UpdateSubtaskContext :one
UPDATE subtasks
SET context = $1
WHERE id = $2
RETURNING *;

-- name: DeleteSubtask :exec
DELETE FROM subtasks
WHERE id = $1;

-- name: DeleteSubtasks :exec
DELETE FROM subtasks
WHERE id = ANY(@ids::BIGINT[]);
