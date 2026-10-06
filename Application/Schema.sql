-- Your database schema. Use the Schema Designer at http://localhost:8001/ to add some tables.
--
-- Schema navigation map:
-- - schema-nav: enum-types - shared status/role/action enums. Some finite
--   domains intentionally remain TEXT + explicit OR checks for IHP parser
--   compatibility; hardening belongs in GitHub issue #53.
-- - schema-nav: identity-and-access - venues, users, email verification,
--   passkeys, memberships, invitations, and onboarding.
-- - schema-nav: staff-profiles - venue staff profile and employment defaults.
-- - schema-nav: staff-documents - private venue-scoped staff compliance
--   documents such as RSA evidence.
-- - schema-nav: venue-config - shift types and venue-level defaults.
-- - schema-nav: roster-group-config - roster groups, staff group assignments,
--   and slot/day names.
-- - schema-nav: pay-reference - relational pay config versions, FWC MAPD
--   imports, award levels, rates, allowances, and public holidays.
-- - schema-nav: async-jobs - durable app jobs and progress/result payloads.
-- - schema-nav: roster-planning - roster weeks, days, slots, and staff shift
--   preferences.
-- - schema-nav: leave-timesheets-audit - leave requests, audit trail, and
--   export jobs.
-- - schema-nav: billing - venue-scoped Stripe customer/subscription mirrors,
--   durable Checkout attempts, provider ordering, event idempotency, and
--   manual billing controls.
-- - schema-nav: xero - OAuth connections, retained reference rows, mappings,
--   preparation choices, and pay item setup.
-- - schema-nav: timesheets - timesheet entries and version history.
-- - schema-nav: xero-submissions - Xero submission runs and submitted entries.
-- - schema-nav: indexes - composite, partial, uniqueness, and lookup indexes.
-- - schema-nav: retention-triggers - hard-delete guards for retained tables.
-- - schema-nav: tenant-integrity-triggers - cross-table venue consistency.
-- - schema-nav: pay-sql-functions - SQL pay calculation helpers.

-- schema-nav: enum-types
CREATE TYPE venue_status_enum AS ENUM ('active', 'inactive');
CREATE TYPE venue_role_enum AS ENUM ('worker', 'supervisor', 'manager', 'venue_admin', 'venue_owner');
CREATE TYPE platform_role_enum AS ENUM ('super_admin');
CREATE TYPE roster_pay_display_mode AS ENUM ('roster_pay_hidden', 'roster_pay_total', 'roster_pay_daily');
CREATE TYPE wage_display_mode_enum AS ENUM ('hidden', 'visible_timesheets', 'all_timesheets', 'visible_and_all_timesheets');
CREATE TYPE invitation_status_enum AS ENUM ('pending', 'accepted', 'revoked');
CREATE TYPE invitation_delivery_status_enum AS ENUM ('queued', 'sent', 'failed');
CREATE TYPE leave_request_status_enum AS ENUM ('pending', 'approved', 'denied');
CREATE TYPE leave_request_event_type_enum AS ENUM ('created', 'approved', 'denied', 'deleted');
CREATE TYPE entry_version_action_enum AS ENUM ('created', 'updated', 'approved', 'unapproved', 'approval_reset', 'deleted');
CREATE TYPE venue_membership_role_event_type_enum AS ENUM ('assigned', 'changed');
CREATE TYPE staff_employment_basis_enum AS ENUM ('permanent', 'casual');
CREATE TYPE pay_assignment_mode_enum AS ENUM ('award_rate', 'xero_rate', 'roster_only', 'staff_default', 'legacy_unresolved');
CREATE TYPE staff_document_type_enum AS ENUM ('rsa_statement_of_attainment');
CREATE TYPE staff_document_status_enum AS ENUM ('pending_review', 'verified', 'rejected', 'expired');
CREATE TYPE award_penalty_kind_enum AS ENUM ('evening_after_7pm', 'late_night_after_midnight', 'saturday_penalty', 'sunday_penalty', 'public_holiday_penalty', 'delayed_meal_break_weekday', 'delayed_meal_break_saturday', 'delayed_meal_break_sunday', 'delayed_meal_break_public_holiday');
CREATE TYPE roster_layout_mode_enum AS ENUM ('day_rows', 'day_columns');
CREATE TYPE roster_day_publication_state_enum AS ENUM ('draft', 'published');
CREATE TYPE roster_template_scale_enum AS ENUM ('day', 'week');
CREATE TYPE roster_timesheet_group_classification_enum AS ENUM ('in_roster_group', 'no_roster_group');
CREATE TYPE feedback_type_enum AS ENUM ('bug', 'suggestion', 'other');
CREATE TYPE feedback_lifecycle_enum AS ENUM ('private', 'public', 'archived');
CREATE TYPE shift_type_colour_key_enum AS ENUM ('no_colour', 'palette_1', 'palette_2', 'palette_3', 'palette_4', 'palette_5', 'palette_6', 'palette_7', 'palette_8', 'palette_9', 'palette_10');
CREATE TYPE xero_sync_status_enum AS ENUM ('running', 'succeeded', 'failed');
CREATE TYPE xero_sync_kind_enum AS ENUM ('payroll_reference_data');
CREATE TYPE xero_reference_sync_category_enum AS ENUM ('xero_staff', 'pay_items', 'payroll_calendars', 'accounts');
CREATE TYPE xero_staff_mapping_status_enum AS ENUM ('unmapped', 'verified', 'not_applicable', 'stale');
CREATE TYPE xero_earnings_rate_mapping_status_enum AS ENUM ('unmapped', 'verified', 'stale');
CREATE TYPE xero_pay_item_account_code_selection_status_enum AS ENUM ('none', 'verified', 'stale');
CREATE TYPE xero_pay_item_requirement_status_enum AS ENUM ('proposed', 'matched', 'created', 'ignored', 'stale', 'rate_changed');
CREATE TYPE xero_submission_source_kind_enum AS ENUM ('approved_timesheets');
CREATE TYPE xero_submission_run_status_enum AS ENUM ('previewed', 'blocked', 'pending', 'submitted', 'partially_failed', 'failed', 'superseded');
CREATE TYPE xero_timesheet_preparation_run_status_enum AS ENUM ('started', 'preparing', 'needs_reconnect', 'needs_approval', 'blocked', 'resolved', 'ready_for_preview', 'previewed', 'submitted', 'failed', 'cancelled');
CREATE TYPE xero_timesheet_preparation_decision_kind_enum AS ENUM ('staff_auto_match', 'staff_manual_mapping', 'staff_not_paid', 'staff_step_approved', 'pay_item_create', 'account_code', 'calendar_selection');
CREATE TYPE xero_timesheet_preparation_decision_status_enum AS ENUM ('pending', 'proposed', 'applied', 'blocked', 'resolved', 'dismissed');
CREATE TYPE xero_timesheet_submission_status_enum AS ENUM ('blocked', 'pending', 'submitted', 'failed', 'skipped', 'superseded');

-- schema-nav: identity-and-access
CREATE TABLE venues (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    name TEXT NOT NULL,
    status venue_status_enum DEFAULT 'active' NOT NULL,
    closed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    closed_by_user_id UUID DEFAULT NULL,
    retention_until TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120))
);
CREATE TABLE users (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    email TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    user_role TEXT DEFAULT 'staff' NOT NULL,
    platform_role platform_role_enum DEFAULT NULL,
    is_profile_completed BOOLEAN DEFAULT FALSE NOT NULL,
    email_verified_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    locked_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    failed_login_attempts INT DEFAULT 0 NOT NULL,
    session_version INT DEFAULT 0 NOT NULL,
    deactivated_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deactivated_by_user_id UUID DEFAULT NULL,
    deactivation_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK ((char_length(btrim(email)) > 0) AND (char_length(email) <= 254)),
    CHECK (session_version >= 0),
    CHECK ((user_role = 'staff') OR (user_role = 'manager') OR (user_role = 'admin'))
);
ALTER TABLE venues
    ADD CONSTRAINT venues_closed_by_user_id_fk
    FOREIGN KEY (closed_by_user_id) REFERENCES users (id) ON DELETE RESTRICT;
ALTER TABLE users
    ADD CONSTRAINT users_deactivated_by_user_id_fk
    FOREIGN KEY (deactivated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT;
CREATE TABLE email_verification_tokens (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    token TEXT NOT NULL,
    sent_to_email TEXT NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    consumed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(token),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
);
CREATE TABLE passkeys (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    credential_id BYTEA NOT NULL,
    public_key BYTEA NOT NULL,
    sign_count BIGINT DEFAULT 0 NOT NULL,
    name TEXT DEFAULT 'Passkey' NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    last_used_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(credential_id),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120))
);
CREATE TABLE passkey_recovery_codes (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    code_hash TEXT NOT NULL,
    used_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(user_id),
    UNIQUE(code_hash),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    CHECK (char_length(btrim(code_hash)) > 0)
);
CREATE TABLE passkey_setup_tokens (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    requested_by_user_id UUID DEFAULT NULL,
    venue_id UUID DEFAULT NULL,
    token_hash TEXT NOT NULL,
    delivery_token_ciphertext TEXT DEFAULT NULL,
    purpose TEXT NOT NULL,
    sent_to_email TEXT NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    consumed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(token_hash),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE CASCADE,
    CHECK ((purpose = 'self_new_device') OR (purpose = 'staff_new_device') OR (purpose = 'staff_recovery')),
    CHECK ((char_length(btrim(sent_to_email)) > 0) AND (char_length(sent_to_email) <= 254)),
    CHECK (char_length(btrim(token_hash)) > 0),
    CHECK ((delivery_token_ciphertext IS NULL) OR (char_length(btrim(delivery_token_ciphertext)) > 0))
);
CREATE TABLE password_reset_tokens (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    requested_by_user_id UUID DEFAULT NULL,
    venue_id UUID NOT NULL,
    token_hash TEXT NOT NULL,
    delivery_token_ciphertext TEXT DEFAULT NULL,
    sent_to_email TEXT NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    consumed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(token_hash),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE CASCADE,
    CHECK ((char_length(btrim(sent_to_email)) > 0) AND (char_length(sent_to_email) <= 254)),
    CHECK (char_length(btrim(token_hash)) > 0),
    CHECK ((delivery_token_ciphertext IS NULL) OR (char_length(btrim(delivery_token_ciphertext)) > 0))
);
CREATE TABLE user_preferences (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    user_id UUID NOT NULL,
    roster_layout_mode roster_layout_mode_enum DEFAULT 'day_rows' NOT NULL,
    show_shift_type_highlights BOOLEAN DEFAULT TRUE NOT NULL,
    show_wage_estimates BOOLEAN DEFAULT FALSE NOT NULL,
    show_timesheet_wage_estimates BOOLEAN DEFAULT TRUE NOT NULL,
    highlight_own_live_shifts BOOLEAN DEFAULT TRUE NOT NULL,
    hide_approved BOOLEAN DEFAULT FALSE NOT NULL,
    show_timesheet_suggestions BOOLEAN DEFAULT TRUE NOT NULL,
    timesheet_preferences_initialized_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    manager_mode_enabled BOOLEAN DEFAULT TRUE NOT NULL,
    timesheet_wage_display_mode wage_display_mode_enum DEFAULT 'hidden' NOT NULL,
    roster_pay_display_mode roster_pay_display_mode DEFAULT 'roster_pay_hidden' NOT NULL,
    roster_fit_whole_week BOOLEAN DEFAULT FALSE NOT NULL,
    UNIQUE(user_id),
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE CASCADE
);
CREATE TABLE venue_memberships (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    user_id UUID NOT NULL,
    venue_role venue_role_enum DEFAULT 'worker' NOT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE venue_invitations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    invited_by_user_id UUID,
    accepted_by_user_id UUID,
    staff_id UUID DEFAULT NULL,
    email TEXT NOT NULL,
    invite_role venue_role_enum DEFAULT 'worker' NOT NULL,
    status invitation_status_enum DEFAULT 'pending' NOT NULL,
    delivery_status invitation_delivery_status_enum DEFAULT 'queued' NOT NULL,
    delivery_error TEXT DEFAULT NULL,
    delivered_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    accepted_at TIMESTAMP WITH TIME ZONE,
    expires_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE CASCADE,
    FOREIGN KEY (invited_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (accepted_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    CHECK ((char_length(btrim(email)) > 0) AND (char_length(email) <= 254))
);
CREATE TABLE venue_onboarding_invitations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    invited_by_user_id UUID,
    accepted_by_user_id UUID,
    email TEXT NOT NULL,
    status invitation_status_enum DEFAULT 'pending' NOT NULL,
    delivery_status invitation_delivery_status_enum DEFAULT 'queued' NOT NULL,
    delivery_error TEXT DEFAULT NULL,
    delivered_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    accepted_at TIMESTAMP WITH TIME ZONE,
    expires_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (invited_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (accepted_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    CHECK ((char_length(btrim(email)) > 0) AND (char_length(email) <= 254))
);

-- schema-nav: staff-profiles
CREATE TABLE staff (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    user_id UUID,
    first_name TEXT NOT NULL,
    last_name TEXT NOT NULL,
    preferred_name TEXT DEFAULT NULL,
    phone TEXT NOT NULL,
    emergency_contact_name TEXT NOT NULL,
    emergency_contact_phone TEXT NOT NULL,
    ideal_shifts_per_week INT DEFAULT 0 NOT NULL,
    employment_basis staff_employment_basis_enum DEFAULT 'casual' NOT NULL,
    pay_assignment_mode pay_assignment_mode_enum DEFAULT 'roster_only' NOT NULL,
    default_award_level_id UUID DEFAULT NULL,
    imported_xero_pay_item_id UUID DEFAULT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(first_name)) > 0) AND (char_length(first_name) <= 80)),
    CHECK ((char_length(btrim(last_name)) > 0) AND (char_length(last_name) <= 80)),
    CHECK (preferred_name IS NULL OR ((char_length(btrim(preferred_name)) > 0) AND (char_length(preferred_name) <= 80))),
    CHECK ((char_length(btrim(phone)) > 0) AND (char_length(phone) <= 80)),
    CHECK ((char_length(btrim(emergency_contact_name)) > 0) AND (char_length(emergency_contact_name) <= 120)),
    CHECK ((char_length(btrim(emergency_contact_phone)) > 0) AND (char_length(emergency_contact_phone) <= 80)),
    CHECK ((ideal_shifts_per_week >= 0) AND (ideal_shifts_per_week <= 7)),
    CHECK (
        (pay_assignment_mode = 'award_rate' AND default_award_level_id IS NOT NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'xero_rate' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NOT NULL)
        OR (pay_assignment_mode = 'roster_only' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'legacy_unresolved' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    )
);

-- schema-nav: staff-documents
CREATE TABLE staff_documents (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    document_type staff_document_type_enum DEFAULT 'rsa_statement_of_attainment' NOT NULL,
    status staff_document_status_enum DEFAULT 'pending_review' NOT NULL,
    issue_date DATE DEFAULT NULL,
    expiry_date DATE NOT NULL,
    issuing_authority TEXT DEFAULT NULL,
    document_number TEXT DEFAULT NULL,
    file_name TEXT NOT NULL,
    content_type TEXT NOT NULL,
    file_encoding TEXT DEFAULT 'base64' NOT NULL,
    file_contents TEXT NOT NULL,
    extraction_method TEXT DEFAULT NULL,
    extraction_confidence INT DEFAULT NULL,
    extraction_warnings_json JSONB DEFAULT NULL,
    extracted_subject_name TEXT DEFAULT NULL,
    uploaded_by_user_id UUID NOT NULL,
    reviewed_by_user_id UUID DEFAULT NULL,
    reviewed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    rejection_reason TEXT DEFAULT NULL,
    expiry_reminder_sent_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    expired_reminder_sent_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (uploaded_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (reviewed_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (issue_date IS NULL OR issue_date <= expiry_date),
    CHECK ((char_length(btrim(file_name)) > 0) AND (char_length(file_name) <= 255)),
    CHECK ((char_length(btrim(content_type)) > 0) AND (char_length(content_type) <= 120)),
    CHECK (file_encoding = 'base64'),
    CHECK (char_length(file_contents) > 0),
    CHECK (issuing_authority IS NULL OR ((char_length(btrim(issuing_authority)) > 0) AND (char_length(issuing_authority) <= 160))),
    CHECK (document_number IS NULL OR ((char_length(btrim(document_number)) > 0) AND (char_length(document_number) <= 80))),
    CHECK (extraction_method IS NULL OR ((char_length(btrim(extraction_method)) > 0) AND (char_length(extraction_method) <= 160))),
    CHECK (extraction_confidence IS NULL OR extraction_confidence >= 0),
    CHECK (extraction_confidence IS NULL OR extraction_confidence <= 100),
    CHECK (extraction_warnings_json IS NULL OR jsonb_typeof(extraction_warnings_json) = 'array'),
    CHECK (extracted_subject_name IS NULL OR ((char_length(btrim(extracted_subject_name)) > 0) AND (char_length(extracted_subject_name) <= 160))),
    CHECK (rejection_reason IS NULL OR ((char_length(btrim(rejection_reason)) > 0) AND (char_length(rejection_reason) <= 500))),
    CHECK (((status = 'rejected') AND rejection_reason IS NOT NULL) OR (status <> 'rejected')),
    CHECK ((reviewed_at IS NULL AND reviewed_by_user_id IS NULL) OR (reviewed_at IS NOT NULL AND reviewed_by_user_id IS NOT NULL))
);

-- schema-nav: venue-config
CREATE TABLE shift_types (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    name TEXT NOT NULL,
    sort_order INT DEFAULT 0 NOT NULL,
    pay_assignment_mode pay_assignment_mode_enum DEFAULT 'staff_default' NOT NULL,
    override_award_level_id UUID DEFAULT NULL,
    imported_xero_pay_item_id UUID DEFAULT NULL,
    colour_key shift_type_colour_key_enum DEFAULT 'no_colour' NOT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120)),
    CHECK (
        (pay_assignment_mode = 'award_rate' AND override_award_level_id IS NOT NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'xero_rate' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NOT NULL)
        OR (pay_assignment_mode = 'roster_only' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'staff_default' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    )
);

-- schema-nav: roster-group-config
CREATE TABLE roster_groups (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    name TEXT NOT NULL,
    sort_order INT DEFAULT 0 NOT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    is_default BOOLEAN DEFAULT FALSE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120))
);
CREATE TABLE staff_roster_groups (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    staff_id UUID NOT NULL,
    roster_group_id UUID NOT NULL,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE slot_names (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    roster_group_id UUID NOT NULL,
    name TEXT NOT NULL,
    sort_order INT DEFAULT 0 NOT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120))
);
CREATE TABLE day_names (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    weekday_index INT NOT NULL,
    name TEXT NOT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(venue_id, weekday_index),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((weekday_index >= 0) AND (weekday_index <= 6))
);
-- auto_timesheet_creation_enabled is a deprecated compatibility column;
-- background roster-to-timesheet creation is retired.
CREATE TABLE venue_config (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    timezone TEXT NOT NULL,
    roster_week_starts_on INT NOT NULL,
    roster_calendar_revision INT DEFAULT 1 NOT NULL,
    late_to_early_min_start_gap_minutes INT DEFAULT 0 NOT NULL,
    time_picker_start_minute_of_day INT DEFAULT 360 NOT NULL,
    time_picker_final_selectable_minute_of_day INT DEFAULT 345 NOT NULL,
    minute_precision_shift_times_enabled BOOLEAN DEFAULT FALSE NOT NULL,
    roster_end_times_enabled BOOLEAN DEFAULT TRUE NOT NULL,
    roster_layout_mode roster_layout_mode_enum DEFAULT 'day_columns' NOT NULL,
    default_staff_pay_assignment_mode pay_assignment_mode_enum DEFAULT 'roster_only' NOT NULL,
    default_staff_award_level_id UUID DEFAULT NULL,
    auto_timesheet_creation_enabled BOOLEAN DEFAULT FALSE NOT NULL,
    staff_timesheet_edit_window_days INT DEFAULT 7 NOT NULL,
    unavailable_staff_warning_threshold INT DEFAULT NULL,
    public_holiday_jurisdiction TEXT DEFAULT 'VIC' NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    unavailable_staff_daily_maximum INT DEFAULT NULL,
    UNIQUE(venue_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    CHECK ((roster_week_starts_on >= 0) AND (roster_week_starts_on <= 6)),
    CHECK (roster_calendar_revision > 0),
    CHECK (late_to_early_min_start_gap_minutes >= 0),
    CHECK ((time_picker_start_minute_of_day >= 0) AND (time_picker_start_minute_of_day < 1440) AND (MOD(time_picker_start_minute_of_day, 15) = 0)),
    CHECK ((time_picker_final_selectable_minute_of_day >= 0) AND (time_picker_final_selectable_minute_of_day < 1440) AND (MOD(time_picker_final_selectable_minute_of_day, 15) = 0)),
    CHECK (time_picker_start_minute_of_day <> time_picker_final_selectable_minute_of_day),
    CHECK (staff_timesheet_edit_window_days >= 0),
    CHECK (unavailable_staff_warning_threshold IS NULL OR ((unavailable_staff_warning_threshold >= 1) AND (unavailable_staff_warning_threshold <= 100))),
    CONSTRAINT venue_config_daily_maximum_range CHECK ((unavailable_staff_daily_maximum >= 1) AND (unavailable_staff_daily_maximum <= 100)),
    CONSTRAINT venue_config_warning_not_above_maximum CHECK (unavailable_staff_warning_threshold <= unavailable_staff_daily_maximum),
    CHECK (
        (default_staff_pay_assignment_mode = 'award_rate' AND default_staff_award_level_id IS NOT NULL)
        OR (default_staff_pay_assignment_mode = 'roster_only' AND default_staff_award_level_id IS NULL)
    )
);

-- schema-nav: pay-reference
CREATE TABLE staff_pay_versions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    pay_assignment_mode pay_assignment_mode_enum DEFAULT 'roster_only' NOT NULL,
    default_award_level_id UUID DEFAULT NULL,
    imported_xero_pay_item_id UUID DEFAULT NULL,
    employment_basis staff_employment_basis_enum NOT NULL,
    effective_from DATE NOT NULL,
    effective_to DATE DEFAULT NULL,
    superseded_by_id UUID DEFAULT NULL,
    created_by_user_id UUID NOT NULL,
    locked_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    locked_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (superseded_by_id) REFERENCES staff_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (locked_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (effective_to IS NULL OR effective_to >= effective_from),
    CHECK (
        (pay_assignment_mode = 'award_rate' AND default_award_level_id IS NOT NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'xero_rate' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NOT NULL)
        OR (pay_assignment_mode = 'roster_only' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'legacy_unresolved' AND default_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    )
);
CREATE TABLE shift_type_pay_versions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    shift_type_id UUID NOT NULL,
    pay_assignment_mode pay_assignment_mode_enum DEFAULT 'staff_default' NOT NULL,
    override_award_level_id UUID DEFAULT NULL,
    imported_xero_pay_item_id UUID DEFAULT NULL,
    payroll_label TEXT NOT NULL,
    effective_from DATE NOT NULL,
    effective_to DATE DEFAULT NULL,
    superseded_by_id UUID DEFAULT NULL,
    created_by_user_id UUID NOT NULL,
    locked_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    locked_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_id) REFERENCES shift_types (id) ON DELETE RESTRICT,
    FOREIGN KEY (superseded_by_id) REFERENCES shift_type_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (locked_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (effective_to IS NULL OR effective_to >= effective_from),
    CHECK (
        (pay_assignment_mode = 'award_rate' AND override_award_level_id IS NOT NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'xero_rate' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NOT NULL)
        OR (pay_assignment_mode = 'roster_only' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
        OR (pay_assignment_mode = 'staff_default' AND override_award_level_id IS NULL AND imported_xero_pay_item_id IS NULL)
    )
);
CREATE TABLE fwc_mapd_sync_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    status TEXT NOT NULL,
    requested_award_fixed_ids INT[] DEFAULT '{}' NOT NULL,
    synced_award_fixed_ids INT[] DEFAULT '{}' NOT NULL,
    fetched_award_count INT DEFAULT 0 NOT NULL,
    fetched_classification_count INT DEFAULT 0 NOT NULL,
    fetched_pay_rate_count INT DEFAULT 0 NOT NULL,
    fetched_penalty_rate_count INT DEFAULT 0 NOT NULL,
    fetched_wage_allowance_count INT DEFAULT 0 NOT NULL,
    error_message TEXT DEFAULT NULL,
    started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    finished_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK ((status = 'running') OR (status = 'succeeded') OR (status = 'failed'))
);
CREATE TABLE fwc_mapd_awards (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    award_id INT NOT NULL,
    code TEXT NOT NULL,
    name TEXT NOT NULL,
    award_operative_from DATE DEFAULT NULL,
    award_operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    version_number INT DEFAULT NULL,
    last_modified_datetime TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);
CREATE TABLE fwc_mapd_classifications (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    classification_fixed_id INT NOT NULL,
    classification TEXT NOT NULL,
    classification_level TEXT DEFAULT NULL,
    parent_classification_name TEXT DEFAULT NULL,
    clause_fixed_id INT DEFAULT NULL,
    clause_description TEXT DEFAULT NULL,
    clauses JSONB DEFAULT '[]'::JSONB NOT NULL,
    next_down_classification_fixed_id INT DEFAULT NULL,
    next_up_classification_fixed_id INT DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    version_number INT DEFAULT NULL,
    last_modified_datetime TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);
CREATE TABLE fwc_mapd_pay_rates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    classification_fixed_id INT DEFAULT NULL,
    classification TEXT NOT NULL,
    classification_level TEXT DEFAULT NULL,
    parent_classification_name TEXT DEFAULT NULL,
    employee_rate_type_code TEXT DEFAULT NULL,
    base_pay_rate_id TEXT DEFAULT NULL,
    base_rate NUMERIC(12,4) DEFAULT NULL,
    base_rate_type TEXT DEFAULT NULL,
    calculated_pay_rate_id TEXT DEFAULT NULL,
    calculated_rate NUMERIC(12,4) DEFAULT NULL,
    calculated_rate_type TEXT DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    version_number INT DEFAULT NULL,
    last_modified_datetime TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);
