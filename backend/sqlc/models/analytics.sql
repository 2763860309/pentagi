-- name: GetFlowsForPeriodLastWeek :many
-- Get flow IDs created in the last week for analytics
SELECT id, title
FROM flows
WHERE created_at >= NOW() - INTERVAL '7 days' AND deleted_at IS NULL AND user_id = $1
ORDER BY created_at DESC;

-- name: GetFlowsForPeriodLastMonth :many
-- Get flow IDs created in the last month for analytics
SELECT id, title
FROM flows
WHERE created_at >= NOW() - INTERVAL '30 days' AND deleted_at IS NULL AND user_id = $1
ORDER BY created_at DESC;

-- name: GetFlowsForPeriodLast3Months :many
-- Get flow IDs created in the last 3 months for analytics
SELECT id, title
FROM flows
WHERE created_at >= NOW() - INTERVAL '90 days' AND deleted_at IS NULL AND user_id = $1
ORDER BY created_at DESC;

-- name: GetTasksForFlow :many
-- Get all tasks for a flow
SELECT id, title, created_at, updated_at
FROM tasks
WHERE flow_id = $1
ORDER BY id ASC;

-- name: GetSubtasksForTasks :many
-- Get all subtasks for multiple tasks
SELECT id, task_id, title, status, created_at, updated_at
FROM subtasks
WHERE task_id = ANY(@task_ids::BIGINT[])
ORDER BY id ASC;

-- name: GetMsgchainsForFlow :many
-- Get all msgchains for a flow (including task and subtask level)
SELECT id, type, flow_id, task_id, subtask_id, duration_seconds, created_at, updated_at
FROM msgchains
WHERE flow_id = $1
ORDER BY created_at ASC;

-- name: GetToolcallsForFlow :many
-- Get all toolcalls for a flow
SELECT tc.id, tc.status, tc.flow_id, tc.task_id, tc.subtask_id, tc.duration_seconds, tc.created_at, tc.updated_at
FROM toolcalls tc
LEFT JOIN tasks t ON tc.task_id = t.id
LEFT JOIN subtasks s ON tc.subtask_id = s.id
INNER JOIN flows f ON tc.flow_id = f.id
WHERE tc.flow_id = $1 AND f.deleted_at IS NULL
  AND (tc.task_id IS NULL OR t.id IS NOT NULL)
  AND (tc.subtask_id IS NULL OR s.id IS NOT NULL)
ORDER BY tc.created_at ASC;

-- name: GetAssistantsCountForFlow :one
-- Get total count of assistants for a specific flow
SELECT COALESCE(COUNT(id), 0)::bigint AS total_assistants_count
FROM assistants
WHERE flow_id = $1 AND deleted_at IS NULL;

