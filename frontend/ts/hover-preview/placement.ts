export type PreviewRect = { left: number; top: number; right: number; bottom: number };
export type PreviewSize = { width: number; height: number };
export type PreviewViewport = { width: number; height: number };
export type PreviewPosition = { left: number; top: number };

const gapPx = 6;
const marginPx = 8;

/** Places the preview below the trigger, flipping above when there is no room and clamping to the viewport. */
export function placePreview(trigger: PreviewRect, size: PreviewSize, viewport: PreviewViewport): PreviewPosition {
    const maxLeft = Math.max(marginPx, viewport.width - size.width - marginPx);
    const left = Math.min(Math.max(trigger.left, marginPx), maxLeft);
    const below = trigger.bottom + gapPx;
    const fitsBelow = below + size.height + marginPx <= viewport.height;
    const above = trigger.top - gapPx - size.height;
    const top = fitsBelow || above < marginPx ? below : above;
    return { left, top };
}
