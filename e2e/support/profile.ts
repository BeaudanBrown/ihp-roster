import { expect, type Page } from '@playwright/test';
import { gotoWhenReady } from './runtime';

export async function openProfileLeaveSection(page: Page) {
    await gotoWhenReady(page, '/EditProfile?section=leave', '#profile-content-fragment');

    const leaveSectionToggle = page.getByRole('button', { name: 'Unavailability' });
    if ((await leaveSectionToggle.getAttribute('aria-expanded')) !== 'true') {
        await leaveSectionToggle.click();
    }

    await expect(page.locator('#self-service-leave-form-fragment')).toBeVisible();
    await expect(page.locator('#self-service-leave-history-fragment')).toBeVisible();
}

// Setup only: bypasses pointer interaction, so it cannot prove the calendar is usable.
export async function setFlatpickrDate(page: Page, selector: string, value: string) {
    await page.locator(selector).evaluate((input, nextValue) => {
        const flatpickr = (input as HTMLInputElement & {
            _flatpickr?: { setDate: (date: string, triggerChange?: boolean) => void };
        })._flatpickr;

        if (!flatpickr) {
            throw new Error(`No flatpickr instance on ${selector}`);
        }

        flatpickr.setDate(nextValue as string, true);
    }, value);
}

export async function openStaffLeaveRequestDialog(page: Page) {
    await page.getByRole('button', { name: 'Add unavailable time', exact: true }).click();
    await expect(page.locator('#staff-leave-request-form')).toBeVisible();
}
