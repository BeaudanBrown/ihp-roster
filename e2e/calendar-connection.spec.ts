import { test, expect } from '@playwright/test';
import { runSql } from './support/database';
import { expectNoHorizontalViewportOverflow } from './support/responsive';
import { attachScreenshots, captureElement, capturePage } from './support/screenshots';
import { loginAs } from './support/session';

const worker = 'e2e-worker@example.com';
const workerId = `(SELECT id FROM users WHERE email = '${worker}')`;

function clearConnections() {
    runSql(`
        DELETE FROM calendar_connections WHERE user_id = ${workerId};
        DELETE FROM calendar_oauth_states WHERE user_id = ${workerId};
    `);
}

function addConnection(status: string) {
    runSql(`
        INSERT INTO calendar_connections (user_id, provider, connection_status, encrypted_refresh_token)
        VALUES (${workerId}, 'google_calendar', '${status}', 'unreadable');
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

        const section = page.locator('#profile-calendar');
        const connect = section.getByRole('button', { name: 'Connect' });
        await expect(section.getByRole('button')).toHaveText(['Connect']);
        await expectNoHorizontalViewportOverflow(page);
        await attachScreenshots(testInfo, 'Not connected', await captureElement(page.locator('#profile-calendar-shell'), testInfo.outputPath('calendar-not-connected.png')));

        await connect.click();
        await expect(page.getByRole('heading', { name: 'Google consent' })).toBeVisible();
        const url = new URL(consentUrl);
        expect(url.origin).toBe('https://accounts.google.com');
        expect(url.searchParams.get('scope')).toBe('https://www.googleapis.com/auth/calendar.app.created');
        expect(url.searchParams.get('state')).toBeTruthy();
    });

    test('a connected calendar can be disconnected', async ({ page }, testInfo) => {
        addConnection('calendar_connected');
        await loginAs(page, worker, 'test-password-123');
        await page.goto('/EditProfile?section=calendar');

        const section = page.locator('#profile-calendar');
        await expect(section.getByText('Connected', { exact: true })).toBeVisible();
        await expect(section.getByRole('button')).toHaveText(['Disconnect']);
        await expectNoHorizontalViewportOverflow(page);
        await attachScreenshots(testInfo, 'Connected', await captureElement(page.locator('#profile-calendar-shell'), testInfo.outputPath('calendar-connected.png')));

        const dialog = page.getByRole('dialog', { name: 'Disconnect Google Calendar?' });
        await section.getByRole('button', { name: 'Disconnect' }).click();
        await expect(dialog.getByText('including past shifts')).toBeVisible();
        await attachScreenshots(testInfo, 'Confirm disconnect', await capturePage(page, testInfo.outputPath('calendar-disconnect-confirmation.png')));
        await dialog.getByRole('button', { name: 'Cancel' }).click();
        await expect(dialog).toBeHidden();
        await expect(section.getByText('Connected', { exact: true })).toBeVisible();

        await section.getByRole('button', { name: 'Disconnect' }).click();
        await dialog.getByRole('button', { name: 'Disconnect' }).click();
        await expect(section.getByText('Not connected')).toBeVisible();
        await expect(section.getByRole('button')).toHaveText(['Connect']);
    });

    test('a broken connection is flagged and offers to reconnect', async ({ page }, testInfo) => {
        addConnection('calendar_reconnection_required');
        await loginAs(page, worker, 'test-password-123');
        await page.goto('/EditProfile?section=calendar');

        const section = page.locator('#profile-calendar');
        await expect(section.getByText('Needs reconnecting')).toBeVisible();
        await expect(section.getByRole('button')).toHaveText(['Reconnect']);
        await expect(page.locator('a[href*="section=calendar"]').getByLabel('Google Calendar needs reconnecting')).not.toHaveCount(0);
        await expectNoHorizontalViewportOverflow(page);
        await attachScreenshots(testInfo, 'Needs reconnecting', await captureElement(page.locator('#profile-calendar-shell'), testInfo.outputPath('calendar-reconnect.png')));
    });
});