CREATE TABLE fwc_mapd_penalty_rates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    classification_fixed_id INT DEFAULT NULL,
    classification TEXT NOT NULL,
    classification_level TEXT DEFAULT NULL,
    parent_classification_name TEXT DEFAULT NULL,
    clause_description TEXT DEFAULT NULL,
    employee_rate_type_code TEXT DEFAULT NULL,
    base_pay_rate_id TEXT DEFAULT NULL,
    penalty_fixed_id INT DEFAULT NULL,
    penalty_description TEXT DEFAULT NULL,
    penalty_text TEXT DEFAULT NULL,
    rate NUMERIC(12,4) DEFAULT NULL,
    penalty_rate_unit TEXT DEFAULT NULL,
    penalty_calculated_value NUMERIC(12,4) DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    version_number INT DEFAULT NULL,
    last_modified_datetime TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);
CREATE TABLE fwc_mapd_wage_allowances (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    wage_allowance_fixed_id INT DEFAULT NULL,
    clause_fixed_id INT DEFAULT NULL,
    clauses TEXT DEFAULT NULL,
    allowance TEXT DEFAULT NULL,
    allowance_type TEXT DEFAULT NULL,
    is_all_purpose BOOLEAN DEFAULT NULL,
    rate NUMERIC(12,4) DEFAULT NULL,
    base_rate NUMERIC(12,4) DEFAULT NULL,
    base_pay_rate_id TEXT DEFAULT NULL,
    rate_unit TEXT DEFAULT NULL,
    allowance_amount NUMERIC(12,4) DEFAULT NULL,
    payment_frequency TEXT DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    version_number INT DEFAULT NULL,
    last_modified_datetime TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL
);
CREATE TABLE award_levels (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    classification_fixed_id INT NOT NULL,
    classification TEXT NOT NULL,
    classification_level TEXT DEFAULT NULL,
    parent_classification_name TEXT DEFAULT NULL,
    clause_description TEXT DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    raw_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(award_fixed_id, classification_fixed_id)
);
ALTER TABLE staff
    ADD CONSTRAINT staff_default_award_level_id_fk
    FOREIGN KEY (default_award_level_id) REFERENCES award_levels (id) ON DELETE SET NULL;
ALTER TABLE shift_types
    ADD CONSTRAINT shift_types_override_award_level_id_fk
    FOREIGN KEY (override_award_level_id) REFERENCES award_levels (id) ON DELETE SET NULL;
ALTER TABLE venue_config
    ADD CONSTRAINT venue_config_default_staff_award_level_id_fk
    FOREIGN KEY (default_staff_award_level_id) REFERENCES award_levels (id) ON DELETE RESTRICT;
CREATE TABLE award_level_base_rates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_level_id UUID NOT NULL,
    employment_basis staff_employment_basis_enum NOT NULL,
    fwc_mapd_pay_rate_id UUID NOT NULL,
    hourly_rate NUMERIC(12,4) NOT NULL,
    rate_label TEXT NOT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(award_level_id, employment_basis, operative_from, operative_to),
    FOREIGN KEY (award_level_id) REFERENCES award_levels (id) ON DELETE CASCADE,
    FOREIGN KEY (fwc_mapd_pay_rate_id) REFERENCES fwc_mapd_pay_rates (id) ON DELETE CASCADE
);
CREATE TABLE award_level_penalty_rates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_level_id UUID NOT NULL,
    employment_basis staff_employment_basis_enum NOT NULL,
    penalty_kind award_penalty_kind_enum NOT NULL,
    fwc_mapd_penalty_rate_id UUID NOT NULL,
    hourly_rate NUMERIC(12,4) NOT NULL,
    starts_at_time TIME DEFAULT NULL,
    ends_at_time TIME DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(award_level_id, employment_basis, penalty_kind, operative_from, operative_to),
    FOREIGN KEY (award_level_id) REFERENCES award_levels (id) ON DELETE CASCADE,
    FOREIGN KEY (fwc_mapd_penalty_rate_id) REFERENCES fwc_mapd_penalty_rates (id) ON DELETE CASCADE
);
CREATE TABLE award_time_penalty_allowances (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    award_fixed_id INT NOT NULL,
    penalty_kind award_penalty_kind_enum NOT NULL,
    fwc_mapd_wage_allowance_id UUID NOT NULL,
    rate_percent NUMERIC(12,4) DEFAULT NULL,
    hourly_amount NUMERIC(12,4) NOT NULL,
    starts_at_time TIME DEFAULT NULL,
    ends_at_time TIME DEFAULT NULL,
    operative_from DATE DEFAULT NULL,
    operative_to DATE DEFAULT NULL,
    published_year INT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(award_fixed_id, penalty_kind, operative_from, operative_to),
    FOREIGN KEY (fwc_mapd_wage_allowance_id) REFERENCES fwc_mapd_wage_allowances (id) ON DELETE CASCADE
);
CREATE TABLE public_holidays (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    jurisdiction TEXT NOT NULL,
    holiday_date DATE NOT NULL,
    name TEXT NOT NULL,
    region TEXT DEFAULT NULL,
    is_regional BOOLEAN DEFAULT FALSE NOT NULL,
    source TEXT DEFAULT NULL,
    source_id TEXT DEFAULT NULL,
    source_url TEXT DEFAULT NULL,
    description TEXT DEFAULT NULL,
    imported_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(jurisdiction, holiday_date, name, region)
);

-- Acceptance is durable independently of the mutable calendar rows. Each v2
-- batch retains before/after dates for operator recovery, never credentials.
CREATE TABLE public_holiday_import_batches (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    jurisdiction TEXT NOT NULL,
    target_years INT[] NOT NULL,
    accepted_at TIMESTAMP WITH TIME ZONE NOT NULL,
    source TEXT NOT NULL,
    previous_calendar JSONB DEFAULT '[]'::JSONB NOT NULL,
    accepted_calendar JSONB DEFAULT '[]'::JSONB NOT NULL,
    reviewed_by_user_id UUID DEFAULT NULL,
    FOREIGN KEY (reviewed_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (cardinality(target_years) > 0),
    CHECK ((source = 'datavic_v2') OR (source = 'legacy_import'))
);

-- Reviewed calendars are explicit authority, never fabricated provider imports.
CREATE TABLE public_holiday_overrides (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    jurisdiction TEXT NOT NULL,
    target_year INT NOT NULL,
    snapshot_key TEXT NOT NULL UNIQUE,
    source_url TEXT NOT NULL,
    verified_at TIMESTAMP WITH TIME ZONE NOT NULL,
    review_due_at TIMESTAMP WITH TIME ZONE NOT NULL,
    retired_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    correction_before JSONB NOT NULL,
    correction_after JSONB NOT NULL,
    review_cycle INT DEFAULT 1 NOT NULL,
    reviewed_by_user_id UUID DEFAULT NULL,
    review_action TEXT DEFAULT 'initial_verification' NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CONSTRAINT public_holiday_override_reviewer_fk FOREIGN KEY (reviewed_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (review_due_at > verified_at),
    CONSTRAINT public_holiday_override_review_cycle_positive CHECK (review_cycle > 0),
    CONSTRAINT public_holiday_override_review_action_bounded CHECK ((char_length(review_action) >= 1) AND (char_length(review_action) <= 160))
);
CREATE UNIQUE INDEX public_holiday_overrides_active_year ON public_holiday_overrides (jurisdiction, target_year) WHERE retired_at IS NULL;

CREATE FUNCTION protect_public_holiday_override() RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        IF NOT OLD.is_regional AND EXISTS (
            SELECT 1 FROM public.public_holiday_overrides
            WHERE retired_at IS NULL AND jurisdiction = OLD.jurisdiction
              AND target_year = EXTRACT(YEAR FROM OLD.holiday_date)::INT
        ) THEN
            RAISE EXCEPTION 'Public holiday year is protected by a reviewed override';
        END IF;
    END IF;
    IF TG_OP <> 'DELETE' THEN
        IF NOT NEW.is_regional AND EXISTS (
            SELECT 1 FROM public.public_holiday_overrides
            WHERE retired_at IS NULL AND jurisdiction = NEW.jurisdiction
              AND target_year = EXTRACT(YEAR FROM NEW.holiday_date)::INT
        ) THEN
            RAISE EXCEPTION 'Public holiday year is protected by a reviewed override';
        END IF;
        RETURN NEW;
    END IF;
    RETURN OLD;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER protect_public_holiday_override BEFORE INSERT OR UPDATE OR DELETE ON public_holidays FOR EACH ROW EXECUTE FUNCTION protect_public_holiday_override();

-- schema-nav: live-invalidations
-- Durable handoff for typed Surface resources. Payloads are versioned JSON so
-- adding a resource never requires database DDL.
CREATE SEQUENCE live_invalidation_events_sequence_number_seq;
CREATE TABLE live_invalidation_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    sequence_number INT DEFAULT nextval('live_invalidation_events_sequence_number_seq') NOT NULL UNIQUE,
    source TEXT NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK ((char_length(btrim(source)) > 0) AND (char_length(source) <= 120))
);
CREATE TABLE live_invalidation_event_resources (
    event_id UUID NOT NULL,
    resource_key TEXT NOT NULL,
    resource_payload JSONB NOT NULL,
    PRIMARY KEY (event_id, resource_key),
    FOREIGN KEY (event_id) REFERENCES live_invalidation_events (id) ON DELETE CASCADE,
    CHECK (octet_length(resource_key) <= 2048),
    CHECK (octet_length(resource_payload::TEXT) <= 8192)
);
-- Historical event headers are prunable; latest_event_id is opaque publication
-- provenance while latest_event_sequence remains authority.
CREATE TABLE live_resource_versions (
    resource_key TEXT PRIMARY KEY NOT NULL,
    resource_payload JSONB NOT NULL,
    latest_event_id UUID NOT NULL,
    latest_event_sequence INT NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK (octet_length(resource_key) <= 2048),
    CHECK (octet_length(resource_payload::TEXT) <= 8192)
);

-- schema-nav: async-jobs
CREATE TABLE app_jobs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    status JOB_STATUS DEFAULT 'job_status_not_started' NOT NULL,
    last_error TEXT DEFAULT NULL,
    attempts_count INT DEFAULT 0 NOT NULL,
    locked_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    locked_by UUID DEFAULT NULL,
    run_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    job_kind TEXT NOT NULL,
    payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    payload_schema_version INT DEFAULT 1 NOT NULL,
    requested_by_user_id UUID DEFAULT NULL,
    venue_id UUID DEFAULT NULL,
    related_table TEXT DEFAULT NULL,
    related_id UUID DEFAULT NULL,
    dedupe_key TEXT DEFAULT NULL,
    progress JSONB DEFAULT '{}'::JSONB NOT NULL,
    result JSONB DEFAULT '{}'::JSONB NOT NULL,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE SET NULL
);

-- Durable single-fire operational incident authority. Producers retain only
-- bounded symptom codes and safe metadata; raw provider errors never belong here.
CREATE TABLE operational_incidents (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    category TEXT NOT NULL,
    scope_key TEXT NOT NULL,
    stable_identity TEXT NOT NULL,
    affected_source TEXT NOT NULL,
    venue_id UUID DEFAULT NULL,
    first_observed_at TIMESTAMP WITH TIME ZONE NOT NULL,
    last_observed_at TIMESTAMP WITH TIME ZONE NOT NULL,
    opened_at TIMESTAMP WITH TIME ZONE NOT NULL,
    resolved_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    state TEXT NOT NULL,
    severity TEXT NOT NULL,
    impact_key TEXT NOT NULL,
    impact_rank INT NOT NULL,
    symptom_codes JSONB DEFAULT '[]'::JSONB NOT NULL,
    safe_metadata JSONB DEFAULT '{}'::JSONB NOT NULL,
    occurrence_count INT DEFAULT 1 NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (category, scope_key, stable_identity),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    CHECK ((state = 'open') OR (state = 'resolved')),
    CHECK ((severity = 'info') OR (severity = 'warning') OR (severity = 'critical')),
    CHECK ((impact_rank >= 0) AND (impact_rank <= 100)),
    CHECK (occurrence_count > 0),
    CHECK ((char_length(category) >= 1) AND (char_length(category) <= 80)),
    CHECK ((char_length(scope_key) >= 1) AND (char_length(scope_key) <= 160)),
    CHECK ((char_length(stable_identity) >= 1) AND (char_length(stable_identity) <= 240)),
    CHECK ((char_length(affected_source) >= 1) AND (char_length(affected_source) <= 120)),
    CHECK ((char_length(impact_key) >= 1) AND (char_length(impact_key) <= 160)),
    CHECK (jsonb_typeof(symptom_codes) = 'array'),
    CHECK (octet_length(symptom_codes::TEXT) <= 2048),
    CHECK (jsonb_typeof(safe_metadata) = 'object'),
    CHECK (octet_length(safe_metadata::TEXT) <= 4096)
);
CREATE TABLE operational_incident_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    operational_incident_id UUID NOT NULL,
    event_sequence INT NOT NULL,
    transition TEXT NOT NULL,
    event_key TEXT NOT NULL,
    observed_at TIMESTAMP WITH TIME ZONE NOT NULL,
    severity TEXT NOT NULL,
    impact_key TEXT NOT NULL,
    symptom_codes JSONB DEFAULT '[]'::JSONB NOT NULL,
    safe_metadata JSONB DEFAULT '{}'::JSONB NOT NULL,
    notification_required BOOLEAN NOT NULL,
    eligible_recipient_count INT DEFAULT 0 NOT NULL,
    recipients_reconciled_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (operational_incident_id, event_sequence),
    UNIQUE (event_key),
    FOREIGN KEY (operational_incident_id) REFERENCES operational_incidents (id) ON DELETE RESTRICT,
    CHECK (event_sequence > 0),
    CHECK ((transition = 'opened') OR (transition = 'impact_escalated') OR (transition = 'recovered') OR (transition = 'recurred')),
    CHECK ((severity = 'info') OR (severity = 'warning') OR (severity = 'critical')),
    CHECK (eligible_recipient_count >= 0),
    CHECK ((char_length(event_key) >= 1) AND (char_length(event_key) <= 320)),
    CHECK ((char_length(impact_key) >= 1) AND (char_length(impact_key) <= 160)),
    CHECK (jsonb_typeof(symptom_codes) = 'array'),
    CHECK (octet_length(symptom_codes::TEXT) <= 2048),
    CHECK (jsonb_typeof(safe_metadata) = 'object'),
    CHECK (octet_length(safe_metadata::TEXT) <= 4096)
);
CREATE TABLE operational_incident_event_recipients (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    operational_incident_event_id UUID NOT NULL,
    recipient_user_id UUID NOT NULL,
    recipient_address TEXT NOT NULL,
    recipient_address_digest TEXT NOT NULL,
    email_delivery_job_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (operational_incident_event_id, recipient_user_id, recipient_address_digest),
    FOREIGN KEY (operational_incident_event_id) REFERENCES operational_incident_events (id) ON DELETE RESTRICT,
    FOREIGN KEY (recipient_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (email_delivery_job_id) REFERENCES app_jobs (id) ON DELETE RESTRICT,
    CHECK ((char_length(recipient_address) >= 3) AND (char_length(recipient_address) <= 320)),
    CHECK (char_length(recipient_address_digest) = 64)
);
CREATE TABLE email_delivery_provider_states (
    email_delivery_job_id UUID PRIMARY KEY NOT NULL,
    message_id TEXT NOT NULL,
    provider_email_id TEXT DEFAULT NULL,
    smtp_accepted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    provider_status TEXT DEFAULT 'unknown' NOT NULL,
    provider_status_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (message_id),
    UNIQUE (provider_email_id),
    FOREIGN KEY (email_delivery_job_id) REFERENCES app_jobs (id) ON DELETE RESTRICT,
    CHECK ((provider_status = 'unknown') OR (provider_status = 'delivered') OR (provider_status = 'bounced') OR (provider_status = 'complained') OR (provider_status = 'failed') OR (provider_status = 'suppressed')),
    CHECK ((char_length(message_id) >= 3) AND (char_length(message_id) <= 320)),
    CHECK (provider_email_id IS NULL OR char_length(provider_email_id) <= 160)
);
CREATE TABLE email_delivery_webhook_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    svix_id TEXT NOT NULL,
    signature_timestamp TIMESTAMP WITH TIME ZONE NOT NULL,
    event_type TEXT NOT NULL,
    provider_email_id TEXT NOT NULL,
    message_id TEXT DEFAULT NULL,
    event_at TIMESTAMP WITH TIME ZONE NOT NULL,
    received_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    processing_outcome TEXT NOT NULL,
    UNIQUE (svix_id),
    CHECK ((event_type = 'email.sent') OR (event_type = 'email.delivered') OR (event_type = 'email.bounced') OR (event_type = 'email.complained') OR (event_type = 'email.failed') OR (event_type = 'email.suppressed')),
    CHECK ((processing_outcome = 'correlated') OR (processing_outcome = 'unknown_message') OR (processing_outcome = 'ignored_older_status')),
    CHECK ((char_length(svix_id) >= 1) AND (char_length(svix_id) <= 160)),
    CHECK ((char_length(provider_email_id) >= 1) AND (char_length(provider_email_id) <= 160)),
    CHECK (message_id IS NULL OR char_length(message_id) <= 320)
);
CREATE TABLE email_delivery_resend_requests (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    original_email_delivery_job_id UUID NOT NULL,
    replacement_email_delivery_job_id UUID DEFAULT NULL,
    requested_by_user_id UUID NOT NULL,
    reason TEXT NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (replacement_email_delivery_job_id),
    FOREIGN KEY (original_email_delivery_job_id) REFERENCES app_jobs (id) ON DELETE RESTRICT,
    FOREIGN KEY (replacement_email_delivery_job_id) REFERENCES app_jobs (id) ON DELETE RESTRICT,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(reason) >= 1) AND (char_length(reason) <= 240))
);

