-- +goose Up
ALTER TABLE subtasks
  ADD COLUMN depends_on BIGINT[] NOT NULL DEFAULT '{}'::BIGINT[],
  ADD CONSTRAINT subtasks_depends_on_no_self CHECK (NOT (id = ANY(depends_on))),
  ADD CONSTRAINT subtasks_depends_on_no_null CHECK (array_position(depends_on, NULL) IS NULL);

CREATE INDEX idx_subtasks_depends_on ON subtasks USING GIN (depends_on);

-- +goose Down
DROP INDEX IF EXISTS idx_subtasks_depends_on;
ALTER TABLE subtasks
  DROP CONSTRAINT IF EXISTS subtasks_depends_on_no_null,
  DROP CONSTRAINT IF EXISTS subtasks_depends_on_no_self,
  DROP COLUMN depends_on;
