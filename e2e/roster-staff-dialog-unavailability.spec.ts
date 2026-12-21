import { expect, test } from '@playwright/test';
import { rosterStaffPanelSortRowDomAttr } from '../frontend/ts/generated/contracts';
import { E2E_TIMEOUT } from './timeouts';
import { openRoster } from './support/roster';
import { uniqueE2EValue } from './support/runtime';
import { querySql, sqlString } from './support/database';

test.describe('Roster staff dialog unavailability', () => {
    test.describe.configure({ timeout: E2E_TIMEOUT.slowTest });

    test('manager picks dates with the calendar and adds unavailability from the staff dialog', async ({ page }) => {
        await page.setViewportSize({ width: 1440, height: 900 });
        await openRoster(page, { email: 'e2e-test@example.com' });

        await page
            .locator(`#roster-staff-panel-fragment [${rosterStaffPanelSortRowDomAttr}]`)
            .filter({ hasText: 'Manager' })
            .first()
            .click();

        const leaveToggle = page.getByRole('button', { name: 'Unavailability', exact: true });
        await expect(leaveToggle).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        if ((await leaveToggle.getAttribute('aria-expanded')) !== 'true') await leaveToggle.click();

        const form = page.locator('#staff-leave-request-form');
        await expect(form).toBeVisible({ timeout: E2E_TIMEOUT.assertion });

        // Real pointer interaction: the visible flatpickr alt inputs must be clickable.
        const pickDay = async (name: 'startDate' | 'endDate', dayIndex: number) => {
            const hidden = form.locator(`input[name="${name}"]`);
            const visible = form.getByRole('textbox').nth(name === 'startDate' ? 0 : 1);
            await visible.click({ timeout: E2E_TIMEOUT.action });
            const calendar = page.locator('.flatpickr-calendar.open');
            await expect(calendar).toBeVisible({ timeout: E2E_TIMEOUT.action });
            await calendar
                .locator('.flatpickr-day:not(.prevMonthDay):not(.nextMonthDay):not(.flatpickr-disabled)')
                .nth(dayIndex)
                .click({ timeout: E2E_TIMEOUT.action });
            await expect(calendar).toHaveCount(0, { timeout: E2E_TIMEOUT.action });
            return hidden;
        };

        const startHidden = await pickDay('startDate', 20);
        const startValue = await startHidden.inputValue();
        const endHidden = await pickDay('endDate', 21);
        const endValue = await endHidden.inputValue();
        expect(startValue).toMatch(/^\d{4}-\d{2}-\d{2}$/);
        expect(endValue).toMatch(/^\d{4}-\d{2}-\d{2}$/);
        expect(endValue >= startValue).toBe(true);

        const note = uniqueE2EValue('e2e-staff-dialog-leave');
        await form.locator('textarea[name="notes"]').fill(note);
        await form.getByRole('button', { name: 'Add unavailable time' }).click();

        // From the roster, a successful submit closes the dialog with a toast.
        await expect(page.getByText('Unavailable period added')).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        await expect.poll(() => querySql(`SELECT start_date::text || ' ' || end_date::text FROM leave_requests
            WHERE notes = ${sqlString(note)} AND deleted_at IS NULL`)).toBe(`${startValue} ${endValue}`);
        // Manager-created periods are approved at creation.
        expect(querySql(`SELECT status::text FROM leave_requests WHERE notes = ${sqlString(note)} AND deleted_at IS NULL`)).toBe('approved');
    });
});
