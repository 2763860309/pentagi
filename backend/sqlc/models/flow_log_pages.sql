-- Cursor pages are ordered newest-first. The client keeps the final row's
-- (created_at, id) tuple as the next cursor, which avoids OFFSET scans and
-- remains stable when several log records share the same timestamp.

-- name: GetFlowMsgLogsPage :many
SELECT ml.*
FROM msglogs ml
INNER JOIN flows f ON ml.flow_id = f.id
WHERE ml.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (ml.created_at, ml.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY ml.created_at DESC, ml.id DESC
LIMIT sqlc.arg(page_size);

-- name: GetFlowTermLogsPage :many
SELECT tl.*
FROM termlogs tl
INNER JOIN flows f ON tl.flow_id = f.id
WHERE tl.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (tl.created_at, tl.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY tl.created_at DESC, tl.id DESC
LIMIT sqlc.arg(page_size);

-- name: GetFlowAgentLogsPage :many
SELECT al.*
FROM agentlogs al
INNER JOIN flows f ON al.flow_id = f.id
WHERE al.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (al.created_at, al.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY al.created_at DESC, al.id DESC
LIMIT sqlc.arg(page_size);

-- name: GetFlowSearchLogsPage :many
SELECT sl.*
FROM searchlogs sl
INNER JOIN flows f ON sl.flow_id = f.id
WHERE sl.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (sl.created_at, sl.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY sl.created_at DESC, sl.id DESC
LIMIT sqlc.arg(page_size);

-- name: GetFlowVectorStoreLogsPage :many
SELECT vl.*
FROM vecstorelogs vl
INNER JOIN flows f ON vl.flow_id = f.id
WHERE vl.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (vl.created_at, vl.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY vl.created_at DESC, vl.id DESC
LIMIT sqlc.arg(page_size);

-- name: GetFlowToolcallsPage :many
SELECT tc.*
FROM toolcalls tc
INNER JOIN flows f ON tc.flow_id = f.id
WHERE tc.flow_id = sqlc.arg(flow_id)
  AND f.deleted_at IS NULL
  AND (
    sqlc.narg(cursor_created_at)::timestamptz IS NULL
    OR (tc.created_at, tc.id) < (sqlc.narg(cursor_created_at)::timestamptz, sqlc.narg(cursor_id)::bigint)
  )
ORDER BY tc.created_at DESC, tc.id DESC
LIMIT sqlc.arg(page_size);