-- schema-nav: roster-planning
CREATE TABLE roster_templates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_group_id UUID NOT NULL,
    name TEXT NOT NULL,
    scale roster_template_scale_enum NOT NULL,
    completion_id UUID DEFAULT uuid_generate_v4() NOT NULL,
    created_by_user_id UUID NOT NULL,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120)),
    CHECK (name = btrim(name))
);
CREATE TABLE roster_template_days (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_template_id UUID NOT NULL,
    day_index INT NOT NULL,
    weekday_index INT DEFAULT NULL,
    is_closed BOOLEAN DEFAULT FALSE NOT NULL,
    row_count INT DEFAULT 2 NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(roster_template_id, day_index),
    FOREIGN KEY (roster_template_id) REFERENCES roster_templates (id) ON DELETE CASCADE,
    CHECK ((day_index >= 0) AND (day_index <= 6)),
    CHECK (weekday_index IS NULL OR ((weekday_index >= 0) AND (weekday_index <= 6))),
    CHECK (row_count >= 0)
);
CREATE TABLE roster_template_columns (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_template_id UUID NOT NULL,
    name TEXT NOT NULL,
    sort_order INT DEFAULT 0 NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (roster_template_id) REFERENCES roster_templates (id) ON DELETE CASCADE,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120)),
    CHECK (name = btrim(name)),
    CHECK (sort_order >= 0)
);
CREATE TABLE roster_template_shifts (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_template_id UUID NOT NULL,
    roster_template_day_id UUID NOT NULL,
    roster_template_column_id UUID NOT NULL,
    assignment_state TEXT NOT NULL,
    staff_id UUID DEFAULT NULL,
    row_index INT NOT NULL,
    start_minute INT NOT NULL,
    end_minute INT NOT NULL,
    shift_type_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CONSTRAINT roster_template_shifts_assignment_shape_check CHECK (
        (assignment_state = 'staff' AND staff_id IS NOT NULL)
        OR (assignment_state = 'open' AND staff_id IS NULL)
    ),
    CONSTRAINT roster_template_shifts_assignment_state_check CHECK (assignment_state = 'staff' OR assignment_state = 'open'),
    CONSTRAINT roster_template_shifts_structure_check CHECK (end_minute > start_minute),
    CHECK (row_index >= 0),
    CHECK (start_minute >= 0),
    CHECK (end_minute <= 2880),
    FOREIGN KEY (roster_template_id) REFERENCES roster_templates (id) ON DELETE CASCADE,
    FOREIGN KEY (roster_template_day_id) REFERENCES roster_template_days (id) ON DELETE CASCADE,
    FOREIGN KEY (roster_template_column_id) REFERENCES roster_template_columns (id) ON DELETE CASCADE,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_id) REFERENCES shift_types (id) ON DELETE RESTRICT
);
CREATE TABLE roster_template_completions (
    id UUID PRIMARY KEY NOT NULL,
    roster_template_id UUID UNIQUE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (roster_template_id) REFERENCES roster_templates (id) ON DELETE CASCADE
);
ALTER TABLE roster_templates
    ADD CONSTRAINT roster_templates_complete_content_fk
    FOREIGN KEY (completion_id)
    REFERENCES roster_template_completions (id)
    DEFERRABLE INITIALLY DEFERRED;
