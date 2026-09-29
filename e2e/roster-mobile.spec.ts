import { test, expect, type Page } from '@playwright/test';
import {
    rosterColumnEditorDomAttr,
    rosterColumnEditStartDomAttr,
    rosterSidePanelShelfToggleDomAttr,
    rosterSidePanelPanelDomAttr,
    rosterSidePanelShelfDomAttr,
    toggleRootDomAttr,
} from '../frontend/ts/generated/contracts';
import { E2E_TIMEOUT } from './timeouts';
import {
    ensureRosterLayout,
    firstRosterDayAddButton,
    firstRosterDayRemoveButton,
    openRoster,
    openRosterSettings,
    seedFitDayRows, setFitWholeWeek,
} from './support/roster';
import { expectContainerToManageHorizontalOverflow, expectNoHorizontalViewportOverflow } from './support/responsive';
import { runSql } from './support/database';

async function ensureAtLeastTwoRosterColumns(page: Page) {
    const frame = page.locator(`[${rosterColumnEditorDomAttr}="true"]`).first();
    const slotScroller = frame.locator('.roster-slots-scroller').first();
    const slotCount = await slotScroller.evaluate((element) => {
        if (!(element instanceof HTMLElement)) {
            throw new Error('Expected roster slot scroller to be an HTMLElement');
        }
        return Number.parseInt(getComputedStyle(element).getPropertyValue('--roster-slot-count'), 10) || 1;
    });

    if (slotCount <= 1) {
        await frame.locator(`[${rosterColumnEditStartDomAttr}="true"]`).click();
        await expect(page.getByRole('button', { name: 'Add roster column' })).toBeVisible();

        const createResponsePromise = page.waitForResponse((response) => {
            return response.request().method() === 'POST' && response.url().includes('/CreateRosterWeekSlotDefinition');
        });
        await page.getByRole('button', { name: 'Add roster column' }).click();
        const createResponse = await createResponsePromise;
        expect(createResponse.status(), await createResponse.text()).toBe(200);
    }

    await expect.poll(async () => {
        return slotScroller.evaluate(async (element, settleMs) => {
            if (!(element instanceof HTMLElement)) return false;
            await new Promise((resolve) => window.setTimeout(resolve, settleMs));
            const currentSlotCount = Number.parseInt(getComputedStyle(element).getPropertyValue('--roster-slot-count'), 10) || 1;
            return element.isConnected
                && currentSlotCount > 1
                && element.clientWidth > 0
                && element.scrollWidth > element.clientWidth;
        }, E2E_TIMEOUT.rosterGeometrySettle);
    }).toBe(true);
}

