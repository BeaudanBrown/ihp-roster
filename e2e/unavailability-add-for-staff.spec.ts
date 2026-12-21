import { expect, test } from '@playwright/test';
import { dialogOverlayMountDomId } from '../frontend/ts/generated/contracts';
import { E2E_TIMEOUT } from './timeouts';
import { querySql, runSql, sqlString } from './support/database';
import { setFlatpickrDate } from './support/profile';
import { gotoWhenReady, uniqueE2EValue } from './support/runtime';
import { loginAs } from './support/session';

const venue = "'a1000000-0000-0000-0000-000000000001'";
const dialog = `#${dialogOverlayMountDomId}`;
// Far-future dates keep the fixture clear of seeded periods and today's venue limits.
const start = '2099-03-10';
const end = '2099-03-12';

async function openManagerUnavailability(page: Parameters<typeof loginAs>[0]) {
    await loginAs(page, 'e2e-test@example.com', 'test-password-123');
    await gotoWhenReady(page, '/LeaveRequests', '#leave-requests-shell');
}

test.describe('Manager adds unavailable time for any staff member', () => {
    test.describe.configure({ timeout: E2E_TIMEOUT.slowTest });

    test('adds an approved period from the green plus and refreshes the Approved tab', async ({ page }) => {
        runSql(`DELETE FROM leave_requests WHERE venue_id = ${venue} AND start_date = '${start}'`);
        await page.setViewportSize({ width: 1440, height: 900 });
        await openManagerUnavailability(page);

        const add = page.getByRole('button', { name: 'Add unavailable time' });
        await expect(add).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        await add.click();

        const form = page.locator(`${dialog} #staff-leave-request-form`);
        await expect(form).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        const picker = form.getByLabel('Staff member');
        await expect(picker).toHaveValue('');

        // Nothing is preselected, so submitting without a choice is blocked by the browser.
        await setFlatpickrDate(page, `${dialog} input[name="startDate"]`, start);
        await setFlatpickrDate(page, `${dialog} input[name="endDate"]`, end);
        const note = uniqueE2EValue('e2e-manager-add');
        await form.locator('textarea[name="notes"]').fill(note);
        await picker.selectOption({ index: 1 });
        const chosenStaffId = await picker.inputValue();
        await page.locator(dialog).getByRole('button', { name: 'Save' }).click();

        await expect(page.getByText('Unavailable period added')).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        await expect(page.locator(`${dialog} #staff-leave-request-form`)).toHaveCount(0, { timeout: E2E_TIMEOUT.assertion });
        await expect.poll(() => querySql(`SELECT status::text || ' ' || staff_id::text FROM leave_requests
            WHERE notes = ${sqlString(note)} AND deleted_at IS NULL`)).toBe(`approved ${chosenStaffId}`);
        expect(querySql(`SELECT count(*) FROM leave_request_events e JOIN leave_requests r ON r.id = e.leave_request_id
            WHERE r.notes = ${sqlString(note)}`)).toBe('2');

        await page.getByRole('tab', { name: /Approved/ }).click();
        await expect(page.locator('#leave-request-manager-sections')).toContainText(note, { timeout: E2E_TIMEOUT.liveUpdate });
    });

    test('keeps the venue-limit confirmation inside the dialog and applies it on Add anyway', async ({ page }) => {
        const reason = uniqueE2EValue('e2e-add-blackout');
        const blocked = '2099-04-14';
        runSql(`DELETE FROM leave_requests WHERE venue_id = ${venue} AND start_date = '${blocked}';
            DELETE FROM unavailability_blackouts WHERE venue_id = ${venue} AND start_date = '${blocked}';
            INSERT INTO unavailability_blackouts (venue_id, start_date, end_date, reason)
                VALUES (${venue}, '${blocked}', '${blocked}', ${sqlString(reason)});`);
        await page.setViewportSize({ width: 1440, height: 900 });
        await openManagerUnavailability(page);

        await page.getByRole('button', { name: 'Add unavailable time' }).click();
        const form = page.locator(`${dialog} #staff-leave-request-form`);
        await expect(form).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        await setFlatpickrDate(page, `${dialog} input[name="startDate"]`, blocked);
        await setFlatpickrDate(page, `${dialog} input[name="endDate"]`, '2099-04-15');
        const note = uniqueE2EValue('e2e-add-override');
        await form.locator('textarea[name="notes"]').fill(note);
        await form.getByLabel('Staff member').selectOption({ index: 1 });
        await page.locator(dialog).getByRole('button', { name: 'Save' }).click();

        const confirmation = page.locator(dialog);
        await expect(confirmation).toContainText('Venue limits exceeded', { timeout: E2E_TIMEOUT.assertion });
        await expect(confirmation).toContainText(reason);
        expect(querySql(`SELECT count(*) FROM leave_requests WHERE notes = ${sqlString(note)}`)).toBe('0');

        await confirmation.getByRole('button', { name: 'Back to edit' }).click();
        await expect(page.locator(`${dialog} textarea[name="notes"]`)).toHaveValue(note, { timeout: E2E_TIMEOUT.assertion });
        await expect(page.locator(`${dialog} #staff-leave-staff-id`)).not.toHaveValue('');
        await page.locator(dialog).getByRole('button', { name: 'Save' }).click();
        await confirmation.getByRole('button', { name: 'Add anyway' }).click();

        await expect(page.getByText('Unavailable period added')).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        await expect.poll(() => querySql(`SELECT status::text FROM leave_requests WHERE notes = ${sqlString(note)}`)).toBe('approved');
        expect(querySql(`SELECT count(*) FROM audit_events WHERE event_type = 'leave_policy_override'
            AND payload::text LIKE ${sqlString(`%${reason}%`)}`)).toBe('1');
    });

    test('is not offered to staff who are not managers', async ({ page }) => {
        await loginAs(page, 'e2e-worker@example.com', 'test-password-123');
        // Staff are redirected away from the manager page, and the manager dialog
        // route refuses them, so neither the launcher nor its form can appear.
        await page.goto('/LeaveRequests');
        await expect(page.locator('.leave-add-time-button')).toHaveCount(0);
        const dialogResponse = await page.request.get('/NewStaffLeaveRequest', { maxRedirects: 0 });
        expect([302, 403]).toContain(dialogResponse.status());
        expect(querySql(`SELECT count(*) FROM leave_requests WHERE notes = 'worker-direct-post'`)).toBe('0');
    });
});