CREATE TABLE roster_days (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    roster_group_id UUID NOT NULL,
    operational_date DATE NOT NULL,
    publication_state roster_day_publication_state_enum DEFAULT 'draft' NOT NULL,
    is_closed BOOLEAN DEFAULT FALSE NOT NULL,
    row_count INT DEFAULT 2 NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(roster_group_id, operational_date),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    CHECK (row_count >= 0)
);
CREATE TABLE roster_lanes (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_day_id UUID NOT NULL,
    name TEXT NOT NULL,
    sort_order INT DEFAULT 0 NOT NULL,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (roster_day_id) REFERENCES roster_days (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 120)),
    CHECK (sort_order >= 0)
);
CREATE TABLE roster_slots (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    roster_day_id UUID NOT NULL,
    roster_lane_id UUID NOT NULL,
    assignment_state TEXT NOT NULL,
    staff_id UUID,
    slot_sort_order INT DEFAULT 0 NOT NULL,
    row_index INT NOT NULL,
    starts_at TIMESTAMP WITH TIME ZONE,
    ends_at TIMESTAMP WITH TIME ZONE,
    timezone TEXT NOT NULL,
    shift_type_id UUID,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CONSTRAINT roster_slots_assignment_shape_check CHECK (
        (assignment_state = 'staff' AND staff_id IS NOT NULL)
        OR (assignment_state = 'open' AND staff_id IS NULL)
    ),
    CONSTRAINT roster_slots_assignment_state_check CHECK (assignment_state = 'staff' OR assignment_state = 'open'),
    CONSTRAINT roster_slots_active_structure_check CHECK (
        deleted_at IS NOT NULL
        OR (starts_at IS NOT NULL AND ends_at IS NOT NULL AND ends_at > starts_at AND shift_type_id IS NOT NULL)
    ),
    CHECK (row_index >= 0),
    CHECK (slot_sort_order >= 0),
    CHECK (starts_at IS NULL OR ends_at IS NULL OR ends_at > starts_at),
    CHECK (char_length(btrim(timezone)) > 0),
    CHECK (timezone = 'Australia/Melbourne'),
    FOREIGN KEY (roster_day_id) REFERENCES roster_days (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_lane_id) REFERENCES roster_lanes (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_id) REFERENCES shift_types (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE roster_notification_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    roster_group_id UUID NOT NULL,
    week_start DATE NOT NULL,
    window_end DATE NOT NULL,
    snapshot_schema_version INT DEFAULT 1 NOT NULL,
    roster_snapshot JSONB NOT NULL,
    recipient_snapshot JSONB NOT NULL,
    skipped_recipient_snapshot JSONB NOT NULL,
    requested_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (snapshot_schema_version > 0),
    CHECK (window_end > week_start),
    CHECK (jsonb_typeof(roster_snapshot) = 'object'),
    CHECK (jsonb_typeof(recipient_snapshot) = 'array'),
    CHECK (jsonb_typeof(skipped_recipient_snapshot) = 'array')
);
CREATE TABLE staff_shift_preferences (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    weekday_index INT NOT NULL,
    preferred_start_hour INT DEFAULT 9 NOT NULL,
    preferred_end_hour INT DEFAULT 17 NOT NULL,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((weekday_index >= 0) AND (weekday_index <= 6)),
    CHECK ((preferred_start_hour >= 5) AND (preferred_start_hour <= 23)),
    CHECK ((preferred_end_hour >= 5) AND (preferred_end_hour <= 23)),
    CHECK (preferred_start_hour <= preferred_end_hour)
);

-- schema-nav: leave-timesheets-audit
CREATE FUNCTION unavailability_blackout_range_is_valid(first_blocked_date DATE, last_blocked_date DATE)
RETURNS BOOLEAN AS $$
    SELECT last_blocked_date >= first_blocked_date
       AND last_blocked_date - first_blocked_date <= 365;
$$ LANGUAGE SQL;

CREATE FUNCTION unavailability_blackout_reason_is_valid(blackout_reason TEXT)
RETURNS BOOLEAN AS $$
    SELECT char_length(btrim(blackout_reason)) BETWEEN 3 AND 160;
$$ LANGUAGE SQL;

CREATE TABLE unavailability_blackouts (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    reason TEXT NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    CHECK (unavailability_blackout_range_is_valid(start_date, end_date)),
    CHECK (unavailability_blackout_reason_is_valid(reason))
);
CREATE INDEX unavailability_blackouts_venue_end_date_index ON unavailability_blackouts (venue_id, end_date);
CREATE TABLE leave_requests (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    status leave_request_status_enum DEFAULT 'pending' NOT NULL,
    notes TEXT,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (notes IS NULL OR char_length(notes) <= 1000),
    CHECK (end_date > start_date)
);
CREATE TABLE leave_policy_confirmations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    actor_user_id UUID NOT NULL,
    effective_user_id UUID NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    binding TEXT NOT NULL,
    conflicts JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (actor_user_id) REFERENCES users (id) ON DELETE CASCADE,
    FOREIGN KEY (effective_user_id) REFERENCES users (id) ON DELETE CASCADE,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE CASCADE,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE CASCADE
);
CREATE INDEX leave_policy_confirmations_created_at_idx ON leave_policy_confirmations (created_at);
CREATE TABLE leave_request_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    leave_request_id UUID NOT NULL,
    actor_user_id UUID NOT NULL,
    event_type leave_request_event_type_enum NOT NULL,
    previous_status leave_request_status_enum,
    new_status leave_request_status_enum,
    payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (leave_request_id) REFERENCES leave_requests (id) ON DELETE RESTRICT,
    FOREIGN KEY (actor_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE audit_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    actor_user_id UUID NOT NULL,
    event_type TEXT NOT NULL,
    target_table TEXT NOT NULL,
    target_id UUID NOT NULL,
    source_channel TEXT DEFAULT 'web' NOT NULL,
    payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (actor_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE user_feedback_items (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    submitted_by_user_id UUID NOT NULL,
    title TEXT NOT NULL,
    feedback_type feedback_type_enum DEFAULT 'bug' NOT NULL,
    lifecycle feedback_lifecycle_enum DEFAULT 'private' NOT NULL,
    published_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    published_by_user_id UUID DEFAULT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    status TEXT DEFAULT 'new' NOT NULL,
    priority TEXT DEFAULT 'normal' NOT NULL,
    content TEXT NOT NULL,
    submitted_path TEXT,
    user_agent TEXT,
    submitted_role TEXT DEFAULT NULL,
    viewport_width INTEGER DEFAULT NULL,
    viewport_height INTEGER DEFAULT NULL,
    device_pixel_ratio DOUBLE PRECISION DEFAULT NULL,
    device_class TEXT DEFAULT NULL,
    display_mode TEXT DEFAULT NULL,
    read_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    read_by_user_id UUID DEFAULT NULL,
    support_note TEXT,
    resolved_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    resolved_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (submitted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CONSTRAINT user_feedback_items_published_by_fk FOREIGN KEY (published_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CONSTRAINT user_feedback_items_archived_by_fk FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (read_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (resolved_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((status = 'new') OR (status = 'triaged') OR (status = 'planned') OR (status = 'in_progress') OR (status = 'done') OR (status = 'closed')),
    CHECK ((priority = 'low') OR (priority = 'normal') OR (priority = 'high')),
    CONSTRAINT user_feedback_items_title_check CHECK ((char_length(regexp_replace(title, '[[:space:]]', '', 'g')) >= 1) AND (char_length(title) <= 120)),
    CONSTRAINT user_feedback_items_lifecycle_facts_check CHECK (
        (lifecycle = 'private' AND published_at IS NULL AND published_by_user_id IS NULL AND archived_at IS NULL AND archived_by_user_id IS NULL)
        OR (lifecycle = 'public' AND published_at IS NOT NULL AND published_by_user_id IS NOT NULL AND archived_at IS NULL AND archived_by_user_id IS NULL)
        OR (lifecycle = 'archived' AND archived_at IS NOT NULL AND archived_by_user_id IS NOT NULL AND ((published_at IS NULL AND published_by_user_id IS NULL) OR (published_at IS NOT NULL AND published_by_user_id IS NOT NULL)))
    ),
    CHECK (char_length(content) >= 3),
    CHECK (char_length(content) <= 3000),
    CHECK (submitted_path IS NULL OR ((char_length(submitted_path) > 0) AND (char_length(submitted_path) <= 500))),
    CHECK (user_agent IS NULL OR char_length(user_agent) <= 500),
    CHECK (submitted_role IS NULL OR (submitted_role = 'worker') OR (submitted_role = 'supervisor') OR (submitted_role = 'manager') OR (submitted_role = 'venue_admin') OR (submitted_role = 'venue_owner') OR (submitted_role = 'support_super_admin')),
    CHECK (viewport_width IS NULL OR ((viewport_width >= 1) AND (viewport_width <= 10000))),
    CHECK (viewport_height IS NULL OR ((viewport_height >= 1) AND (viewport_height <= 10000))),
    CHECK (device_pixel_ratio IS NULL OR ((device_pixel_ratio > 0) AND (device_pixel_ratio <= 100))),
    CHECK (device_class IS NULL OR (device_class = 'mobile') OR (device_class = 'desktop')),
    CHECK (display_mode IS NULL OR (display_mode = 'browser') OR (display_mode = 'standalone')),
    CHECK (support_note IS NULL OR char_length(support_note) <= 3000),
    CHECK (((read_at IS NULL) AND (read_by_user_id IS NULL)) OR ((read_at IS NOT NULL) AND (read_by_user_id IS NOT NULL))),
    CHECK (((resolved_at IS NULL) AND (resolved_by_user_id IS NULL)) OR ((resolved_at IS NOT NULL) AND (resolved_by_user_id IS NOT NULL)))
);
CREATE INDEX user_feedback_items_unread_idx ON user_feedback_items (created_at) WHERE read_at IS NULL;
CREATE INDEX user_feedback_items_venue_created_at_idx ON user_feedback_items (venue_id, created_at);
CREATE INDEX user_feedback_items_public_order_idx ON user_feedback_items (published_at DESC, id) WHERE lifecycle = 'public';
CREATE TABLE feedback_votes (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    feedback_item_id UUID NOT NULL,
    user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (feedback_item_id) REFERENCES user_feedback_items (id) ON DELETE CASCADE,
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CONSTRAINT feedback_votes_item_user_key UNIQUE (feedback_item_id, user_id)
);
CREATE INDEX feedback_votes_item_created_idx ON feedback_votes (feedback_item_id, created_at, id);

CREATE FUNCTION enforce_feedback_vote_public_lifecycle()
RETURNS TRIGGER AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM user_feedback_items
        WHERE id = NEW.feedback_item_id AND lifecycle = 'public'
        FOR UPDATE
    ) THEN
        RAISE EXCEPTION 'feedback votes require a public feedback item';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_feedback_votes_public_lifecycle BEFORE INSERT OR UPDATE ON feedback_votes FOR EACH ROW EXECUTE FUNCTION enforce_feedback_vote_public_lifecycle();

CREATE FUNCTION enforce_feedback_nonpublic_has_no_votes()
RETURNS TRIGGER AS $$
BEGIN
    IF NEW.lifecycle <> 'public' AND EXISTS (
        SELECT 1 FROM feedback_votes WHERE feedback_item_id = NEW.id
    ) THEN
        RAISE EXCEPTION 'private or archived feedback cannot retain votes';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_feedback_nonpublic_has_no_votes BEFORE INSERT OR UPDATE ON user_feedback_items FOR EACH ROW EXECUTE FUNCTION enforce_feedback_nonpublic_has_no_votes();

CREATE TABLE payroll_workbook_configurations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    name TEXT NOT NULL,
    definition_version INT DEFAULT 1 NOT NULL,
    revision INT DEFAULT 0 NOT NULL,
    created_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 100) AND (name = regexp_replace(btrim(name), '[[:space:]]+', ' ', 'g'))),
    CHECK (definition_version = 1),
    CHECK (revision >= 0)
);
CREATE UNIQUE INDEX payroll_workbook_configurations_venue_name_idx ON payroll_workbook_configurations (venue_id, lower(name));
CREATE TABLE payroll_workbook_configuration_families (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    configuration_id UUID NOT NULL,
    family_key TEXT NOT NULL,
    position INT NOT NULL,
    FOREIGN KEY (configuration_id) REFERENCES payroll_workbook_configurations (id) ON DELETE CASCADE,
    UNIQUE(configuration_id, position),
    UNIQUE(configuration_id, family_key),
    CHECK (position >= 0)
);
CREATE TABLE recipient_groups (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    name TEXT NOT NULL,
    recipients TEXT[] NOT NULL,
    revision INT DEFAULT 0 NOT NULL,
    created_by_user_id UUID NOT NULL,
    updated_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    archived_at TIMESTAMP WITH TIME ZONE,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 100) AND (name = regexp_replace(btrim(name), '[[:space:]]+', ' ', 'g'))),
    CHECK ((cardinality(recipients) > 0) AND (cardinality(recipients) <= 50)),
    CHECK (revision >= 0)
);
CREATE UNIQUE INDEX recipient_groups_venue_name_idx ON recipient_groups (venue_id, lower(name)) WHERE archived_at IS NULL;
CREATE TABLE payroll_report_settings (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL UNIQUE,
    configuration_id UUID,
    recipients TEXT[] DEFAULT '{}' NOT NULL,
    enabled BOOLEAN DEFAULT FALSE NOT NULL,
    weekday INT DEFAULT 1 NOT NULL,
    minute_of_day INT DEFAULT 360 NOT NULL,
    revision INT DEFAULT 0 NOT NULL,
    delivery_revision INT DEFAULT 0 NOT NULL,
    schedule_activated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    recipient_group_id UUID,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (configuration_id) REFERENCES payroll_workbook_configurations (id) ON DELETE RESTRICT,
    CONSTRAINT payroll_report_settings_recipient_group_fkey FOREIGN KEY (recipient_group_id) REFERENCES recipient_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((weekday >= 0) AND (weekday <= 6)),
    CHECK ((minute_of_day >= 0) AND (minute_of_day < 1440)),
    CHECK ((revision >= 0) AND (delivery_revision >= 0)),
    CHECK (cardinality(recipients) <= 50),
    CHECK ((enabled = FALSE) OR ((configuration_id IS NOT NULL) AND (cardinality(recipients) > 0)))
);
CREATE TABLE export_jobs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    requested_by_user_id UUID NOT NULL,
    export_type TEXT NOT NULL,
    status TEXT DEFAULT 'pending' NOT NULL,
    schema_version INT DEFAULT 1 NOT NULL,
    pay_config_version_manifest TEXT,
    range_start DATE,
    range_end DATE,
    scope JSONB DEFAULT '{}'::JSONB NOT NULL,
    delivery_method TEXT DEFAULT 'browser_download' NOT NULL,
    destination_metadata JSONB DEFAULT '{}'::JSONB NOT NULL,
    generated_file_id UUID DEFAULT uuid_generate_v4() NOT NULL,
    file_name TEXT,
    content_type TEXT,
    file_encoding TEXT DEFAULT 'utf8' NOT NULL,
    file_contents TEXT,
    download_token UUID DEFAULT uuid_generate_v4() NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    downloaded_at TIMESTAMP WITH TIME ZONE,
    downloaded_by_user_id UUID,
    retention_until TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    purged_file_contents_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    purged_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (downloaded_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (purged_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((export_type <> 'payroll_workbook_xlsx') OR (status <> 'ready') OR ((file_encoding = 'base64') AND (content_type IS NOT NULL) AND (content_type = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet') AND (file_name IS NOT NULL) AND (right(file_name, 5) = '.xlsx')))
);

CREATE TYPE payroll_report_origin_enum AS ENUM ('payroll_report_scheduled', 'payroll_report_manual', 'payroll_report_updated');
CREATE TYPE payroll_report_status_enum AS ENUM ('payroll_report_ready', 'payroll_report_no_data', 'payroll_report_failed', 'payroll_report_missed', 'payroll_report_cancelled', 'payroll_report_queued', 'payroll_report_accepted', 'payroll_report_bounced', 'payroll_report_ambiguous', 'payroll_report_disabled');
CREATE TABLE payroll_report_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    settings_id UUID,
    export_job_id UUID,
    reporting_week DATE NOT NULL,
    range_end DATE NOT NULL,
    origin payroll_report_origin_enum NOT NULL,
    status payroll_report_status_enum NOT NULL,
    recipients TEXT[] NOT NULL,
    template_snapshot JSONB NOT NULL,
    excluded_entry_count INT DEFAULT 0 NOT NULL,
    approved_entry_count INT DEFAULT 0 NOT NULL,
    delivery_revision INT NOT NULL,
    schedule_activated_at TIMESTAMP WITH TIME ZONE NOT NULL,
    scheduled_at TIMESTAMP WITH TIME ZONE,
    requested_by_user_id UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    configuration_id UUID,
    recipient_group_id UUID,
    recipient_group_revision INT,
    FOREIGN KEY (settings_id) REFERENCES payroll_report_settings (id) ON DELETE RESTRICT,
    CONSTRAINT payroll_report_runs_recipient_group_fkey FOREIGN KEY (recipient_group_id) REFERENCES recipient_groups (id) ON DELETE RESTRICT,
    CONSTRAINT payroll_report_runs_schedule_link_check CHECK ((origin <> 'payroll_report_scheduled') OR (settings_id IS NOT NULL)),
    CONSTRAINT payroll_report_runs_group_snapshot_check CHECK (((recipient_group_id IS NULL) AND (recipient_group_revision IS NULL)) OR ((recipient_group_id IS NOT NULL) AND (recipient_group_revision IS NOT NULL) AND (recipient_group_revision >= 0))),
    CONSTRAINT payroll_report_runs_manual_provenance_check CHECK ((settings_id IS NOT NULL) OR ((origin = 'payroll_report_manual') AND (configuration_id IS NOT NULL) AND (recipient_group_id IS NOT NULL))),
    FOREIGN KEY (export_job_id) REFERENCES export_jobs (id) ON DELETE RESTRICT,
    FOREIGN KEY (requested_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((excluded_entry_count >= 0) AND (approved_entry_count >= 0)),
    CHECK (range_end >= reporting_week),
    CHECK ((cardinality(recipients) > 0) AND (cardinality(recipients) <= 50)),
    CHECK ((origin <> 'payroll_report_scheduled') OR (scheduled_at IS NOT NULL))
);
CREATE UNIQUE INDEX payroll_report_runs_scheduled_week_idx ON payroll_report_runs (venue_id, reporting_week) WHERE origin = 'payroll_report_scheduled';
CREATE INDEX payroll_report_runs_venue_week_idx ON payroll_report_runs (venue_id, reporting_week, created_at);
CREATE INDEX payroll_report_runs_template_week_idx ON payroll_report_runs (venue_id, configuration_id, reporting_week);

-- schema-nav: billing
CREATE TABLE venue_billing_customers (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    stripe_customer_id TEXT NOT NULL,
    livemode BOOLEAN NOT NULL,
    created_by_user_id UUID DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(venue_id),
    UNIQUE(stripe_customer_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(stripe_customer_id)) > 0) AND (char_length(stripe_customer_id) <= 255))
);
CREATE TABLE billing_checkout_attempts (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    initiated_by_user_id UUID NOT NULL,
    livemode BOOLEAN NOT NULL,
    stripe_customer_id TEXT NOT NULL,
    stripe_price_id TEXT NOT NULL,
    stripe_checkout_session_id TEXT DEFAULT NULL,
    stripe_subscription_id TEXT DEFAULT NULL,
    status TEXT DEFAULT 'open' NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    completed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    error_code TEXT DEFAULT NULL,
    error_summary TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(stripe_checkout_session_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (initiated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((status = 'open') OR (status = 'completed') OR (status = 'expired') OR (status = 'failed')),
    CHECK (((status = 'completed') AND completed_at IS NOT NULL AND stripe_checkout_session_id IS NOT NULL) OR ((status <> 'completed') AND completed_at IS NULL)),
    CHECK ((char_length(btrim(stripe_customer_id)) > 0) AND (char_length(stripe_customer_id) <= 255)),
    CHECK ((char_length(btrim(stripe_price_id)) > 0) AND (char_length(stripe_price_id) <= 255)),
    CHECK (stripe_checkout_session_id IS NULL OR ((char_length(btrim(stripe_checkout_session_id)) > 0) AND (char_length(stripe_checkout_session_id) <= 255))),
    CHECK (stripe_subscription_id IS NULL OR ((char_length(btrim(stripe_subscription_id)) > 0) AND (char_length(stripe_subscription_id) <= 255))),
    CHECK (error_code IS NULL OR ((char_length(btrim(error_code)) > 0) AND (char_length(error_code) <= 120))),
    CHECK (error_summary IS NULL OR ((char_length(btrim(error_summary)) > 0) AND (char_length(error_summary) <= 1000)))
);
CREATE TABLE venue_subscriptions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    stripe_subscription_id TEXT NOT NULL,
    stripe_price_id TEXT NOT NULL,
    livemode BOOLEAN NOT NULL,
    status TEXT NOT NULL,
    current_period_start TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    current_period_end TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    cancel_at_period_end BOOLEAN DEFAULT FALSE NOT NULL,
    last_synced_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    last_applied_stripe_event_created_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    last_applied_stripe_event_id TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(venue_id),
    UNIQUE(stripe_subscription_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(stripe_subscription_id)) > 0) AND (char_length(stripe_subscription_id) <= 255)),
    CHECK ((char_length(btrim(stripe_price_id)) > 0) AND (char_length(stripe_price_id) <= 255)),
    CHECK ((status = 'incomplete') OR (status = 'incomplete_expired') OR (status = 'trialing') OR (status = 'active') OR (status = 'past_due') OR (status = 'canceled') OR (status = 'unpaid') OR (status = 'paused')),
    CHECK (current_period_start IS NULL OR current_period_end IS NULL OR current_period_start <= current_period_end),
    CHECK ((last_applied_stripe_event_created_at IS NULL AND last_applied_stripe_event_id IS NULL) OR (last_applied_stripe_event_created_at IS NOT NULL AND last_applied_stripe_event_id IS NOT NULL)),
    CHECK (last_applied_stripe_event_id IS NULL OR ((char_length(btrim(last_applied_stripe_event_id)) > 0) AND (char_length(last_applied_stripe_event_id) <= 255)))
);
CREATE TABLE billing_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    stripe_event_id TEXT NOT NULL,
    event_type TEXT NOT NULL,
    stripe_created_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    livemode BOOLEAN NOT NULL,
    api_version TEXT DEFAULT NULL,
    provider_object_type TEXT DEFAULT NULL,
    provider_object_id TEXT DEFAULT NULL,
    venue_id UUID DEFAULT NULL,
    stripe_customer_id TEXT DEFAULT NULL,
    stripe_subscription_id TEXT DEFAULT NULL,
    status TEXT DEFAULT 'received' NOT NULL,
    notification_snapshot JSONB DEFAULT '[]'::JSONB NOT NULL,
    error_summary TEXT DEFAULT NULL,
    received_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    processed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(stripe_event_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(stripe_event_id)) > 0) AND (char_length(stripe_event_id) <= 255)),
    CHECK ((char_length(btrim(event_type)) > 0) AND (char_length(event_type) <= 255)),
    CHECK (api_version IS NULL OR ((char_length(btrim(api_version)) > 0) AND (char_length(api_version) <= 80))),
    CHECK (provider_object_type IS NULL OR ((char_length(btrim(provider_object_type)) > 0) AND (char_length(provider_object_type) <= 120))),
    CHECK (provider_object_id IS NULL OR ((char_length(btrim(provider_object_id)) > 0) AND (char_length(provider_object_id) <= 255))),
    CHECK (stripe_customer_id IS NULL OR ((char_length(btrim(stripe_customer_id)) > 0) AND (char_length(stripe_customer_id) <= 255))),
    CHECK (stripe_subscription_id IS NULL OR ((char_length(btrim(stripe_subscription_id)) > 0) AND (char_length(stripe_subscription_id) <= 255))),
    CHECK ((status = 'received') OR (status = 'processed') OR (status = 'failed') OR (status = 'ignored')),
    CHECK (jsonb_typeof(notification_snapshot) = 'array'),
    CHECK (error_summary IS NULL OR ((char_length(btrim(error_summary)) > 0) AND (char_length(error_summary) <= 1000))),
    CHECK (((status = 'processed') AND processed_at IS NOT NULL) OR (status <> 'processed'))
);
CREATE TABLE venue_billing_controls (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    billing_required BOOLEAN DEFAULT TRUE NOT NULL,
    manual_read_only BOOLEAN DEFAULT FALSE NOT NULL,
    manual_read_only_reason TEXT DEFAULT NULL,
    set_by_user_id UUID DEFAULT NULL,
    set_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(venue_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (set_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (manual_read_only_reason IS NULL OR ((char_length(btrim(manual_read_only_reason)) > 0) AND (char_length(manual_read_only_reason) <= 500))),
    CHECK ((set_by_user_id IS NULL AND set_at IS NULL) OR (set_by_user_id IS NOT NULL AND set_at IS NOT NULL)),
    CHECK ((manual_read_only = FALSE) OR (manual_read_only_reason IS NOT NULL AND set_by_user_id IS NOT NULL AND set_at IS NOT NULL))
);

-- schema-nav: xero
CREATE TABLE xero_connections (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    tenant_id TEXT NOT NULL,
    tenant_name TEXT,
    xero_connection_remote_id TEXT,
    connection_status TEXT DEFAULT 'active' NOT NULL,
    scopes TEXT NOT NULL,
    encrypted_refresh_token TEXT NOT NULL,
    encrypted_access_token TEXT,
    access_token_expires_at TIMESTAMP WITH TIME ZONE,
    last_refreshed_at TIMESTAMP WITH TIME ZONE,
    last_sync_at TIMESTAMP WITH TIME ZONE,
    last_error TEXT,
    connected_by_user_id UUID,
    connected_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    disconnected_by_user_id UUID,
    disconnected_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (connected_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (disconnected_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((connection_status = 'active') OR (connection_status = 'disconnected') OR (connection_status = 'reauthorization_required') OR (connection_status = 'error'))
);
CREATE TABLE xero_oauth_states (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    user_id UUID NOT NULL,
    state_token TEXT NOT NULL,
    requested_scopes TEXT NOT NULL,
    redirect_uri TEXT NOT NULL,
    expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    consumed_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (user_id) REFERENCES users (id) ON DELETE RESTRICT,
    UNIQUE(state_token)
);
CREATE TABLE xero_sync_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    sync_status xero_sync_status_enum NOT NULL,
    sync_kind xero_sync_kind_enum DEFAULT 'payroll_reference_data' NOT NULL,
    employees_count INT DEFAULT 0 NOT NULL,
    earnings_rates_count INT DEFAULT 0 NOT NULL,
    payroll_calendars_count INT DEFAULT 0 NOT NULL,
    error_message TEXT,
    started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    finished_at TIMESTAMP WITH TIME ZONE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT
);
CREATE TABLE xero_reference_sync_leases (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    tenant_id TEXT NOT NULL UNIQUE,
    app_job_id UUID DEFAULT NULL,
    lease_expires_at TIMESTAMP WITH TIME ZONE NOT NULL,
    next_request_not_before TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (app_job_id) REFERENCES app_jobs (id) ON DELETE SET NULL
);
CREATE INDEX idx_xero_reference_sync_leases_expiry ON xero_reference_sync_leases (lease_expires_at);
CREATE TABLE xero_reference_sync_category_states (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    category xero_reference_sync_category_enum NOT NULL,
    last_success_at TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(xero_connection_id, category),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT
);
CREATE TABLE xero_employees (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_employee_id TEXT NOT NULL,
    display_name TEXT NOT NULL,
    email TEXT,
    status TEXT,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE NOT NULL,
    provider_available BOOLEAN DEFAULT TRUE NOT NULL,
    provider_unavailable_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (provider_available = (provider_unavailable_at IS NULL))
);
CREATE TABLE xero_earnings_rates (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_earnings_rate_id TEXT NOT NULL,
    name TEXT NOT NULL,
    earnings_type TEXT,
    rate_type TEXT,
    account_code TEXT,
    is_active BOOLEAN DEFAULT TRUE NOT NULL,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE NOT NULL,
    provider_available BOOLEAN DEFAULT TRUE NOT NULL,
    provider_unavailable_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (provider_available = (provider_unavailable_at IS NULL))
);
CREATE TABLE xero_imported_pay_items (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_earnings_rate_id TEXT NOT NULL,
    name TEXT NOT NULL,
    account_code TEXT,
    earnings_type TEXT NOT NULL,
    rate_type TEXT NOT NULL,
    type_of_units TEXT NOT NULL,
    rate_per_unit NUMERIC(12,4) NOT NULL,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    imported_by_user_id UUID NOT NULL,
    imported_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    last_seen_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    provider_available BOOLEAN DEFAULT TRUE NOT NULL,
    provider_unavailable_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    archived_by_user_id UUID DEFAULT NULL,
    archive_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (imported_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (archived_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(btrim(name)) > 0) AND (char_length(name) <= 255)),
    CHECK (char_length(btrim(xero_earnings_rate_id)) > 0),
    CHECK (account_code IS NULL OR ((char_length(btrim(account_code)) > 0) AND (char_length(account_code) <= 80))),
    CHECK (lower(earnings_type) = 'ordinarytimeearnings'),
    CHECK (lower(rate_type) = 'rateperunit'),
    CHECK (lower(type_of_units) = 'hours'),
    CHECK (rate_per_unit > 0),
    CHECK (provider_available = (provider_unavailable_at IS NULL)),
    CHECK (archived_at IS NULL OR archived_by_user_id IS NOT NULL)
);
CREATE TABLE xero_accounts (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_account_id TEXT NOT NULL,
    code TEXT,
    name TEXT NOT NULL,
    account_type TEXT,
    status TEXT,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE NOT NULL,
    provider_available BOOLEAN DEFAULT TRUE NOT NULL,
    provider_unavailable_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (provider_available = (provider_unavailable_at IS NULL))
);
CREATE TABLE xero_payroll_calendars (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_payroll_calendar_id TEXT NOT NULL,
    name TEXT NOT NULL,
    calendar_type TEXT,
    start_date DATE,
    payment_date DATE,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE NOT NULL,
    provider_available BOOLEAN DEFAULT TRUE NOT NULL,
    provider_unavailable_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (provider_available = (provider_unavailable_at IS NULL))
);
CREATE TABLE xero_pay_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_pay_run_id TEXT NOT NULL,
    xero_payroll_calendar_id TEXT NOT NULL,
    pay_period_start DATE NOT NULL,
    pay_period_end DATE NOT NULL,
    payment_date DATE,
    pay_run_status TEXT,
    raw_payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    synced_at TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (pay_period_end >= pay_period_start)
);
CREATE TABLE xero_staff_mappings (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    xero_employee_id TEXT,
    xero_employee_name TEXT,
    xero_employee_email TEXT,
    mapping_status xero_staff_mapping_status_enum DEFAULT 'unmapped' NOT NULL,
    last_verified_at TIMESTAMP WITH TIME ZONE,
    reference_refreshed_at TIMESTAMP WITH TIME ZONE,
    created_by_user_id UUID,
    updated_by_user_id UUID,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE xero_earnings_rate_mappings (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    local_bucket_key TEXT NOT NULL,
    local_bucket_label TEXT NOT NULL,
    xero_earnings_rate_id TEXT,
    xero_earnings_rate_name TEXT,
    mapping_status xero_earnings_rate_mapping_status_enum DEFAULT 'unmapped' NOT NULL,
    last_verified_at TIMESTAMP WITH TIME ZONE,
    created_by_user_id UUID,
    updated_by_user_id UUID,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE xero_pay_item_account_code_selections (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    account_code TEXT,
    selection_status xero_pay_item_account_code_selection_status_enum DEFAULT 'none' NOT NULL,
    last_verified_at TIMESTAMP WITH TIME ZONE,
    created_by_user_id UUID,
    updated_by_user_id UUID,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE xero_pay_item_requirement_records (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    requirement_key TEXT NOT NULL,
    display_name TEXT NOT NULL,
    penalty_kind TEXT,
    earnings_type TEXT DEFAULT 'ORDINARYTIMEEARNINGS' NOT NULL,
    rate_type TEXT NOT NULL,
    multiplier NUMERIC(12,4),
    rate_per_unit NUMERIC(12,4),
    source_description TEXT NOT NULL,
    requirement_status xero_pay_item_requirement_status_enum DEFAULT 'proposed' NOT NULL,
    xero_earnings_rate_id TEXT,
    xero_earnings_rate_name TEXT,
    xero_earnings_rate_rate_type TEXT,
    last_verified_at TIMESTAMP WITH TIME ZONE,
    created_by_user_id UUID,
    updated_by_user_id UUID,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);

-- schema-nav: timesheets
CREATE TABLE timesheet_entries (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    shift_type_id UUID NOT NULL,
    starts_at TIMESTAMP WITH TIME ZONE NOT NULL,
    ends_at TIMESTAMP WITH TIME ZONE NOT NULL,
    break_starts_at TIMESTAMP WITH TIME ZONE,
    break_ends_at TIMESTAMP WITH TIME ZONE,
    timezone TEXT NOT NULL,
    operational_date DATE NOT NULL,
    active_pay_calculation_id UUID DEFAULT NULL,
    legacy_pay_backfill_pending BOOLEAN DEFAULT FALSE NOT NULL,
    staff_pay_version_id UUID,
    shift_type_pay_version_id UUID,
    source_roster_slot_id UUID DEFAULT NULL,
    staff_comment TEXT DEFAULT NULL,
    manager_note TEXT DEFAULT NULL,
    is_approved BOOLEAN DEFAULT FALSE NOT NULL,
    approved_at TIMESTAMP WITH TIME ZONE,
    approved_by_user_id UUID,
    deleted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    deleted_by_user_id UUID DEFAULT NULL,
    delete_reason TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    roster_group_classification roster_timesheet_group_classification_enum DEFAULT 'no_roster_group' NOT NULL,
    roster_group_id UUID DEFAULT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_id) REFERENCES shift_types (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_pay_version_id) REFERENCES staff_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_pay_version_id) REFERENCES shift_type_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (source_roster_slot_id) REFERENCES roster_slots (id) ON DELETE RESTRICT,
    FOREIGN KEY (roster_group_id) REFERENCES roster_groups (id) ON DELETE RESTRICT,
    FOREIGN KEY (approved_by_user_id) REFERENCES users (id) ON DELETE SET NULL,
    FOREIGN KEY (deleted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (ends_at > starts_at),
    CHECK ((break_starts_at IS NULL AND break_ends_at IS NULL) OR (break_starts_at IS NOT NULL AND break_ends_at IS NOT NULL AND break_starts_at >= starts_at AND break_ends_at > break_starts_at AND break_ends_at <= ends_at)),
    CHECK (char_length(btrim(timezone)) > 0),
    CHECK (timezone = 'Australia/Melbourne'),
    CHECK (staff_comment IS NULL OR char_length(staff_comment) <= 1000),
    CHECK (manager_note IS NULL OR char_length(manager_note) <= 1000),
    CHECK (((is_approved = FALSE) AND approved_at IS NULL AND approved_by_user_id IS NULL AND staff_pay_version_id IS NULL AND shift_type_pay_version_id IS NULL) OR ((is_approved = TRUE) AND approved_at IS NOT NULL AND approved_by_user_id IS NOT NULL AND staff_pay_version_id IS NOT NULL AND shift_type_pay_version_id IS NOT NULL)),
    CONSTRAINT timesheet_entries_roster_group_classification_check CHECK ((roster_group_classification = 'in_roster_group' AND roster_group_id IS NOT NULL) OR (roster_group_classification = 'no_roster_group' AND roster_group_id IS NULL))
);
CREATE TABLE timesheet_pay_calculations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    timesheet_entry_id UUID NOT NULL,
    calculation_version TEXT NOT NULL,
    calculation_source TEXT NOT NULL,
    rate_book_version TEXT DEFAULT NULL,
    operational_date DATE NOT NULL,
    roster_window_start DATE NOT NULL,
    roster_week_starts_on INT NOT NULL,
    venue_timezone TEXT NOT NULL,
    holiday_jurisdiction TEXT NOT NULL,
    staff_pay_version_id UUID NOT NULL,
    shift_type_pay_version_id UUID NOT NULL,
    approved_at TIMESTAMP WITH TIME ZONE NOT NULL,
    approved_by_user_id UUID NOT NULL,
    sealed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (timesheet_entry_id) REFERENCES timesheet_entries (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_pay_version_id) REFERENCES staff_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_pay_version_id) REFERENCES shift_type_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (approved_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (char_length(btrim(calculation_version)) > 0),
    CHECK (calculation_source = 'hospitality_award' OR calculation_source = 'external_imported_pay_item'),
    CHECK (roster_week_starts_on >= 0),
    CHECK (roster_week_starts_on <= 6),
    CHECK (char_length(btrim(venue_timezone)) > 0),
    CHECK (char_length(btrim(holiday_jurisdiction)) > 0)
);
CREATE TABLE timesheet_pay_time_segments (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    timesheet_pay_calculation_id UUID NOT NULL,
    ordinal INT NOT NULL,
    paid_time_kind TEXT NOT NULL,
    starts_at TIMESTAMP WITH TIME ZONE NOT NULL,
    ends_at TIMESTAMP WITH TIME ZONE NOT NULL,
    local_date DATE NOT NULL,
    source_condition TEXT NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (timesheet_pay_calculation_id) REFERENCES timesheet_pay_calculations (id) ON DELETE RESTRICT,
    CHECK (ordinal >= 0),
    CHECK (ends_at > starts_at),
    CHECK (paid_time_kind = 'worked' OR paid_time_kind = 'casual_minimum_engagement_top_up' OR paid_time_kind = 'public_holiday_minimum_top_up'),
    CHECK (char_length(btrim(source_condition)) > 0),
    UNIQUE (timesheet_pay_calculation_id, ordinal)
);
CREATE TABLE timesheet_pay_earnings_components (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    timesheet_pay_calculation_id UUID NOT NULL,
    ordinal INT NOT NULL,
    quantity NUMERIC NOT NULL,
    unit_type TEXT NOT NULL,
    rate_per_unit NUMERIC NOT NULL,
    exact_amount NUMERIC NOT NULL,
    component_date DATE DEFAULT NULL,
    resolved_rate_boundary_date DATE DEFAULT NULL,
    xero_local_bucket_key TEXT DEFAULT NULL,
    xero_earnings_rate_id TEXT DEFAULT NULL,
    xero_mapping_legacy_fallback BOOLEAN DEFAULT FALSE NOT NULL,
    source_condition TEXT NOT NULL,
    calculation_source TEXT NOT NULL,
    source_rate_identity TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (timesheet_pay_calculation_id) REFERENCES timesheet_pay_calculations (id) ON DELETE RESTRICT,
    CHECK (ordinal >= 0),
    CHECK (quantity >= 0),
    CHECK (unit_type = 'hours' OR unit_type = 'commenced_hours'),
    CHECK (rate_per_unit >= 0),
    CHECK (exact_amount >= 0),
    CHECK (char_length(btrim(source_condition)) > 0),
    CHECK (calculation_source = 'hospitality_award' OR calculation_source = 'external_imported_pay_item'),
    CHECK (source_rate_identity IS NULL OR char_length(btrim(source_rate_identity)) > 0),
    CHECK (xero_local_bucket_key IS NULL OR char_length(btrim(xero_local_bucket_key)) > 0),
    CHECK (xero_earnings_rate_id IS NULL OR char_length(btrim(xero_earnings_rate_id)) > 0),
    CHECK ((xero_local_bucket_key IS NULL) = (xero_earnings_rate_id IS NULL)),
    UNIQUE (timesheet_pay_calculation_id, ordinal)
);
ALTER TABLE timesheet_entries
    ADD CONSTRAINT timesheet_entries_active_pay_calculation_id_fk
        FOREIGN KEY (active_pay_calculation_id) REFERENCES timesheet_pay_calculations (id) ON DELETE RESTRICT;
CREATE INDEX idx_timesheet_pay_calculations_entry ON timesheet_pay_calculations (timesheet_entry_id, created_at DESC);
CREATE INDEX idx_timesheet_pay_time_segments_calculation ON timesheet_pay_time_segments (timesheet_pay_calculation_id, ordinal);
CREATE INDEX idx_timesheet_pay_earnings_components_calculation ON timesheet_pay_earnings_components (timesheet_pay_calculation_id, ordinal);
CREATE TABLE timesheet_pay_component_xero_bindings (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    timesheet_pay_earnings_component_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    local_bucket_key TEXT NOT NULL,
    xero_earnings_rate_id TEXT NOT NULL,
    resolution_source TEXT NOT NULL,
    resolved_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (timesheet_pay_earnings_component_id) REFERENCES timesheet_pay_earnings_components (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    CHECK (char_length(btrim(local_bucket_key)) > 0),
    CHECK (char_length(btrim(xero_earnings_rate_id)) > 0),
    CHECK (resolution_source = 'verified_mapping' OR resolution_source = 'managed_pay_item' OR resolution_source = 'imported_pay_item'),
    UNIQUE (timesheet_pay_earnings_component_id, xero_connection_id)
);
CREATE INDEX idx_timesheet_pay_component_xero_bindings_connection ON timesheet_pay_component_xero_bindings (xero_connection_id);
CREATE OR REPLACE FUNCTION enforce_timesheet_pay_calculation_immutability()
RETURNS TRIGGER
AS $$
BEGIN
    IF TG_OP = 'UPDATE'
        AND OLD.sealed_at IS NULL
        AND NEW.sealed_at IS NOT NULL
        AND (to_jsonb(OLD) - 'sealed_at') = (to_jsonb(NEW) - 'sealed_at')
    THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'approved timesheet pay calculation rows are immutable after creation';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION enforce_timesheet_pay_child_immutability()
RETURNS TRIGGER
AS $$
BEGIN
    IF TG_OP = 'INSERT' AND NOT EXISTS (
        SELECT 1 FROM timesheet_pay_calculations calculation
        WHERE calculation.id = NEW.timesheet_pay_calculation_id
            AND calculation.sealed_at IS NOT NULL
    ) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'approved timesheet pay child rows are immutable after calculation sealing';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_timesheet_pay_calculations_immutable BEFORE UPDATE OR DELETE ON timesheet_pay_calculations FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_pay_calculation_immutability();
CREATE TRIGGER enforce_timesheet_pay_time_segments_immutable BEFORE INSERT OR UPDATE OR DELETE ON timesheet_pay_time_segments FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_pay_child_immutability();
CREATE TRIGGER enforce_timesheet_pay_earnings_components_immutable BEFORE INSERT OR UPDATE OR DELETE ON timesheet_pay_earnings_components FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_pay_child_immutability();
CREATE OR REPLACE FUNCTION enforce_timesheet_pay_component_xero_binding_immutability()
RETURNS TRIGGER
AS $$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'late Xero component bindings are immutable';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM timesheet_pay_earnings_components component
        JOIN timesheet_pay_calculations calculation ON calculation.id = component.timesheet_pay_calculation_id
        JOIN timesheet_entries entry ON entry.id = calculation.timesheet_entry_id
        JOIN xero_connections connection ON connection.id = NEW.xero_connection_id AND connection.venue_id = entry.venue_id
        WHERE component.id = NEW.timesheet_pay_earnings_component_id
            AND component.xero_local_bucket_key IS NULL
            AND component.xero_earnings_rate_id IS NULL
            AND component.xero_mapping_legacy_fallback = FALSE
            AND calculation.sealed_at IS NOT NULL
            AND entry.is_approved = TRUE
            AND entry.active_pay_calculation_id = calculation.id
    ) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'late Xero binding requires an active sealed component without approval-time routing';
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_timesheet_pay_component_xero_bindings_immutable BEFORE INSERT OR UPDATE OR DELETE ON timesheet_pay_component_xero_bindings FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_pay_component_xero_binding_immutability();
CREATE OR REPLACE FUNCTION prevent_legacy_pay_backfill_grant()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.legacy_pay_backfill_pending = TRUE
        AND (TG_OP = 'INSERT' OR OLD.legacy_pay_backfill_pending = FALSE)
    THEN
        RAISE EXCEPTION 'legacy pay backfill exemption cannot be granted after migration';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER prevent_legacy_pay_backfill_grant BEFORE INSERT OR UPDATE ON timesheet_entries FOR EACH ROW EXECUTE FUNCTION prevent_legacy_pay_backfill_grant();
CREATE OR REPLACE FUNCTION enforce_timesheet_active_pay_calculation_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM timesheet_entries entry
        WHERE entry.id = NEW.id
            AND (
                (entry.is_approved = FALSE AND entry.active_pay_calculation_id IS NULL AND entry.legacy_pay_backfill_pending = FALSE)
                OR (
                    entry.is_approved = TRUE
                    AND (
                        (entry.legacy_pay_backfill_pending = TRUE AND entry.active_pay_calculation_id IS NULL)
                        OR (
                            entry.legacy_pay_backfill_pending = FALSE
                            AND entry.active_pay_calculation_id IS NOT NULL
                            AND EXISTS (
                                SELECT 1 FROM timesheet_pay_calculations calculation
                                WHERE calculation.id = entry.active_pay_calculation_id
                                    AND calculation.timesheet_entry_id = entry.id
                                    AND calculation.operational_date = entry.operational_date
                                    AND calculation.sealed_at IS NOT NULL
                            )
                        )
                    )
                )
            )
    ) THEN
        RAISE EXCEPTION 'timesheet approval requires a sealed same-entry active pay calculation with matching Operational date';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER enforce_timesheet_active_pay_calculation_integrity AFTER INSERT OR UPDATE ON timesheet_entries FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_active_pay_calculation_integrity();

CREATE TABLE timesheet_entry_versions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    timesheet_entry_id UUID NOT NULL,
    actor_user_id UUID NOT NULL,
    version_action entry_version_action_enum NOT NULL,
    snapshot JSONB DEFAULT '{}'::JSONB NOT NULL,
    payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (timesheet_entry_id) REFERENCES timesheet_entries (id) ON DELETE RESTRICT,
    FOREIGN KEY (actor_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE export_job_entries (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    export_job_id UUID NOT NULL,
    timesheet_entry_id UUID NOT NULL,
    staff_pay_version_id UUID NOT NULL,
    shift_type_pay_version_id UUID NOT NULL,
    entry_updated_at_at_export TIMESTAMP WITH TIME ZONE NOT NULL,
    entry_approved_at_at_export TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (export_job_id) REFERENCES export_jobs (id) ON DELETE RESTRICT,
    FOREIGN KEY (timesheet_entry_id) REFERENCES timesheet_entries (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_pay_version_id) REFERENCES staff_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_pay_version_id) REFERENCES shift_type_pay_versions (id) ON DELETE RESTRICT
);

-- schema-nav: xero-submissions
CREATE TABLE xero_submission_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    submitted_by_user_id UUID NOT NULL,
    pay_period_start DATE NOT NULL,
    pay_period_end DATE NOT NULL,
    xero_timesheet_preparation_run_id UUID DEFAULT NULL,
    selected_payroll_calendar_id TEXT DEFAULT NULL,
    selected_payroll_calendar_name TEXT DEFAULT NULL,
    selected_period_key TEXT DEFAULT NULL,
    payment_date DATE DEFAULT NULL,
    xero_pay_run_id TEXT DEFAULT NULL,
    xero_pay_run_status TEXT DEFAULT NULL,
    source_kind xero_submission_source_kind_enum DEFAULT 'approved_timesheets' NOT NULL,
    status xero_submission_run_status_enum DEFAULT 'previewed' NOT NULL,
    preview_payload_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    readiness_snapshot_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    xero_duplicate_check_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    submitted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    completed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    error_summary TEXT DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (submitted_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (pay_period_end >= pay_period_start)
);
CREATE TABLE xero_timesheet_preparation_runs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    created_by_user_id UUID NOT NULL,
    selected_payroll_calendar_id TEXT DEFAULT NULL,
    selected_payroll_calendar_name TEXT,
    selected_period_key TEXT DEFAULT NULL,
    selected_entries_json JSONB DEFAULT NULL,
    pay_period_start DATE DEFAULT NULL,
    pay_period_end DATE DEFAULT NULL,
    payment_date DATE,
    xero_pay_run_id TEXT,
    xero_pay_run_status TEXT,
    status xero_timesheet_preparation_run_status_enum DEFAULT 'started' NOT NULL,
    connection_snapshot_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    remote_pay_runs_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    remote_timesheets_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    readiness_snapshot_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    proposed_actions_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    events_json JSONB DEFAULT '[]'::JSONB NOT NULL,
    preview_payload_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    xero_submission_run_id UUID DEFAULT NULL,
    error_summary TEXT DEFAULT NULL,
    started_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    completed_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_submission_run_id) REFERENCES xero_submission_runs (id) ON DELETE RESTRICT,
    CHECK (pay_period_end >= pay_period_start)
);
CREATE TABLE xero_timesheet_preparation_decisions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    xero_timesheet_preparation_run_id UUID NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    staff_id UUID DEFAULT NULL,
    decision_kind xero_timesheet_preparation_decision_kind_enum NOT NULL,
    decision_status xero_timesheet_preparation_decision_status_enum DEFAULT 'pending' NOT NULL,
    xero_employee_id TEXT,
    xero_employee_name TEXT,
    local_bucket_key TEXT,
    payload_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    decided_by_user_id UUID DEFAULT NULL,
    decided_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (xero_timesheet_preparation_run_id) REFERENCES xero_timesheet_preparation_runs (id) ON DELETE RESTRICT,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    FOREIGN KEY (decided_by_user_id) REFERENCES users (id) ON DELETE RESTRICT
);
CREATE TABLE xero_timesheet_submissions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    xero_submission_run_id UUID NOT NULL,
    venue_id UUID NOT NULL,
    xero_connection_id UUID NOT NULL,
    staff_id UUID NOT NULL,
    xero_employee_id TEXT NOT NULL,
    pay_period_start DATE NOT NULL,
    pay_period_end DATE NOT NULL,
    status xero_timesheet_submission_status_enum DEFAULT 'pending' NOT NULL,
    idempotency_key TEXT NOT NULL,
    request_payload_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    response_payload_json JSONB DEFAULT '{}'::JSONB NOT NULL,
    xero_timesheet_id TEXT DEFAULT NULL,
    xero_timesheet_status TEXT DEFAULT NULL,
    xero_updated_date_utc TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    attempt_count INT DEFAULT 0 NOT NULL,
    last_error TEXT DEFAULT NULL,
    submitted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (xero_submission_run_id) REFERENCES xero_submission_runs (id) ON DELETE RESTRICT,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (xero_connection_id) REFERENCES xero_connections (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT,
    CHECK (char_length(idempotency_key) <= 128),
    CHECK (attempt_count >= 0),
    CHECK (pay_period_end >= pay_period_start)
);
CREATE TABLE xero_timesheet_submission_entries (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    xero_timesheet_submission_id UUID NOT NULL,
    timesheet_entry_id UUID NOT NULL,
    staff_pay_version_id UUID NOT NULL,
    shift_type_pay_version_id UUID NOT NULL,
    entry_updated_at_at_preview TIMESTAMP WITH TIME ZONE NOT NULL,
    entry_approved_at_at_preview TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (xero_timesheet_submission_id) REFERENCES xero_timesheet_submissions (id) ON DELETE RESTRICT,
    FOREIGN KEY (timesheet_entry_id) REFERENCES timesheet_entries (id) ON DELETE RESTRICT,
    FOREIGN KEY (staff_pay_version_id) REFERENCES staff_pay_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (shift_type_pay_version_id) REFERENCES shift_type_pay_versions (id) ON DELETE RESTRICT
);
CREATE TABLE venue_membership_role_events (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    venue_membership_id UUID NOT NULL,
    actor_user_id UUID NOT NULL,
    event_type venue_membership_role_event_type_enum NOT NULL,
    previous_role venue_role_enum,
    new_role venue_role_enum NOT NULL,
    payload JSONB DEFAULT '{}'::JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (venue_membership_id) REFERENCES venue_memberships (id) ON DELETE RESTRICT,
    FOREIGN KEY (actor_user_id) REFERENCES users (id) ON DELETE RESTRICT
);

