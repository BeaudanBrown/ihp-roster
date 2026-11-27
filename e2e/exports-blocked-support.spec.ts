import { test, expect, type Page } from '@playwright/test';
import { E2E_TIMEOUT } from './timeouts';
import { currentReportWeek, gotoExportsWeek, payrollReportCard } from './support/exports';
import { loginAsPrivilegedUserWithSeededPasskeySession, webauthnBaseURL } from './support/passkeys';
import { querySql, runSql } from './support/database';
import { capturePage } from './support/screenshots';
import { toastOverlayMountDomId } from '../frontend/ts/generated/contracts';

test.use({ baseURL: webauthnBaseURL });

const toastHost = (page: Page) => page.locator(`#${toastOverlayMountDomId}`);
const sentToastText = "Sent to Bepis support. We'll look into it.";

const venueId = 'a1000000-0000-0000-0000-000000000001';
const entryId = 'a1000000-0000-0000-0000-000000000991';
const calculationId = 'a2000000-0000-0000-0000-000000000991';
// Monday eight weeks back keeps this blocked entry away from current-week fixtures.
const weekStartSql = "((CURRENT_DATE - ((EXTRACT(ISODOW FROM CURRENT_DATE)::INT) - 1)) - 56)";
const workDaySql = `(${weekStartSql} + 1)`;

// Sealed payroll facts are immutable, so the fixture is insert-once: the sealed
// worked segment ends an hour after the entry, which payroll export rejects.
function seedBlockedApprovedEntry() {
    runSql(`
        INSERT INTO timesheet_entries (id, venue_id, staff_id, shift_type_id, starts_at, ends_at, timezone, operational_date, is_approved)
        VALUES ('${entryId}', '${venueId}', 'a1000000-0000-0000-0000-000000000031', 'a1000000-0000-0000-0000-000000000132',
            (${workDaySql} + TIME '10:00') AT TIME ZONE 'Australia/Melbourne',
            (${workDaySql} + TIME '14:00') AT TIME ZONE 'Australia/Melbourne',
            'Australia/Melbourne', ${workDaySql}::date, FALSE)
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO timesheet_pay_calculations (
            id, timesheet_entry_id, calculation_version, calculation_source, rate_book_version, operational_date,
            roster_window_start, roster_week_starts_on, venue_timezone, holiday_jurisdiction,
            staff_pay_version_id, shift_type_pay_version_id, approved_at, approved_by_user_id)
        VALUES ('${calculationId}', '${entryId}', 'hospitality-award-v1', 'hospitality_award', 'e2e-rate-book', ${workDaySql}::date,
            ${weekStartSql}::date, 1, 'Australia/Melbourne', 'VIC',
            'a1000000-0000-0000-0000-000000000302', 'a1000000-0000-0000-0000-000000000312', '2025-01-12 01:05:00+00', 'a0000000-0000-0000-0000-000000000001')
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO timesheet_pay_time_segments (id, timesheet_pay_calculation_id, ordinal, paid_time_kind, starts_at, ends_at, local_date, source_condition)
        SELECT 'a2100000-0000-0000-0000-000000000991', '${calculationId}', 0, 'worked',
            (${workDaySql} + TIME '10:00') AT TIME ZONE 'Australia/Melbourne',
            (${workDaySql} + TIME '15:00') AT TIME ZONE 'Australia/Melbourne',
            ${workDaySql}::date, 'ordinary'
        WHERE NOT EXISTS (SELECT 1 FROM timesheet_pay_calculations WHERE id = '${calculationId}' AND sealed_at IS NOT NULL)
        ON CONFLICT (id) DO NOTHING;
        INSERT INTO timesheet_pay_earnings_components (
            id, timesheet_pay_calculation_id, ordinal, quantity, unit_type, rate_per_unit, exact_amount, component_date,
            xero_mapping_legacy_fallback, source_condition, calculation_source, source_rate_identity)
        SELECT 'a2200000-0000-0000-0000-000000000991', '${calculationId}', 0, 4, 'hours', 30, 120, ${workDaySql}::date,
            TRUE, 'ordinary', 'hospitality_award', 'e2e:ordinary'
        WHERE NOT EXISTS (SELECT 1 FROM timesheet_pay_calculations WHERE id = '${calculationId}' AND sealed_at IS NOT NULL)
        ON CONFLICT (id) DO NOTHING;
        UPDATE timesheet_pay_calculations SET sealed_at = '2025-01-12 01:20:00+00'
        WHERE id = '${calculationId}' AND sealed_at IS NULL;
        UPDATE timesheet_entries
        SET staff_pay_version_id = 'a1000000-0000-0000-0000-000000000302',
            shift_type_pay_version_id = 'a1000000-0000-0000-0000-000000000312',
            active_pay_calculation_id = '${calculationId}',
            is_approved = TRUE,
            approved_at = '2025-01-12 01:05:00+00',
            approved_by_user_id = 'a0000000-0000-0000-0000-000000000001'
        WHERE id = '${entryId}' AND NOT is_approved;
        DELETE FROM user_feedback_items
        WHERE venue_id = '${venueId}' AND title = 'Payroll export blocked' AND lifecycle = 'private';
    `);
}

