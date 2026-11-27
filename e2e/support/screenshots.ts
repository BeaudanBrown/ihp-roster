import { extname } from 'node:path';
import type { Locator, Page, TestInfo } from '@playwright/test';

/**
 * Model providers reject images with a side over 3000 px, and a rejected image
 * breaks the agent conversation that opens it. Every capture written to disk or
 * attached stays at or below this many CSS pixels per side.
 */
export const MAX_SCREENSHOT_SIDE = 2000;

type PageShotOptions = NonNullable<Parameters<Page['screenshot']>[0]>;

/**
 * Playwright screenshot options, minus those the helper owns: the output path is
 * a separate argument, `scale` is always 'css', `clip` is derived from slicing,
 * and the format is always PNG.
 */
export type CaptureOptions = Omit<PageShotOptions, 'path' | 'scale' | 'clip' | 'fullPage' | 'type' | 'quality'> & {
    /** Page captures only: capture the whole scrollable page instead of the viewport. */
    fullPage?: boolean;
};

type Rect = { x: number; y: number; width: number; height: number };

function slicesOf(width: number, height: number): Rect[] {
    const rects: Rect[] = [];
    for (let y = 0; y < height; y += MAX_SCREENSHOT_SIDE) {
        for (let x = 0; x < width; x += MAX_SCREENSHOT_SIDE) {
            rects.push({
                x,
                y,
                width: Math.min(MAX_SCREENSHOT_SIDE, width - x),
                height: Math.min(MAX_SCREENSHOT_SIDE, height - y),
            });
        }
    }
    return rects;
}

function slicePath(path: string, index: number, count: number): string {
    if (count === 1) {
        return path;
    }
    const extension = extname(path);
    return `${path.slice(0, path.length - extension.length)}-${index + 1}${extension}`;
}

/**
 * Captures the page (viewport by default, whole page with `fullPage`) at CSS
 * pixel size, independent of deviceScaleFactor. A capture that fits is written
 * to `path`; a larger one is written as row-major slices of at most
 * MAX_SCREENSHOT_SIDE per side named `<path stem>-1.png`, `-2.png`, and so on.
 * Returns the written paths.
 */
export async function capturePage(page: Page, path: string, options: CaptureOptions = {}): Promise<string[]> {
    const { fullPage = false, ...rest } = options;
    const shot = { ...rest, scale: 'css' } as const;
    const viewport = page.viewportSize();
    // A viewport capture is the configured CSS viewport; window.innerWidth can be
    // larger under mobile emulation when content overflows. Playwright sizes a
    // fullPage capture from the same document extents measured here.
    const size = viewport !== null && !fullPage ? viewport : await page.evaluate((whole) => {
        const root = document.documentElement;
        const body = document.body;
        return whole
            ? {
                width: Math.max(body.scrollWidth, root.scrollWidth, body.offsetWidth, root.offsetWidth, body.clientWidth, root.clientWidth),
                height: Math.max(body.scrollHeight, root.scrollHeight, body.offsetHeight, root.offsetHeight, body.clientHeight, root.clientHeight),
            }
            : { width: window.innerWidth, height: window.innerHeight };
    }, fullPage);
    const rects = slicesOf(Math.ceil(size.width), Math.ceil(size.height));
    if (rects.length <= 1) {
        await page.screenshot({ ...shot, path, fullPage });
        return [path];
    }
    const paths: string[] = [];
    for (const [index, clip] of rects.entries()) {
        const slice = slicePath(path, index, rects.length);
        await page.screenshot({ ...shot, path: slice, fullPage, clip });
        paths.push(slice);
    }
    return paths;
}

/**
 * Captures one element at CSS pixel size, slicing like `capturePage` when the
 * element is larger than MAX_SCREENSHOT_SIDE on either side. Slices are cut from
 * the element's document rectangle, so very large elements inside a nested
 * scroll container include whatever the container clips.
 */
export async function captureElement(locator: Locator, path: string, options: Omit<CaptureOptions, 'fullPage'> = {}): Promise<string[]> {
    const shot = { ...options, scale: 'css' } as const;
    const box = await locator.boundingBox();
    if (box === null || (Math.ceil(box.width) <= MAX_SCREENSHOT_SIDE && Math.ceil(box.height) <= MAX_SCREENSHOT_SIDE)) {
        await locator.screenshot({ ...shot, path });
        return [path];
    }
    const page = locator.page();
    const scroll = await page.evaluate(() => ({ x: window.scrollX, y: window.scrollY }));
    const left = Math.floor(box.x + scroll.x);
    const top = Math.floor(box.y + scroll.y);
    const rects = slicesOf(Math.ceil(box.x + scroll.x + box.width) - left, Math.ceil(box.y + scroll.y + box.height) - top);
    const paths: string[] = [];
    for (const [index, rect] of rects.entries()) {
        const slice = slicePath(path, index, rects.length);
        await page.screenshot({ ...shot, path: slice, fullPage: true, clip: { ...rect, x: left + rect.x, y: top + rect.y } });
        paths.push(slice);
    }
    return paths;
}

/** Attaches every written capture; slices become separate `name (n/N)` attachments. */
export async function attachScreenshots(testInfo: TestInfo, name: string, paths: string[]): Promise<void> {
    for (const [index, path] of paths.entries()) {
        await testInfo.attach(paths.length === 1 ? name : `${name} (${index + 1}/${paths.length})`, {
            path,
            contentType: 'image/png',
        });
    }
}
