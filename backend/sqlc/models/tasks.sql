-- name: GetFlowTasks :many
SELECT
  t.*
FROM tasks t
INNER JOIN flows f ON t.flow_id = f.id
WHERE t.flow_id = $1 AND f.deleted_at IS NULL
ORDER BY t.created_at ASC;

-- name: GetUserFlowTasks :many
SELECT
  t.*
FROM tasks t
INNER JOIN flows f ON t.flow_id = f.id
INNER JOIN users u ON f.user_id = u.id
WHERE t.flow_id = $1 AND f.user_id = $2 AND f.deleted_at IS NULL
ORDER BY t.created_at ASC;

-- name: GetFlowTask :one
SELECT
  t.*
FROM tasks t
INNER JOIN flows f ON t.flow_id = f.id
WHERE t.id = $1 AND t.flow_id = $2 AND f.deleted_at IS NULL;

-- name: GetUserFlowTask :one
SELECT
  t.*
FROM tasks t
INNER JOIN flows f ON t.flow_id = f.id
INNER JOIN users u ON f.user_id = u.id
WHERE t.id = $1 AND t.flow_id = $2 AND f.user_id = $3 AND f.deleted_at IS NULL;

-- name: GetTask :one
SELECT
  t.*
FROM tasks t
WHERE t.id = $1;

-- name: CreateTask :one
INSERT INTO tasks (
  status,
  title,
  input,
  flow_id
) VALUES (
  $1, $2, $3, $4
)
RETURNING *;

-- name: RecordTaskParallelBatch :exec
INSERT INTO task_execution_telemetry (
  task_id, flow_id, queued_at, parallel_batch_count, max_parallel_subtasks
)
SELECT id, flow_id, COALESCE(created_at, CURRENT_TIMESTAMP), 1, sqlc.arg(parallelism)::int
FROM tasks WHERE id = sqlc.arg(id)::bigint
ON CONFLICT (task_id) DO UPDATE SET
  parallel_batch_count = task_execution_telemetry.parallel_batch_count + 1,
  max_parallel_subtasks = GREATEST(
    task_execution_telemetry.max_parallel_subtasks,
    EXCLUDED.max_parallel_subtasks
  );

-- name: UpdateTaskStatus :one
WITH telemetry AS (
  INSERT INTO task_execution_telemetry (task_id, flow_id, queued_at, started_at, finished_at)
  SELECT id, flow_id, COALESCE(created_at, CURRENT_TIMESTAMP),
    CASE WHEN sqlc.arg(status)::task_status = 'running' THEN CURRENT_TIMESTAMP END,
    CASE WHEN sqlc.arg(status)::task_status IN ('finished', 'failed') THEN CURRENT_TIMESTAMP END
  FROM tasks WHERE id = sqlc.arg(id)::bigint
  ON CONFLICT (task_id) DO UPDATE SET
    started_at = CASE WHEN sqlc.arg(status)::task_status = 'running'
      THEN COALESCE(task_execution_telemetry.started_at, CURRENT_TIMESTAMP)
      ELSE task_execution_telemetry.started_at END,
    finished_at = CASE WHEN sqlc.arg(status)::task_status IN ('finished', 'failed')
      THEN COALESCE(task_execution_telemetry.finished_at, CURRENT_TIMESTAMP)
      ELSE task_execution_telemetry.finished_at END
)
UPDATE tasks
SET status = sqlc.arg(status)::task_status, updated_at = CURRENT_TIMESTAMP
WHERE id = sqlc.arg(id)::bigint
RETURNING *;

-- name: UpdateTaskResult :one
UPDATE tasks
SET result = $1
WHERE id = $2
RETURNING *;

-- name: UpdateTaskFinishedResult :one
WITH telemetry AS (
  INSERT INTO task_execution_telemetry (task_id, flow_id, queued_at, finished_at)
  SELECT id, flow_id, COALESCE(created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP
  FROM tasks WHERE id = $2
  ON CONFLICT (task_id) DO UPDATE SET
    finished_at = COALESCE(task_execution_telemetry.finished_at, CURRENT_TIMESTAMP)
)
UPDATE tasks
SET status = 'finished', result = $1,
    updated_at = CURRENT_TIMESTAMP
WHERE id = $2
RETURNING *;

-- name: UpdateTaskFailedResult :one
WITH telemetry AS (
  INSERT INTO task_execution_telemetry (task_id, flow_id, queued_at, finished_at)
  SELECT id, flow_id, COALESCE(created_at, CURRENT_TIMESTAMP), CURRENT_TIMESTAMP
  FROM tasks WHERE id = $2
  ON CONFLICT (task_id) DO UPDATE SET
    finished_at = COALESCE(task_execution_telemetry.finished_at, CURRENT_TIMESTAMP)
)
UPDATE tasks
SET status = 'failed', result = $1,
    updated_at = CURRENT_TIMESTAMP
WHERE id = $2
RETURNING *;
