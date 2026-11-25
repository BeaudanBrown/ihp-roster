import { expect, test } from '@playwright/test';
import type { Page } from '@playwright/test';
import { parseFrontendSurfaceMountConfig, surfaceConfigDomAttr, surfaceDomAttr } from '../frontend/ts/generated/contracts';
import { E2E_TIMEOUT } from './timeouts';
import { openAdminWithSeededPasskeySession } from './support/passkeys';

type LiveSubscriptionWindow = Window & { __liveSubscriptionKeys?: string[] };

async function installLiveSubscriptionObserver(page: Page) {
    await page.addInitScript(() => {
        const state = window as LiveSubscriptionWindow;
        state.__liveSubscriptionKeys = [];
        document.addEventListener('app:live-update-debug', (event) => {
            const detail = (event as CustomEvent).detail;
            if (detail?.name !== 'subscription_added' || typeof detail.scopeKey !== 'string') return;
            state.__liveSubscriptionKeys?.push(detail.scopeKey);
        });
    });
}

async function waitForShiftTypesSubscription(page: Page) {
    await expect.poll(
        () => page.evaluate(() => (window as LiveSubscriptionWindow).__liveSubscriptionKeys?.some((scopeKey) => scopeKey.startsWith('admin-shift-types:')) ?? false),
        { timeout: E2E_TIMEOUT.liveUpdate },
    ).toBe(true);
}

async function duplicateIds(page: Page) {
    return page.evaluate(() => {
        const counts = new Map<string, number>();
        document.querySelectorAll<HTMLElement>('[id]').forEach((element) => {
            counts.set(element.id, (counts.get(element.id) ?? 0) + 1);
        });
        return Array.from(counts.entries())
            .filter(([, count]) => count > 1)
            .map(([id, count]) => ({ id, count }))
            .sort((left, right) => left.id.localeCompare(right.id));
    });
}

