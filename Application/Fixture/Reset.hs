module Application.Fixture.Reset
    ( applicationTableNames
    , resetDatabase
    , resetPopulatedTables
    ) where

import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Database.PostgreSQL.Simple.Types as PGTypes
import IHP.ModelSupport (unsafeSqlExecDiscardResult)
import IHP.Prelude

-- | Closed manifest of application-owned tables from Application/Schema.sql.
-- Keep this explicit: reset code must never discover framework or migration
-- bookkeeping tables from a live database.
applicationTableNames :: [Text]
applicationTableNames =
    [ "venues"
    , "users"
    , "email_verification_tokens"
    , "passkeys"
    , "passkey_recovery_codes"
    , "passkey_setup_tokens"
    , "password_reset_tokens"
    , "user_preferences"
    , "venue_memberships"
    , "venue_invitations"
    , "venue_onboarding_invitations"
    , "staff"
    , "staff_documents"
    , "shift_types"
    , "roster_groups"
    , "staff_roster_groups"
    , "slot_names"
    , "day_names"
    , "venue_config"
    , "staff_pay_versions"
    , "staff_salary_xero_updates"
    , "staff_salaries"
    , "shift_type_pay_versions"
    , "fwc_mapd_sync_runs"
    , "fwc_mapd_awards"
    , "fwc_mapd_classifications"
    , "fwc_mapd_pay_rates"
    , "fwc_mapd_penalty_rates"
    , "fwc_mapd_wage_allowances"
    , "award_levels"
    , "award_level_base_rates"
    , "award_level_penalty_rates"
    , "award_time_penalty_allowances"
    , "public_holiday_import_batches"
    , "public_holidays"
    , "public_holiday_overrides"
    , "live_invalidation_event_resources"
    , "live_resource_versions"
    , "live_invalidation_events"
    , "app_jobs"
    , "operational_incidents"
    , "operational_incident_events"
    , "operational_incident_event_recipients"
    , "host_watchdog_dispatches"
    , "host_watchdog_statuses"
    , "email_delivery_provider_states"
    , "email_delivery_webhook_events"
    , "email_delivery_resend_requests"
    , "roster_templates"
    , "roster_template_completions"
    , "roster_template_days"
    , "roster_template_columns"
    , "roster_template_shifts"
    , "roster_days"
    , "roster_day_notes"
    , "roster_lanes"
    , "roster_slots"
    , "roster_notification_runs"
    , "calendar_connections"
    , "calendar_oauth_states"
    , "calendar_event_links"
    , "staff_shift_preferences"
    , "leave_requests"
    , "leave_policy_confirmations"
    , "leave_request_events"
    , "unavailability_blackouts"
    , "audit_events"
    , "feedback_votes"
    , "user_feedback_items"
    , "payroll_report_runs"
    , "payroll_report_settings"
    , "recipient_groups"
    , "payroll_workbook_configurations"
    , "payroll_workbook_configuration_families"
    , "export_jobs"
    , "venue_billing_customers"
    , "billing_checkout_attempts"
    , "venue_subscriptions"
    , "billing_events"
    , "venue_billing_controls"
    , "xero_connections"
    , "xero_oauth_states"
    , "xero_sync_runs"
    , "xero_reference_sync_leases"
    , "xero_reference_sync_category_states"
    , "xero_employees"
    , "xero_earnings_rates"
    , "xero_imported_pay_items"
    , "xero_accounts"
    , "xero_payroll_calendars"
    , "xero_pay_runs"
    , "xero_staff_mappings"
    , "xero_earnings_rate_mappings"
    , "xero_pay_item_account_code_selections"
    , "xero_leave_accrual_activations"
    , "xero_pay_item_requirement_records"
    , "timesheet_entries"
    , "timesheet_pay_calculations"
    , "timesheet_pay_time_segments"
    , "timesheet_pay_earnings_components"
    , "timesheet_pay_component_xero_bindings"
    , "timesheet_entry_versions"
    , "export_job_entries"
    , "xero_submission_runs"
    , "xero_timesheet_preparation_runs"
    , "xero_timesheet_preparation_decisions"
    , "xero_timesheet_submissions"
    , "xero_timesheet_submission_entries"
    , "venue_membership_role_events"
    ]

resetDatabase :: (?modelContext :: ModelContext) => IO ()
resetDatabase =
    unsafeSqlExecDiscardResult
        (PGTypes.Query (TextEncoding.encodeUtf8 resetStatement))
        ()
  where
    resetStatement =
        "TRUNCATE TABLE "
            <> Text.intercalate ", " applicationTableNames
            <> " RESTART IDENTITY CASCADE"

-- | Per-example reset for disposable Hspec databases. It leaves the same empty
-- manifest as 'resetDatabase', but most examples touch few tables and TRUNCATE
-- pays for all of them.
--
-- The up-front lock matches TRUNCATE: a transaction leaked by an earlier example
-- must finish before rows are inspected, or its later commit would survive.
-- Replica mode is transaction-local. It skips delete guards and foreign keys,
-- which is only sound because every populated manifest table is emptied; it also
-- requires a superuser, so it must never become a development or deployed path.
resetPopulatedTables :: (?modelContext :: ModelContext) => IO ()
resetPopulatedTables =
    unsafeSqlExecDiscardResult
        (PGTypes.Query (TextEncoding.encodeUtf8 resetStatement))
        ()
  where
    resetStatement =
        "DO $$ DECLARE table_name text; populated boolean; BEGIN LOCK TABLE "
            <> Text.intercalate ", " applicationTableNames
            <> " IN ACCESS EXCLUSIVE MODE; "
            <> "PERFORM set_config('session_replication_role', 'replica', true); "
            <> "FOREACH table_name IN ARRAY ARRAY['"
            <> Text.intercalate "', '" applicationTableNames
            <> "'] LOOP "
            <> "EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I)', table_name) INTO populated; "
            <> "IF populated THEN EXECUTE format('DELETE FROM %I', table_name); END IF; "
            <> "END LOOP; END $$"
