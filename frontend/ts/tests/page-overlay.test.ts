import { describeOverlayElement, overlayIsolationTargets } from "../shared/page-overlay";
import { assertDeepEqual, assertEqual, test } from "./harness";
import { MiniElement } from "./mini-dom";

function body() {
    const root = new MiniElement({}, "body");
    const shell = root.append(new MiniElement({}, "app-shell"));
    const main = shell.append(new MiniElement({}, "main"));
    const panel = shell.append(new MiniElement({}, "panel"));
    const dialogMount = root.append(new MiniElement({}, "dialog-overlay-mount"));
    const dialog = dialogMount.append(new MiniElement({}, "dialog"));
    const backdrop = dialogMount.append(new MiniElement({}, "dialog-backdrop"));
    const pickerLane = root.append(new MiniElement({}, "picker-overlay-mount"));
    const calendar = pickerLane.append(new MiniElement({}, "calendar"));
    const stray = root.append(new MiniElement({}, "vendor-popup"));
    return { root, shell, main, panel, dialogMount, dialog, backdrop, pickerLane, calendar, stray };
}

const ids = (elements: readonly MiniElement[]) => elements.map((element) => element.id);
const childrenOf = (node: MiniElement) => node.children;
const contains = (ancestor: MiniElement, node: MiniElement) => ancestor.contains(node);

test("page overlay isolation keeps the picker lane usable above an active dialog", () => {
    const dom = body();
    const blocked = overlayIsolationTargets(dom.root, [dom.dialog, dom.backdrop], [dom.pickerLane], childrenOf, contains);
    assertDeepEqual(ids(blocked), ["app-shell", "vendor-popup"]);
    assertEqual(blocked.includes(dom.pickerLane), false);
    assertEqual(blocked.includes(dom.calendar), false);
});

test("page overlay isolation keeps the picker lane usable above a nested shelf", () => {
    const dom = body();
    const blocked = overlayIsolationTargets(dom.root, [dom.panel], [dom.pickerLane], childrenOf, contains);
    assertDeepEqual(ids(blocked), ["main", "dialog-overlay-mount", "vendor-popup"]);
});

test("page overlay isolation without a picker lane isolates every unregistered body child", () => {
    const dom = body();
    const blocked = overlayIsolationTargets(dom.root, [dom.dialog, dom.backdrop], [], childrenOf, contains);
    assertDeepEqual(ids(blocked), ["app-shell", "picker-overlay-mount", "vendor-popup"]);
});

test("page overlay diagnostics name stray elements by tag, id and classes", () => {
    assertEqual(describeOverlayElement({ tagName: "DIV", id: "", className: " flatpickr-calendar  open " }), "<div.flatpickr-calendar.open>");
    assertEqual(describeOverlayElement({ tagName: "UL", id: "menu", className: "" }), "<ul#menu>");
    assertEqual(describeOverlayElement({ tagName: "svg", id: "", className: { baseVal: "icon" } }), "<svg>");
});
