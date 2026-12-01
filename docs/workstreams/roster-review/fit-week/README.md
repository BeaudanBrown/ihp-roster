# Fit whole week · final UI mock

Open the [standalone roster](index.html) offline. **Fit whole week** is the only added control, beside Published. It starts unchecked. Enabling it fits the entire original [day-row table](../day-rows/baseline.html) in its existing panel below the week toolbar. The same DOM, 36 assignments, 14 rows, rail, start and end times, roles and empty positions remain. Only scale and scroll change. Unchecking restores the ordinary pinned rail and former horizontal offset. No modal, fit toolbar, footer or stress controls.

In fit mode, pinch or use a desktop mouse wheel over the grid to zoom around the pointer; drag to pan without snapping. Keyboard: tab into the grid, +/− to zoom, 1 for actual size, arrows to pan, Home or 0 to refit, Escape to uncheck. The rail moves with the table when panning in fit mode. No visible gesture hints by design; on a phone, names at fitted size are not reliably legible until zoomed in.

| Viewport | Seed week, 14 rows | Synthetic stress, 70 rows (verifier only) |
|---|---:|---:|
| 1024 × 768 | [86.2%](fit-1024x768.png) | [25.6%](stress-1024x768.png) |
| 768 × 640 | [65.6%](fit-768x640.png) | [18.3%](stress-768x640.png) |
| 390 × 844 | [39.5%](fit-390x844.png) | [26.7%](stress-390x844.png) |

The normal week is width-limited. The synthetic specimen repeats each day's rows five times and is height-limited. Only the verifier introduces synthetic data. The three fitted seed-week captures were visually inspected. Chromium passed all six cases: one enabled input, original rows retained, whole table inside available viewport, wheel zoom, free two-axis drag, keyboard navigation/reset and checkbox-off scroll restoration; phone touch emulation also verified pinch zoom. No live app, physical mobile browser or assistive-technology test.

Rebuild with Node and [build.cjs](build.cjs) after changing [camera.js](camera.js). Exact [browser verification](verify.cjs) invocation in this checkout:

	cd docs/workstreams/roster-review/fit-week
	FONTCONFIG_FILE=$(echo /nix/store/0qv*fontconfig-conf/etc/fonts/fonts.conf) NODE_PATH=$(echo /nix/store/*playwright-test-1.58.2/lib/node_modules) BROWSER=$(echo /nix/store/*chromium-146*/bin/chromium) /nix/store/fisi9algzl2pcxb2xfhgp2yw5mzjfdwg-nodejs-slim-24.21.0/bin/node verify.cjs