-- schema-nav: indexes
-- Composite indexes for common venue-scoped access paths
CREATE INDEX idx_venue_memberships_venue_user ON venue_memberships (venue_id, user_id);
CREATE INDEX idx_venue_memberships_user_active ON venue_memberships (user_id, is_active);
CREATE UNIQUE INDEX idx_venue_memberships_active_venue_user ON venue_memberships (venue_id, user_id) WHERE is_active = TRUE AND archived_at IS NULL;
CREATE UNIQUE INDEX idx_users_email_lower ON users (LOWER(email));
CREATE INDEX idx_passkeys_user_id ON passkeys (user_id);
CREATE INDEX idx_passkey_setup_tokens_user_id ON passkey_setup_tokens (user_id);
CREATE INDEX idx_passkey_setup_tokens_venue_id ON passkey_setup_tokens (venue_id);
CREATE INDEX idx_password_reset_tokens_user_id ON password_reset_tokens (user_id);
CREATE INDEX idx_password_reset_tokens_venue_id ON password_reset_tokens (venue_id);
CREATE UNIQUE INDEX idx_password_reset_tokens_one_active_per_user ON password_reset_tokens (user_id) WHERE consumed_at IS NULL;
CREATE INDEX idx_venue_invitations_venue_status ON venue_invitations (venue_id, status);
CREATE INDEX idx_venue_invitations_email_status ON venue_invitations (email, status);
CREATE INDEX idx_venue_invitations_staff ON venue_invitations (staff_id) WHERE staff_id IS NOT NULL;
CREATE INDEX idx_venue_onboarding_invitations_email_status ON venue_onboarding_invitations (email, status);
CREATE UNIQUE INDEX idx_venue_onboarding_invitations_pending_email_unique ON venue_onboarding_invitations (LOWER(email)) WHERE status = 'pending' AND accepted_at IS NULL;
CREATE INDEX idx_staff_venue ON staff (venue_id);
CREATE INDEX idx_staff_default_award_level ON staff (default_award_level_id) WHERE default_award_level_id IS NOT NULL;
CREATE INDEX idx_staff_imported_xero_pay_item ON staff (imported_xero_pay_item_id) WHERE imported_xero_pay_item_id IS NOT NULL;
CREATE UNIQUE INDEX idx_staff_linked_user_per_venue ON staff (venue_id, user_id) WHERE user_id IS NOT NULL AND is_active = TRUE AND archived_at IS NULL;
CREATE INDEX idx_staff_documents_venue_staff_type_created ON staff_documents (venue_id, staff_id, document_type, created_at DESC);
CREATE INDEX idx_staff_documents_rsa_expiry ON staff_documents (venue_id, expiry_date) WHERE document_type = 'rsa_statement_of_attainment' AND status <> 'rejected';
CREATE UNIQUE INDEX idx_roster_groups_active_name ON roster_groups (venue_id, name) WHERE is_active = TRUE AND archived_at IS NULL;
CREATE UNIQUE INDEX idx_roster_groups_one_active_default ON roster_groups (venue_id) WHERE is_default = TRUE AND is_active = TRUE AND archived_at IS NULL;
CREATE UNIQUE INDEX idx_staff_roster_groups_active_assignment ON staff_roster_groups (staff_id, roster_group_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_staff_roster_groups_group_staff ON staff_roster_groups (roster_group_id, staff_id);
CREATE INDEX idx_slot_names_group_sort ON slot_names (roster_group_id, sort_order ASC, created_at ASC);
CREATE UNIQUE INDEX idx_slot_names_active_name ON slot_names (roster_group_id, name) WHERE is_active = TRUE AND archived_at IS NULL;
CREATE UNIQUE INDEX idx_shift_types_active_name ON shift_types (venue_id, name) WHERE is_active = TRUE AND archived_at IS NULL;
CREATE INDEX idx_shift_types_imported_xero_pay_item ON shift_types (imported_xero_pay_item_id) WHERE imported_xero_pay_item_id IS NOT NULL;
CREATE UNIQUE INDEX idx_roster_templates_active_name ON roster_templates (roster_group_id, LOWER(btrim(name))) WHERE deleted_at IS NULL;
CREATE INDEX idx_roster_templates_group_updated ON roster_templates (roster_group_id, updated_at DESC) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX idx_roster_template_days_template_weekday ON roster_template_days (roster_template_id, weekday_index) WHERE weekday_index IS NOT NULL;
CREATE UNIQUE INDEX idx_roster_template_columns_template_name ON roster_template_columns (roster_template_id, LOWER(btrim(name)));
CREATE UNIQUE INDEX idx_roster_template_columns_template_sort ON roster_template_columns (roster_template_id, sort_order);
CREATE UNIQUE INDEX idx_roster_template_shifts_cell ON roster_template_shifts (roster_template_id, roster_template_day_id, row_index, roster_template_column_id);
CREATE INDEX idx_roster_template_shifts_staff ON roster_template_shifts (staff_id) WHERE staff_id IS NOT NULL;
CREATE INDEX idx_roster_template_shifts_shift_type ON roster_template_shifts (shift_type_id);
CREATE INDEX idx_roster_days_venue_date ON roster_days (venue_id, operational_date);
CREATE INDEX idx_roster_lanes_day_sort ON roster_lanes (roster_day_id, sort_order);
CREATE INDEX idx_roster_slots_day ON roster_slots (roster_day_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_roster_slots_lane ON roster_slots (roster_lane_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_roster_slots_staff ON roster_slots (staff_id) WHERE staff_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX idx_roster_slots_shift_type ON roster_slots (shift_type_id) WHERE shift_type_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX idx_roster_notification_runs_group_window_created ON roster_notification_runs (roster_group_id, week_start, window_end, created_at DESC);
CREATE UNIQUE INDEX idx_roster_slots_active_lane_cell ON roster_slots (roster_day_id, row_index, roster_lane_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_staff_pay_versions_staff_effective ON staff_pay_versions (staff_id, effective_from DESC, created_at DESC);
CREATE UNIQUE INDEX idx_staff_pay_versions_one_open ON staff_pay_versions (staff_id) WHERE effective_to IS NULL;
CREATE INDEX idx_staff_pay_versions_imported_xero_pay_item ON staff_pay_versions (imported_xero_pay_item_id) WHERE imported_xero_pay_item_id IS NOT NULL;
CREATE INDEX idx_shift_type_pay_versions_shift_effective ON shift_type_pay_versions (shift_type_id, effective_from DESC, created_at DESC);
CREATE UNIQUE INDEX idx_shift_type_pay_versions_one_open ON shift_type_pay_versions (shift_type_id) WHERE effective_to IS NULL;
CREATE INDEX idx_shift_type_pay_versions_imported_xero_pay_item ON shift_type_pay_versions (imported_xero_pay_item_id) WHERE imported_xero_pay_item_id IS NOT NULL;
CREATE INDEX idx_fwc_mapd_sync_runs_started_at ON fwc_mapd_sync_runs (started_at DESC);
CREATE INDEX idx_fwc_mapd_awards_fixed_id ON fwc_mapd_awards (award_fixed_id, award_operative_to);
CREATE INDEX idx_fwc_mapd_awards_code ON fwc_mapd_awards (code);
CREATE INDEX idx_fwc_mapd_classifications_award_current ON fwc_mapd_classifications (award_fixed_id, operative_to, classification_fixed_id);
CREATE INDEX idx_fwc_mapd_pay_rates_award_current ON fwc_mapd_pay_rates (award_fixed_id, operative_to, classification_fixed_id);
CREATE INDEX idx_fwc_mapd_penalty_rates_award_current ON fwc_mapd_penalty_rates (award_fixed_id, operative_to, classification_fixed_id);
CREATE INDEX idx_fwc_mapd_wage_allowances_award_current ON fwc_mapd_wage_allowances (award_fixed_id, operative_to, wage_allowance_fixed_id);
CREATE INDEX idx_award_levels_classification ON award_levels (award_fixed_id, classification_fixed_id, is_active);
CREATE INDEX idx_award_level_base_rates_lookup ON award_level_base_rates (award_level_id, employment_basis, operative_from, operative_to);
CREATE INDEX idx_award_level_penalty_rates_lookup ON award_level_penalty_rates (award_level_id, employment_basis, penalty_kind, operative_from, operative_to);
CREATE INDEX idx_award_time_penalty_allowances_lookup ON award_time_penalty_allowances (award_fixed_id, penalty_kind, operative_from, operative_to);
CREATE INDEX idx_public_holidays_lookup ON public_holidays (jurisdiction, holiday_date);
CREATE INDEX idx_live_invalidation_events_created_at ON live_invalidation_events (created_at, id);
CREATE INDEX idx_live_invalidation_event_resources_resource_key ON live_invalidation_event_resources (resource_key);
CREATE UNIQUE INDEX idx_public_holidays_unique_null_safe ON public_holidays (jurisdiction, holiday_date, name, COALESCE(region, ''));
CREATE INDEX idx_app_jobs_pending ON app_jobs (status, run_at, created_at);
CREATE INDEX idx_app_jobs_kind_created_at ON app_jobs (job_kind, created_at DESC);
CREATE INDEX idx_app_jobs_venue_created_at ON app_jobs (venue_id, created_at DESC);
CREATE INDEX idx_app_jobs_related ON app_jobs (related_table, related_id);
CREATE UNIQUE INDEX idx_app_jobs_active_dedupe ON app_jobs (dedupe_key) WHERE dedupe_key IS NOT NULL AND (status = 'job_status_not_started' OR status = 'job_status_running' OR status = 'job_status_retry');
CREATE UNIQUE INDEX idx_app_jobs_email_delivery_dedupe ON app_jobs (dedupe_key) WHERE job_kind = 'email_delivery' AND dedupe_key IS NOT NULL;
CREATE INDEX idx_timesheet_entries_venue_staff ON timesheet_entries (venue_id, staff_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_timesheet_entries_venue_starts_at ON timesheet_entries (venue_id, starts_at) WHERE deleted_at IS NULL;
CREATE INDEX idx_timesheet_entries_venue_operational_date ON timesheet_entries (venue_id, operational_date) WHERE deleted_at IS NULL;
CREATE INDEX idx_timesheet_entries_venue_roster_group ON timesheet_entries (venue_id, roster_group_id, operational_date) WHERE deleted_at IS NULL;
CREATE INDEX idx_timesheet_entries_staff_pay_version ON timesheet_entries (staff_pay_version_id);
CREATE INDEX idx_timesheet_entries_shift_type_pay_version ON timesheet_entries (shift_type_pay_version_id);
CREATE UNIQUE INDEX idx_timesheet_entries_source_roster_slot ON timesheet_entries (source_roster_slot_id) WHERE source_roster_slot_id IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX idx_timesheet_entry_versions_entry_created_at ON timesheet_entry_versions (timesheet_entry_id, created_at DESC);
CREATE INDEX idx_leave_requests_venue_staff ON leave_requests (venue_id, staff_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_leave_requests_venue_start_date ON leave_requests (venue_id, start_date) WHERE deleted_at IS NULL;
CREATE INDEX idx_leave_requests_venue_status_staff_dates ON leave_requests (venue_id, status, staff_id, start_date, end_date) WHERE deleted_at IS NULL;
CREATE INDEX idx_leave_request_events_request_created_at ON leave_request_events (leave_request_id, created_at DESC);
CREATE INDEX idx_staff_shift_preferences_venue_staff ON staff_shift_preferences (venue_id, staff_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_staff_shift_preferences_staff ON staff_shift_preferences (staff_id) WHERE deleted_at IS NULL;
CREATE INDEX idx_staff_shift_preferences_venue_day ON staff_shift_preferences (venue_id, weekday_index) WHERE deleted_at IS NULL;
CREATE UNIQUE INDEX idx_staff_shift_preferences_active_unique ON staff_shift_preferences (staff_id, weekday_index) WHERE deleted_at IS NULL;
CREATE INDEX idx_audit_events_venue_created_at ON audit_events (venue_id, created_at DESC);
CREATE INDEX idx_audit_events_target ON audit_events (target_table, target_id);
CREATE INDEX idx_export_jobs_venue_created_at ON export_jobs (venue_id, created_at DESC);
CREATE INDEX idx_export_job_entries_export ON export_job_entries (export_job_id);
CREATE UNIQUE INDEX idx_export_job_entries_unique_entry ON export_job_entries (export_job_id, timesheet_entry_id);
CREATE INDEX idx_venue_membership_role_events_membership_created_at ON venue_membership_role_events (venue_membership_id, created_at DESC);
CREATE UNIQUE INDEX idx_export_jobs_generated_file_id ON export_jobs (generated_file_id);
CREATE UNIQUE INDEX idx_export_jobs_download_token ON export_jobs (download_token);
CREATE INDEX idx_venue_billing_customers_venue ON venue_billing_customers (venue_id);
CREATE UNIQUE INDEX idx_billing_checkout_attempts_one_open_per_venue ON billing_checkout_attempts (venue_id) WHERE status = 'open';
CREATE INDEX idx_billing_checkout_attempts_venue_created_at ON billing_checkout_attempts (venue_id, created_at DESC);
CREATE INDEX idx_billing_checkout_attempts_subscription ON billing_checkout_attempts (stripe_subscription_id) WHERE stripe_subscription_id IS NOT NULL;
CREATE INDEX idx_venue_subscriptions_venue_status ON venue_subscriptions (venue_id, status);
CREATE INDEX idx_billing_events_received_at ON billing_events (received_at DESC);
CREATE INDEX idx_billing_events_stripe_created_at ON billing_events (stripe_created_at, stripe_event_id) WHERE stripe_created_at IS NOT NULL;
CREATE INDEX idx_billing_events_status_received_at ON billing_events (status, received_at);
CREATE INDEX idx_billing_events_venue_received_at ON billing_events (venue_id, received_at DESC) WHERE venue_id IS NOT NULL;
CREATE INDEX idx_billing_events_provider_object ON billing_events (provider_object_type, provider_object_id) WHERE provider_object_id IS NOT NULL;
CREATE INDEX idx_venue_billing_controls_manual_read_only ON venue_billing_controls (manual_read_only) WHERE manual_read_only = TRUE;
CREATE INDEX idx_xero_connections_venue_created_at ON xero_connections (venue_id, created_at DESC);
CREATE INDEX idx_xero_connections_remote_id ON xero_connections (xero_connection_remote_id);
CREATE UNIQUE INDEX idx_xero_connections_active_venue ON xero_connections (venue_id) WHERE connection_status = 'active';
CREATE INDEX idx_xero_oauth_states_token ON xero_oauth_states (state_token);
CREATE INDEX idx_xero_oauth_states_venue_user_created_at ON xero_oauth_states (venue_id, user_id, created_at DESC);
CREATE INDEX idx_xero_sync_runs_venue_started_at ON xero_sync_runs (venue_id, started_at DESC);
CREATE INDEX idx_xero_reference_sync_category_states_venue ON xero_reference_sync_category_states (venue_id, category, last_success_at DESC);
CREATE UNIQUE INDEX idx_xero_employees_connection_employee ON xero_employees (xero_connection_id, xero_employee_id);
CREATE INDEX idx_xero_employees_venue_name ON xero_employees (venue_id, display_name) WHERE provider_available = TRUE;
CREATE UNIQUE INDEX idx_xero_earnings_rates_connection_rate ON xero_earnings_rates (xero_connection_id, xero_earnings_rate_id);
CREATE INDEX idx_xero_earnings_rates_venue_name ON xero_earnings_rates (venue_id, name) WHERE provider_available = TRUE;
CREATE UNIQUE INDEX idx_xero_imported_pay_items_active_remote ON xero_imported_pay_items (xero_connection_id, xero_earnings_rate_id) WHERE archived_at IS NULL;
CREATE INDEX idx_xero_imported_pay_items_venue_active_name ON xero_imported_pay_items (venue_id, name) WHERE archived_at IS NULL AND provider_available = TRUE;
CREATE INDEX idx_xero_imported_pay_items_venue_archived ON xero_imported_pay_items (venue_id, archived_at DESC) WHERE archived_at IS NOT NULL;
CREATE UNIQUE INDEX idx_xero_accounts_connection_account ON xero_accounts (xero_connection_id, xero_account_id);
CREATE INDEX idx_xero_accounts_connection_code ON xero_accounts (xero_connection_id, code);
CREATE INDEX idx_xero_accounts_venue_type_status ON xero_accounts (venue_id, account_type, status) WHERE provider_available = TRUE;
CREATE UNIQUE INDEX idx_xero_payroll_calendars_connection_calendar ON xero_payroll_calendars (xero_connection_id, xero_payroll_calendar_id);
CREATE INDEX idx_xero_payroll_calendars_venue_name ON xero_payroll_calendars (venue_id, name) WHERE provider_available = TRUE;
CREATE UNIQUE INDEX idx_xero_pay_runs_connection_pay_run ON xero_pay_runs (xero_connection_id, xero_pay_run_id);
CREATE INDEX idx_xero_pay_runs_connection_calendar_period ON xero_pay_runs (xero_connection_id, xero_payroll_calendar_id, pay_period_start, pay_period_end);
CREATE INDEX idx_xero_pay_runs_venue_period ON xero_pay_runs (venue_id, pay_period_start DESC, pay_period_end DESC);
CREATE UNIQUE INDEX idx_xero_staff_mappings_staff_connection ON xero_staff_mappings (staff_id, xero_connection_id);
CREATE UNIQUE INDEX idx_xero_staff_mappings_verified_employee ON xero_staff_mappings (xero_connection_id, xero_employee_id) WHERE mapping_status = 'verified' AND xero_employee_id IS NOT NULL;
CREATE INDEX idx_xero_staff_mappings_venue_status ON xero_staff_mappings (venue_id, mapping_status);
CREATE UNIQUE INDEX idx_xero_earnings_rate_mappings_bucket_connection ON xero_earnings_rate_mappings (xero_connection_id, local_bucket_key);
CREATE INDEX idx_xero_earnings_rate_mappings_venue_status ON xero_earnings_rate_mappings (venue_id, mapping_status);
CREATE UNIQUE INDEX idx_xero_pay_item_account_code_selections_connection ON xero_pay_item_account_code_selections (xero_connection_id);
CREATE UNIQUE INDEX idx_xero_pay_item_requirement_records_connection_key ON xero_pay_item_requirement_records (xero_connection_id, requirement_key);
CREATE INDEX idx_xero_pay_item_requirement_records_venue_status ON xero_pay_item_requirement_records (venue_id, requirement_status);
ALTER TABLE venue_invitations ADD CONSTRAINT venue_invitations_staff_id_fk FOREIGN KEY (staff_id) REFERENCES staff (id) ON DELETE RESTRICT;
ALTER TABLE staff ADD CONSTRAINT staff_imported_xero_pay_item_id_fk FOREIGN KEY (imported_xero_pay_item_id) REFERENCES xero_imported_pay_items (id) ON DELETE RESTRICT;
ALTER TABLE shift_types ADD CONSTRAINT shift_types_imported_xero_pay_item_id_fk FOREIGN KEY (imported_xero_pay_item_id) REFERENCES xero_imported_pay_items (id) ON DELETE RESTRICT;
ALTER TABLE staff_pay_versions ADD CONSTRAINT staff_pay_versions_imported_xero_pay_item_id_fk FOREIGN KEY (imported_xero_pay_item_id) REFERENCES xero_imported_pay_items (id) ON DELETE RESTRICT;
ALTER TABLE shift_type_pay_versions ADD CONSTRAINT shift_type_pay_versions_imported_xero_pay_item_id_fk FOREIGN KEY (imported_xero_pay_item_id) REFERENCES xero_imported_pay_items (id) ON DELETE RESTRICT;
ALTER TABLE xero_submission_runs ADD CONSTRAINT xero_submission_runs_preparation_run_id_fk FOREIGN KEY (xero_timesheet_preparation_run_id) REFERENCES xero_timesheet_preparation_runs (id) ON DELETE RESTRICT;
CREATE INDEX idx_xero_submission_runs_connection_period ON xero_submission_runs (xero_connection_id, pay_period_start, pay_period_end);
CREATE INDEX idx_xero_submission_runs_preparation ON xero_submission_runs (xero_timesheet_preparation_run_id) WHERE xero_timesheet_preparation_run_id IS NOT NULL;
CREATE INDEX idx_xero_timesheet_preparation_runs_connection_period ON xero_timesheet_preparation_runs (xero_connection_id, pay_period_start, pay_period_end);
CREATE INDEX idx_xero_timesheet_preparation_runs_venue_created ON xero_timesheet_preparation_runs (venue_id, created_at DESC);
CREATE INDEX idx_xero_timesheet_preparation_decisions_run_kind_status ON xero_timesheet_preparation_decisions (xero_timesheet_preparation_run_id, decision_kind, decision_status);
CREATE INDEX idx_xero_timesheet_preparation_decisions_run_staff ON xero_timesheet_preparation_decisions (xero_timesheet_preparation_run_id, staff_id);
CREATE INDEX idx_xero_timesheet_submissions_run ON xero_timesheet_submissions (xero_submission_run_id);
CREATE INDEX idx_xero_timesheet_submissions_staff_period ON xero_timesheet_submissions (staff_id, pay_period_start, pay_period_end);
CREATE UNIQUE INDEX idx_xero_timesheet_submissions_active_remote_period ON xero_timesheet_submissions (xero_connection_id, xero_employee_id, pay_period_start, pay_period_end) WHERE status <> 'superseded';
CREATE INDEX idx_xero_timesheet_submission_entries_submission ON xero_timesheet_submission_entries (xero_timesheet_submission_id);
CREATE UNIQUE INDEX idx_xero_timesheet_submission_entries_unique_entry ON xero_timesheet_submission_entries (xero_timesheet_submission_id, timesheet_entry_id);

-- schema-nav: retention-triggers
CREATE OR REPLACE FUNCTION prevent_hard_delete()
RETURNS TRIGGER
AS $$
BEGIN
    IF current_setting('ihp_roster.allow_hard_delete', true) = 'on' THEN
        RETURN OLD;
    END IF;

    RAISE EXCEPTION 'hard delete blocked for protected table %', TG_TABLE_NAME;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_roster_notification_run_immutability()
RETURNS TRIGGER
AS $$
BEGIN
    RAISE EXCEPTION 'roster notification runs are immutable retained communication records';
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION prevent_xero_imported_pay_item_identity_change()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.venue_id IS DISTINCT FROM OLD.venue_id
        OR NEW.xero_connection_id IS DISTINCT FROM OLD.xero_connection_id
        OR NEW.xero_earnings_rate_id IS DISTINCT FROM OLD.xero_earnings_rate_id
    THEN
        RAISE EXCEPTION 'imported Xero pay item identity is immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION prevent_locked_staff_pay_version_change()
RETURNS TRIGGER
AS $$
BEGIN
    IF OLD.locked_at IS NOT NULL
        AND (
            NEW.pay_assignment_mode IS DISTINCT FROM OLD.pay_assignment_mode
            OR NEW.default_award_level_id IS DISTINCT FROM OLD.default_award_level_id
            OR NEW.imported_xero_pay_item_id IS DISTINCT FROM OLD.imported_xero_pay_item_id
        )
    THEN
        RAISE EXCEPTION 'locked staff pay assignment is immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION prevent_locked_shift_pay_version_change()
RETURNS TRIGGER
AS $$
BEGIN
    IF OLD.locked_at IS NOT NULL
        AND (
            NEW.pay_assignment_mode IS DISTINCT FROM OLD.pay_assignment_mode
            OR NEW.override_award_level_id IS DISTINCT FROM OLD.override_award_level_id
            OR NEW.imported_xero_pay_item_id IS DISTINCT FROM OLD.imported_xero_pay_item_id
        )
    THEN
        RAISE EXCEPTION 'locked shift pay assignment is immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION prevent_locked_shift_pay_version_label_change()
RETURNS TRIGGER
AS $$
BEGIN
    IF OLD.locked_at IS NOT NULL
        AND NEW.payroll_label IS DISTINCT FROM OLD.payroll_label
    THEN
        RAISE EXCEPTION 'locked shift pay version payroll label is immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER prevent_hard_delete_venues BEFORE DELETE ON venues FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_users BEFORE DELETE ON users FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_venue_memberships BEFORE DELETE ON venue_memberships FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_staff BEFORE DELETE ON staff FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_staff_documents BEFORE DELETE ON staff_documents FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_staff_roster_groups BEFORE DELETE ON staff_roster_groups FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_roster_groups BEFORE DELETE ON roster_groups FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_slot_names BEFORE DELETE ON slot_names FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_day_names BEFORE DELETE ON day_names FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_shift_types BEFORE DELETE ON shift_types FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_venue_config BEFORE DELETE ON venue_config FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_staff_pay_versions BEFORE DELETE ON staff_pay_versions FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_shift_type_pay_versions BEFORE DELETE ON shift_type_pay_versions FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_locked_staff_pay_version_imported_item_update BEFORE UPDATE ON staff_pay_versions FOR EACH ROW EXECUTE FUNCTION prevent_locked_staff_pay_version_change();
CREATE TRIGGER prevent_locked_shift_pay_version_imported_item_update BEFORE UPDATE ON shift_type_pay_versions FOR EACH ROW EXECUTE FUNCTION prevent_locked_shift_pay_version_change();
CREATE TRIGGER prevent_locked_shift_pay_version_payroll_label_update BEFORE UPDATE ON shift_type_pay_versions FOR EACH ROW EXECUTE FUNCTION prevent_locked_shift_pay_version_label_change();
CREATE TRIGGER enforce_roster_notification_runs_immutable BEFORE UPDATE OR DELETE ON roster_notification_runs FOR EACH ROW EXECUTE FUNCTION enforce_roster_notification_run_immutability();
CREATE TRIGGER prevent_hard_delete_roster_days BEFORE DELETE ON roster_days FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_roster_lanes BEFORE DELETE ON roster_lanes FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_roster_slots BEFORE DELETE ON roster_slots FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_staff_shift_preferences BEFORE DELETE ON staff_shift_preferences FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_leave_requests BEFORE DELETE ON leave_requests FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_leave_request_events BEFORE DELETE ON leave_request_events FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_timesheet_entries BEFORE DELETE ON timesheet_entries FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_timesheet_entry_versions BEFORE DELETE ON timesheet_entry_versions FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_venue_membership_role_events BEFORE DELETE ON venue_membership_role_events FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_audit_events BEFORE DELETE ON audit_events FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_export_jobs BEFORE DELETE ON export_jobs FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_export_job_entries BEFORE DELETE ON export_job_entries FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_connections BEFORE DELETE ON xero_connections FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_sync_runs BEFORE DELETE ON xero_sync_runs FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_reference_sync_category_states BEFORE DELETE ON xero_reference_sync_category_states FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_employees BEFORE DELETE ON xero_employees FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_earnings_rates BEFORE DELETE ON xero_earnings_rates FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_imported_pay_items BEFORE DELETE ON xero_imported_pay_items FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_xero_imported_pay_item_identity_update BEFORE UPDATE ON xero_imported_pay_items FOR EACH ROW EXECUTE FUNCTION prevent_xero_imported_pay_item_identity_change();
CREATE TRIGGER prevent_hard_delete_xero_accounts BEFORE DELETE ON xero_accounts FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_payroll_calendars BEFORE DELETE ON xero_payroll_calendars FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_pay_runs BEFORE DELETE ON xero_pay_runs FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_staff_mappings BEFORE DELETE ON xero_staff_mappings FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_earnings_rate_mappings BEFORE DELETE ON xero_earnings_rate_mappings FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_pay_item_account_code_selections BEFORE DELETE ON xero_pay_item_account_code_selections FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_pay_item_requirement_records BEFORE DELETE ON xero_pay_item_requirement_records FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_submission_runs BEFORE DELETE ON xero_submission_runs FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_timesheet_preparation_runs BEFORE DELETE ON xero_timesheet_preparation_runs FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_timesheet_preparation_decisions BEFORE DELETE ON xero_timesheet_preparation_decisions FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_timesheet_submissions BEFORE DELETE ON xero_timesheet_submissions FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();
CREATE TRIGGER prevent_hard_delete_xero_timesheet_submission_entries BEFORE DELETE ON xero_timesheet_submission_entries FOR EACH ROW EXECUTE FUNCTION prevent_hard_delete();

-- schema-nav: tenant-integrity-triggers
CREATE OR REPLACE FUNCTION advance_roster_calendar_revision()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.roster_week_starts_on IS DISTINCT FROM OLD.roster_week_starts_on THEN
        IF OLD.roster_calendar_revision = 2147483647 THEN
            RAISE EXCEPTION 'roster calendar revision exhausted';
        END IF;
        NEW.roster_calendar_revision := OLD.roster_calendar_revision + 1;
    ELSE
        NEW.roster_calendar_revision := OLD.roster_calendar_revision;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_slot_name_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM roster_groups rg
        WHERE rg.id = NEW.roster_group_id
            AND rg.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'slot name venue_id must match roster_group_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_roster_template_identity_immutable()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.roster_group_id <> OLD.roster_group_id
        OR NEW.scale <> OLD.scale
        OR NEW.completion_id <> OLD.completion_id THEN
        RAISE EXCEPTION 'roster template group, scale, and completion identity are immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION validate_roster_notification_window()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.window_end <> NEW.week_start + 7 THEN
        RAISE EXCEPTION 'roster notification window must span exactly seven days';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_roster_template_content_integrity()
RETURNS TRIGGER
AS $$
DECLARE
    template_group_id UUID;
    template_scale TEXT;
    group_venue_id UUID;
BEGIN
    SELECT t.roster_group_id, t.scale, rg.venue_id
    INTO template_group_id, template_scale, group_venue_id
    FROM roster_templates t
    JOIN roster_groups rg ON rg.id = t.roster_group_id
    WHERE t.id = NEW.roster_template_id;

    IF template_group_id IS NULL THEN
        RAISE EXCEPTION 'roster template content must reference an existing template';
    END IF;

    IF TG_TABLE_NAME = 'roster_template_days' THEN
        IF template_scale = 'day' AND (NEW.day_index <> 0 OR NEW.weekday_index IS NOT NULL) THEN
            RAISE EXCEPTION 'day roster templates may contain only target-relative day index zero';
        END IF;
        IF template_scale = 'week' AND NEW.weekday_index IS NULL THEN
            RAISE EXCEPTION 'week roster template days require explicit weekday identity';
        END IF;
        IF EXISTS (
            SELECT 1 FROM roster_template_shifts s
            WHERE s.roster_template_day_id = NEW.id
              AND (s.row_index >= NEW.row_count OR s.roster_template_id <> NEW.roster_template_id)
        ) THEN
            RAISE EXCEPTION 'roster template day must contain every shift row in one template';
        END IF;
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'roster_template_columns' THEN
        IF EXISTS (
            SELECT 1 FROM roster_template_shifts s
            WHERE s.roster_template_column_id = NEW.id
              AND s.roster_template_id <> NEW.roster_template_id
        ) THEN
            RAISE EXCEPTION 'roster template column and shifts must stay in one template';
        END IF;
        RETURN NEW;
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM roster_template_days d
        JOIN roster_template_columns c ON c.roster_template_id = d.roster_template_id
        WHERE d.id = NEW.roster_template_day_id
          AND c.id = NEW.roster_template_column_id
          AND d.roster_template_id = NEW.roster_template_id
          AND NEW.row_index < d.row_count
    ) THEN
        RAISE EXCEPTION 'roster template shift must occupy a valid cell in one template';
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM shift_types st
        WHERE st.id = NEW.shift_type_id AND st.venue_id = group_venue_id
    ) THEN
        RAISE EXCEPTION 'roster template shift type must stay within template venue';
    END IF;

    IF NEW.staff_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM staff s
        WHERE s.id = NEW.staff_id AND s.venue_id = group_venue_id
    ) THEN
        RAISE EXCEPTION 'roster template staff assignment must stay within template venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION invalidate_roster_template_completion()
RETURNS TRIGGER
AS $$
BEGIN
    DELETE FROM roster_template_completions
    WHERE roster_template_id IN (
        CASE WHEN TG_OP = 'INSERT' THEN NEW.roster_template_id ELSE OLD.roster_template_id END,
        CASE WHEN TG_OP = 'DELETE' THEN OLD.roster_template_id ELSE NEW.roster_template_id END
    );
    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION certify_roster_template_completion()
RETURNS TRIGGER
AS $$
DECLARE
    template_scale TEXT;
    template_venue_id UUID;
    day_count INT;
    column_count INT;
BEGIN
    SELECT t.scale, rg.venue_id
    INTO template_scale, template_venue_id
    FROM roster_templates t
    JOIN roster_groups rg ON rg.id = t.roster_group_id
    WHERE t.id = NEW.roster_template_id
      AND t.completion_id = NEW.id;

    IF template_scale IS NULL THEN
        RAISE EXCEPTION 'roster template completion token must match its template';
    END IF;

    SELECT COUNT(*) INTO day_count FROM roster_template_days WHERE roster_template_id = NEW.roster_template_id;
    SELECT COUNT(*) INTO column_count FROM roster_template_columns WHERE roster_template_id = NEW.roster_template_id;
    IF (template_scale = 'week' AND day_count <> 7)
        OR (template_scale = 'day' AND day_count <> 1) THEN
        RAISE EXCEPTION 'roster template content must contain every day required by its scale';
    END IF;
    IF column_count = 0 THEN
        RAISE EXCEPTION 'roster template content must contain at least one column';
    END IF;
    IF EXISTS (
        SELECT 1
        FROM roster_template_shifts s
        JOIN roster_template_days d ON d.id = s.roster_template_day_id
        JOIN roster_template_columns c ON c.id = s.roster_template_column_id
        LEFT JOIN staff ON staff.id = s.staff_id
        JOIN shift_types ON shift_types.id = s.shift_type_id
        WHERE s.roster_template_id = NEW.roster_template_id
          AND (
            d.roster_template_id <> s.roster_template_id
            OR c.roster_template_id <> s.roster_template_id
            OR s.row_index >= d.row_count
            OR shift_types.venue_id <> template_venue_id
            OR (staff.id IS NOT NULL AND staff.venue_id <> template_venue_id)
          )
    ) THEN
        RAISE EXCEPTION 'roster template completion contains invalid shift structure or scope';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION remediate_roster_template_assignments(p_roster_template_id UUID, p_shift_ids UUID[])
RETURNS BOOLEAN
AS $$
BEGIN
    DELETE FROM roster_template_completions
    WHERE roster_template_id = p_roster_template_id;

    UPDATE roster_template_shifts
    SET assignment_state = 'open', staff_id = NULL, updated_at = NOW()
    WHERE roster_template_id = p_roster_template_id
      AND id = ANY(p_shift_ids);

    INSERT INTO roster_template_completions (id, roster_template_id)
    SELECT completion_id, id
    FROM roster_templates
    WHERE id = p_roster_template_id;

    RETURN TRUE;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION validate_roster_day_scope()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM roster_groups roster_group
        WHERE roster_group.id = NEW.roster_group_id
          AND roster_group.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'roster day venue and roster group must share scope';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION validate_roster_slot_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.deleted_at IS NOT NULL THEN
        RETURN NEW;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM roster_lanes lane
        WHERE lane.id = NEW.roster_lane_id
          AND lane.roster_day_id = NEW.roster_day_id
          AND lane.deleted_at IS NULL
    ) THEN
        RAISE EXCEPTION 'roster slot lane must be active and belong to its roster day';
    END IF;
    IF NEW.shift_type_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM roster_days roster_day
        JOIN shift_types shift_type ON shift_type.id = NEW.shift_type_id
        WHERE roster_day.id = NEW.roster_day_id
          AND shift_type.venue_id = roster_day.venue_id
    ) THEN
        RAISE EXCEPTION 'roster slot shift type must stay within roster day venue';
    END IF;
    IF NEW.staff_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM roster_days roster_day
        JOIN staff staff_member ON staff_member.id = NEW.staff_id
        WHERE roster_day.id = NEW.roster_day_id
          AND staff_member.venue_id = roster_day.venue_id
    ) THEN
        RAISE EXCEPTION 'roster slot staff assignment must stay within roster day venue';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_venue_invitation_staff_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.staff_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'venue invitation staff_id must match invitation venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_staff_roster_group_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        JOIN roster_groups rg ON rg.id = NEW.roster_group_id
        WHERE s.id = NEW.staff_id
            AND s.venue_id = rg.venue_id
    ) THEN
        RAISE EXCEPTION 'staff roster group assignment must stay within one venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_staff_shift_preference_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'staff shift preference staff must stay within its venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_staff_document_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'staff document venue_id must match staff_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_leave_request_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'leave request venue_id must match staff_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_timesheet_entry_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'timesheet entry venue_id must match staff_id venue';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM shift_types st
        WHERE st.id = NEW.shift_type_id
            AND st.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'timesheet entry venue_id must match shift_type_id venue';
    END IF;

    IF NEW.staff_pay_version_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
            FROM staff_pay_versions spv
            WHERE spv.id = NEW.staff_pay_version_id
                AND spv.venue_id = NEW.venue_id
                AND spv.staff_id = NEW.staff_id
        )
    THEN
        RAISE EXCEPTION 'timesheet entry staff_pay_version_id must match entry staff and venue';
    END IF;

    IF NEW.shift_type_pay_version_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
            FROM shift_type_pay_versions stpv
            WHERE stpv.id = NEW.shift_type_pay_version_id
                AND stpv.venue_id = NEW.venue_id
                AND stpv.shift_type_id = NEW.shift_type_id
        )
    THEN
        RAISE EXCEPTION 'timesheet entry shift_type_pay_version_id must match entry shift type and venue';
    END IF;

    IF NEW.roster_group_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1 FROM roster_groups rg
            WHERE rg.id = NEW.roster_group_id
                AND rg.venue_id = NEW.venue_id
        )
    THEN
        RAISE EXCEPTION 'timesheet entry roster group must match entry venue';
    END IF;

    IF NEW.source_roster_slot_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
            FROM roster_slots rs
            JOIN roster_days rd ON rd.id = rs.roster_day_id
            WHERE rs.id = NEW.source_roster_slot_id
                AND rd.venue_id = NEW.venue_id
                AND rd.operational_date = NEW.operational_date
                AND rd.roster_group_id = NEW.roster_group_id
                AND NEW.roster_group_classification = 'in_roster_group'
        )
    THEN
        RAISE EXCEPTION 'timesheet entry source roster slot must match entry venue, Operational date and roster group';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_roster_derived_timesheet_identity_immutable()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.roster_group_classification IS DISTINCT FROM OLD.roster_group_classification
        OR NEW.roster_group_id IS DISTINCT FROM OLD.roster_group_id
    THEN
        RAISE EXCEPTION 'timesheet roster group classification is immutable';
    END IF;

    IF (OLD.source_roster_slot_id IS NOT NULL OR NEW.source_roster_slot_id IS NOT NULL)
        AND (
            NEW.source_roster_slot_id IS DISTINCT FROM OLD.source_roster_slot_id
            OR NEW.operational_date IS DISTINCT FROM OLD.operational_date
            OR NEW.timezone IS DISTINCT FROM OLD.timezone
        )
    THEN
        RAISE EXCEPTION 'roster-derived timesheet Operational date, timezone and source are immutable';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_xero_connection_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM xero_connections xc
        WHERE xc.id = NEW.xero_connection_id
            AND xc.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'xero child row venue_id must match xero_connection_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_imported_xero_pay_item_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NEW.imported_xero_pay_item_id IS NOT NULL
        AND NOT EXISTS (
            SELECT 1
            FROM xero_imported_pay_items xipi
            WHERE xipi.id = NEW.imported_xero_pay_item_id
                AND xipi.venue_id = NEW.venue_id
        )
    THEN
        RAISE EXCEPTION 'imported_xero_pay_item_id venue_id must match row venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_xero_staff_mapping_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM xero_connections xc
        WHERE xc.id = NEW.xero_connection_id
            AND xc.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'xero child row venue_id must match xero_connection_id venue';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'xero staff mapping venue_id must match staff_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION enforce_xero_preparation_decision_venue_integrity()
