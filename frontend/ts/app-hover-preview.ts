import {
    hoverPreviewConfigDomAttr,
    hoverPreviewTriggerDomAttr,
} from "./generated/contracts";
import { parseHoverPreviewConfiguration, pointerTypeOpensPreview } from "./hover-preview/configuration";
import { placePreview } from "./hover-preview/placement";
import { onAppPageReady } from "./shared/lifecycle";

const triggerSelector = `[${hoverPreviewTriggerDomAttr}]`;

type OpenPreview = { trigger: HTMLElement; content: HTMLElement };

let openPreview: OpenPreview | null = null;
let pendingTimer: ReturnType<typeof window.setTimeout> | null = null;
let pendingTrigger: HTMLElement | null = null;

function triggerFrom(target: EventTarget | null): HTMLElement | null {
    if (!(target instanceof Element)) return null;
    const trigger = target.closest(triggerSelector);
    return trigger instanceof HTMLElement ? trigger : null;
}

function contentFor(trigger: HTMLElement): HTMLElement | null {
    const contentId = trigger.getAttribute(hoverPreviewTriggerDomAttr);
    if (contentId === null || contentId === "") return null;
    return document.getElementById(contentId);
}

function cancelPending(): void {
    if (pendingTimer !== null) window.clearTimeout(pendingTimer);
    pendingTimer = null;
    pendingTrigger = null;
}

function closePreview(): void {
    cancelPending();
    if (openPreview === null) return;
    const { content } = openPreview;
    openPreview = null;
    if (content.isConnected && typeof content.hidePopover === "function") {
        try {
            content.hidePopover();
        } catch {
            // Already hidden by the browser.
        }
    }
}

function showPreview(trigger: HTMLElement): void {
    const content = contentFor(trigger);
    if (content === null || !trigger.isConnected || typeof content.showPopover !== "function") return;
    if (openPreview?.trigger === trigger) return;
    closePreview();
    content.style.position = "fixed";
    content.style.inset = "auto";
    content.style.margin = "0";
    content.showPopover();
    const rect = trigger.getBoundingClientRect();
    const size = content.getBoundingClientRect();
    const position = placePreview(rect, { width: size.width, height: size.height }, {
        width: window.innerWidth,
        height: window.innerHeight,
    });
    content.style.left = `${position.left}px`;
    content.style.top = `${position.top}px`;
    openPreview = { trigger, content };
}

function schedule(trigger: HTMLElement): void {
    if (openPreview?.trigger === trigger || pendingTrigger === trigger) return;
    cancelPending();
    const raw = trigger.getAttribute(hoverPreviewConfigDomAttr);
    if (raw === null) return;
    let delay: number;
    try {
        delay = parseHoverPreviewConfiguration(raw).openDelayMs;
    } catch (error) {
        console.error?.("Invalid generated hover-preview configuration", error);
        return;
    }
    pendingTrigger = trigger;
    pendingTimer = window.setTimeout(() => {
        pendingTimer = null;
        pendingTrigger = null;
        showPreview(trigger);
    }, delay);
}

function onPointerOver(event: PointerEvent): void {
    if (!pointerTypeOpensPreview(event.pointerType)) return;
    const trigger = triggerFrom(event.target);
    if (trigger !== null) schedule(trigger);
}

function onPointerOut(event: PointerEvent): void {
    const trigger = triggerFrom(event.target);
    if (trigger === null) return;
    const next = event.relatedTarget;
    if (next instanceof Node && trigger.contains(next)) return;
    if (openPreview?.trigger === trigger || pendingTrigger === trigger) closePreview();
}

function onFocusIn(event: FocusEvent): void {
    const trigger = triggerFrom(event.target);
    if (trigger === null || !trigger.matches(":focus-visible")) return;
    cancelPending();
    showPreview(trigger);
}

function onFocusOut(event: FocusEvent): void {
    const trigger = triggerFrom(event.target);
    if (trigger !== null && (openPreview?.trigger === trigger || pendingTrigger === trigger)) closePreview();
}

function onKeyDown(event: KeyboardEvent): void {
    if (event.key === "Escape") closePreview();
}

function installHoverPreview(): void {
    if (typeof document === "undefined") return;
    document.addEventListener("pointerover", onPointerOver);
    document.addEventListener("pointerout", onPointerOut);
    document.addEventListener("focusin", onFocusIn);
    document.addEventListener("focusout", onFocusOut);
    document.addEventListener("keydown", onKeyDown);
    document.addEventListener("click", closePreview, true);
    document.addEventListener("scroll", closePreview, true);
    document.addEventListener("htmx:beforeSwap", closePreview);
    document.addEventListener("htmx:afterSwap", closePreview);
    window.addEventListener("blur", closePreview);
}

installHoverPreview();
onAppPageReady(closePreview);
