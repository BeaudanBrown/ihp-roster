import { expect, Page, test } from '@playwright/test';
import { E2E_TIMEOUT } from './timeouts';
import { gotoWhenReady, uniqueE2EValue } from './support/runtime';
import { loginAs } from './support/session';
import { openAdminWithSeededPasskeySession } from './support/passkeys';
import { querySql, runSql, sqlString } from './support/database';
import { openProfileLeaveSection, setFlatpickrDate } from './support/profile';

type LiveSubscriptionWindow = Window & { __blackoutSubscriptionKeys?: string[] };

async function installSubscriptionObserver(page: Page) {
    await page.addInitScript(() => {
        const state = window as LiveSubscriptionWindow;
        state.__blackoutSubscriptionKeys = [];
        document.addEventListener('app:live-update-debug', (event) => {
            const detail = (event as CustomEvent).detail;
            if (detail?.name !== 'subscription_added' || typeof detail.scopeKey !== 'string') return;
            state.__blackoutSubscriptionKeys?.push(detail.scopeKey);
        });
    });
}

async function openLeaveSettings(page: Page) {
    await gotoWhenReady(page, '/LeaveRequests', '#leave-requests-shell');
    await page.getByRole('tab', { name: 'Settings' }).click();
    await expect(page.locator('#unavailability-blackouts')).toBeVisible();
}

async function waitForSubscription(page: Page, prefix: string) {
    await expect.poll(
        () => page.evaluate((expectedPrefix) =>
            (window as LiveSubscriptionWindow).__blackoutSubscriptionKeys?.some((key) => key.startsWith(expectedPrefix)) ?? false,
        prefix),
        { timeout: E2E_TIMEOUT.liveUpdate },
    ).toBe(true);
}