test.describe('Admin shift types live updates', () => {
    test('changing the create-row pay-rate select does not swap the admin page into the shift-types fragment', async ({ page }) => {
        await openAdminWithSeededPasskeySession(page);
        await page.getByRole('button', { name: 'Shift Types' }).click();
        await expect(page.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });

        const createPayRateSelect = page.locator('#new-shift-type-pay-rate');
        await expect(createPayRateSelect).toBeVisible({ timeout: E2E_TIMEOUT.assertion });
        // A create-row edit is local until Add: catch an unintended HTMX request
        // at dispatch rather than hoping its response swaps within a fixed delay.
        const requests = await createPayRateSelect.evaluateHandle((select: HTMLSelectElement) => {
            const state = { count: 0 };
            select.form!.addEventListener('htmx:beforeRequest', () => { state.count++; });
            return state;
        });
        const [value] = await createPayRateSelect.selectOption({ index: 1 });
        await expect(createPayRateSelect).toHaveValue(value);
        expect(await requests.evaluate(state => state.count)).toBe(0);

        await expect(page.locator('#admin-shift-types-fragment #admin-config-sections')).toHaveCount(0);
        await expect(page.locator('#admin-shift-types-fragment #shift-types')).toHaveCount(0);
        await expect(page.locator('#admin-shift-types-fragment #app')).toHaveCount(0);
        expect(await duplicateIds(page)).toEqual([]);
    });

    test('defers a protected shift-types refresh until the focused field blurs', async ({ browser }) => {
        const viewerContext = await browser.newContext();
        const actorContext = await browser.newContext();
        const viewer = await viewerContext.newPage();
        const actor = await actorContext.newPage();
        await installLiveSubscriptionObserver(viewer);
        await installLiveSubscriptionObserver(actor);

        try {
            await openAdminWithSeededPasskeySession(viewer);
            await viewer.getByRole('button', { name: 'Shift Types' }).click();
            await expect(viewer.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });
            await waitForShiftTypesSubscription(viewer);

            const focusedName = viewer.locator('#admin-shift-types-fragment input[data-admin-shift-type-field-key]').first();
            const originalName = await focusedName.inputValue();
            await viewer.evaluate(() => {
                (window as Window & { __focusedFieldDeferrals?: number }).__focusedFieldDeferrals = 0;
                document.addEventListener('app:live-update-performance', (event) => {
                    const detail = (event as CustomEvent).detail;
                    if (detail?.name === 'live_updates.defer_fragment' && detail?.reason === 'active_input') {
                        const state = window as Window & { __focusedFieldDeferrals?: number };
                        state.__focusedFieldDeferrals = (state.__focusedFieldDeferrals ?? 0) + 1;
                    }
                });
            });

            const rawConfig = await viewer.locator(`[${surfaceDomAttr}="admin-shift-types"]`).getAttribute(surfaceConfigDomAttr);
            if (!rawConfig) throw new Error('Expected admin shift-types mount config');
            const mountConfig = parseFrontendSurfaceMountConfig(JSON.parse(rawConfig));
            const mountedFragment = mountConfig.fragments.find((candidate) => candidate.targetId === 'admin-shift-types-fragment');
            if (!mountedFragment) throw new Error('Expected admin shift-types live fragment');
            const fragmentUrl = new URL(mountedFragment.url, viewer.url()).toString();
            let releaseDelayedResponse!: () => void;
            const delayedResponse = new Promise<void>((resolve) => { releaseDelayedResponse = resolve; });
            let interceptedRefreshes = 0;
            await viewer.route(fragmentUrl, async (route) => {
                interceptedRefreshes += 1;
                const response = await route.fetch();
                if (interceptedRefreshes === 1) await delayedResponse;
                await route.fulfill({ response });
            });

            await openAdminWithSeededPasskeySession(actor);
            await actor.getByRole('button', { name: 'Shift Types' }).click();
            await expect(actor.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });
            await waitForShiftTypesSubscription(actor);

            const shiftTypeName = `Focus Protected Shift Type ${Date.now()}`;
            await actor.locator('#new-shift-type-name').fill(shiftTypeName);
            await actor.locator('#admin-shift-types-fragment form').first().getByRole('button', { name: 'Add' }).click();
            await expect(actor.locator(`#admin-shift-types-fragment input[value="${shiftTypeName}"]`)).toHaveCount(1, { timeout: E2E_TIMEOUT.assertion });
            await expect.poll(() => interceptedRefreshes, { timeout: E2E_TIMEOUT.liveUpdate }).toBe(1);

            await focusedName.focus();
            await expect(focusedName).toBeFocused();
            releaseDelayedResponse();
            await expect.poll(() => viewer.evaluate(() => (window as Window & { __focusedFieldDeferrals?: number }).__focusedFieldDeferrals ?? 0), { timeout: E2E_TIMEOUT.liveUpdate }).toBeGreaterThan(0);
            await expect(viewer.locator(`#admin-shift-types-fragment input[value="${shiftTypeName}"]`)).toHaveCount(0);
            await expect(focusedName).toBeFocused();
            await expect(focusedName).toHaveValue(originalName);

            await focusedName.blur();

            await expect.poll(() => interceptedRefreshes, { timeout: E2E_TIMEOUT.liveUpdate }).toBeGreaterThanOrEqual(2);
            await expect(viewer.locator(`#admin-shift-types-fragment input[value="${shiftTypeName}"]`)).toHaveCount(1, { timeout: E2E_TIMEOUT.liveUpdate });
            await expect(viewer.locator('#admin-shift-types-fragment input[data-admin-shift-type-field-key]').first()).toHaveValue(originalName);
        } finally {
            await actorContext.close();
            await viewerContext.close();
        }
    });

    test('replace only the shift types fragment after another admin creates a shift type', async ({ browser }) => {
        const viewerContext = await browser.newContext();
        const actorContext = await browser.newContext();
        const viewer = await viewerContext.newPage();
        const actor = await actorContext.newPage();
        await installLiveSubscriptionObserver(viewer);
        await installLiveSubscriptionObserver(actor);

        try {
            await openAdminWithSeededPasskeySession(viewer);
            await viewer.getByRole('button', { name: 'Shift Types' }).click();
            await expect(viewer.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });
            await waitForShiftTypesSubscription(viewer);
            expect(await duplicateIds(viewer)).toEqual([]);

            await openAdminWithSeededPasskeySession(actor);
            await actor.getByRole('button', { name: 'Shift Types' }).click();
            await expect(actor.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });
            await waitForShiftTypesSubscription(actor);
            expect(await duplicateIds(actor)).toEqual([]);

            const shiftTypeName = `Live Shift Type ${Date.now()}`;
            await actor.locator('#new-shift-type-name').fill(shiftTypeName);
            await actor.locator('#admin-shift-types-fragment form').first().getByRole('button', { name: 'Add' }).click();

            await expect(actor.locator(`#admin-shift-types-fragment input[value="${shiftTypeName}"]`)).toHaveCount(1, { timeout: E2E_TIMEOUT.assertion });
            await viewer.reload();
            await viewer.getByRole('button', { name: 'Shift Types' }).click();
            await expect(viewer.locator('#shift-types-collapse')).toHaveClass(/show/, { timeout: E2E_TIMEOUT.action });
            await expect(viewer.locator(`#admin-shift-types-fragment input[value="${shiftTypeName}"]`)).toHaveCount(1, { timeout: E2E_TIMEOUT.liveUpdate });

            await expect(viewer.locator('#admin-shift-types-fragment #admin-config-sections')).toHaveCount(0);
            await expect(viewer.locator('#admin-shift-types-fragment #shift-types')).toHaveCount(0);
            expect(await duplicateIds(viewer)).toEqual([]);
        } finally {
            await actorContext.close();
            await viewerContext.close();
        }
    });
});
