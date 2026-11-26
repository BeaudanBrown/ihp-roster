import { test, expect } from '@playwright/test';
import { E2E_TIMEOUT } from './timeouts';
import { checkboxListItemDomAttr, checkboxListGroupToggleDomAttr } from '../frontend/ts/generated/contracts';
import {
    currentReportWeek,
    generatePayrollReport,
    gotoExports,
    gotoExportsWeek,
    payrollReportCard,
    readZipEntryText,
    shiftExportWeek,
} from './support/exports';
import { loginAsPrivilegedUserWithSeededPasskeySession, webauthnBaseURL } from './support/passkeys';
import { querySql, runSql, sqlString } from './support/database';
import { gotoWhenReady } from './support/runtime';
import { resetTimesheetDisplayPreferences } from './support/timesheets';

test.use({ baseURL: webauthnBaseURL });

test.describe('Payroll export downloads', () => {
    test.setTimeout(E2E_TIMEOUT.test);

    test.beforeEach(async ({ page }) => {
        runSql(`
            DELETE FROM payroll_workbook_configurations
            WHERE name IN ('Wages then Summary', 'Hours then Wages');
            INSERT INTO payroll_workbook_configurations
                (id, venue_id, name, definition_version, revision, created_by_user_id, created_at, updated_at)
            VALUES
                ('a1000000-0000-0000-0000-000000000801', 'a1000000-0000-0000-0000-000000000001',
                 'Payroll Workbook', 1, 0, 'a0000000-0000-0000-0000-000000000003', NOW(), NOW())
            ON CONFLICT (id) DO UPDATE SET
                venue_id = EXCLUDED.venue_id,
                name = EXCLUDED.name,
                definition_version = EXCLUDED.definition_version,
                revision = EXCLUDED.revision,
                created_by_user_id = EXCLUDED.created_by_user_id,
                updated_at = NOW();
            DELETE FROM payroll_workbook_configuration_families
            WHERE configuration_id = 'a1000000-0000-0000-0000-000000000801';
            INSERT INTO payroll_workbook_configuration_families (id, configuration_id, family_key, position)
            VALUES
                ('a1000000-0000-0000-0000-000000000811', 'a1000000-0000-0000-0000-000000000801', 'summary', 0),
                ('a1000000-0000-0000-0000-000000000812', 'a1000000-0000-0000-0000-000000000801', 'employee-pay-bucket-hours', 1),
                ('a1000000-0000-0000-0000-000000000813', 'a1000000-0000-0000-0000-000000000801', 'shift-type-hours', 2),
                ('a1000000-0000-0000-0000-000000000814', 'a1000000-0000-0000-0000-000000000801', 'employee-pay-bucket-wages', 3),
                ('a1000000-0000-0000-0000-000000000815', 'a1000000-0000-0000-0000-000000000801', 'shift-type-wages', 4);
        `);
        await loginAsPrivilegedUserWithSeededPasskeySession(page);
        await gotoExports(page);
    });

    test('seeded workbook export warning rejects reads, cancels without effects, and continues once', async ({ page }, testInfo) => {
        test.setTimeout(E2E_TIMEOUT.payrollWorkflowTest);
        const standardCard = payrollReportCard(page, 'Payroll Workbook');
        await expect(standardCard).toHaveCount(1);
        await expect(standardCard).toContainText('Sheets: Summary → Hours by Staff → Hours by Shift Type → Wages by Staff → Wages by Shift Type');
        await expect(page.getByText('Each export uses its sheet families in the order shown.')).toHaveCount(0);
        await expect(page.getByText('Download a configured Payroll Workbook for the selected roster week.')).toHaveCount(0);
        await expect(standardCard.getByRole('button', { name: 'Download', exact: true })).toHaveCount(1);
        await expect(standardCard.getByRole('button', { name: 'Edit' })).toHaveCount(1);
        await expect(standardCard.getByRole('button', { name: 'Delete' })).toHaveCount(1);
        await expect(payrollReportCard(page, 'Payroll Earnings CSV')).toHaveCount(0);
        await expect(payrollReportCard(page, 'Approved Timesheets CSV')).toHaveCount(0);
        await expect(page.locator('[data-export-history="true"]')).toHaveCount(0);

        const currentWeek = await currentReportWeek(page);
        await shiftExportWeek(page, 'Previous');
        const resetWeek = await shiftExportWeek(page, 'Current');
        expect(resetWeek).toEqual(currentWeek);
        const fileName = `payroll-workbook-${currentWeek.weekStart}-to-${currentWeek.weekEnd}.xlsx`;

        const exportJobs = () => Number(querySql("SELECT count(*) FROM export_jobs WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'"));
        const reviewEffects = () => querySql(`SELECT
            (SELECT count(*) FROM export_jobs WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'),
            (SELECT count(*) FROM audit_events WHERE venue_id = 'a1000000-0000-0000-0000-000000000001' AND target_table = 'export_jobs'),
            (SELECT count(*) FROM live_invalidation_events WHERE source = 'export.create')`);
        const beforeReview = reviewEffects();
        const jobsBeforeReview = exportJobs();
        const params = {
            selectionExportType: 'payroll_workbook_xlsx',
            selectionRangeStart: currentWeek.weekStart,
            selectionRangeEnd: currentWeek.weekEnd,
            payrollWorkbookConfigurationId: 'a1000000-0000-0000-0000-000000000801',
            selectedTimesheetEntries: '[]',
        };
        // Exercise the router with the authenticated session, not a mocked POST action.
        for (const action of ['ConfirmTimesheetExportDownload', 'ConfirmTimesheetExportSelection', 'GenerateSelectedTimesheetExport', 'SendBlockedExportToSupport']) {
            for (const method of ['GET', 'HEAD']) {
                const rejected = await page.request.fetch('/' + action, { method, params, maxRedirects: 0 });
                expect(rejected.status()).toBe(405);
                expect(rejected.headers().allow).toBe('POST');
            }
        }
        expect(reviewEffects()).toBe(beforeReview);

        const exportsUrl = page.url();
        const generationRequests: string[] = [];
        const recordExportRequest = (request: import('@playwright/test').Request) => {
            if (request.url().includes('/ConfirmTimesheetExportDownload')) generationRequests.push(request.method());
        };
        page.on('request', recordExportRequest);
        const reviewRequest = page.waitForRequest(request => new URL(request.url()).pathname === '/CreateExportJob');
        await standardCard.getByRole('button', { name: 'Download', exact: true }).click();
        const review = await reviewRequest;
        expect(review.method()).toBe('POST');
        expect(await review.headerValue('hx-request')).toBe('true');
        const warningDialog = page.getByRole('dialog', { name: 'Unapproved timesheets in this export period' });
        await expect(warningDialog).toBeVisible();
        await expect(warningDialog).toContainText('These timesheets are unapproved and will not be included in the export.');
        await expect(warningDialog).not.toContainText('Continue with the approved timesheets only?');
        await expect(warningDialog.locator('li')).toHaveCount(1);
        await expect(warningDialog.locator('li').getByRole('button', { name: 'Approve', exact: true })).toHaveCount(1);
        await expect(warningDialog.getByRole('button', { name: 'Approve all', exact: true })).toHaveCount(1);
        await page.screenshot({ path: testInfo.outputPath('unapproved-export-warning.png') });
        await warningDialog.getByRole('button', { name: 'Cancel', exact: true }).click();
        await expect(warningDialog).toHaveCount(0);
        expect(generationRequests).toEqual([]);
        expect(reviewEffects()).toBe(beforeReview);
        await expect(page).toHaveURL(exportsUrl);
        expect(await currentReportWeek(page)).toEqual(currentWeek);

        const standardDownload = await generatePayrollReport(page, 'Payroll Workbook', 'Download', true);
        expect(standardDownload.suggestedFilename()).toBe(fileName);
        expect(generationRequests).toEqual(['POST']);
        page.off('request', recordExportRequest);
        expect(exportJobs()).toBe(jobsBeforeReview + 1);

        await gotoExports(page);
        await standardCard.getByRole('button', { name: 'Filtered…' }).click();
        await expect(warningDialog).toBeVisible();
        await warningDialog.getByRole('button', { name: 'Continue anyway' }).click();
        const selectionDialog = page.getByRole('dialog', { name: 'Choose shifts for export' });
        await expect(selectionDialog).toBeVisible();
        await expect(selectionDialog).not.toContainText('Review this selection');
        await expect(selectionDialog.locator('legend').first()).toHaveText(/^[A-Za-z]+ \d{2}\/\d{2}$/);
        const selectedDownload = selectionDialog.getByRole('button', { name: 'Download', exact: true });
        await expect(selectedDownload).toHaveAttribute('form', 'timesheet-selection-form');
        await expect(selectedDownload).toHaveAttribute('type', 'submit');
        await expect(selectedDownload).not.toHaveAttribute('hx-post');
        await expect(selectionDialog.locator('form').getByRole('button', { name: 'Download', exact: true })).toHaveCount(0);
        const shifts = selectionDialog.locator(`[${checkboxListItemDomAttr}]`);
        const firstDay = selectionDialog.locator('fieldset').first();
        const dayCheckbox = firstDay.locator(`[${checkboxListGroupToggleDomAttr}]`);
        const firstDayShifts = firstDay.locator(`[${checkboxListItemDomAttr}]`);
        const selectionRequests: string[] = [];
        const recordSelectionRequest = (request: import('@playwright/test').Request) => {
            if (request.method() === 'POST') selectionRequests.push(request.url());
        };
        page.on('request', recordSelectionRequest);
        expect(await shifts.count()).toBeGreaterThan(0);
        await selectionDialog.getByRole('button', { name: 'Clear all', exact: true }).click();
        await expect(selectionDialog.getByRole('status')).toContainText('0 shifts selected');
        await expect(selectedDownload).toBeDisabled();
        await shifts.first().locator('..').click();
        await expect(selectionDialog.getByRole('status')).toContainText('1 shifts selected');
        await expect(selectedDownload).toBeEnabled();
        expect(await firstDayShifts.count()).toBeGreaterThan(1);
        await expect(dayCheckbox).not.toBeChecked();
        for (const shift of await firstDayShifts.all()) await shift.check();
        await expect(dayCheckbox).toBeChecked();
        await firstDay.locator('legend label').click();
        await expect(firstDay.locator(`[${checkboxListItemDomAttr}]:checked`)).toHaveCount(0);
        await expect(dayCheckbox).not.toBeChecked();
        await firstDay.locator('legend label').click();
        await expect(dayCheckbox).toBeChecked();
        await expect(firstDay.locator('input:not(:checked)')).toHaveCount(0);
        await selectionDialog.getByRole('button', { name: 'Select all', exact: true }).click();
        expect(selectionRequests).toEqual([]);
        page.off('request', recordSelectionRequest);
        await page.screenshot({ path: testInfo.outputPath('selection-checklist.png') });
        await expect(selectionDialog.locator('input[type="checkbox"]:not(:checked)')).toHaveCount(0);
        const filteredDownloadEvent = page.waitForEvent('download');
        await selectedDownload.click();
        const filteredDownload = await filteredDownloadEvent;
        expect(filteredDownload.suggestedFilename()).toBe(fileName);
        await expect(selectionDialog).toHaveCount(0);
        expect(await readZipEntryText(filteredDownload, 'xl/worksheets/sheet1.xml'))
            .toEqual(await readZipEntryText(standardDownload, 'xl/worksheets/sheet1.xml'));

    });

    test('review approves rows in place, keeps refused rows, refreshes live views, and continues', async ({ page, context }, testInfo) => {
        test.setTimeout(E2E_TIMEOUT.payrollWorkflowTest);
        const venueId = 'a1000000-0000-0000-0000-000000000001';
        // A dedicated future week keeps the seeded current-week review intact.
        const anchor = querySql(`SELECT (date_trunc('week', CURRENT_DATE)::date + 21)::text`);
        await gotoExportsWeek(page, anchor);
        const week = await currentReportWeek(page);
        const day = (offset: number) => querySql(`SELECT (${sqlString(week.weekStart)}::date + ${offset})::text`);
        // psql prints the command tag after RETURNING output.
        const insertReturningId = (sql: string) => querySql(sql).split('\n')[0];
        const shiftTypeId = insertReturningId(`
            INSERT INTO shift_types (venue_id, name, sort_order, pay_assignment_mode, is_active)
            VALUES ('${venueId}', 'E2E review unpaid', 99, 'staff_default', TRUE)
            RETURNING id`);
        const insertEntry = (staffId: string, entryShiftTypeId: string, offset: number, start: string, end: string) => insertReturningId(`
            INSERT INTO timesheet_entries (venue_id, staff_id, shift_type_id, starts_at, ends_at, timezone, operational_date, is_approved)
            VALUES ('${venueId}', '${staffId}', '${entryShiftTypeId}',
                (${sqlString(day(offset))}::date + TIME '${start}') AT TIME ZONE 'Australia/Melbourne',
                (${sqlString(day(offset))}::date + TIME '${end}') AT TIME ZONE 'Australia/Melbourne',
                'Australia/Melbourne', ${sqlString(day(offset))}::date, FALSE)
            RETURNING id`);
        const first = insertEntry('a1000000-0000-0000-0000-000000000031', 'a1000000-0000-0000-0000-000000000131', 0, '08:00', '12:00');
        const second = insertEntry('a1000000-0000-0000-0000-000000000031', 'a1000000-0000-0000-0000-000000000131', 1, '13:00', '17:00');
        // A roster-only Trial on a staff-default shift type has no pay facts.
        const refused = insertEntry('a1000000-0000-0000-0000-000000000035', shiftTypeId, 2, '09:00', '11:00');
        const isApproved = (id: string) => querySql(`SELECT is_approved FROM timesheet_entries WHERE id = '${id}'`) === 't';
        resetTimesheetDisplayPreferences('e2e-admin@example.com');
        const timesheetPage = await context.newPage();
        try {
            await gotoWhenReady(timesheetPage, `/ShowTimesheetWindow?anchorDate=${week.weekStart}`, '#timesheet-week-shell');
            const firstCard = timesheetPage.locator(`[data-timesheet-operational-date="${day(0)}"] .timesheet-entry-card`).filter({ hasText: 'Alpha Crew' });
            await expect(firstCard).toHaveAttribute('data-timesheet-entry-approved', 'false');

            await gotoExportsWeek(page, anchor);
            await payrollReportCard(page, 'Payroll Workbook').getByRole('button', { name: 'Download', exact: true }).click();
            const dialog = page.getByRole('dialog', { name: 'Unapproved timesheets in this export period' });
            await expect(dialog).toBeVisible();
            const row = (id: string) => dialog.locator(`li[data-unapproved-timesheet-id="${id}"]`);
            await expect(dialog.locator('li')).toHaveCount(3);
            const continueButton = dialog.getByRole('button', { name: 'Continue anyway', exact: true });
            await expect(continueButton).toBeVisible();

            const exportsUrl = page.url();
            await row(first).getByRole('button', { name: 'Approve', exact: true }).click();
            await expect(row(first)).toHaveCount(0);
            await expect(dialog.locator('li')).toHaveCount(2);
            await expect(page).toHaveURL(exportsUrl);
            await expect(continueButton).toBeVisible();
            expect(isApproved(first)).toBe(true);
            await expect(firstCard).toHaveAttribute('data-timesheet-entry-approved', 'true', { timeout: E2E_TIMEOUT.liveUpdate });

            await row(refused).getByRole('button', { name: 'Approve', exact: true }).click();
            await expect(row(refused).getByRole('alert')).toContainText('This Timesheet approval is still blocked by current pay facts or Xero mappings.');
            await expect(dialog.locator('li')).toHaveCount(2);
            expect(isApproved(refused)).toBe(false);

            await dialog.getByRole('button', { name: 'Approve all', exact: true }).click();
            await expect(row(second)).toHaveCount(0);
            await expect(row(refused).getByRole('alert')).toContainText('still blocked');
            expect(isApproved(second)).toBe(true);
            await page.screenshot({ path: testInfo.outputPath('unapproved-export-review-refusal.png') });

            // Repair the refused entry's pay facts, then clear the review.
            runSql(`UPDATE timesheet_entries SET shift_type_id = 'a1000000-0000-0000-0000-000000000131' WHERE id = '${refused}'`);
            await row(refused).getByRole('button', { name: 'Approve', exact: true }).click();
            await expect(dialog.locator('li')).toHaveCount(0);
            await expect(dialog).toContainText('No unapproved timesheets remain.');
            await expect(dialog.getByRole('button', { name: 'Approve all', exact: true })).toHaveCount(0);
            await expect(dialog.getByRole('button', { name: 'Continue anyway', exact: true })).toHaveCount(0);
            const finalContinue = dialog.getByRole('button', { name: 'Continue', exact: true });
            await expect(finalContinue).toBeVisible();
            await page.screenshot({ path: testInfo.outputPath('unapproved-export-review-cleared.png') });
            const download = page.waitForEvent('download', { timeout: E2E_TIMEOUT.assertion });
            await finalContinue.click();
            expect((await download).suggestedFilename()).toBe(`payroll-workbook-${week.weekStart}-to-${week.weekEnd}.xlsx`);
        } finally {
            await timesheetPage.close();
            runSql(`
                UPDATE timesheet_entries SET deleted_at = NOW(), delete_reason = 'e2e_cleanup', updated_at = NOW()
                WHERE id IN ('${first}', '${second}', '${refused}') AND deleted_at IS NULL;
                UPDATE shift_types SET is_active = FALSE WHERE id = '${shiftTypeId}';
            `);
        }
    });

    test('venue admin creates, edits, generates, and deletes ordered Payroll Workbook exports', async ({ page }) => {
        test.setTimeout(E2E_TIMEOUT.payrollWorkflowTest);
        const currentWeek = await currentReportWeek(page);
        await page.getByRole('button', { name: 'Create new export' }).click();
        const addDialog = page.getByRole('dialog', { name: 'Add export' });
        await expect(addDialog).toBeVisible();
        await expect(addDialog.getByText('No sheets included.')).toBeVisible();
        await expect(addDialog.getByRole('heading', { name: 'Excluded sheets' })).toBeVisible();
        await expect(addDialog.locator('#payroll-workbook-configuration-name')).toHaveValue('');
        await addDialog.locator('#payroll-workbook-configuration-name').fill('Empty export');
        await addDialog.getByRole('button', { name: 'Save' }).click();
        await expect(addDialog.getByRole('alert')).toContainText('at least one presentation sheet family');

        await addDialog.locator('#payroll-workbook-configuration-name').fill('Wages then Summary');
        await addDialog.getByRole('button', { name: 'Add Summary' }).click();
        await addDialog.getByRole('button', { name: 'Add Wages by Shift Type' }).click();
        await addDialog.getByRole('button', { name: 'Move Wages by Shift Type up' }).click();
        const createSaveResponse = page.waitForResponse((response) =>
            response.request().method() === 'POST' && response.url().includes('/CreatePayrollWorkbookConfiguration')
        );
        await addDialog.getByRole('button', { name: 'Save' }).click();
        expect((await createSaveResponse).ok()).toBe(true);
        await page.reload();
        await gotoExports(page);

        const configurationRow = page.locator('[data-payroll-workbook-configuration]').filter({ hasText: 'Wages then Summary' });
        await expect(configurationRow).toHaveCount(1, { timeout: E2E_TIMEOUT.assertion });
        await expect(configurationRow).toContainText('Sheets: Wages by Shift Type → Summary');

        const configuredRefresh = page.waitForResponse((response) => response.url().includes('/ShowadminExportsLiveFragment'), { timeout: E2E_TIMEOUT.assertion });
        const configuredDownload = await generatePayrollReport(page, 'Wages then Summary', 'Download', true);
        expect(configuredDownload.suggestedFilename()).toBe(`wages-then-summary-${currentWeek.weekStart}-to-${currentWeek.weekEnd}.xlsx`);
        await configuredRefresh;
        const workbookXml = await readZipEntryText(configuredDownload, 'xl/workbook.xml');
        expect(workbookXml).toContain('Shift Type Wages Mon');
        expect(workbookXml).toContain('Summary ');
        expect(workbookXml).not.toContain('Hours Mon');
        expect(workbookXml).toContain('name="Data"');

        await gotoExports(page);
        await configurationRow.getByRole('button', { name: 'Edit' }).click();
        const editDialog = page.getByRole('dialog', { name: 'Edit export' });
        await expect(editDialog).toBeVisible();
        await editDialog.locator('#payroll-workbook-configuration-name').fill('Hours then Wages');
        await editDialog.getByRole('button', { name: 'Remove Summary' }).click();
        await editDialog.getByRole('button', { name: 'Add Hours by Staff' }).click();
        await editDialog.getByRole('button', { name: 'Move Hours by Staff up' }).click();
        const editSaveResponse = page.waitForResponse((response) =>
            response.request().method() === 'POST' && response.url().includes('/UpdatePayrollWorkbookConfiguration')
        );
        await editDialog.getByRole('button', { name: 'Save' }).click();
        expect((await editSaveResponse).ok()).toBe(true);
        await page.reload();
        await gotoExports(page);

        const editedRow = page.locator('[data-payroll-workbook-configuration]').filter({ hasText: 'Hours then Wages' });
        await expect(editedRow).toHaveCount(1, { timeout: E2E_TIMEOUT.assertion });
        await expect(editedRow).toContainText('Sheets: Hours by Staff → Wages by Shift Type');
        await expect(configurationRow).toHaveCount(0);

        await editedRow.getByRole('button', { name: 'Delete' }).click();
        const deleteEditedDialog = page.getByRole('dialog', { name: 'Delete export' });
        await expect(deleteEditedDialog).toContainText('Hours then Wages');
        const deleteEditedForm = deleteEditedDialog.locator('form');
        await expect(deleteEditedForm).toHaveCount(1);
        await expect(deleteEditedForm).toHaveAttribute('action', /DeletePayrollWorkbookConfiguration/);
        const editedDeleteResponse = page.waitForResponse((response) =>
            response.request().method() === 'DELETE' && response.url().includes('/DeletePayrollWorkbookConfiguration')
        );
        await deleteEditedDialog.getByRole('button', { name: 'Delete' }).click();
        expect((await editedDeleteResponse).ok()).toBe(true);
        await expect(deleteEditedDialog).toHaveCount(0);
        await expect(editedRow).toHaveCount(0, { timeout: E2E_TIMEOUT.assertion });

        const refreshedStandardCard = payrollReportCard(page, 'Payroll Workbook');
        await refreshedStandardCard.getByRole('button', { name: 'Delete' }).click();
        const deleteStandardDialog = page.getByRole('dialog', { name: 'Delete export' });
        await expect(deleteStandardDialog).toContainText('Payroll Workbook');
        const standardDeleteResponse = page.waitForResponse((response) =>
            response.request().method() === 'DELETE' && response.url().includes('/DeletePayrollWorkbookConfiguration')
        );
        await deleteStandardDialog.getByRole('button', { name: 'Delete' }).click();
        expect((await standardDeleteResponse).ok()).toBe(true);
        await expect(deleteStandardDialog).toHaveCount(0);
        await expect(page.locator('#exports-collapse')).toBeVisible({ timeout: E2E_TIMEOUT.action });
        await expect(page.locator('[data-payroll-workbook-configuration]')).toHaveCount(0, { timeout: E2E_TIMEOUT.assertion });
        await expect(page.getByText('No Payroll Workbook exports configured.')).toBeVisible();
        await expect(page.getByRole('button', { name: 'Create new export' })).toBeVisible();
    });
});
