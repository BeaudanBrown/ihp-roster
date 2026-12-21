import { expect, test } from '@playwright/test';
import { dialogOverlayMountDomId } from '../frontend/ts/generated/contracts';
import { openRoster } from './support/roster';
import { E2E_TIMEOUT } from './timeouts';
import { runSql } from './support/database';

const dayNoteWeekOffset = 141;
const dialog = `#${dialogOverlayMountDomId}`;

test('Managers can add, preview, edit, and delete a roster day note', async ({ page }) => {
    test.setTimeout(E2E_TIMEOUT.slowTest);
    runSql('DELETE FROM roster_day_notes');
    await openRoster(page, { weekOffset: dayNoteWeekOffset });

    const addButton = page.getByRole('button', { name: 'Add day note' }).first();
    await expect(addButton).toBeVisible({ timeout: E2E_TIMEOUT.liveUpdate });
    await addButton.click();

    const textarea = page.locator(`${dialog} textarea`);
    await expect(textarea).toBeVisible({ timeout: E2E_TIMEOUT.liveUpdate });
    await textarea.fill('Deliveries arrive at 7am');
    await page.locator(dialog).getByRole('button', { name: 'Save' }).click();
    await expect(textarea).toHaveCount(0, { timeout: E2E_TIMEOUT.liveUpdate });

    const editButton = page.getByRole('button', { name: 'Edit day note' }).first();
    await expect(editButton).toBeVisible({ timeout: E2E_TIMEOUT.liveUpdate });
    await editButton.hover();
    await expect(page.getByText('Deliveries arrive at 7am').first()).toBeVisible({ timeout: E2E_TIMEOUT.liveUpdate });

    await editButton.click();
    await expect(textarea).toHaveValue('Deliveries arrive at 7am');
    await textarea.fill('Deliveries arrive at 8am');
    await page.locator(dialog).getByRole('button', { name: 'Save' }).click();
    await expect(textarea).toHaveCount(0, { timeout: E2E_TIMEOUT.liveUpdate });

    await page.getByRole('button', { name: 'Edit day note' }).first().click();
    await expect(textarea).toHaveValue('Deliveries arrive at 8am');
    await page.locator(dialog).getByRole('button', { name: 'Delete note' }).click();
    await expect(textarea).toHaveCount(0, { timeout: E2E_TIMEOUT.liveUpdate });
    await expect(page.getByRole('button', { name: 'Edit day note' })).toHaveCount(0, { timeout: E2E_TIMEOUT.liveUpdate });
});
