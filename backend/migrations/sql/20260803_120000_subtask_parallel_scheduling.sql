-- +goose Up

ALTER TABLE subtasks
    ADD COLUMN parallel_safe BOOLEAN NOT NULL DEFAULT FALSE;

CREATE INDEX idx_subtasks_task_parallel_planned
    ON subtasks (task_id, parallel_safe, id)
    WHERE status IN ('created', 'waiting');

ALTER TABLE task_execution_telemetry
    ADD COLUMN parallel_batch_count BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN max_parallel_subtasks INT NOT NULL DEFAULT 1;

-- +goose Down

DROP INDEX IF EXISTS idx_subtasks_task_parallel_planned;
ALTER TABLE task_execution_telemetry
    DROP COLUMN max_parallel_subtasks,
    DROP COLUMN parallel_batch_count;
ALTER TABLE subtasks DROP COLUMN parallel_safe;