RETURNS TRIGGER
AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM xero_connections xc
        WHERE xc.id = NEW.xero_connection_id
            AND xc.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'xero child row venue_id must match xero_connection_id venue';
    END IF;

    IF NOT EXISTS (
        SELECT 1
        FROM xero_timesheet_preparation_runs run
        WHERE run.id = NEW.xero_timesheet_preparation_run_id
            AND run.venue_id = NEW.venue_id
            AND run.xero_connection_id = NEW.xero_connection_id
    ) THEN
        RAISE EXCEPTION 'xero preparation decision must match preparation run venue and connection';
    END IF;

    IF NEW.staff_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM staff s
        WHERE s.id = NEW.staff_id
            AND s.venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'xero preparation decision venue_id must match staff_id venue';
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER validate_roster_notification_window BEFORE INSERT OR UPDATE ON roster_notification_runs FOR EACH ROW EXECUTE FUNCTION validate_roster_notification_window();
CREATE TRIGGER enforce_roster_template_identity_immutable BEFORE UPDATE ON roster_templates FOR EACH ROW EXECUTE FUNCTION enforce_roster_template_identity_immutable();
CREATE TRIGGER enforce_roster_template_day_integrity BEFORE INSERT OR UPDATE ON roster_template_days FOR EACH ROW EXECUTE FUNCTION enforce_roster_template_content_integrity();
CREATE TRIGGER enforce_roster_template_column_integrity BEFORE INSERT OR UPDATE ON roster_template_columns FOR EACH ROW EXECUTE FUNCTION enforce_roster_template_content_integrity();
CREATE TRIGGER enforce_roster_template_shift_integrity BEFORE INSERT OR UPDATE ON roster_template_shifts FOR EACH ROW EXECUTE FUNCTION enforce_roster_template_content_integrity();
CREATE TRIGGER invalidate_roster_template_completion_from_days AFTER INSERT OR UPDATE OR DELETE ON roster_template_days FOR EACH ROW EXECUTE FUNCTION invalidate_roster_template_completion();
CREATE TRIGGER invalidate_roster_template_completion_from_columns AFTER INSERT OR UPDATE OR DELETE ON roster_template_columns FOR EACH ROW EXECUTE FUNCTION invalidate_roster_template_completion();
CREATE TRIGGER invalidate_roster_template_completion_from_shifts AFTER INSERT OR UPDATE OR DELETE ON roster_template_shifts FOR EACH ROW EXECUTE FUNCTION invalidate_roster_template_completion();
CREATE TRIGGER certify_roster_template_completion BEFORE INSERT OR UPDATE ON roster_template_completions FOR EACH ROW EXECUTE FUNCTION certify_roster_template_completion();
CREATE TRIGGER advance_roster_calendar_revision BEFORE UPDATE ON venue_config FOR EACH ROW EXECUTE FUNCTION advance_roster_calendar_revision();
CREATE TRIGGER validate_roster_day_scope BEFORE INSERT OR UPDATE ON roster_days FOR EACH ROW EXECUTE FUNCTION validate_roster_day_scope();
CREATE TRIGGER enforce_slot_name_venue_integrity BEFORE INSERT OR UPDATE ON slot_names FOR EACH ROW EXECUTE FUNCTION enforce_slot_name_venue_integrity();
CREATE TRIGGER validate_roster_slot_integrity BEFORE INSERT OR UPDATE ON roster_slots FOR EACH ROW EXECUTE FUNCTION validate_roster_slot_integrity();
CREATE TRIGGER enforce_venue_invitation_staff_venue_integrity BEFORE INSERT OR UPDATE ON venue_invitations FOR EACH ROW EXECUTE FUNCTION enforce_venue_invitation_staff_venue_integrity();
CREATE TRIGGER enforce_staff_roster_group_venue_integrity BEFORE INSERT OR UPDATE ON staff_roster_groups FOR EACH ROW EXECUTE FUNCTION enforce_staff_roster_group_venue_integrity();
CREATE TRIGGER enforce_staff_shift_preference_venue_integrity BEFORE INSERT OR UPDATE ON staff_shift_preferences FOR EACH ROW EXECUTE FUNCTION enforce_staff_shift_preference_venue_integrity();
CREATE TRIGGER enforce_staff_document_venue_integrity BEFORE INSERT OR UPDATE ON staff_documents FOR EACH ROW EXECUTE FUNCTION enforce_staff_document_venue_integrity();
CREATE TRIGGER enforce_leave_request_venue_integrity BEFORE INSERT OR UPDATE ON leave_requests FOR EACH ROW EXECUTE FUNCTION enforce_leave_request_venue_integrity();
CREATE TRIGGER enforce_timesheet_entry_venue_integrity BEFORE INSERT OR UPDATE ON timesheet_entries FOR EACH ROW EXECUTE FUNCTION enforce_timesheet_entry_venue_integrity();
CREATE TRIGGER enforce_roster_derived_timesheet_identity_immutable BEFORE UPDATE ON timesheet_entries FOR EACH ROW EXECUTE FUNCTION enforce_roster_derived_timesheet_identity_immutable();
CREATE TRIGGER enforce_xero_sync_runs_venue_integrity BEFORE INSERT OR UPDATE ON xero_sync_runs FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_reference_sync_category_states_venue_integrity BEFORE INSERT OR UPDATE ON xero_reference_sync_category_states FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_employees_venue_integrity BEFORE INSERT OR UPDATE ON xero_employees FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_staff_xero_pay_item_venue BEFORE INSERT OR UPDATE ON staff FOR EACH ROW EXECUTE FUNCTION enforce_imported_xero_pay_item_venue_integrity();
CREATE TRIGGER enforce_shift_types_xero_pay_item_venue BEFORE INSERT OR UPDATE ON shift_types FOR EACH ROW EXECUTE FUNCTION enforce_imported_xero_pay_item_venue_integrity();
CREATE TRIGGER enforce_staff_pay_versions_xero_pay_item_venue BEFORE INSERT OR UPDATE ON staff_pay_versions FOR EACH ROW EXECUTE FUNCTION enforce_imported_xero_pay_item_venue_integrity();
CREATE TRIGGER enforce_shift_pay_versions_xero_pay_item_venue BEFORE INSERT OR UPDATE ON shift_type_pay_versions FOR EACH ROW EXECUTE FUNCTION enforce_imported_xero_pay_item_venue_integrity();
CREATE TRIGGER enforce_xero_earnings_rates_venue_integrity BEFORE INSERT OR UPDATE ON xero_earnings_rates FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_imported_pay_items_venue_integrity BEFORE INSERT OR UPDATE ON xero_imported_pay_items FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_accounts_venue_integrity BEFORE INSERT OR UPDATE ON xero_accounts FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_payroll_calendars_venue_integrity BEFORE INSERT OR UPDATE ON xero_payroll_calendars FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_pay_runs_venue_integrity BEFORE INSERT OR UPDATE ON xero_pay_runs FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_staff_mappings_venue_integrity BEFORE INSERT OR UPDATE ON xero_staff_mappings FOR EACH ROW EXECUTE FUNCTION enforce_xero_staff_mapping_venue_integrity();
CREATE TRIGGER enforce_xero_earnings_rate_mappings_venue_integrity BEFORE INSERT OR UPDATE ON xero_earnings_rate_mappings FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_pay_item_account_code_selections_venue_integrity BEFORE INSERT OR UPDATE ON xero_pay_item_account_code_selections FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_pay_item_requirement_records_venue_integrity BEFORE INSERT OR UPDATE ON xero_pay_item_requirement_records FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_timesheet_preparation_runs_venue_integrity BEFORE INSERT OR UPDATE ON xero_timesheet_preparation_runs FOR EACH ROW EXECUTE FUNCTION enforce_xero_connection_venue_integrity();
CREATE TRIGGER enforce_xero_timesheet_preparation_decisions_venue_integrity BEFORE INSERT OR UPDATE ON xero_timesheet_preparation_decisions FOR EACH ROW EXECUTE FUNCTION enforce_xero_preparation_decision_venue_integrity();

