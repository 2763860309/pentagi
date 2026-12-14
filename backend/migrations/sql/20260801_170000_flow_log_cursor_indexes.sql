-- +goose Up
CREATE INDEX IF NOT EXISTS idx_msglogs_flow_created_id ON msglogs (flow_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_termlogs_flow_created_id ON termlogs (flow_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_agentlogs_flow_created_id ON agentlogs (flow_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_searchlogs_flow_created_id ON searchlogs (flow_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_vecstorelogs_flow_created_id ON vecstorelogs (flow_id, created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS idx_toolcalls_flow_created_id ON toolcalls (flow_id, created_at DESC, id DESC);

-- +goose Down
DROP INDEX IF EXISTS idx_toolcalls_flow_created_id;
DROP INDEX IF EXISTS idx_vecstorelogs_flow_created_id;
DROP INDEX IF EXISTS idx_searchlogs_flow_created_id;
DROP INDEX IF EXISTS idx_agentlogs_flow_created_id;
DROP INDEX IF EXISTS idx_termlogs_flow_created_id;
DROP INDEX IF EXISTS idx_msglogs_flow_created_id;
