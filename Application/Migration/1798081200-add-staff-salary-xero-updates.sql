-- One owner-approved Xero pay template update per salary. Additive.
CREATE TABLE staff_salary_xero_updates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_salary_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_employee_id TEXT NOT NULL,
    annual_leave_type_id TEXT NOT NULL,
    personal_leave_type_id TEXT NOT NULL,
    approved_fingerprint TEXT NOT NULL,
    approved_by_user_id UUID NOT NULL,
    approved_at TIMESTAMP WITH TIME ZONE NOT NULL,
    status TEXT DEFAULT 'approved' NOT NULL,
    note TEXT DEFAULT NULL,
    applied_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(staff_salary_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_salary_id) REFERENCES staff_salaries (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (approved_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CONSTRAINT staff_salary_xero_updates_status_check CHECK (status = 'approved' OR status = 'applied' OR status = 'needs_approval' OR status = 'cancelled'),
    CONSTRAINT staff_salary_xero_updates_applied_check CHECK ((status = 'applied') = (applied_at IS NOT NULL))
);
CREATE INDEX idx_staff_salary_xero_updates_approved ON staff_salary_xero_updates (approved_at) WHERE status = 'approved';
CREATE OR REPLACE FUNCTION enforce_staff_salary_xero_update_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff_salaries s
        JOIN xero_connections c ON c.id = NEW.xero_connection_id
        WHERE s.id = NEW.staff_salary_id
            AND s.venue_id = NEW.venue_id
            AND c.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'staff salary Xero update must stay within its salary and connection venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_staff_salary_xero_update_venue_integrity BEFORE INSERT OR UPDATE ON staff_salary_xero_updates FOR EACH ROW EXECUTE FUNCTION enforce_staff_salary_xero_update_venue_integrity();
CREATE TRIGGER prevent_hard_delete_staff_salary_xero_updates BEFORE DELETE ON staff_salary_xero_updates FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
