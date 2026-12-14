-- +goose Up

-- Keep telemetry separate from hot domain rows. This avoids widening every
-- SELECT * query and makes it possible to evolve measurements independently.
CREATE TABLE task_execution_telemetry (
    task_id BIGINT PRIMARY KEY REFERENCES tasks(id) ON DELETE CASCADE,
    flow_id BIGINT NOT NULL REFERENCES flows(id) ON DELETE CASCADE,
    queued_at TIMESTAMPTZ NOT NULL,
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ
);

CREATE TABLE subtask_execution_telemetry (
    subtask_id BIGINT PRIMARY KEY REFERENCES subtasks(id) ON DELETE CASCADE,
    task_id BIGINT NOT NULL REFERENCES tasks(id) ON DELETE CASCADE,
    flow_id BIGINT NOT NULL REFERENCES flows(id) ON DELETE CASCADE,
    queued_at TIMESTAMPTZ NOT NULL,
    started_at TIMESTAMPTZ,
    finished_at TIMESTAMPTZ
);

CREATE TABLE msgchain_execution_telemetry (
    msgchain_id BIGINT PRIMARY KEY REFERENCES msgchains(id) ON DELETE CASCADE,
    flow_id BIGINT NOT NULL REFERENCES flows(id) ON DELETE CASCADE,
    llm_calls BIGINT NOT NULL DEFAULT 0,
    compaction_count BIGINT NOT NULL DEFAULT 0,
    compaction_before_bytes BIGINT NOT NULL DEFAULT 0,
    compaction_after_bytes BIGINT NOT NULL DEFAULT 0
);

CREATE INDEX idx_task_execution_telemetry_flow_started
    ON task_execution_telemetry (flow_id, started_at);
CREATE INDEX idx_subtask_execution_telemetry_flow_started
    ON subtask_execution_telemetry (flow_id, started_at);
CREATE INDEX idx_msgchain_execution_telemetry_flow
    ON msgchain_execution_telemetry (flow_id);

-- Historical rows lack a true start event. Backfill only queue timestamps;
-- future status transitions will populate accurate start/finish timestamps.
INSERT INTO task_execution_telemetry (task_id, flow_id, queued_at)
SELECT id, flow_id, COALESCE(created_at, CURRENT_TIMESTAMP)
FROM tasks;

INSERT INTO subtask_execution_telemetry (subtask_id, task_id, flow_id, queued_at)
SELECT s.id, s.task_id, t.flow_id, COALESCE(s.created_at, CURRENT_TIMESTAMP)
FROM subtasks s
INNER JOIN tasks t ON t.id = s.task_id;

INSERT INTO msgchain_execution_telemetry (msgchain_id, flow_id)
SELECT id, flow_id
FROM msgchains;

-- +goose Down

DROP TABLE IF EXISTS msgchain_execution_telemetry;
DROP TABLE IF EXISTS subtask_execution_telemetry;
DROP TABLE IF EXISTS task_execution_telemetry;