-- name: GetFlowPerformanceStats :one
-- Durable per-flow performance baseline. Large payloads are measured in bytes,
-- while provider-reported token usage remains in the existing usage columns.
WITH task_stats AS (
  SELECT
    COUNT(*)::bigint AS task_count,
    COUNT(*) FILTER (WHERE status = 'failed')::bigint AS failed_task_count,
    COALESCE(SUM(tt.parallel_batch_count), 0)::bigint AS parallel_batch_count,
    COALESCE(MAX(tt.max_parallel_subtasks), 1)::bigint AS max_parallel_subtasks,
    COALESCE(AVG(EXTRACT(EPOCH FROM (tt.started_at - tt.queued_at)))
      FILTER (WHERE tt.started_at IS NOT NULL), 0)::double precision AS avg_task_queue_seconds,
    COALESCE(AVG(EXTRACT(EPOCH FROM (COALESCE(tt.finished_at, CURRENT_TIMESTAMP) - tt.started_at)))
      FILTER (WHERE tt.started_at IS NOT NULL), 0)::double precision AS avg_task_execution_seconds
  FROM tasks t
  LEFT JOIN task_execution_telemetry tt ON tt.task_id = t.id
  WHERE t.flow_id = $1
), subtask_stats AS (
  SELECT
    COUNT(*)::bigint AS subtask_count,
    COUNT(*) FILTER (WHERE s.status = 'failed')::bigint AS failed_subtask_count,
    COALESCE(AVG(EXTRACT(EPOCH FROM (st.started_at - st.queued_at)))
      FILTER (WHERE st.started_at IS NOT NULL), 0)::double precision AS avg_subtask_queue_seconds,
    COALESCE(AVG(EXTRACT(EPOCH FROM (COALESCE(st.finished_at, CURRENT_TIMESTAMP) - st.started_at)))
      FILTER (WHERE st.started_at IS NOT NULL), 0)::double precision AS avg_subtask_execution_seconds
  FROM subtasks s
  INNER JOIN tasks t ON t.id = s.task_id
  LEFT JOIN subtask_execution_telemetry st ON st.subtask_id = s.id
  WHERE t.flow_id = $1
), llm_stats AS (
  SELECT
    COALESCE(SUM(mt.llm_calls), 0)::bigint AS llm_call_count,
    COUNT(*)::bigint AS message_chain_count,
    COALESCE(SUM(duration_seconds), 0)::double precision AS llm_duration_seconds,
    COALESCE(SUM(usage_in), 0)::bigint AS input_tokens,
    COALESCE(SUM(usage_out), 0)::bigint AS output_tokens,
    COALESCE(SUM(usage_cache_in), 0)::bigint AS cache_read_tokens,
    COALESCE(SUM(usage_cache_out), 0)::bigint AS cache_write_tokens,
    COALESCE(SUM(usage_cost_in + usage_cost_out), 0)::double precision AS estimated_cost,
    COALESCE(MAX(octet_length(chain::text)), 0)::bigint AS max_context_bytes,
    COALESCE(AVG(octet_length(chain::text)), 0)::double precision AS avg_context_bytes,
    COALESCE(MAX(json_array_length(chain)), 0)::bigint AS max_context_messages,
    COALESCE(SUM(mt.compaction_count), 0)::bigint AS compaction_count,
    COALESCE(SUM(mt.compaction_before_bytes), 0)::bigint AS compaction_before_bytes,
    COALESCE(SUM(mt.compaction_after_bytes), 0)::bigint AS compaction_after_bytes
  FROM msgchains mc
  LEFT JOIN msgchain_execution_telemetry mt ON mt.msgchain_id = mc.id
  WHERE mc.flow_id = $1
), tool_stats AS (
  SELECT
    COUNT(*)::bigint AS tool_call_count,
    COUNT(*) FILTER (WHERE status = 'failed')::bigint AS failed_tool_call_count,
    COALESCE(SUM(duration_seconds), 0)::double precision AS tool_duration_seconds,
    COALESCE(AVG(duration_seconds), 0)::double precision AS avg_tool_duration_seconds,
    COALESCE(percentile_cont(0.95) WITHIN GROUP (ORDER BY duration_seconds), 0)::double precision
      AS p95_tool_duration_seconds,
    COALESCE(SUM(octet_length(result)), 0)::bigint AS tool_output_bytes
  FROM toolcalls
  WHERE flow_id = $1
)
SELECT
  f.id AS flow_id,
  f.title AS flow_title,
  ts.task_count,
  ts.failed_task_count,
  ts.parallel_batch_count,
  ts.max_parallel_subtasks,
  ts.avg_task_queue_seconds,
  ts.avg_task_execution_seconds,
  ss.subtask_count,
  ss.failed_subtask_count,
  ss.avg_subtask_queue_seconds,
  ss.avg_subtask_execution_seconds,
  ls.llm_call_count,
  ls.message_chain_count,
  ls.llm_duration_seconds,
  CASE WHEN ls.llm_call_count > 0 THEN ls.llm_duration_seconds / ls.llm_call_count ELSE 0 END::double precision
    AS avg_llm_call_duration_seconds,
  ls.input_tokens,
  ls.output_tokens,
  ls.cache_read_tokens,
  ls.cache_write_tokens,
  ls.estimated_cost,
  ls.max_context_bytes,
  ls.avg_context_bytes,
  ls.max_context_messages,
  ls.compaction_count,
  ls.compaction_before_bytes,
  ls.compaction_after_bytes,
  GREATEST(ls.compaction_before_bytes - ls.compaction_after_bytes, 0)::bigint AS compaction_saved_bytes,
  tls.tool_call_count,
  tls.failed_tool_call_count,
  tls.tool_duration_seconds,
  tls.avg_tool_duration_seconds,
  tls.p95_tool_duration_seconds,
  tls.tool_output_bytes
FROM flows f
CROSS JOIN task_stats ts
CROSS JOIN subtask_stats ss
CROSS JOIN llm_stats ls
CROSS JOIN tool_stats tls
WHERE f.id = $1 AND f.deleted_at IS NULL;
