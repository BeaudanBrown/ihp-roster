-- Dated salaries for full-time staff paid through Xero. Additive: a staff
-- member without a row keeps their existing hourly or roster-only pay.
CREATE TABLE staff_salaries (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    annual_salary NUMERIC(12,2) NOT NULL,
    effective_from DATE NOT NULL,
    effective_to DATE DEFAULT NULL,
    created_by_user_id UUID NOT NULL,
    cancelled_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    cancelled_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (cancelled_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CONSTRAINT staff_salaries_annual_salary_positive CHECK (annual_salary > 0),
    CONSTRAINT staff_salaries_effective_range CHECK (effective_to IS NULL OR effective_to > effective_from),
    CONSTRAINT staff_salaries_cancellation_complete CHECK ((cancelled_at IS NULL) = (cancelled_by_user_id IS NULL))
);
CREATE UNIQUE INDEX idx_staff_salaries_one_start ON staff_salaries (staff_id, effective_from) WHERE cancelled_at IS NULL;
CREATE INDEX idx_staff_salaries_venue ON staff_salaries (venue_id);
CREATE OR REPLACE FUNCTION enforce_staff_salary_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'staff salary must stay within its staff member venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_staff_salary_venue_integrity BEFORE INSERT OR UPDATE ON staff_salaries FOR EACH ROW EXECUTE FUNCTION enforce_staff_salary_venue_integrity();
CREATE TRIGGER prevent_hard_delete_staff_salaries BEFORE DELETE ON staff_salaries FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();

-- Approved salaried Timesheets pin a salaried pay version and seal worked time
-- with no earnings components.
ALTER TABLE staff_pay_versions DROP CONSTRAINT staff_pay_versions_check1;
ALTER TABLE staff_pay_versions ADD CONSTRAINT staff_pay_versions_check1 CHECK (
    (pay_assignment_mode = 'award_rate' AND default_award_level_id IS NOT NULL AND imported_xero_pay_item_id IS NULL)
    OR (pay_assignment_mode = 'xero_rate' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NOT NULL)
    OR (pay_assignment_mode = 'roster_only' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    OR (pay_assignment_mode = 'legacy_unresolved' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    OR (pay_assignment_mode = 'salaried' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
);
ALTER TABLE timesheet_pay_calculations DROP CONSTRAINT timesheet_pay_calculations_calculation_source_check;
ALTER TABLE timesheet_pay_calculations ADD CONSTRAINT timesheet_pay_calculations_calculation_source_check CHECK (calculation_source = 'hospitality_award' OR calculation_source = 'external_imported_pay_item' OR calculation_source = 'salaried');

-- Whether admin and owner wage totals include salaries.
ALTER TABLE user_preferences ADD COLUMN include_salaries_in_wage_totals BOOLEAN DEFAULT TRUE NOT NULL;