test.describe('Roster mobile baseline', () => {
    test.beforeEach(async ({ page }) => {
        seedFitDayRows();
        await openRoster(page);
        await expect(page.locator('#roster-week-shell')).toBeVisible();
        await expect(page.locator('#roster-content')).toBeVisible();
        await expect(page.locator('.roster-grid')).toBeVisible();
    });

    test('fit gestures inspect without launching a shift and ordinary taps still open it', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        const view = page.locator('.roster-fit-viewport');
        const frame = view.locator('.roster-grid-frame');
        const transform = () => frame.evaluate(el => getComputedStyle(el).transform);
        try {
            await setFitWholeWeek(page, true);
            const start = await transform();
            await view.focus();
            await page.keyboard.press('=');
            await expect.poll(transform).not.toBe(start);
            await page.keyboard.press('Home');
            const launcher = view.locator('[data-roster-shift-launcher="true"]').first();
            await launcher.hover();
            const box = await launcher.boundingBox();
            if (!box) throw new Error('Missing fitted shift launcher');
            const x = box.x + box.width / 2, y = box.y + box.height / 2;
            await page.mouse.move(x, y);
            await page.mouse.wheel(0, -320);
            await expect.poll(transform).not.toBe(start);
            await page.mouse.down();
            await page.mouse.move(x - 40, y - 30, { steps: 6 });
            await page.mouse.up();
            await expect(page.getByRole('dialog')).toHaveCount(0);
            await view.focus();
            await page.keyboard.press('Home');
            // Chromium touch events exercise native pointer capture and synthesized click.
            const session = await page.context().newCDPSession(page);
            try {
                await session.send('Input.dispatchTouchEvent', { type: 'touchStart', touchPoints: [{ x, y, id: 0 }, { x: x + 15, y, id: 1 }] });
                await session.send('Input.dispatchTouchEvent', { type: 'touchMove', touchPoints: [{ x: x - 12, y, id: 0 }, { x: x + 32, y, id: 1 }] });
                await session.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
                await expect.poll(transform).not.toBe(start);
                await expect(page.getByRole('dialog')).toHaveCount(0);
            } finally {
                await session.detach();
            }
            await view.press('Home');
            await launcher.click();
            await expect(page.getByRole('dialog')).toBeVisible();
            await page.keyboard.press('Escape');
        } finally {
            await setFitWholeWeek(page, false);
        }
    });

    test('shelf motion preserves immediate isolation, reverses safely and uses transform frames', async ({ page }, testInfo) => {
        const metrics = await page.evaluate(async ({ toggleAttr, panelAttr, contentAttr }) => {
            const bar = document.querySelector<HTMLButtonElement>(`[${toggleAttr}]`)!;
            const panel = document.querySelector<HTMLElement>(`[${panelAttr}]`)!;
            const content = document.querySelector<HTMLElement>(`[${contentAttr}="true"]`)!;
            const main = document.getElementById('roster-content')!;
            const frame = () => new Promise<number>((resolve) => requestAnimationFrame(resolve));
            await frame();
            const heightBefore = panel.getBoundingClientRect().height;
            bar.click();
            const isolatedImmediately = !!main.closest('[inert]');
            const openContentInert = content.inert;
            const keys = panel.getAnimations().flatMap((animation) =>
                (animation.effect as KeyframeEffect).getKeyframes().flatMap((keyframe) => Object.keys(keyframe)));
            const times: number[] = [];
            let previous = await frame();
            for (let index = 0; index < 20; index++) {
                const now = await frame();
                times.push(now - previous);
                previous = now;
            }
            const heightAfter = panel.getBoundingClientRect().height;
            // Reverse in successive frames, without waiting for motion to finish.
            bar.click();
            const closedContentInert = content.inert;
            await frame();
            bar.click();
            await frame();
            bar.click();
            await Promise.allSettled(panel.getAnimations().map((animation) => animation.finished));
            return { isolatedImmediately, openContentInert, closedContentInert, keys, heightBefore, heightAfter, times,
                expanded: bar.getAttribute('aria-expanded'), locked: document.body.classList.contains('app-shelf-scroll-locked'),
                staleMotion: panel.classList.contains('app-shelf-motion') };
        }, { toggleAttr: rosterSidePanelShelfToggleDomAttr, panelAttr: rosterSidePanelPanelDomAttr, contentAttr: rosterSidePanelShelfDomAttr });
        await testInfo.attach('shelf-frame-timing', { body: JSON.stringify(metrics), contentType: 'application/json' });
        expect(metrics.isolatedImmediately).toBe(true);
        expect(metrics.openContentInert).toBe(false);
        expect(metrics.closedContentInert).toBe(true);
        expect(metrics.keys).toContain('transform');
        expect(metrics.keys).not.toContain('height');
        expect(metrics.keys).not.toContain('bottom');
        expect(Math.abs(metrics.heightAfter - metrics.heightBefore)).toBeLessThan(1);
        expect(metrics.expanded).toBe('false');
        expect(metrics.locked).toBe(false);
        await expect(page.locator(`[${rosterSidePanelPanelDomAttr}]`)).not.toHaveClass(/app-shelf-motion/);
        await page.emulateMedia({ reducedMotion: 'reduce' });
        await page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`).click();
        await expect(page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`)).toHaveAttribute('aria-expanded', 'true');
        expect(await page.locator(`[${rosterSidePanelPanelDomAttr}]`).evaluate((panel) => panel.getAnimations().length)).toBe(0);
        await page.keyboard.press('Escape');
        await expect(page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`)).toBeFocused();
    });

    test('shelf snaps to simulated keyboard insets and real viewport resize', async ({ page }) => {
        const geometry = await page.evaluate(async ({ toggleAttr, panelAttr }) => {
            const bar = document.querySelector<HTMLButtonElement>(`[${toggleAttr}]`)!;
            const panel = document.querySelector<HTMLElement>(`[${panelAttr}]`)!;
            const viewport = window.visualViewport!;
            const height = viewport.height;
            const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
            bar.click();
            // Chromium headless has no software keyboard: exercise its visual
            // viewport resize boundary explicitly, without changing layout size.
            Object.defineProperty(viewport, 'height', { configurable: true, value: height - 240 });
            try {
                viewport.dispatchEvent(new Event('resize'));
                const motionCancelled = !panel.classList.contains('app-shelf-motion') && !panel.getAnimations().some(animation => 'transitionProperty' in animation && animation.transitionProperty === 'transform');
                await frame();
                return { motionCancelled, bottom: panel.getBoundingClientRect().bottom,
                    expectedBottom: viewport.offsetTop + viewport.height,
                    locked: document.documentElement.classList.contains('app-page-scroll-locked') };
            } finally {
                Reflect.deleteProperty(viewport, 'height');
                viewport.dispatchEvent(new Event('resize'));
            }
        }, { toggleAttr: rosterSidePanelShelfToggleDomAttr, panelAttr: rosterSidePanelPanelDomAttr });
        expect(geometry.motionCancelled, JSON.stringify(geometry)).toBe(true);
        expect(geometry.locked).toBe(true);
        expect(Math.abs(geometry.bottom - geometry.expectedBottom)).toBeLessThan(2);
        const viewport = page.viewportSize()!;
        await page.setViewportSize({ width: viewport.width, height: viewport.height - 120 });
        await expect.poll(() => page.locator(`[${rosterSidePanelPanelDomAttr}]`).evaluate(panel => {
            const viewport = window.visualViewport!;
            return Math.abs(panel.getBoundingClientRect().bottom - viewport.offsetTop - viewport.height);
        })).toBeLessThan(2);
        await expect(page.locator(`[${rosterSidePanelPanelDomAttr}]`)).not.toHaveClass(/app-shelf-motion/);
        await page.keyboard.press('Escape');
        await expect(page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`)).toBeFocused();
        expect(await page.evaluate(() => document.documentElement.classList.contains('app-page-scroll-locked'))).toBe(false);
    });

    test('fits the Published roster email confirmation within the viewport', async ({ page }) => {
        runSql(`
            INSERT INTO roster_days (venue_id, roster_group_id, operational_date, publication_state, is_closed, row_count)
            SELECT
                'a1000000-0000-0000-0000-000000000001',
                'a1000000-0000-0000-0000-000000000211',
                CURRENT_DATE - ((EXTRACT(ISODOW FROM CURRENT_DATE)::INT) - 1) + 357 + day_index,
                'draft',
                FALSE,
                2
            FROM generate_series(0, 6) AS day_index
            ON CONFLICT (roster_group_id, operational_date) DO UPDATE SET publication_state = 'draft';
        `);
        await openRoster(page, { weekOffset: 51, useCurrentSession: true });
        const closeRosterTools = page.getByRole('button', { name: 'Close Roster tools' });
        if (await closeRosterTools.isVisible()) await closeRosterTools.click();
        const publishToggleRoot = page.locator(`[${toggleRootDomAttr}]`).filter({ hasText: 'Published' });
        const publishToggle = publishToggleRoot.getByRole('switch');
        const publishResponsePromise = page.waitForResponse((response) => response.url().includes('/ToggleRosterWeekLiveStatus'));
        await publishToggleRoot.click();
        const publishResponse = await publishResponsePromise;
        expect(publishResponse.status()).toBe(200);
        await expect(publishToggle).toBeChecked();
        await page.reload();
        await expect(page.locator('#roster-week-shell')).toBeVisible();
        try {
            await openRosterSettings(page);
            const emailRoster = page.locator('#roster-email-button');
            await expect(emailRoster).toBeVisible();
            await expect(emailRoster).toBeEnabled();
            await emailRoster.click();
            const dialog = page.getByRole('dialog', { name: 'Email roster' });
            await expect(dialog).toBeVisible();
            await expect(dialog).toContainText('Recipients');
            const dialogBox = await dialog.boundingBox();
            expect(dialogBox).not.toBeNull();
            expect(dialogBox!.x).toBeGreaterThanOrEqual(0);
            expect(dialogBox!.x + dialogBox!.width).toBeLessThanOrEqual(page.viewportSize()!.width);
        } finally {
            await page.keyboard.press('Escape');
            const shelfToggle = page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`);
            if (await shelfToggle.isVisible() && await shelfToggle.getAttribute('aria-expanded') === 'true') {
                await shelfToggle.click();
                await expect(shelfToggle).toHaveAttribute('aria-expanded', 'false');
            }
            if (await publishToggle.isChecked()) await publishToggleRoot.click();
        }
    });

    test('keeps the roster shell within the viewport and contains any grid overflow locally', async ({ page }) => {
        await expectNoHorizontalViewportOverflow(page);
        await expectContainerToManageHorizontalOverflow(page, '.roster-slots-scroller');

        const rosterTableMetrics = await page.locator('.roster-grid-frame').first().evaluate((frame) => {
            if (!(frame instanceof HTMLElement)) {
                throw new Error('Expected roster grid frame to be an HTMLElement');
            }

            const scroller = frame.querySelector('.roster-slots-scroller');
            const grid = frame.querySelector('.roster-grid');
            const dayRail = frame.querySelector('.roster-day-rail');
            const daySection = frame.querySelector('.roster-day-rail-section');
            const firstGridSection = frame.querySelector('.roster-grid-day-section');

            if (
                !(scroller instanceof HTMLElement)
                || !(grid instanceof HTMLElement)
                || !(dayRail instanceof HTMLElement)
                || !(daySection instanceof HTMLElement)
                || !(firstGridSection instanceof HTMLElement)
            ) {
                return null;
            }

            const railBefore = dayRail.getBoundingClientRect();
            const scrollerBefore = scroller.getBoundingClientRect();
            scroller.scrollLeft = Math.floor((scroller.scrollWidth - scroller.clientWidth) / 2);
            const railAfter = dayRail.getBoundingClientRect();
            const scrollerAfter = scroller.getBoundingClientRect();

            return {
                scrollerClientWidth: scroller.clientWidth,
                scrollerScrollWidth: scroller.scrollWidth,
                overflowX: getComputedStyle(scroller).overflowX,
                gridMinWidth: getComputedStyle(grid).minWidth,
                slotCount: Number.parseInt(getComputedStyle(scroller).getPropertyValue('--roster-slot-count'), 10) || 0,
                dayRailPosition: getComputedStyle(dayRail).position,
                daySectionPosition: getComputedStyle(daySection).position,
                firstDayRailHeight: Math.round(daySection.getBoundingClientRect().height),
                firstGridSectionHeight: Math.round(firstGridSection.getBoundingClientRect().height),
                railLeftBefore: Math.round(railBefore.left),
                railLeftAfter: Math.round(railAfter.left),
                railRightAfter: Math.round(railAfter.right),
                scrollerLeftBefore: Math.round(scrollerBefore.left),
                scrollerLeftAfter: Math.round(scrollerAfter.left),
                cellWidths: Array.from(grid.querySelector('.day-row')?.querySelectorAll(':scope > [role="gridcell"]') ?? []).map((cell) =>
                    Math.round(cell.getBoundingClientRect().width)
                ),
            };
        });

        expect(rosterTableMetrics).not.toBeNull();
        expect(rosterTableMetrics?.overflowX).toBe('auto');
        expect(rosterTableMetrics?.scrollerScrollWidth).toBeGreaterThanOrEqual(rosterTableMetrics?.scrollerClientWidth ?? 0);
        if ((rosterTableMetrics?.slotCount ?? 0) > 1) {
            expect(rosterTableMetrics?.scrollerScrollWidth).toBeGreaterThan(rosterTableMetrics?.scrollerClientWidth ?? 0);
        }
        expect(rosterTableMetrics?.gridMinWidth).not.toBe('0px');
        expect(rosterTableMetrics?.dayRailPosition).toBe('static');
        expect(rosterTableMetrics?.daySectionPosition).toBe('static');
        expect(rosterTableMetrics?.firstDayRailHeight).toBe(rosterTableMetrics?.firstGridSectionHeight);
        expect(rosterTableMetrics?.railLeftAfter).toBe(rosterTableMetrics?.railLeftBefore);
        expect(rosterTableMetrics?.scrollerLeftAfter).toBe(rosterTableMetrics?.scrollerLeftBefore);
        expect(rosterTableMetrics?.scrollerLeftAfter).toBeGreaterThanOrEqual((rosterTableMetrics?.railRightAfter ?? 0) - 1);
        expect(rosterTableMetrics?.cellWidths.length).toBeGreaterThanOrEqual(1);
        if ((rosterTableMetrics?.cellWidths.length ?? 0) > 1) {
            expect(rosterTableMetrics?.cellWidths[1]).toBeGreaterThanOrEqual(rosterTableMetrics?.cellWidths[0] ?? 0);
        }

        await expect(page.getByRole('button', { name: 'Expand roster' })).toBeHidden();

        const metrics = await page.evaluate(() => {
            const side = document.querySelector('.roster-layout-side');
            const panel = document.querySelector('.roster-staff-panel');
            const list = document.querySelector('.roster-staff-panel-list');

            if (!(side instanceof HTMLElement) || !(panel instanceof HTMLElement) || !(list instanceof HTMLElement)) {
                return null;
            }

            return {
                sidePosition: getComputedStyle(side).position,
                panelOverflowY: getComputedStyle(panel).overflowY,
                listOverflowY: getComputedStyle(list).overflowY,
                paneOverflowY: getComputedStyle(document.querySelector('#roster-staff-panel-staff-pane')!).overflowY,
            };
        });

        expect(metrics).not.toBeNull();
        expect(metrics?.sidePosition).toBe('fixed');
        expect(metrics?.panelOverflowY).toBe('hidden');
        expect(metrics?.listOverflowY).not.toBe('auto');
        expect(metrics?.paneOverflowY).toBe('auto');
        const shelfToggle = page.locator(`[${rosterSidePanelShelfToggleDomAttr}]`);
        await expect(shelfToggle).toHaveAttribute('aria-expanded', 'false');
        await shelfToggle.click();
        await expect(page.locator('#roster-staff-panel-staff-pane')).toBeVisible();
        await expectNoHorizontalViewportOverflow(page);
        await page.keyboard.press('Escape');
        await expect(shelfToggle).toHaveAttribute('aria-expanded', 'false');
    });

    test('keeps the day-row day rail width stable when end times are enabled on phone widths', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });

        const readMetrics = async () => page.locator('.roster-grid-frame').first().evaluate((frame) => {
            if (!(frame instanceof HTMLElement)) {
                throw new Error('Expected roster frame to be an HTMLElement');
            }

            const rail = frame.querySelector('.roster-day-rail');
            const scroller = frame.querySelector('.roster-slots-scroller');
            if (!(rail instanceof HTMLElement) || !(scroller instanceof HTMLElement)) {
                throw new Error('Expected day-row rail and scroller to be present');
            }

            return {
                endTimes: frame.dataset.rosterEndTimes,
                railWidth: Math.round(rail.getBoundingClientRect().width),
                scrollerWidth: Math.round(scroller.getBoundingClientRect().width),
                slotCount: Number.parseInt(getComputedStyle(scroller).getPropertyValue('--roster-slot-count'), 10) || 1,
                scrollerScrollWidth: scroller.scrollWidth,
            };
        });

        runSql("UPDATE venue_config SET roster_end_times_enabled = FALSE WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'");
        await page.reload();
        await expect(page.locator('.roster-grid-frame[data-roster-end-times="false"]')).toBeVisible();
        const withoutEndTimes = await readMetrics();

        runSql("UPDATE venue_config SET roster_end_times_enabled = TRUE WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'");
        await page.reload();
        await expect(page.locator('.roster-grid-frame[data-roster-end-times="true"]')).toBeVisible();
        const withEndTimes = await readMetrics();

        runSql("UPDATE venue_config SET roster_end_times_enabled = FALSE WHERE venue_id = 'a1000000-0000-0000-0000-000000000001'");

        expect(withoutEndTimes.endTimes).toBe('false');
        expect(withEndTimes.endTimes).toBe('true');
        expect(withEndTimes.railWidth).toBe(withoutEndTimes.railWidth);
        expect(withEndTimes.scrollerWidth).toBe(withoutEndTimes.scrollerWidth);
        expect(withEndTimes.scrollerScrollWidth).toBeGreaterThanOrEqual(withEndTimes.scrollerWidth * withEndTimes.slotCount);
    });

    test('snaps horizontal day-row scrolling to one slot group on phone widths', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        await page.emulateMedia({ reducedMotion: 'reduce' });
        await ensureAtLeastTwoRosterColumns(page);

        const snapMetrics = await page.locator('.roster-slots-scroller').first().evaluate(async (scroller) => {
            if (!(scroller instanceof HTMLElement)) {
                throw new Error('Expected roster slot scroller to be an HTMLElement');
            }

            const frame = scroller.closest('.roster-grid-frame');
            if (!(frame instanceof HTMLElement)) {
                throw new Error('Expected roster slot scroller to live in a roster frame');
            }

            const slotCount = Number.parseInt(getComputedStyle(scroller).getPropertyValue('--roster-slot-count'), 10) || 1;
            const maxScrollLeft = Math.max(0, scroller.scrollWidth - scroller.clientWidth);
            const groupWidth = scroller.scrollWidth / slotCount;
            const rawScrollLeft = groupWidth * 1.45;
            const expectedScrollLeft = Math.min(Math.max(0, Math.round(rawScrollLeft / groupWidth) * groupWidth), maxScrollLeft);

            scroller.scrollLeft = rawScrollLeft;
            scroller.dispatchEvent(new Event('scroll', { bubbles: false }));

            await new Promise((resolve) => window.setTimeout(resolve, 260));

            return {
                slotCount,
                clientWidth: scroller.clientWidth,
                scrollWidth: scroller.scrollWidth,
                groupWidth,
                expectedScrollLeft,
                actualScrollLeft: scroller.scrollLeft,
                snapType: getComputedStyle(scroller).scrollSnapType,
                dayRailRight: Math.round(frame.querySelector('.roster-day-rail')?.getBoundingClientRect().right ?? 0),
                scrollerLeft: Math.round(scroller.getBoundingClientRect().left),
            };
        });

        expect(snapMetrics.slotCount).toBeGreaterThan(1);
        expect(snapMetrics.scrollWidth).toBeGreaterThan(snapMetrics.clientWidth);
        expect(snapMetrics.snapType).toContain('mandatory');
        expect(Math.abs(snapMetrics.actualScrollLeft - snapMetrics.expectedScrollLeft)).toBeLessThanOrEqual(2);
        expect(snapMetrics.scrollerLeft).toBeGreaterThanOrEqual(snapMetrics.dayRailRight - 1);
    });

    test('waits until all pointer input ends before applying phone horizontal snap', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        await page.emulateMedia({ reducedMotion: 'reduce' });
        await ensureAtLeastTwoRosterColumns(page);

        const snapMetrics = await page.locator('.roster-slots-scroller').first().evaluate(async (scroller) => {
            if (!(scroller instanceof HTMLElement)) {
                throw new Error('Expected roster slot scroller to be an HTMLElement');
            }

            const frame = scroller.closest('.roster-grid-frame');
            if (!(frame instanceof HTMLElement)) {
                throw new Error('Expected roster slot scroller to live in a roster frame');
            }

            const slotCount = Number.parseInt(getComputedStyle(scroller).getPropertyValue('--roster-slot-count'), 10) || 1;
            const groupWidth = scroller.scrollWidth / slotCount;
            const rawScrollLeft = groupWidth * 0.42;
            const expectedScrollLeft = Math.round(rawScrollLeft / groupWidth) * groupWidth;

            scroller.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                pointerId: 101,
                pointerType: 'touch',
            }));
            scroller.dispatchEvent(new PointerEvent('pointerdown', {
                bubbles: true,
                pointerId: 102,
                pointerType: 'touch',
            }));
            scroller.scrollLeft = rawScrollLeft;
            scroller.dispatchEvent(new Event('scroll', { bubbles: false }));

            await new Promise((resolve) => window.setTimeout(resolve, 260));
            const duringPointerScrollLeft = scroller.scrollLeft;
            const snapTypeDuringPointer = getComputedStyle(scroller).scrollSnapType;
            const draggingDuringPointer = scroller.classList.contains('is-horizontal-snap-dragging');

            scroller.dispatchEvent(new PointerEvent('pointerup', {
                bubbles: true,
                pointerId: 101,
                pointerType: 'touch',
            }));
            await new Promise((resolve) => window.setTimeout(resolve, 260));
            const afterFirstPointerScrollLeft = scroller.scrollLeft;
            const draggingAfterFirstPointer = scroller.classList.contains('is-horizontal-snap-dragging');

            scroller.dispatchEvent(new PointerEvent('pointercancel', {
                bubbles: true,
                pointerId: 102,
                pointerType: 'touch',
            }));
            await new Promise((resolve) => window.setTimeout(resolve, 260));

            return {
                rawScrollLeft,
                expectedScrollLeft,
                duringPointerScrollLeft,
                afterFirstPointerScrollLeft,
                finalScrollLeft: scroller.scrollLeft,
                snapTypeDuringPointer,
                draggingDuringPointer,
                draggingAfterFirstPointer,
                draggingAfterPointer: scroller.classList.contains('is-horizontal-snap-dragging'),
            };
        });

        expect(Math.abs(snapMetrics.duringPointerScrollLeft - snapMetrics.rawScrollLeft)).toBeLessThanOrEqual(2);
        expect(Math.abs(snapMetrics.afterFirstPointerScrollLeft - snapMetrics.rawScrollLeft)).toBeLessThanOrEqual(2);
        expect(snapMetrics.snapTypeDuringPointer).toBe('none');
        expect(snapMetrics.draggingDuringPointer).toBe(true);
        expect(snapMetrics.draggingAfterFirstPointer).toBe(true);
        expect(snapMetrics.draggingAfterPointer).toBe(false);
        expect(Math.abs(snapMetrics.finalScrollLeft - snapMetrics.expectedScrollLeft)).toBeLessThanOrEqual(2);
    });

    test('snaps horizontal day-column scrolling to the nearest centered day on phone widths', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        await page.emulateMedia({ reducedMotion: 'reduce' });
        await ensureRosterLayout(page, 'day_columns');
        await expect(page.locator('.roster-day-columns')).toBeVisible();

        const snapMetrics = await page.locator('.roster-grid-frame[data-roster-layout="day_columns"]').first().evaluate(async (frame) => {
            if (!(frame instanceof HTMLElement)) {
                throw new Error('Expected day-column roster frame to be an HTMLElement');
            }

            const columnsContainer = frame.querySelector('.roster-day-columns');
            if (!(columnsContainer instanceof HTMLElement)) {
                throw new Error('Expected day-column roster frame to contain day columns');
            }

            while (columnsContainer.querySelectorAll('.roster-day-column').length < 3) {
                const firstColumn = columnsContainer.querySelector('.roster-day-column');
                if (!(firstColumn instanceof HTMLElement)) {
                    throw new Error('Expected at least one rendered day column');
                }
                columnsContainer.appendChild(firstColumn.cloneNode(true));
            }
            columnsContainer.style.setProperty('--roster-day-count', String(columnsContainer.querySelectorAll('.roster-day-column').length));

            const columns = Array.from(frame.querySelectorAll('.roster-day-column')).filter((column): column is HTMLElement => column instanceof HTMLElement);
            const maxScrollLeft = Math.max(0, frame.scrollWidth - frame.clientWidth);
            const secondColumnTarget = columns[1].offsetLeft + (columns[1].offsetWidth / 2) - (frame.clientWidth / 2);
            const rawScrollLeft = Math.min(Math.max(0, secondColumnTarget - (columns[1].offsetWidth * 0.32)), maxScrollLeft);

            frame.scrollLeft = rawScrollLeft;
            const frameRectBeforeSnap = frame.getBoundingClientRect();
            const secondColumnRectBeforeSnap = columns[1].getBoundingClientRect();
            const expectedScrollLeft = Math.min(
                Math.max(
                    0,
                    frame.scrollLeft
                        + (secondColumnRectBeforeSnap.left + (secondColumnRectBeforeSnap.width / 2))
                        - (frameRectBeforeSnap.left + (frameRectBeforeSnap.width / 2)),
                ),
                maxScrollLeft,
            );
            frame.dispatchEvent(new Event('scroll', { bubbles: false }));

            await new Promise((resolve) => window.setTimeout(resolve, 260));

            const frameRect = frame.getBoundingClientRect();
            const frameCenter = frameRect.left + (frameRect.width / 2);
            const nearestColumn = columns.reduce((nearest, column) => {
                const columnRect = column.getBoundingClientRect();
                const columnCenter = columnRect.left + (columnRect.width / 2);
                const distance = Math.abs(columnCenter - frameCenter);
                if (!nearest || distance < nearest.distance) {
                    return { index: columns.indexOf(column), distance, centerOffset: columnCenter - frameCenter };
                }
                return nearest;
            }, null as null | { index: number; distance: number; centerOffset: number });

            return {
                columnCount: columns.length,
                clientWidth: frame.clientWidth,
                scrollWidth: frame.scrollWidth,
                maxScrollLeft,
                expectedScrollLeft,
                actualScrollLeft: frame.scrollLeft,
                nearestIndex: nearestColumn?.index ?? -1,
                nearestCenterOffset: nearestColumn?.centerOffset ?? Number.NaN,
                snapType: getComputedStyle(frame).scrollSnapType,
                columnSnapAlign: getComputedStyle(columns[1]).scrollSnapAlign,
            };
        });

        expect(snapMetrics).not.toBeNull();
        expect(snapMetrics?.columnCount).toBeGreaterThan(1);
        expect(snapMetrics?.scrollWidth).toBeGreaterThan(snapMetrics?.clientWidth ?? 0);
        expect(snapMetrics?.snapType).toContain('mandatory');
        expect(snapMetrics?.columnSnapAlign).toBe('center');
        expect(snapMetrics?.nearestIndex).toBe(1);
        expect(Math.abs((snapMetrics?.actualScrollLeft ?? 0) - (snapMetrics?.expectedScrollLeft ?? 0))).toBeLessThanOrEqual(2);
        expect(Math.abs(snapMetrics?.nearestCenterOffset ?? 0)).toBeLessThanOrEqual(8);
    });

    test('allows native horizontal wheel scrolling in day-column layout', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        await page.emulateMedia({ reducedMotion: 'reduce' });
        await ensureRosterLayout(page, 'day_columns');
        await expect(page.locator('.roster-day-columns')).toBeVisible();

        const frame = page.locator('.roster-grid-frame[data-roster-layout="day_columns"]').first();
        const frameMetrics = await frame.evaluate((element) => {
            if (!(element instanceof HTMLElement)) {
                throw new Error('Expected day-column roster frame to be an HTMLElement');
            }

            const columnsContainer = element.querySelector('.roster-day-columns');
            if (!(columnsContainer instanceof HTMLElement)) {
                throw new Error('Expected day-column roster frame to contain day columns');
            }

            while (element.scrollWidth <= element.clientWidth) {
                const firstColumn = columnsContainer.querySelector('.roster-day-column');
                if (!(firstColumn instanceof HTMLElement)) {
                    throw new Error('Expected at least one rendered day column');
                }
                columnsContainer.appendChild(firstColumn.cloneNode(true));
                columnsContainer.style.setProperty('--roster-day-count', String(columnsContainer.querySelectorAll('.roster-day-column').length));
            }

            element.scrollLeft = 0;
            return {
                overflowX: getComputedStyle(element).overflowX,
                clientWidth: element.clientWidth,
                scrollWidth: element.scrollWidth,
            };
        });

        expect(frameMetrics.overflowX).toBe('auto');
        expect(frameMetrics.scrollWidth).toBeGreaterThan(frameMetrics.clientWidth);

        const box = await frame.boundingBox();
        expect(box).not.toBeNull();
        if (!box) return;

        await page.mouse.move(box.x + (box.width / 2), box.y + (box.height / 2));
        await page.mouse.wheel(420, 0);

        await expect.poll(async () => frame.evaluate((element) => {
            if (!(element instanceof HTMLElement)) return 0;
            return element.scrollLeft;
        })).toBeGreaterThan(0);
    });

    test('keeps day-column closed controls stable on phone widths', async ({ page }) => {
        await page.setViewportSize({ width: 390, height: 844 });
        await ensureRosterLayout(page, 'day_columns');

        const firstColumn = page.locator('.roster-day-column').first();
        const closeButton = firstColumn.locator('[data-roster-day-closed-toggle="true"]');
        await expect(closeButton).toBeVisible();

        const readMetrics = async () => firstColumn.evaluate((column) => {
            if (!(column instanceof HTMLElement)) {
                throw new Error('Expected roster day column to be an HTMLElement');
            }

            const header = column.querySelector('.roster-day-column-header');
            const controlSlot = column.querySelector('.roster-day-column-control-slot');
            const toggle = column.querySelector('[data-roster-day-closed-toggle="true"]');
            if (!(header instanceof HTMLElement) || !(controlSlot instanceof HTMLElement) || !(toggle instanceof HTMLElement)) {
                throw new Error('Expected day-column header controls');
            }

            const headerRect = header.getBoundingClientRect();
            const slotRect = controlSlot.getBoundingClientRect();
            const toggleRect = toggle.getBoundingClientRect();

            return {
                headerHeight: Math.round(headerRect.height),
                slotLeft: Math.round(slotRect.left),
                slotRight: Math.round(slotRect.right),
                slotWidth: Math.round(slotRect.width),
                toggleLeft: Math.round(toggleRect.left),
                toggleRight: Math.round(toggleRect.right),
                toggleWidth: Math.round(toggleRect.width),
                bodyScrollWidth: document.body.scrollWidth,
                viewportWidth: document.documentElement.clientWidth,
            };
        });

        const before = await readMetrics();
        const waitForStableMetrics = async (matches: (metrics: Awaited<ReturnType<typeof readMetrics>>) => boolean) => {
            let stableSince: number | null = null;
            let settledMetrics = await readMetrics();
            await expect.poll(async () => {
                settledMetrics = await readMetrics();
                if (!matches(settledMetrics)) {
                    stableSince = null;
                    return false;
                }
                stableSince ??= Date.now();
                return Date.now() - stableSince >= E2E_TIMEOUT.stableGeometryWindow;
            }, { timeout: E2E_TIMEOUT.navigation, intervals: [E2E_TIMEOUT.pollInterval] }).toBe(true);
            return settledMetrics;
        };

        await closeButton.click();
        await expect(firstColumn.locator('[data-roster-day-closed-toggle="true"]')).toContainText('CLOSED');
        const closed = await waitForStableMetrics((metrics) => metrics.headerHeight === before.headerHeight);
        await firstColumn.locator('[data-roster-day-closed-toggle="true"]').click();
        await expect(firstColumn.locator('[data-roster-day-closed-toggle="true"] .bi-unlock')).toBeVisible();
        const reopened = await waitForStableMetrics((metrics) =>
            Math.abs(metrics.slotLeft - before.slotLeft) <= 1
            && Math.abs(metrics.toggleWidth - before.toggleWidth) <= 1
        );

        expect(closed.headerHeight).toBe(before.headerHeight);
        expect(Math.abs(closed.slotLeft - before.slotLeft)).toBeLessThanOrEqual(60);
        expect(Math.abs(closed.slotRight - before.slotRight)).toBeLessThanOrEqual(60);
        expect(Math.abs(closed.slotWidth - before.slotWidth)).toBeLessThanOrEqual(60);
        expect(Math.abs(closed.toggleLeft - before.toggleLeft)).toBeLessThanOrEqual(60);
        expect(Math.abs(closed.toggleRight - before.toggleRight)).toBeLessThanOrEqual(60);
        expect(Math.abs(closed.toggleWidth - before.toggleWidth)).toBeLessThanOrEqual(60);
        expect(Math.abs(reopened.slotLeft - before.slotLeft)).toBeLessThanOrEqual(1);
        expect(Math.abs(reopened.toggleWidth - before.toggleWidth)).toBeLessThanOrEqual(1);
        expect(closed.bodyScrollWidth).toBeLessThanOrEqual(closed.viewportWidth + 1);
        await expectNoHorizontalViewportOverflow(page);
    });

    test('preserves core week navigation and row controls on a narrow viewport @canonical-mobile', async ({ page }) => {
        await expect(firstRosterDayAddButton(page)).toBeAttached();
        await expect(firstRosterDayRemoveButton(page)).toBeAttached();

        const shell = page.locator('#roster-week-shell');
        const initialShellHtml = await shell.evaluate((el) => el.outerHTML);

        const nextWeekButton = page.getByRole('link', { name: 'Next week' });
        await nextWeekButton.click();
        await expect(shell).toBeVisible();
        const nextShellHtml = await shell.evaluate((el) => el.outerHTML);
        expect(nextShellHtml).not.toBe(initialShellHtml);
        await expectNoHorizontalViewportOverflow(page);
    });

    test('uses compact closed-day controls without add or remove actions @canonical-mobile', async ({ page }) => {
        const firstDayRailSection = page.locator('.roster-day-rail-section').first();
        const firstSlotDaySection = page.locator('[data-roster-day-section="true"]').first();
        const closeButton = firstDayRailSection.locator('[data-roster-day-closed-toggle="true"]');

        await expect(closeButton).toBeVisible();
        await expect(closeButton.locator('.bi-unlock')).toBeVisible();
        await expect(firstDayRailSection.locator('[data-roster-day-add="true"]')).toBeAttached();
        await expect(firstDayRailSection.locator('[data-roster-day-remove="true"]')).toBeAttached();

        await closeButton.click();

        const reopenButton = firstDayRailSection.locator('[data-roster-day-closed-toggle="true"]');
        await expect(reopenButton).toContainText('CLOSED');
        await expect(reopenButton.locator('.bi-lock-fill')).toBeVisible();
        await expect(firstDayRailSection.locator('[data-roster-day-add="true"]')).toHaveCount(0);
        await expect(firstDayRailSection.locator('[data-roster-day-remove="true"]')).toHaveCount(0);
        await expect(firstSlotDaySection.locator('[data-roster-row]')).toHaveCount(2);

        await reopenButton.click();
        await expect(firstDayRailSection.locator('[data-roster-day-add="true"]')).toBeAttached();
    });

    test('keeps roster shift launchers reachable without requiring the staff sidebar first', async ({ page }) => {
        const launchers = page.locator('[data-roster-shift-launcher="true"]');
        await expect(launchers.first()).toBeVisible();

        const sampleCount = Math.min(await launchers.count(), 3);
        for (let index = 0; index < sampleCount; index += 1) {
            // Live fragments can replace a launcher during scroll stability checks.
            // Re-resolve this read-only geometry assertion, never a business action.
            await expect(async () => {
                const launcher = launchers.nth(index);
                await launcher.scrollIntoViewIfNeeded();

                const reachable = await launcher.evaluate((element) => {
                    if (!(element instanceof HTMLElement)) {
                        throw new Error('Expected roster launcher to be an HTMLElement');
                    }

                    const scroller = element.closest('.roster-slots-scroller');
                    if (!(scroller instanceof HTMLElement)) {
                        throw new Error('Expected roster launcher to live in the slot scroller');
                    }

                    element.scrollIntoView({ block: 'nearest', inline: 'center' });
                    const rect = element.getBoundingClientRect();
                    const scrollerRect = scroller.getBoundingClientRect();
                    const visibleLeft = Math.max(rect.left, scrollerRect.left, 0);
                    const visibleRight = Math.min(rect.right, scrollerRect.right, window.innerWidth);

                    return {
                        visibleWidth: Math.round(Math.max(0, visibleRight - visibleLeft)),
                    };
                });

                expect(reachable.visibleWidth).toBeGreaterThan(20);
                await expectNoHorizontalViewportOverflow(page);
            }).toPass({ timeout: E2E_TIMEOUT.assertion });
        }
    });
});
