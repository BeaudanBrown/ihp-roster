import { test, expect } from '@playwright/test';
import { runSql } from './support/database';
import { expectNoHorizontalViewportOverflow } from './support/responsive';
import { attachScreenshots, capturePage } from './support/screenshots';
import { loginAs } from './support/session';

const worker = 'e2e-worker@example.com';
const workerId = `(SELECT id FROM users WHERE email = '${worker}')`;

function clearConnections() {
    runSql(`
        DELETE FROM calendar_connections WHERE user_id = ${workerId};
        DELETE FROM calendar_oauth_states WHERE user_id = ${workerId};
    `);
}

test.describe('Google Calendar connection', () => {
    test.beforeEach(clearConnections);
    test.afterEach(clearConnections);

    test('connecting leaves Bepis for Google consent', async ({ page }, testInfo) => {
        // Playwright cannot intercept a redirect's target, so stop at Bepis's
        // own response: this test must never reach Google.
        let consentUrl = '';
        await page.route('**/StartCalendarConnection', async (route) => {
            expect(route.request().isNavigationRequest()).toBe(true);
            const response = await route.fetch({ maxRedirects: 0 });
            consentUrl = response.headers()['location'] ?? '';
            await route.fulfill({ contentType: 'text/html', body: '<h1>Google consent</h1>' });
        });
        await loginAs(page, worker, 'test-password-123');
        await page.goto('/EditProfile?section=calendar');

        const connect = page.getByRole('button', { name: 'Connect Google Calendar' });
        await expect(connect).toBeVisible();
        await expectNoHorizontalViewportOverflow(page);
        await attachScreenshots(testInfo, 'Not connected', await capturePage(page, testInfo.outputPath('calendar-not-connected.png')));

        await connect.click();
        await expect(page.getByRole('heading', { name: 'Google consent' })).toBeVisible();
        const url = new URL(consentUrl);
        expect(url.origin).toBe('https://accounts.google.com');
        expect(url.searchParams.get('scope')).toBe('https://www.googleapis.com/auth/calendar.app.created');
        expect(url.searchParams.get('state')).toBeTruthy();
    });

    test('a broken connection is flagged and can be reconnected or removed', async ({ page }, testInfo) => {
        runSql(`
            INSERT INTO calendar_connections (user_id, provider, connection_status, encrypted_refresh_token)
            VALUES (${workerId}, 'google_calendar', 'calendar_reconnection_required', 'unreadable');
        `);
        await loginAs(page, worker, 'test-password-123');
        await page.goto('/EditProfile?section=calendar');

        await expect(page.getByRole('button', { name: 'Reconnect Google Calendar' })).toBeVisible();
        await expect(page.locator('a[href*="section=calendar"]').getByLabel('Google Calendar needs reconnecting')).not.toHaveCount(0);
        await page.getByText('Disconnect Google Calendar').click();
        await expect(page.getByText('including past shifts')).toBeVisible();
        await expectNoHorizontalViewportOverflow(page);
        await attachScreenshots(testInfo, 'Needs reconnecting', await capturePage(page, testInfo.outputPath('calendar-reconnect.png')));

        await page.getByRole('button', { name: 'Disconnect and delete calendar' }).click();
        await expect(page.getByRole('button', { name: 'Connect Google Calendar', exact: true })).toBeVisible();
        await expect(page.getByLabel('Google Calendar needs reconnecting')).toHaveCount(0);
    });
});
