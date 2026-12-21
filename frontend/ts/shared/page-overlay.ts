import { pickerOverlayMountDomId } from "../generated/contracts";

// Shared browser mechanics only: feature adapters supply their active layer and
// isolation boundary. The highest layer owns interaction; every owner keeps the
// document locked until it releases, including when a picker covers a dialog.
//
// Anchored popups (calendars, menus) cannot live inside the layer that opened
// them without being clipped, so vendors attach them to the generated picker
// lane instead. That lane is never isolated: a popup can only be opened from a
// control that is already interactive, so it always belongs to the top layer.
export interface PageOverlayLayer {
    element: HTMLElement;
    boundary: HTMLElement;
    priority: number;
    companions?: readonly HTMLElement[];
}

export type PageOverlayDiagnostic = {
    code: "unregistered-overlay-element";
    message: string;
    element: string;
};

export type PageOverlayDiagnosticReporter = (diagnostic: PageOverlayDiagnostic) => void;

// Structural view of the DOM used by the pure isolation decision so it can be
// tested without a browser document.
// `children` and `contains` are supplied separately so HTMLElement (whose
// HTMLCollection yields Element) and test doubles share one decision.
export function overlayIsolationTargets<T>(
    boundary: T,
    allowed: readonly T[],
    lanes: readonly T[],
    childrenOf: (node: T) => readonly T[],
    contains: (ancestor: T, node: T) => boolean,
): T[] {
    const exempt = [...allowed, ...lanes];
    const blocked: T[] = [];
    const visit = (parent: T): void => {
        for (const child of childrenOf(parent)) {
            if (exempt.includes(child)) continue;
            if (exempt.some((element) => contains(child, element))) visit(child);
            else blocked.push(child);
        }
    };
    visit(boundary);
    return blocked;
}

export function describeOverlayElement(element: { tagName: string; id: string; className: unknown }): string {
    const id = element.id ? `#${element.id}` : "";
    const classes = typeof element.className === "string" && element.className.trim() !== ""
        ? `.${element.className.trim().split(/\s+/).join(".")}`
        : "";
    return `<${element.tagName.toLowerCase()}${id}${classes}>`;
}

function defaultDiagnosticReporter(diagnostic: PageOverlayDiagnostic): void {
    console.warn?.("Page overlay isolation", diagnostic);
}

let reportDiagnostic: PageOverlayDiagnosticReporter = defaultDiagnosticReporter;

export function setPageOverlayDiagnosticReporter(reporter: PageOverlayDiagnosticReporter | null): void {
    reportDiagnostic = reporter ?? defaultDiagnosticReporter;
}

const layers = new Map<object, PageOverlayLayer>();
const previousInert = new Map<HTMLElement, boolean>();
let scrollPosition: { left: number; top: number } | null = null;
let observer: MutationObserver | null = null;

// Vendor adapters pass this as their popup container (e.g. flatpickr
// `appendTo`). Absent only on documents rendered without the app layout.
export function pageOverlayPickerLane(): HTMLElement | null {
    return pickerLane();
}

function pickerLane(): HTMLElement | null {
    const lane = document.getElementById(pickerOverlayMountDomId);
    return lane instanceof HTMLElement ? lane : null;
}

// Log-only guard: a body child appearing while an overlay owns interaction is
// isolated like any background content. Name it so an anchored popup that
// bypassed the picker lane is diagnosable instead of silently unclickable.
function reportUnregisteredBodyChildren(records: readonly MutationRecord[]): void {
    const active = activeLayer();
    if (active === undefined || document.body === null) return;
    const lane = pickerLane();
    const allowed = [active.element, ...(active.companions ?? [])];
    for (const record of records) {
        if (record.target !== document.body) continue;
        for (const node of Array.from(record.addedNodes)) {
            if (!(node instanceof HTMLElement) || !node.isConnected) continue;
            if (node === lane || allowed.some((element) => node === element || node.contains(element))) continue;
            reportDiagnostic({
                code: "unregistered-overlay-element",
                message: `Element added to <body> while an overlay is active is isolated; render anchored popups in #${pickerOverlayMountDomId}`,
                element: describeOverlayElement(node),
            });
        }
    }
}

function activeLayer(): PageOverlayLayer | undefined {
    return [...layers.values()].sort((a, b) => b.priority - a.priority)[0];
}

function reconcilePageOverlays(): void {
    if (document.body === null) return;
    for (const [owner, layer] of layers) {
        if (!layer.element.isConnected || !layer.boundary.isConnected) layers.delete(owner);
    }
    const active = activeLayer();
    const blocked = new Set<HTMLElement>();
    if (active !== undefined) {
        const allowed = [active.element, ...(active.companions ?? [])].filter((element) => element.isConnected);
        const lane = pickerLane();
        const targets = overlayIsolationTargets<HTMLElement>(
            active.boundary,
            allowed,
            lane === null ? [] : [lane],
            (node) => Array.from(node.children).filter((child): child is HTMLElement => child instanceof HTMLElement),
            (ancestor, node) => ancestor.contains(node),
        );
        for (const element of targets) {
            blocked.add(element);
        }
    }

    for (const [element, wasInert] of previousInert) {
        if (!blocked.has(element)) {
            element.inert = wasInert;
            previousInert.delete(element);
        }
    }
    for (const element of blocked) {
        if (!previousInert.has(element)) previousInert.set(element, element.inert);
        element.inert = true;
    }

    if (active !== undefined && scrollPosition === null) {
        scrollPosition = { left: window.scrollX, top: window.scrollY };
        // Classes, rather than inline styles, survive Bootstrap's independent
        // body overflow cleanup and leave pre-existing inline styles untouched.
        document.documentElement.classList.add("app-page-scroll-locked");
        observer = new MutationObserver((records) => {
            reportUnregisteredBodyChildren(records);
            reconcilePageOverlays();
        });
        observer.observe(document.body, { childList: true, subtree: true });
    } else if (active === undefined && scrollPosition !== null) {
        const position = scrollPosition;
        scrollPosition = null;
        observer?.disconnect();
        observer = null;
        document.documentElement.classList.remove("app-page-scroll-locked");
        window.scrollTo({ ...position, behavior: "instant" });
    }
}

export function setPageOverlay(owner: object, layer: PageOverlayLayer | null): void {
    if (layer === null) layers.delete(owner);
    else layers.set(owner, layer);
    reconcilePageOverlays();
}

if (typeof window !== "undefined") {
    window.addEventListener("pagehide", () => {
        layers.clear();
        reconcilePageOverlays();
    });
}
