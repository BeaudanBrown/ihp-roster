CREATE TABLE roster_day_notes (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    roster_day_id UUID NOT NULL,
    body TEXT NOT NULL,
    revision INT DEFAULT 1 NOT NULL,
    created_by_user_id UUID NOT NULL,
    updated_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(roster_day_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_day_id) REFERENCES roster_days (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((body = btrim(body)) AND (char_length(body) >= 1) AND (char_length(body) <= 1000)),
    CHECK (revision >= 1)
);
CREATE INDEX idx_roster_day_notes_venue ON roster_day_notes (venue_id);
CREATE OR REPLACE FUNCTION enforce_roster_day_note_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM roster_days rd
        WHERE rd.id = NEW.roster_day_id
            AND rd.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'roster day note must stay within its roster day venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER enforce_roster_day_note_venue_integrity BEFORE INSERT OR UPDATE ON roster_day_notes FOR EACH ROW EXECUTE FUNCTION enforce_roster_day_note_venue_integrity();