-- schema-nav: pay-sql-functions
CREATE OR REPLACE FUNCTION resolve_effective_pay_level(p_staff_id UUID, p_shift_type_id UUID, p_day_of_week INT)
RETURNS UUID
AS $$
    SELECT
        COALESCE(
            (
                SELECT st.override_award_level_id
                FROM shift_types st
                WHERE st.id = p_shift_type_id
                    AND st.override_award_level_id IS NOT NULL
                LIMIT 1
            ),
            (
                SELECT s.default_award_level_id
                FROM staff s
                WHERE s.id = p_staff_id
                LIMIT 1
            )
        );
$$ LANGUAGE SQL;

CREATE OR REPLACE FUNCTION venue_effective_award_rate_from(p_week_starts_on INT, p_operative_from DATE)
RETURNS DATE
AS $$
    SELECT CASE
        WHEN p_operative_from IS NULL THEN NULL
        ELSE p_operative_from + (((p_week_starts_on - EXTRACT(DOW FROM p_operative_from)::INT + 7) % 7)::INT)
    END;
$$ LANGUAGE SQL;

CREATE OR REPLACE FUNCTION venue_effective_award_rate_to(p_week_starts_on INT, p_operative_to DATE)
RETURNS DATE
AS $$
    SELECT CASE
        WHEN p_operative_to IS NULL THEN NULL
        ELSE venue_effective_award_rate_from(p_week_starts_on, p_operative_to + 1) - 1
    END;
$$ LANGUAGE SQL;

-- schema-nav: host-watchdog
-- Host-local watchdog least-privilege database boundary and application projection.
-- Additive only: existing jobs, incidents and deliveries are preserved.

CREATE TABLE host_watchdog_dispatches (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    operational_incident_event_id UUID NOT NULL,
    recipient_address_digest TEXT NOT NULL,
    dispatch_status TEXT NOT NULL,
    provider_email_id TEXT DEFAULT NULL,
    attempted_at TIMESTAMP WITH TIME ZONE NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE (operational_incident_event_id, recipient_address_digest),
    FOREIGN KEY (operational_incident_event_id) REFERENCES operational_incident_events (id) ON DELETE RESTRICT,
    CHECK (char_length(recipient_address_digest) = 64),
    CHECK ((dispatch_status = 'sent') OR (dispatch_status = 'failed')),
    CHECK (provider_email_id IS NULL OR char_length(provider_email_id) <= 160)
);

CREATE OR REPLACE FUNCTION bepis_watchdog_poll()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
    snapshot JSONB;
BEGIN
    IF session_user <> 'bepis_watchdog' THEN
        RAISE EXCEPTION 'watchdog database role required';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM public.app_jobs
        WHERE job_kind = 'worker_heartbeat'
          AND status IN ('job_status_not_started', 'job_status_retry', 'job_status_running')
          AND created_at >= clock_timestamp() - INTERVAL '1 minute'
    ) THEN
        INSERT INTO public.app_jobs (job_kind, payload, dedupe_key, run_at)
        VALUES ('worker_heartbeat', '{"source":"host_watchdog"}'::JSONB, 'host-watchdog-heartbeat:' || floor(extract(epoch FROM clock_timestamp()) / 60)::TEXT, clock_timestamp())
        ON CONFLICT DO NOTHING;
    END IF;

    SELECT jsonb_build_object(
        'observedAt', clock_timestamp(),
        'eligibleRecipients', COALESCE((
            SELECT jsonb_agg(jsonb_build_object('userId', id, 'address', email) ORDER BY id)
            FROM public.users
            WHERE platform_role = 'super_admin' AND deactivated_at IS NULL
        ), '[]'::JSONB),
        'latestWorkerHeartbeatAt', (
            SELECT max(updated_at) FROM public.app_jobs
            WHERE job_kind = 'worker_heartbeat' AND status = 'job_status_succeeded'
        ),
        'overdueRunnableJobCount', (
            SELECT count(*) FROM public.app_jobs
            WHERE status IN ('job_status_not_started', 'job_status_retry')
              AND run_at <= clock_timestamp() - INTERVAL '5 minutes'
        ),
        'recentEmailFailureCount', (
            SELECT count(*)
            FROM public.app_jobs jobs
            LEFT JOIN public.email_delivery_provider_states provider
              ON provider.email_delivery_job_id = jobs.id
            WHERE jobs.job_kind = 'email_delivery'
              AND jobs.updated_at >= clock_timestamp() - INTERVAL '24 hours'
              AND (
                jobs.status IN ('job_status_failed', 'job_status_timed_out')
                OR provider.provider_status IN ('bounced', 'complained', 'failed', 'suppressed')
              )
        )
    ) INTO snapshot;
    RETURN snapshot;
END;
$$;

CREATE OR REPLACE FUNCTION bepis_watchdog_record_event(p_event_key TEXT, p_category TEXT, p_stable_identity TEXT, p_transition TEXT, p_observed_at TIMESTAMP WITH TIME ZONE, p_severity TEXT, p_impact_key TEXT, p_impact_rank INT, p_symptom_codes JSONB, p_safe_metadata JSONB, p_notification_required BOOLEAN, p_eligible_recipient_count INT)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
    incident_id UUID;
    next_sequence INT;
    effective_transition TEXT := p_transition;
