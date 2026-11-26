import { expect, test, type Page } from '@playwright/test';
import { rosterSidePanelShelfToggleDomAttr } from '../frontend/ts/generated/contracts';
import { openRoster, seedFitDayRows, setFitWholeWeek } from './support/roster';
import { loginAsWithFreshBrowserSession } from './support/session';
import { E2E_TIMEOUT } from './timeouts';

// The fitted grid fills the width or the height available above the closed phone shelf.
async function expectFittedGrid(page: Page) {
    await expect.poll(() => page.locator('.roster-fit-viewport').evaluate((view, shelfAttr) => {
        const bounds = view.getBoundingClientRect();
        const frame = view.querySelector('.roster-grid-frame');
        if (!frame) return false;
        const fitted = frame.getBoundingClientRect();
        const bar = document.querySelector('[' + shelfAttr + ']');
        const barBox = bar instanceof HTMLElement ? bar.getBoundingClientRect() : null;
        const bottom = barBox && barBox.height > 0 ? Math.min(innerHeight, barBox.top) : innerHeight;
        const parts = view.querySelectorAll('.roster-grid-header, [data-roster-row], [data-roster-shift-launcher]');
        const contained = parts.length > 7 && Array.from(parts).every(part => {
            const box = part.getBoundingClientRect();
            return box.left >= bounds.left - 1 && box.right <= bounds.right + 1
                && box.top >= bounds.top - 1 && box.bottom <= bounds.bottom + 1;
        });
        const fillsWidth = fitted.width >= view.clientWidth - 2;
        const fillsHeight = bounds.bottom >= bottom - 12;
        return contained && bounds.bottom <= bottom + 1 && (fillsWidth || fillsHeight);
    }, rosterSidePanelShelfToggleDomAttr), { timeout: E2E_TIMEOUT.liveUpdate }).toBe(true);
}

test('Fit whole week is a Settings display switch that fits the day rows', async ({ page }) => {
    test.setTimeout(E2E_TIMEOUT.slowTest);
    seedFitDayRows();
    await openRoster(page);
    try {
        await setFitWholeWeek(page, false);
        const toolbar = page.locator('[aria-label="Roster week controls"]');
        await expect(toolbar).toHaveCount(1);
        await expect(toolbar.locator('#roster-fit-whole-week')).toHaveCount(0);
        await expect(toolbar).not.toContainText('Fit whole week');
        const settingsSwitch = page.locator('#roster-staff-panel-settings-pane').getByRole('switch', { name: 'Fit whole week', exact: true, includeHidden: true });
        await expect(settingsSwitch).toHaveCount(1);
        await expect(settingsSwitch).not.toBeChecked();

        await setFitWholeWeek(page, true);
        await expect(settingsSwitch).toBeChecked();
        await expectFittedGrid(page);

        await page.setViewportSize({ width: 390, height: 844 });
        await page.reload();
        await expect(page.locator('#roster-week-shell')).toBeVisible();
        await expect(page.locator('.roster-fit-viewport')).toHaveClass(/is-fit-measured/, { timeout: E2E_TIMEOUT.liveUpdate });
        await setFitWholeWeek(page, false);
        await setFitWholeWeek(page, true);
        await expect(page.locator('[' + rosterSidePanelShelfToggleDomAttr + ']')).toHaveAttribute('aria-expanded', 'false');
        await expectFittedGrid(page);
    } finally {
        await setFitWholeWeek(page, false);
    }
});

test('Fit whole week follows the user across devices, not the venue or week', async ({ browser }) => {
    test.setTimeout(E2E_TIMEOUT.slowTest);
    seedFitDayRows();
    const sessions = await Promise.all([browser.newContext(), browser.newContext({viewport: {width: 390, height: 844}}), browser.newContext()]);
    try {
        const [desktop, phone, colleague] = await Promise.all(sessions.map(context => context.newPage()));
        const email = 'e2e-test@example.com';
        await openRoster(desktop, {email});
        await loginAsWithFreshBrowserSession(phone, email, 'test-password-123');
        await openRoster(phone, {email, useCurrentSession: true, weekOffset: 1});
        await openRoster(colleague, {email: 'e2e-admin@example.com'});
        const urls = [desktop.url(), phone.url()];
        expect(urls[0]).not.toBe(urls[1]);
        const [first, second, unrelated] = [desktop, phone, colleague].map(page => page.locator('#roster-fit-whole-week'));
        const original = await first.isChecked();
        const colleagueOriginal = await unrelated.isChecked();
        await setFitWholeWeek(desktop, !original);
        await expect(second).toBeChecked({checked: !original, timeout: E2E_TIMEOUT.liveUpdate});
        await expect(unrelated).toBeChecked({checked: colleagueOriginal});
        await phone.reload();
        await expect(second).toBeChecked({checked: !original});
        await setFitWholeWeek(phone, original);
        await expect(first).toBeChecked({checked: original, timeout: E2E_TIMEOUT.liveUpdate});
        expect([desktop.url(), phone.url()]).toEqual(urls);
        await expect(unrelated).toBeChecked({checked: colleagueOriginal});
    } finally {
        await Promise.all(sessions.map(context => context.close()));
    }
});
