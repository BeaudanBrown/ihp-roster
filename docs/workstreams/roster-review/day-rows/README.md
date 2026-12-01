# Day rows · second review

[Portable six-capture gallery](gallery.html) · [Baseline HTML](baseline.html) · [Compact concept](compact.html). The gallery embeds the PNGs. The live mocks use stylesheets relative to this checkout. End times on, wages hidden, neutral display scale, published Front of House. No day-column layout or tablet/laptop day jump.

| Viewport | Baseline: rail / usable / visible lanes | Concept: rail / usable / visible lanes |
|---|---:|---:|
| 1024 × 768 | 178 / 812 px / 2.51 | 85 / 906 px / 3 |
| 768 × 640 | 156 / 584 px / 1.81 | 85 / 655 px / 3 |
| 390 × 844 | 86 / 268 px / 1 | 69 / 285 px / 1.78 |

Measured at the first scroll position in Chromium; usable width excludes the day rail. Baseline lane width 323 / 323 / 268 px; compact 302 / 218 / 160 px. At 768 px the prototype exposes Late without panning, but 49 px rows instead of 30 px mean only Mon–Wed fit completely versus Mon–Fri. Try both “who closes Wednesday?” and “compare Saturday and Sunday” before choosing a density. On phone the selector scrolls vertically to the chosen day; the pinned date rail stays while the slot grid pans independently.

[Fixture projection](fixture.json): row and slot indices zero-based; 14 rows, 42 positions, 36 assignments, 6 empty positions. Thursday row 0 contains only Mid; row 1 contains all three lanes. The projection uses the same seed/week/pay-matrix override as the [previous reconstruction](../render-notes.md) and the fixture's 330-minute shift duration. Names are full seed labels. Header controls are visual references; badges, conflicts, wages, live navigation, edits, and snap behavior are not tested. This is not a runtime seed-dev capture.

[Capture/check script](render.cjs): run with Node and Playwright in the checkout; optional BROWSER selects a Chromium executable. All six runs checked page overflow, rail anchoring and rail alignment at Sunday. Phone jump-to-Sunday checked after scrolling settled; larger-view selectors confirmed hidden. All six screenshots visually inspected.