test.describe('Blocked payroll export support', () => {
    test.setTimeout(E2E_TIMEOUT.test);

    test.beforeEach(async ({ page }) => {
        seedBlockedApprovedEntry();
        await loginAsPrivilegedUserWithSeededPasskeySession(page);
    });

    test('hides blocked details from the manager and sends one private report to support', async ({ page }, testInfo) => {
        const weekStart = querySql(`SELECT ${weekStartSql}::date`);
        await gotoExportsWeek(page, weekStart);
        expect((await currentReportWeek(page)).weekStart).toBe(weekStart);
        const exportJobs = () => Number(querySql(`SELECT count(*) FROM export_jobs WHERE venue_id = '${venueId}'`));
        const jobsBefore = exportJobs();

        await payrollReportCard(page, 'Payroll Workbook').getByRole('button', { name: 'Download', exact: true }).click();
        const dialog = page.getByRole('dialog', { name: 'Payroll export blocked' });
        await expect(dialog).toBeVisible();
        await expect(dialog).toContainText("We couldn't create this payroll file. Something in the timesheet data needs our attention. Send the details to Bepis support and we'll look into it.");
        await expect(dialog.getByRole('link')).toHaveCount(0);
        await expect(dialog.getByRole('textbox')).toHaveCount(0);
        await expect(dialog).not.toContainText(entryId);
        await expect(dialog).not.toContainText('segment');
        await expect(dialog.getByRole('button', { name: 'Close', exact: true }).filter({ hasText: 'Close' })).toBeVisible();
        const send = dialog.getByRole('button', { name: 'Send to support', exact: true });
        await expect(send).toBeVisible();
        await capturePage(page, testInfo.outputPath('blocked-export-dialog.png'));
        expect(exportJobs()).toBe(jobsBefore);

        const sendRequests: string[] = [];
        page.on('request', (request) => {
            if (new URL(request.url()).pathname === '/SendBlockedExportToSupport') sendRequests.push(request.method());
        });
        const sent = page.waitForResponse((response) => new URL(response.url()).pathname === '/SendBlockedExportToSupport');
        await send.dblclick();
        expect((await sent).status()).toBe(200);
        // The dialog closes and the confirmation is a success toast, not dialog copy.
        await expect(dialog).toHaveCount(0);
        const toast = toastHost(page).locator('.app-toast-success').filter({ hasText: sentToastText });
        await expect(toast).toBeVisible();
        await expect(toast).not.toContainText(entryId);
        await capturePage(page, testInfo.outputPath('blocked-export-sent.png'));

        const reports = querySql(`SELECT feedback_type || '|' || (content LIKE '%Timesheet ${entryId}%')::text
            FROM user_feedback_items
            WHERE venue_id = '${venueId}' AND title = 'Payroll export blocked' AND lifecycle = 'private'
                AND submitted_by_user_id = (SELECT id FROM users WHERE email = 'e2e-admin@example.com')`);
        expect(reports).toBe('bug|true');
        expect(sendRequests.length).toBeGreaterThanOrEqual(1);
        expect(exportJobs()).toBe(jobsBefore);
    });

    test('a repeat send within the guard window closes the dialog with the same toast', async ({ page }) => {
        const weekStart = querySql(`SELECT ${weekStartSql}::date`);
        await gotoExportsWeek(page, weekStart);
        const sentToast = toastHost(page).locator('.app-toast-success').filter({ hasText: sentToastText });
        const reports = () => Number(querySql(`SELECT count(*) FROM user_feedback_items WHERE venue_id = '${venueId}' AND title = 'Payroll export blocked' AND lifecycle = 'private'`));

        for (const attempt of [1, 2]) {
            await payrollReportCard(page, 'Payroll Workbook').getByRole('button', { name: 'Download', exact: true }).click();
            const dialog = page.getByRole('dialog', { name: 'Payroll export blocked' });
            await expect(dialog).toBeVisible();
            await dialog.getByRole('button', { name: 'Send to support', exact: true }).click();
            await expect(dialog).toHaveCount(0);
            await expect(sentToast).toBeVisible();
            await expect(toastHost(page).locator('.app-toast-error')).toHaveCount(0);
            expect(reports(), `reports after attempt ${attempt}`).toBe(1);
            await sentToast.getByRole('button', { name: 'Dismiss' }).click();
            await expect(sentToast).toHaveCount(0);
        }
    });
});