BEGIN
    IF session_user <> 'bepis_watchdog' THEN
        RAISE EXCEPTION 'watchdog database role required';
    END IF;
    IF p_event_key IS NULL OR char_length(p_event_key) NOT BETWEEN 1 AND 320
       OR p_category IS NULL OR char_length(p_category) NOT BETWEEN 1 AND 80
       OR p_stable_identity IS NULL OR char_length(p_stable_identity) NOT BETWEEN 1 AND 240
       OR p_transition NOT IN ('opened', 'impact_escalated', 'recovered', 'recurred')
       OR p_severity NOT IN ('info', 'warning', 'critical')
       OR p_impact_rank NOT BETWEEN 0 AND 100
       OR jsonb_typeof(p_symptom_codes) <> 'array' OR octet_length(p_symptom_codes::TEXT) > 2048
       OR jsonb_typeof(p_safe_metadata) <> 'object' OR octet_length(p_safe_metadata::TEXT) > 4096
       OR p_eligible_recipient_count < 0 THEN
        RAISE EXCEPTION 'invalid bounded watchdog event';
    END IF;

    IF EXISTS (SELECT 1 FROM public.operational_incident_events WHERE event_key = p_event_key) THEN
        RETURN;
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('host-watchdog:' || p_category || ':' || p_stable_identity, 0));
    SELECT id INTO incident_id
    FROM public.operational_incidents
    WHERE category = p_category AND scope_key = 'host:rozzy' AND stable_identity = p_stable_identity
    FOR UPDATE;

    IF incident_id IS NULL THEN
        IF p_transition = 'recovered' THEN
            RETURN;
        END IF;
        effective_transition := 'opened';
        INSERT INTO public.operational_incidents (
            category, scope_key, stable_identity, affected_source, first_observed_at,
            last_observed_at, opened_at, state, severity, impact_key, impact_rank,
            symptom_codes, safe_metadata
        ) VALUES (
            p_category, 'host:rozzy', p_stable_identity, 'host_watchdog', p_observed_at,
            p_observed_at, p_observed_at, 'open', p_severity, p_impact_key, p_impact_rank,
            p_symptom_codes, p_safe_metadata
        ) RETURNING id INTO incident_id;
    ELSIF p_transition = 'recovered' THEN
        UPDATE public.operational_incidents
        SET state = 'resolved', resolved_at = p_observed_at, last_observed_at = p_observed_at,
            symptom_codes = p_symptom_codes, safe_metadata = p_safe_metadata, updated_at = clock_timestamp()
        WHERE id = incident_id AND state = 'open';
    ELSIF p_transition = 'recurred' THEN
        UPDATE public.operational_incidents
        SET state = 'open', resolved_at = NULL, opened_at = p_observed_at,
            last_observed_at = p_observed_at, severity = p_severity, impact_key = p_impact_key,
            impact_rank = p_impact_rank, symptom_codes = p_symptom_codes,
            safe_metadata = p_safe_metadata, occurrence_count = occurrence_count + 1,
            updated_at = clock_timestamp()
        WHERE id = incident_id;
    ELSE
        UPDATE public.operational_incidents
        SET last_observed_at = p_observed_at, severity = p_severity, impact_key = p_impact_key,
            impact_rank = greatest(impact_rank, p_impact_rank), symptom_codes = p_symptom_codes,
            safe_metadata = p_safe_metadata, updated_at = clock_timestamp()
        WHERE id = incident_id;
    END IF;

    SELECT COALESCE(max(event_sequence), 0) + 1 INTO next_sequence
    FROM public.operational_incident_events WHERE operational_incident_id = incident_id;

    INSERT INTO public.operational_incident_events (
        operational_incident_id, event_sequence, transition, event_key, observed_at,
        severity, impact_key, symptom_codes, safe_metadata, notification_required,
        eligible_recipient_count, recipients_reconciled_at
    ) VALUES (
        incident_id, next_sequence, effective_transition, p_event_key, p_observed_at,
        p_severity, p_impact_key, p_symptom_codes, p_safe_metadata, p_notification_required,
        p_eligible_recipient_count, p_observed_at
    ) ON CONFLICT (event_key) DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION bepis_watchdog_record_dispatch(p_event_key TEXT, p_recipient_address_digest TEXT, p_dispatch_status TEXT, p_provider_email_id TEXT, p_attempted_at TIMESTAMP WITH TIME ZONE)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
BEGIN
    IF session_user <> 'bepis_watchdog' THEN
        RAISE EXCEPTION 'watchdog database role required';
    END IF;
    IF char_length(p_recipient_address_digest) <> 64
       OR p_dispatch_status NOT IN ('sent', 'failed')
       OR (p_provider_email_id IS NOT NULL AND char_length(p_provider_email_id) > 160) THEN
        RAISE EXCEPTION 'invalid bounded watchdog dispatch';
    END IF;
    INSERT INTO public.host_watchdog_dispatches (
        operational_incident_event_id, recipient_address_digest, dispatch_status,
        provider_email_id, attempted_at
    )
    SELECT id, p_recipient_address_digest, p_dispatch_status, p_provider_email_id, p_attempted_at
    FROM public.operational_incident_events WHERE event_key = p_event_key
    ON CONFLICT (operational_incident_event_id, recipient_address_digest) DO UPDATE
    SET dispatch_status = EXCLUDED.dispatch_status,
        provider_email_id = COALESCE(EXCLUDED.provider_email_id, host_watchdog_dispatches.provider_email_id),
        attempted_at = EXCLUDED.attempted_at,
        updated_at = clock_timestamp();
END;
$$;

-- schema-nav: host-backup-status
-- Bounded host backup/restore-verification status projected by the watchdog.
-- No backup contents, repository credentials, or snapshot identifiers are stored.
CREATE TABLE host_watchdog_statuses (
    host_name TEXT PRIMARY KEY NOT NULL,
    observed_at TIMESTAMP WITH TIME ZONE NOT NULL,
    last_backup_snapshot_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    last_restore_verified_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    backup_result TEXT NOT NULL,
    verification_result TEXT NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    CHECK (host_name = 'rozzy'),
    CHECK ((char_length(backup_result) >= 1) AND (char_length(backup_result) <= 80)),
    CHECK ((char_length(verification_result) >= 1) AND (char_length(verification_result) <= 80))
);

CREATE OR REPLACE FUNCTION bepis_watchdog_record_status(p_status JSONB)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
    observed TIMESTAMP WITH TIME ZONE;
    backup_snapshot TIMESTAMP WITH TIME ZONE;
    restore_verified TIMESTAMP WITH TIME ZONE;
    backup_state TEXT;
    verification_state TEXT;
BEGIN
    IF session_user <> 'bepis_watchdog' THEN
        RAISE EXCEPTION 'watchdog database role required';
    END IF;
    IF jsonb_typeof(p_status) <> 'object' OR octet_length(p_status::TEXT) > 2048 THEN
        RAISE EXCEPTION 'invalid bounded watchdog status';
    END IF;
    observed := (p_status ->> 'observedAt')::TIMESTAMP WITH TIME ZONE;
    backup_snapshot := NULLIF(p_status ->> 'lastBackupSnapshotAt', '')::TIMESTAMP WITH TIME ZONE;
    restore_verified := NULLIF(p_status ->> 'lastRestoreVerifiedAt', '')::TIMESTAMP WITH TIME ZONE;
    backup_state := p_status ->> 'backupResult';
    verification_state := p_status ->> 'verificationResult';
    IF observed IS NULL OR backup_state IS NULL OR char_length(backup_state) NOT BETWEEN 1 AND 80
       OR verification_state IS NULL OR char_length(verification_state) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'invalid bounded watchdog status';
    END IF;
    INSERT INTO public.host_watchdog_statuses (
        host_name, observed_at, last_backup_snapshot_at, last_restore_verified_at,
        backup_result, verification_result
    ) VALUES (
        'rozzy', observed, backup_snapshot, restore_verified, backup_state, verification_state
    )
    ON CONFLICT (host_name) DO UPDATE SET
        observed_at = EXCLUDED.observed_at,
        last_backup_snapshot_at = EXCLUDED.last_backup_snapshot_at,
        last_restore_verified_at = EXCLUDED.last_restore_verified_at,
        backup_result = EXCLUDED.backup_result,
        verification_result = EXCLUDED.verification_result,
        updated_at = clock_timestamp();
END;
$$;
CREATE TABLE daysheet_definition_versions (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    version_number INT NOT NULL,
    definition JSONB NOT NULL,
    reference_data JSONB NOT NULL,
    published_by UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (published_by) REFERENCES users (id) ON DELETE RESTRICT,
    UNIQUE (venue_id, version_number),
    CHECK (version_number > 0),
    CHECK (jsonb_typeof(definition) = 'object'),
    CHECK (jsonb_typeof(reference_data) = 'object'),
    CHECK (octet_length(definition::TEXT) <= 1048576),
    CHECK (octet_length(reference_data::TEXT) <= 1048576)
);
CREATE TABLE daysheet_configurations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL UNIQUE,
    published_version_id UUID,
    revision BIGINT DEFAULT 0 NOT NULL,
    reference_data JSONB DEFAULT '{}'::JSONB NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (published_version_id) REFERENCES daysheet_definition_versions (id) ON DELETE RESTRICT,
    CHECK (revision >= 0),
    CHECK (jsonb_typeof(reference_data) = 'object'),
    CHECK (octet_length(reference_data::TEXT) <= 1048576)
);
CREATE TABLE daysheet_definition_drafts (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL UNIQUE,
    base_revision BIGINT NOT NULL,
    revision BIGINT DEFAULT 0 NOT NULL,
    definition JSONB NOT NULL,
    reference_data JSONB NOT NULL,
    updated_by UUID NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (updated_by) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (base_revision >= 0),
    CHECK (revision >= 0),
    CHECK (jsonb_typeof(definition) = 'object'),
    CHECK (jsonb_typeof(reference_data) = 'object'),
    CHECK (octet_length(definition::TEXT) <= 1048576),
    CHECK (octet_length(reference_data::TEXT) <= 1048576)
);
CREATE TABLE daysheet_definition_captures (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    operational_date DATE NOT NULL,
    timezone TEXT NOT NULL,
    definition_version_id UUID NOT NULL,
    reference_data JSONB NOT NULL,
    captured_by UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (definition_version_id) REFERENCES daysheet_definition_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (captured_by) REFERENCES users (id) ON DELETE RESTRICT,
    UNIQUE (venue_id, operational_date),
    CHECK (char_length(btrim(timezone)) > 0),
    CHECK (jsonb_typeof(reference_data) = 'object'),
    CHECK (octet_length(reference_data::TEXT) <= 1048576)
);
CREATE OR REPLACE FUNCTION enforce_daysheet_definition_immutability()
RETURNS TRIGGER AS $$
BEGIN
    RAISE EXCEPTION 'published Daysheet definitions and captures are immutable';
END;
$$ LANGUAGE plpgsql;
CREATE OR REPLACE FUNCTION enforce_daysheet_version_venue()
RETURNS TRIGGER AS $$
DECLARE
    selected_version UUID;
BEGIN
    IF TG_TABLE_NAME = 'daysheet_configurations' THEN
        selected_version := NEW.published_version_id;
    ELSE
        selected_version := NEW.definition_version_id;
    END IF;
    IF selected_version IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM daysheet_definition_versions
        WHERE id = selected_version AND venue_id = NEW.venue_id
    ) THEN
        RAISE EXCEPTION 'Daysheet definition version belongs to another venue';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER daysheet_versions_immutable BEFORE UPDATE OR DELETE ON daysheet_definition_versions FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_definition_immutability();
CREATE TRIGGER daysheet_captures_immutable BEFORE UPDATE OR DELETE ON daysheet_definition_captures FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_definition_immutability();
CREATE TRIGGER daysheet_configurations_version_venue BEFORE INSERT OR UPDATE ON daysheet_configurations FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_version_venue();
CREATE TRIGGER daysheet_captures_version_venue BEFORE INSERT OR UPDATE ON daysheet_definition_captures FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_version_venue();
CREATE TABLE daysheet_report_recipients (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    report_id UUID NOT NULL,
    definition_version_id UUID NOT NULL,
    address TEXT NOT NULL,
    created_by UUID NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    removed_at TIMESTAMP WITH TIME ZONE,
    removed_by UUID,
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (definition_version_id) REFERENCES daysheet_definition_versions (id) ON DELETE RESTRICT,
    FOREIGN KEY (created_by) REFERENCES users (id) ON DELETE RESTRICT,
    FOREIGN KEY (removed_by) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK ((char_length(address) > 0) AND (char_length(address) <= 254)),
    CHECK (address = lower(btrim(address))),
    CHECK ((removed_at IS NULL) = (removed_by IS NULL))
);
CREATE UNIQUE INDEX daysheet_report_recipient_active_address ON daysheet_report_recipients (venue_id, report_id, address) WHERE removed_at IS NULL;
CREATE OR REPLACE FUNCTION enforce_daysheet_recipient_identity()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Daysheet recipient identities must be retained';
    END IF;
    IF (to_jsonb(OLD) - 'removed_at' - 'removed_by') IS DISTINCT FROM (to_jsonb(NEW) - 'removed_at' - 'removed_by')
       OR (OLD.removed_at IS NOT NULL AND (NEW.removed_at IS DISTINCT FROM OLD.removed_at OR NEW.removed_by IS DISTINCT FROM OLD.removed_by)) THEN
        RAISE EXCEPTION 'Daysheet recipient identity and cancellation are immutable';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER daysheet_recipient_identity BEFORE UPDATE OR DELETE ON daysheet_report_recipients FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_recipient_identity();
CREATE TRIGGER daysheet_recipient_version_venue BEFORE INSERT OR UPDATE ON daysheet_report_recipients FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_version_venue();

CREATE TABLE daysheets (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    operational_date DATE NOT NULL,
    definition_capture_id UUID NOT NULL,
    revision INT DEFAULT 0 NOT NULL,
    saved_data JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    created_by UUID NOT NULL,
    last_edited_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    last_edited_by UUID NOT NULL,
    submitted_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    submitted_by UUID DEFAULT NULL,
    CONSTRAINT daysheets_venue_day_unique UNIQUE (venue_id, operational_date),
    CONSTRAINT daysheets_capture_unique UNIQUE (definition_capture_id),
    CONSTRAINT daysheets_revision_nonnegative CHECK (revision >= 0),
    CONSTRAINT daysheets_submission_pair CHECK ((submitted_at IS NULL) = (submitted_by IS NULL)),
    CONSTRAINT daysheets_data_object CHECK (jsonb_typeof(saved_data) = 'object'),
    CONSTRAINT daysheets_data_bound CHECK (octet_length(saved_data::TEXT) <= 8388608)
);
ALTER TABLE daysheets ADD CONSTRAINT daysheets_ref_venue FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT;
ALTER TABLE daysheets ADD CONSTRAINT daysheets_ref_capture FOREIGN KEY (definition_capture_id) REFERENCES daysheet_definition_captures (id) ON DELETE RESTRICT;
ALTER TABLE daysheets ADD CONSTRAINT daysheets_ref_creator FOREIGN KEY (created_by) REFERENCES users (id) ON DELETE RESTRICT;
ALTER TABLE daysheets ADD CONSTRAINT daysheets_ref_editor FOREIGN KEY (last_edited_by) REFERENCES users (id) ON DELETE RESTRICT;
ALTER TABLE daysheets ADD CONSTRAINT daysheets_ref_submitter FOREIGN KEY (submitted_by) REFERENCES users (id) ON DELETE RESTRICT;
CREATE OR REPLACE FUNCTION enforce_daysheet_daily_identity()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        RAISE EXCEPTION 'Saved Daysheets require controlled retention handling';
    END IF;
    IF TG_OP = 'UPDATE' THEN
        IF NEW.id IS DISTINCT FROM OLD.id OR NEW.venue_id IS DISTINCT FROM OLD.venue_id
           OR NEW.operational_date IS DISTINCT FROM OLD.operational_date
           OR NEW.definition_capture_id IS DISTINCT FROM OLD.definition_capture_id
           OR NEW.created_at IS DISTINCT FROM OLD.created_at OR NEW.created_by IS DISTINCT FROM OLD.created_by
           OR NEW.revision <= OLD.revision THEN
            RAISE EXCEPTION 'Daysheet identity is immutable and revisions must advance';
        END IF;
        IF OLD.submitted_at IS NOT NULL AND (NEW.submitted_at IS DISTINCT FROM OLD.submitted_at OR NEW.submitted_by IS DISTINCT FROM OLD.submitted_by) THEN
            RAISE EXCEPTION 'Daysheet submission does not reopen';
        END IF;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM daysheet_definition_captures WHERE id = NEW.definition_capture_id AND venue_id = NEW.venue_id AND operational_date = NEW.operational_date) THEN
        RAISE EXCEPTION 'Daysheet capture must belong to its venue and Operational day';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER daysheet_daily_identity BEFORE INSERT OR UPDATE OR DELETE ON daysheets FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_daily_identity();
CREATE TYPE daysheet_report_origin AS ENUM ('daysheet_manual', 'daysheet_scheduled');
CREATE TABLE daysheet_report_snapshots (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    daysheet_id UUID NOT NULL,
    definition_capture_id UUID NOT NULL,
    report_id UUID NOT NULL,
    request_key UUID NOT NULL,
    origin daysheet_report_origin NOT NULL,
    sender_id UUID DEFAULT NULL,
    cutoff_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    captured_at TIMESTAMP WITH TIME ZONE NOT NULL,
    source_revision INT NOT NULL,
    content JSONB NOT NULL,
    recipient_ids JSONB NOT NULL,
    CONSTRAINT daysheet_report_request_unique UNIQUE (venue_id, request_key),
    CONSTRAINT daysheet_report_revision_nonnegative CHECK (source_revision >= 0),
    CONSTRAINT daysheet_report_origin_shape CHECK (
        (origin = 'daysheet_manual' AND sender_id IS NOT NULL AND cutoff_at IS NULL)
        OR (origin = 'daysheet_scheduled' AND sender_id IS NULL AND cutoff_at IS NOT NULL AND captured_at >= cutoff_at)),
    CONSTRAINT daysheet_report_content_object CHECK (jsonb_typeof(content) = 'object'),
    CONSTRAINT daysheet_report_content_bound CHECK (octet_length(content::TEXT) <= 33554432),
    CONSTRAINT daysheet_report_recipients_array CHECK (jsonb_typeof(recipient_ids) = 'array'),
    CONSTRAINT daysheet_report_recipients_bound CHECK (jsonb_array_length(recipient_ids) <= 10000)
);
ALTER TABLE daysheet_report_snapshots ADD CONSTRAINT daysheet_report_ref_venue FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT;
ALTER TABLE daysheet_report_snapshots ADD CONSTRAINT daysheet_report_ref_day FOREIGN KEY (daysheet_id) REFERENCES daysheets (id) ON DELETE RESTRICT;
ALTER TABLE daysheet_report_snapshots ADD CONSTRAINT daysheet_report_ref_capture FOREIGN KEY (definition_capture_id) REFERENCES daysheet_definition_captures (id) ON DELETE RESTRICT;
ALTER TABLE daysheet_report_snapshots ADD CONSTRAINT daysheet_report_ref_sender FOREIGN KEY (sender_id) REFERENCES users (id) ON DELETE RESTRICT;
CREATE UNIQUE INDEX daysheet_report_cutoff_unique ON daysheet_report_snapshots (daysheet_id, report_id, cutoff_at) WHERE origin = 'daysheet_scheduled';
CREATE INDEX daysheet_report_history ON daysheet_report_snapshots (venue_id, daysheet_id, captured_at DESC);
CREATE OR REPLACE FUNCTION enforce_daysheet_report_snapshot()
RETURNS TRIGGER AS $$
BEGIN
    IF TG_OP <> 'INSERT' THEN
        RAISE EXCEPTION 'Frozen Daysheet reports require controlled retention handling';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM daysheets
        WHERE id = NEW.daysheet_id AND venue_id = NEW.venue_id
          AND definition_capture_id = NEW.definition_capture_id
          AND revision = NEW.source_revision AND submitted_at IS NOT NULL
          AND last_edited_at <= NEW.captured_at AND submitted_at <= NEW.captured_at
          AND (NEW.cutoff_at IS NULL OR (last_edited_at <= NEW.cutoff_at AND submitted_at <= NEW.cutoff_at))) THEN
        RAISE EXCEPTION 'Frozen Daysheet report must match a submitted saved source';
    END IF;
    IF jsonb_typeof(NEW.recipient_ids) <> 'array' THEN
        RAISE EXCEPTION 'Frozen Daysheet recipients must be a captured set';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements_text(NEW.recipient_ids) AS intended(recipient_id)
        WHERE NOT EXISTS (SELECT 1 FROM daysheet_report_recipients
            WHERE id = intended.recipient_id::UUID AND venue_id = NEW.venue_id
              AND report_id = NEW.report_id AND removed_at IS NULL))
       OR (SELECT count(DISTINCT recipient_id) FROM jsonb_array_elements_text(NEW.recipient_ids) AS intended(recipient_id)) <> jsonb_array_length(NEW.recipient_ids) THEN
        RAISE EXCEPTION 'Frozen Daysheet recipients must be distinct active scoped identities';
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;
CREATE TRIGGER daysheet_report_snapshot_guard BEFORE INSERT OR UPDATE OR DELETE ON daysheet_report_snapshots FOR EACH ROW EXECUTE FUNCTION enforce_daysheet_report_snapshot();

CREATE TABLE daysheet_capture_jobs (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    status JOB_STATUS DEFAULT 'job_status_not_started' NOT NULL,
    last_error TEXT DEFAULT NULL,
    attempts_count INT DEFAULT 0 NOT NULL,
    locked_at TIMESTAMP WITH TIME ZONE DEFAULT NULL,
    locked_by UUID DEFAULT NULL,
    run_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    daysheet_id UUID NOT NULL,
    cutoff_at TIMESTAMP WITH TIME ZONE NOT NULL,
    result JSONB DEFAULT '{}'::JSONB NOT NULL,
    CONSTRAINT daysheet_capture_jobs_cutoff_unique UNIQUE (daysheet_id, cutoff_at),
    CONSTRAINT daysheet_capture_jobs_attempts_nonnegative CHECK (attempts_count >= 0)
);
ALTER TABLE daysheet_capture_jobs ADD CONSTRAINT daysheet_capture_jobs_ref_daysheet FOREIGN KEY (daysheet_id) REFERENCES daysheets (id) ON DELETE RESTRICT;
CREATE INDEX daysheet_capture_jobs_pending ON daysheet_capture_jobs (run_at) WHERE status IN ('job_status_not_started', 'job_status_retry');
