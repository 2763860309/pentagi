-- +goose Up

ALTER TABLE subtasks
  ADD COLUMN lease_owner TEXT,
  ADD COLUMN lease_token TEXT,
  ADD COLUMN lease_heartbeat_at TIMESTAMPTZ,
  ADD COLUMN lease_expires_at TIMESTAMPTZ,
  ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0,
  ADD CONSTRAINT subtasks_lease_fields_consistent CHECK (
    (lease_owner IS NULL AND lease_token IS NULL AND lease_heartbeat_at IS NULL AND lease_expires_at IS NULL)
    OR
    (lease_owner IS NOT NULL AND lease_token IS NOT NULL AND lease_heartbeat_at IS NOT NULL AND lease_expires_at IS NOT NULL)
  );

-- A pre-lease running row has no safe owner. Requeue it once during migration;
-- its existing message chain is retained and consistency-checked before reuse.
UPDATE subtasks
SET status = 'created', updated_at = CURRENT_TIMESTAMP
WHERE status = 'running';

CREATE INDEX idx_subtasks_running_lease_expiry
  ON subtasks (lease_expires_at, task_id)
  WHERE status = 'running';

-- +goose Down

DROP INDEX IF EXISTS idx_subtasks_running_lease_expiry;
ALTER TABLE subtasks
  DROP CONSTRAINT IF EXISTS subtasks_lease_fields_consistent,
  DROP COLUMN attempt_count,
  DROP COLUMN lease_expires_at,
  DROP COLUMN lease_heartbeat_at,
  DROP COLUMN lease_token,
  DROP COLUMN lease_owner;
