-- Additive. Existing connections start with no recorded failure.
ALTER TABLE calendar_connections ADD COLUMN sync_failing_since TIMESTAMP WITH TIME ZONE DEFAULT NULL;
