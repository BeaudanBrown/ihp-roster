import { parseHoverPreviewConfiguration, pointerTypeOpensPreview } from "../hover-preview/configuration";
import { placePreview } from "../hover-preview/placement";
import { assertDeepEqual, assertEqual, assertThrows, test } from "./harness";

test("hover preview parses exact generated configuration and rejects malformed values", () => {
    assertDeepEqual(parseHoverPreviewConfiguration('{"openDelayMs":250}'), { openDelayMs: 250 });
    assertThrows(() => parseHoverPreviewConfiguration('{"openDelayMs":-1}'), "out of range");
    assertThrows(() => parseHoverPreviewConfiguration('{"openDelayMs":9999}'), "out of range");
    assertThrows(() => parseHoverPreviewConfiguration('{"openDelayMs":"250"}'), "Invalid HoverPreviewConfig");
    assertThrows(() => parseHoverPreviewConfiguration('{"openDelayMs":250,"extra":1}'), "Invalid HoverPreviewConfig");
});

test("hover preview ignores touch pointers", () => {
    assertEqual(pointerTypeOpensPreview("mouse"), true);
    assertEqual(pointerTypeOpensPreview("pen"), true);
    assertEqual(pointerTypeOpensPreview("touch"), false);
    assertEqual(pointerTypeOpensPreview(""), false);
});

test("hover preview places below the trigger, flips above when cramped, and clamps horizontally", () => {
    const viewport = { width: 800, height: 600 };
    const size = { width: 200, height: 100 };
    assertDeepEqual(placePreview({ left: 50, top: 100, right: 70, bottom: 120 }, size, viewport), { left: 50, top: 126 });
    assertDeepEqual(placePreview({ left: 50, top: 540, right: 70, bottom: 560 }, size, viewport), { left: 50, top: 434 });
    assertDeepEqual(placePreview({ left: 760, top: 100, right: 780, bottom: 120 }, size, viewport), { left: 592, top: 126 });
    assertDeepEqual(placePreview({ left: 0, top: 10, right: 20, bottom: 30 }, { width: 200, height: 590 }, viewport), { left: 8, top: 36 });
});