test.describe('Unavailability submission blackouts', () => {
    test('one confirmation covers blackout and capacity and Back preserves the draft @canonical-mobile', async ({ page }) => {
        test.setTimeout(E2E_TIMEOUT.slowTest);
        const venue = "'a1000000-0000-0000-0000-000000000001'";
        const worker = 'a0000000-0000-0000-0000-000000000101';
        const notes = uniqueE2EValue('e2e-combined-request');
        const reason = uniqueE2EValue('e2e-blackout');
        const start = '2099-11-10';
        const end = '2099-11-11';
        const savedSettings = querySql(`SELECT concat_ws(', ', coalesce(unavailable_staff_warning_threshold::text, 'NULL'),
            coalesce(unavailable_staff_daily_maximum::text, 'NULL')) FROM venue_config WHERE venue_id = ${venue}`);
        const createdRequests = () => querySql(`SELECT status FROM leave_requests WHERE venue_id = ${venue}
            AND staff_id = '${worker}' AND notes = ${sqlString(notes)}`);
        const form = page.locator('#self-service-leave-form');
        const confirmation = page.getByRole('dialog').filter({ hasText: 'Venue limits exceeded' });
        try {
            runSql(`UPDATE venue_config SET (unavailable_staff_warning_threshold, unavailable_staff_daily_maximum) = (NULL, 1)
                WHERE venue_id = ${venue};
                INSERT INTO unavailability_blackouts (venue_id, start_date, end_date, reason)
                    VALUES (${venue}, '${start}', '${start}', ${sqlString(reason)});
                INSERT INTO leave_requests (venue_id, staff_id, start_date, end_date, notes)
                    VALUES (${venue}, 'a1000000-0000-0000-0000-000000000033', '${start}', '${end}', ${sqlString(reason)});`);
            await loginAs(page, 'e2e-test@example.com', 'test-password-123');
            await openProfileLeaveSection(page);
            await setFlatpickrDate(page, '#self-service-leave-form input[name="startDate"]', start);
            await setFlatpickrDate(page, '#self-service-leave-form input[name="endDate"]', end);
            await form.locator('textarea[name="notes"]').fill(notes);
            await form.getByRole('button', { name: 'Add unavailable time' }).click();
            await expect(confirmation).toContainText(reason);
            const policyRow = confirmation.getByRole('row').filter({ hasText: reason });
            await expect(policyRow.getByRole('cell')).toHaveText(['10/11/2099', reason, '2 (maximum 1)']);
            await expect(confirmation).toContainText('E2E Manager · 10/11/2099 to 11/11/2099');
            expect(createdRequests()).toBe('');
            await confirmation.getByRole('button', { name: 'Back to edit' }).click();
            await expect(form.locator('input[name="startDate"]')).toHaveValue(start);
            await expect(form.locator('input[name="endDate"]')).toHaveValue(end);
            await expect(form.locator('textarea[name="notes"]')).toHaveValue(notes);
            expect(createdRequests()).toBe('');
            await form.getByRole('button', { name: 'Add unavailable time' }).click();
            await confirmation.getByRole('button', { name: 'Add anyway' }).click();
            await expect.poll(createdRequests).toBe('pending'); // Exactly one row, not two Pending rows.
            expect(querySql(`SELECT count(*) FROM unavailability_blackouts WHERE venue_id = ${venue}
                AND start_date = '${start}' AND end_date = '${start}' AND reason = ${sqlString(reason)}`)).toBe('1');
        } finally {
            runSql(`UPDATE venue_config SET (unavailable_staff_warning_threshold, unavailable_staff_daily_maximum) = (${savedSettings})
                WHERE venue_id = ${venue};`);
        }
    });

    for (const context of [
        { label: 'worker', email: 'e2e-worker@example.com', path: '/EditProfile?section=leave', form: '#self-service-leave-form', id: 'visible-unavailability-blackouts-fragment', surface: null },
        { label: 'staff manager', email: 'e2e-test@example.com', path: '/EditStaff?staffId=a1000000-0000-0000-0000-000000000031&section=leave', form: '#staff-leave-request-form-fragment', id: 'staff-visible-unavailability-blackouts', surface: 'staff' },
    ]) {
        test(`${context.label} blackout placeholder loads once and stays unchanged on failure`, async ({ page }) => {
            await loginAs(page, context.email, 'test-password-123');
            await page.addInitScript((id) => {
                document.addEventListener('htmx:afterRequest', (event) => {
                    const { elt, xhr } = (event as CustomEvent).detail;
                    if (elt?.id === id && xhr?.status === 503) elt.dataset.testLoadFailed = 'true';
                });
            }, context.id);
            const requests: Array<{ method: string; surface: string | null }> = [];
            await page.route('**/ShowVisibleUnavailabilityBlackoutsFragment*', async (route) => {
                const request = route.request();
                requests.push({ method: request.method(), surface: new URL(request.url()).searchParams.get('surface') });
                await route.fulfill({ status: 503, body: 'Unavailable' });
            });

            await gotoWhenReady(page, context.path, context.form);
            const placeholder = page.locator('#' + context.id);
            await expect(placeholder).toHaveAttribute('data-test-load-failed', 'true');
            expect(requests).toEqual([{ method: 'GET', surface: context.surface }]);
            await expect(placeholder).toHaveAttribute('hx-trigger', 'load');
            await expect(placeholder).toHaveText('Loading submission blackout periods…');
            await expect(placeholder.getByRole('button', { name: 'Retry' })).toHaveCount(0);
        });
    }

    test('admins manage periods live while staff submissions remain blocked', async ({ browser, page: adminPage }) => {
        const managerContext = await browser.newContext();
        const workerContext = await browser.newContext();
        const staffManagerContext = await browser.newContext();
        const managerPage = await managerContext.newPage();
        const workerPage = await workerContext.newPage();
        const staffManagerPage = await staffManagerContext.newPage();
        const initialReason = 'E2E annual maintenance closure';
        const updatedReason = 'E2E updated maintenance closure';

        try {
            runSql(`
                DELETE FROM unavailability_blackouts
                WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'
                  AND reason LIKE 'E2E % maintenance closure';
            `);

            await Promise.all([
                installSubscriptionObserver(adminPage),
                installSubscriptionObserver(managerPage),
                installSubscriptionObserver(workerPage),
                installSubscriptionObserver(staffManagerPage),
            ]);

            await openAdminWithSeededPasskeySession(adminPage);
            await openLeaveSettings(adminPage);
            await loginAs(managerPage, 'e2e-test@example.com', 'test-password-123');
            await openLeaveSettings(managerPage);
            await loginAs(workerPage, 'e2e-worker@example.com', 'test-password-123');
            await gotoWhenReady(workerPage, '/EditProfile?section=leave', '#self-service-leave-form');
            await loginAs(staffManagerPage, 'e2e-test@example.com', 'test-password-123');
            await gotoWhenReady(staffManagerPage, '/EditStaff?staffId=a1000000-0000-0000-0000-000000000031&section=leave', '#staff-leave-request-form-fragment');
            await staffManagerPage.locator('#staff-leave-request-form-fragment textarea[name="notes"]').fill('Focused manager draft');
            await expect(workerPage.locator('#visible-unavailability-blackouts-fragment')).toBeAttached();

            await Promise.all([
                waitForSubscription(adminPage, 'leave-requests:'),
                waitForSubscription(managerPage, 'leave-requests:'),
                waitForSubscription(workerPage, 'self-service-leave:'),
                waitForSubscription(staffManagerPage, 'staff:'),
            ]);

            await setFlatpickrDate(adminPage, '#blackout-start-date', '2099-10-10');
            await setFlatpickrDate(adminPage, '#blackout-end-date', '2099-10-10');
            await adminPage.locator('#blackout-reason').fill(initialReason);
            const createResponsePromise = adminPage.waitForResponse((response) =>
                response.request().method() === 'POST' && response.url().includes('/CreateUnavailabilityBlackout'),
            );
            await adminPage.getByRole('button', { name: 'Add blackout' }).click();
            const createResponse = await createResponsePromise;
            expect(createResponse.status(), await createResponse.text()).toBe(200);
            await createResponse.finished();

            await expect(managerPage.locator('#unavailability-blackouts')).toContainText(initialReason, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(managerPage.getByRole('button', { name: 'Add blackout' })).toHaveCount(0);
            await expect(workerPage.locator('#visible-unavailability-blackouts-fragment')).toContainText(initialReason, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(staffManagerPage.locator('#staff-visible-unavailability-blackouts')).toContainText(initialReason, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(staffManagerPage.locator('#staff-leave-request-form-fragment textarea[name="notes"]')).toHaveValue('Focused manager draft');

            const workerForm = workerPage.locator('#self-service-leave-form');
            await setFlatpickrDate(workerPage, '#self-service-leave-form input[name="startDate"]', '2099-10-10');
            await setFlatpickrDate(workerPage, '#self-service-leave-form input[name="endDate"]', '2099-10-11');
            const blockedResponsePromise = workerPage.waitForResponse((response) =>
                response.request().method() === 'POST' && response.url().includes('/CreateLeaveRequest'),
            );
            await workerForm.getByRole('button', { name: 'Add unavailable time' }).click();
            const blockedResponse = await blockedResponsePromise;
            expect(blockedResponse.status(), await blockedResponse.text()).toBe(200);
            await blockedResponse.finished();
            const workerFormFragment = workerPage.locator('#self-service-leave-form-fragment');
            await expect(workerFormFragment).toContainText('Venue limits exceeded');
            const rejectionRow = workerFormFragment.getByRole('row').filter({ hasText: initialReason });
            await expect(rejectionRow.getByRole('cell').first()).toHaveText('10/10/2099');
            await expect(workerFormFragment.getByRole('button', { name: 'Add anyway' })).toHaveCount(0);
            await expect(workerForm.locator('input[name="startDate"]')).toHaveValue('2099-10-10');

            const blackoutCard = adminPage.locator('[data-blackout-id]').filter({ hasText: initialReason });
            await blackoutCard.getByText('Edit period').click();
            await blackoutCard.locator('input[name="reason"]').fill(updatedReason);
            const updateResponsePromise = adminPage.waitForResponse((response) =>
                response.request().method() === 'POST' && response.url().includes('/UpdateUnavailabilityBlackout'),
            );
            await blackoutCard.getByRole('button', { name: 'Save blackout' }).click();
            const updateResponse = await updateResponsePromise;
            expect(updateResponse.status(), await updateResponse.text()).toBe(200);
            await updateResponse.finished();
            await expect(managerPage.locator('#unavailability-blackouts')).toContainText(updatedReason, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(workerPage.locator('#visible-unavailability-blackouts-fragment')).toContainText(updatedReason, { timeout: E2E_TIMEOUT.liveUpdate });

            const updatedCard = adminPage.locator('[data-blackout-id]').filter({ hasText: updatedReason });
            const deleteResponsePromise = adminPage.waitForResponse((response) =>
                response.request().method() === 'DELETE' && response.url().includes('/DeleteUnavailabilityBlackout'),
            );
            await updatedCard.getByRole('button', { name: 'Remove' }).click();
            const deleteResponse = await deleteResponsePromise;
            expect(deleteResponse.status(), await deleteResponse.text()).toBe(200);
            await deleteResponse.finished();
            await expect(managerPage.locator('#unavailability-blackouts')).not.toContainText(updatedReason, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(workerPage.locator('#visible-unavailability-blackouts-fragment')).not.toContainText(updatedReason, { timeout: E2E_TIMEOUT.liveUpdate });
        } finally {
            await Promise.allSettled([managerContext.close(), workerContext.close(), staffManagerContext.close()]);
            runSql(`
                DELETE FROM unavailability_blackouts
                WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'
                  AND reason LIKE 'E2E % maintenance closure';
            `);
        }
    });
});
