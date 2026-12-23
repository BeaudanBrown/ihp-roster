-- Purely additive calendar sync storage. Existing Draft days have no hold and no
-- linked events, so no backfill is needed.
CREATE TYPE calendar_provider_enum AS ENUM ('google_calendar');
CREATE TYPE calendar_connection_status_enum AS ENUM ('calendar_connected', 'calendar_reconnection_required', 'calendar_disconnected');
ALTER TABLE roster_days ADD COLUMN calendar_hold_until TIMESTAMP WITH TIME ZONE DEFAULT NULL;
ALTER TABLE roster_days ADD CONSTRAINT roster_days_calendar_hold_check CHECK (publication_state = 'draft' OR calendar_hold_until IS NULL);
CREATE TABLE calendar_connections (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    provider calendar_provider_enum NOT NULL,
    connection_status calendar_connection_status_enum DEFAULT 'calendar_connected' NOT NULL,
    external_calendar_id TEXT DEFAULT NULL,
    encrypted_refresh_token TEXT DEFAULT NULL,
    requested_revision INT DEFAULT 1 NOT NULL,
    synced_revision INT DEFAULT 0 NOT NULL,
    sync_lease_job_id UUID DEFAULT NULL,
    sync_lease_expires_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    last_synced_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    disconnected_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (synced_revision >= 0),
    CHECK (requested_revision >= synced_revision),
    CHECK ((connection_status = 'calendar_disconnected' AND disconnected_at IS NOT NULL AND encrypted_refresh_token IS NULL) OR (connection_status <> 'calendar_disconnected' AND disconnected_at IS NULL AND encrypted_refresh_token IS NOT NULL))
);
CREATE TABLE calendar_oauth_states (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    provider calendar_provider_enum NOT NULL,
    state_digest TEXT NOT NULL,
    encrypted_code_verifier TEXT NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(state_digest),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
);
CREATE TABLE calendar_event_links (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    calendar_connection_id UUID NOT NULL,
    roster_slot_id UUID NOT NULL,
    roster_day_id UUID NOT NULL,
    provider_event_id TEXT NOT NULL,
    content_fingerprint TEXT NOT NULL,
    event_ends_at TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(calendar_connection_id, roster_slot_id),
    FOREIGN KEY (calendar_connection_id) REFERENCES calendar_connections (id) ON DELETE CASCADE,
    FOREIGN KEY (roster_slot_id) REFERENCES roster_slots (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_day_id) REFERENCES roster_days (id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX idx_calendar_connections_live_user_provider ON calendar_connections (user_id, provider) WHERE disconnected_at IS NULL;
CREATE INDEX idx_calendar_event_links_roster_day ON calendar_event_links (roster_day_id);
CREATE INDEX idx_calendar_oauth_states_user ON calendar_oauth_states (user_id);
