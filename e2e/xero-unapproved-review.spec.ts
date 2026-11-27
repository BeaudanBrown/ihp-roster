import { expect, type Page } from '@playwright/test';
import { loginAsPrivilegedUserWithSeededPasskeySession, webauthnBaseURL } from './support/passkeys';
import { gotoWhenReady } from './support/runtime';
import { querySql, sqlString } from './support/database';
import { test, type XeroFixture } from './support/xero';

test.use({ baseURL: webauthnBaseURL });

// Never submit to a provider: these examples stop at the selection dialog.
// The native Xero fixture owns a fixed pay period and its own venue, so every
// date here is derived from that venue's sealed entries (operational dates and
// venue timezone), never from the UTC date.
function insertUnapprovedEntries(fixture: XeroFixture, dayOffsets: number[]): string[] {
    return dayOffsets.map(offset => querySql(`
        INSERT INTO timesheet_entries (venue_id, staff_id, shift_type_id, operational_date, timezone, starts_at, ends_at)
        SELECT venue_id, staff_id, shift_type_id, operational_date + ${offset}, timezone,
               ((starts_at AT TIME ZONE timezone) + ${offset} * INTERVAL '1 day') AT TIME ZONE timezone,
               ((ends_at AT TIME ZONE timezone) + ${offset} * INTERVAL '1 day') AT TIME ZONE timezone
        FROM timesheet_entries
        WHERE venue_id = ${sqlString(fixture.venueId)} AND is_approved
        ORDER BY operational_date DESC LIMIT 1
        RETURNING id`).split('\n')[0]);
}

const isApproved = (id: string) => querySql(`SELECT is_approved FROM timesheet_entries WHERE id = ${sqlString(id)}`) === 't';

async function openUnapprovedReview(page: Page, fixture: XeroFixture) {
    await loginAsPrivilegedUserWithSeededPasskeySession(page, fixture.email, 'test-password-123');
    await gotoWhenReady(page, '/Xero', '#admin-xero-fragment');
    await page.getByRole('button', { name: 'Upload timesheets', exact: true }).click();
    await expect(page.getByRole('combobox', { name: 'Xero pay period' })).toHaveValue(fixture.periodKey);
    await page.getByRole('button', { name: 'Continue', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'Unapproved timesheets in this pay period' });
    await expect(dialog).toBeVisible();
    return dialog;
}

test.describe('Xero unapproved timesheet review', () => {
    test('approves one row in place and turns the continuation into Continue', async ({ page, xero }) => {
        const [entry] = insertUnapprovedEntries(xero, [1]);
        const dialog = await openUnapprovedReview(page, xero);
        await expect(dialog).toContainText('These timesheets are unapproved and will not be uploaded to Xero.');
        await expect(dialog).not.toContainText('Continue with the approved timesheets only?');
        const row = dialog.locator(`li[data-unapproved-timesheet-id="${entry}"]`);
        await expect(dialog.locator('li')).toHaveCount(1);
        await expect(dialog.getByRole('button', { name: 'Continue anyway', exact: true })).toBeVisible();
        await expect(dialog.getByRole('button', { name: 'Continue', exact: true })).toHaveCount(0);

        const url = page.url();
        await row.getByRole('button', { name: 'Approve', exact: true }).click();
        await expect(row).toHaveCount(0);
        await expect(dialog).toContainText('No unapproved timesheets remain.');
        await expect(dialog.getByRole('button', { name: 'Approve all', exact: true })).toHaveCount(0);
        await expect(dialog.getByRole('button', { name: 'Continue anyway', exact: true })).toHaveCount(0);
        const proceed = dialog.getByRole('button', { name: 'Continue', exact: true });
        await expect(proceed).toBeVisible();
        await expect(page).toHaveURL(url);
        expect(isApproved(entry)).toBe(true);

        await proceed.click();
        const chooser = page.getByRole('dialog', { name: 'Choose shifts for Xero' });
        // A shift approved in the review joins the period's default selection.
        const shifts = chooser.getByRole('checkbox', { name: /worked hours/ });
        await expect(shifts).toHaveCount(3);
        await expect(shifts.and(page.locator(':checked'))).toHaveCount(3);
        await expect(chooser.getByRole('status')).toContainText('3 shifts selected');
        await page.keyboard.press('Escape');
    });

    test('approves every listed row with Approve all', async ({ page, xero }) => {
        const entries = insertUnapprovedEntries(xero, [1, 2]);
        expect(new Set(entries).size).toBe(2);
        const dialog = await openUnapprovedReview(page, xero);
        await expect(dialog.locator('li')).toHaveCount(2);
        await expect(dialog.getByRole('button', { name: 'Approve', exact: true })).toHaveCount(2);

        await dialog.getByRole('button', { name: 'Approve all', exact: true }).click();
        await expect(dialog.locator('li')).toHaveCount(0);
        await expect(dialog).toContainText('No unapproved timesheets remain.');
        await expect(dialog.getByRole('button', { name: 'Approve all', exact: true })).toHaveCount(0);
        expect(entries.map(isApproved)).toEqual([true, true]);

        await dialog.getByRole('button', { name: 'Continue', exact: true }).click();
        const chooser = page.getByRole('dialog', { name: 'Choose shifts for Xero' });
        const shifts = chooser.getByRole('checkbox', { name: /worked hours/ });
        await expect(shifts).toHaveCount(4);
        await expect(shifts.and(page.locator(':checked'))).toHaveCount(4);
        await expect(chooser.getByRole('status')).toContainText('4 shifts selected');
        await page.keyboard.press('Escape');
    });
});