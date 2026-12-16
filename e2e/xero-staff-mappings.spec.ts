import { expect, type Page } from '@playwright/test';
import { E2E_TIMEOUT } from './timeouts';
import { gotoWhenReady } from './support/runtime';
import { loginAsPrivilegedUserWithSeededPasskeySession, webauthnBaseURL } from './support/passkeys';
import { querySql, runSql, sqlString } from './support/database';
import { test, type XeroFixture } from './support/xero';

test.use({ baseURL: webauthnBaseURL });

function latestReferenceJobStatus(fixture: XeroFixture): string {
    return querySql(`
        SELECT status FROM app_jobs
        WHERE related_id = ${sqlString(fixture.connectionId)} AND job_kind = 'xero_reference_sync'
        ORDER BY created_at DESC LIMIT 1;
    `);
}

async function openXeroPage(page: Page, fixture: XeroFixture) {
    await loginAsPrivilegedUserWithSeededPasskeySession(page, fixture.email, 'test-password-123');
    await gotoWhenReady(page, '/Xero', '#admin-xero-fragment');
    await expect(page.getByRole('button', { name: 'Staff mappings', exact: true })).toBeEnabled({ timeout: E2E_TIMEOUT.action });
}

test.describe('Xero reference sync status live updates', () => {
    test('updates the reference sync diagnostics after Sync Xero data without a page reload', async ({ page, xero }) => {
        // Manual reference refresh and its diagnostics are founder-support only.
        runSql(`UPDATE users SET platform_role = 'super_admin' WHERE email = ${sqlString(xero.email)};`);
        runSql(`UPDATE xero_connections SET last_sync_at = NULL WHERE id = ${sqlString(xero.connectionId)};`);
        await openXeroPage(page, xero);

        const diagnostics = page.locator('[data-xero-reference-sync-diagnostics="true"]');
        await expect(diagnostics).toContainText('Never', { timeout: E2E_TIMEOUT.assertion });

        await page.getByRole('button', { name: 'Sync Xero data', exact: true }).click();
        await expect.poll(() => latestReferenceJobStatus(xero), { timeout: E2E_TIMEOUT.liveUpdate }).toBe('job_status_succeeded');

        // The worker publishes reference-sync-state; the panel must leave its
        // pre-sync state without the user reloading the page.
        await expect(diagnostics).not.toContainText('Never', { timeout: E2E_TIMEOUT.liveUpdate });
        await expect(diagnostics).toContainText('Idle');
    });
});

test.describe('Xero staff mappings live waiting', () => {
    test('replaces the waiting dialog with the mapping table after the real worker refreshes staff', async ({ page, xero }) => {
        // No staff freshness: the click must return the waiting dialog and
        // enqueue a staff refresh that the real worker completes.
        runSql(`DELETE FROM xero_reference_sync_category_states WHERE xero_connection_id = ${sqlString(xero.connectionId)};`);
        await openXeroPage(page, xero);

        // The real worker can finish before a DOM assertion runs, so prove the
        // waiting path from the open response rather than the transient dialog.
        const openResponse = page.waitForResponse((response) =>
            response.request().method() === 'POST' && new URL(response.url()).pathname === '/OpenXeroStaffMappings');
        await page.getByRole('button', { name: 'Staff mappings', exact: true }).click();
        expect(await (await openResponse).text()).toContain('data-xero-staff-mappings-waiting="true"');
        const waitingDialog = page.locator('[data-xero-staff-mappings-waiting="true"]');
        await expect.poll(() => latestReferenceJobStatus(xero), { timeout: E2E_TIMEOUT.liveUpdate }).toBe('job_status_succeeded');

        await expect(page.locator('#xero-staff-mappings')).toBeVisible({ timeout: E2E_TIMEOUT.liveUpdate });
        await expect(waitingDialog).toHaveCount(0);
    });
});
