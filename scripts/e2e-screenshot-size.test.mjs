import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawnSync } from "node:child_process";
import test from "node:test";
import { fileURLToPath } from "node:url";

const policyScript = fileURLToPath(new URL("./e2e-screenshot-size.mjs", import.meta.url));
const helper = `export const MAX_SCREENSHOT_SIDE = 2000;
const shot = { scale: 'css' };
`;

function runPolicy(files, { withHelper = true } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bepis-e2e-screenshot-size-"));
  try {
    const all = withHelper ? { "e2e/support/screenshots.ts": helper, ...files } : files;
    for (const [relativePath, source] of Object.entries(all)) {
      const target = path.join(root, relativePath);
      fs.mkdirSync(path.dirname(target), { recursive: true });
      fs.writeFileSync(target, source);
    }
    return spawnSync(process.execPath, [policyScript, "--root", root], { encoding: "utf8" });
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
}

function assertRejected(files, pattern, options) {
  const result = runPolicy(files, options);
  assert.notEqual(result.status, 0, result.stdout);
  assert.match(result.stderr, pattern);
}

test("rejects direct page.screenshot", () => {
  assertRejected({ "e2e/a.spec.ts": "await page.screenshot({ path: 'a.png' });" }, /e2e\/a\.spec\.ts:1: direct \.screenshot/);
});

test("rejects direct locator.screenshot, including optional chaining and bracket access", () => {
  assertRejected({ "e2e/a.spec.ts": "await page.locator('#x').screenshot();" }, /direct \.screenshot/);
  assertRejected({ "e2e/a.spec.ts": "await maybe?.screenshot();" }, /direct \.screenshot/);
  assertRejected({ "e2e/a.spec.ts": "await page['screenshot']();" }, /direct \.screenshot/);
});

test("rejects fullPage: true passed to anything but capturePage", () => {
  assertRejected({ "e2e/a.spec.ts": "await attach({ fullPage: true });" }, /fullPage outside capturePage/);
  assertRejected({ "e2e/a.spec.ts": "const options = { fullPage: true };" }, /fullPage outside capturePage/);
});

test("rejects violations in helper modules and diagnostics, not only specs", () => {
  assertRejected({ "e2e/roster-mobile-diagnostics.ts": "body: await page.screenshot({ fullPage: true })" }, /roster-mobile-diagnostics\.ts:1/);
  assertRejected({ "e2e/screenshot-page.mjs": "await page.screenshot({ path });" }, /screenshot-page\.mjs:1/);
});

test("finds a violation after a glob string that looks like a comment opener", () => {
  assertRejected({ "e2e/a.spec.ts": "const glob = 'e2e/**/*.ts';\nawait page.screenshot();" }, /a\.spec\.ts:2: direct/);
});

test("rejects a helper without CSS scale or with an oversized cap", () => {
  assertRejected({ "e2e/support/screenshots.ts": "export const MAX_SCREENSHOT_SIDE = 2000;" }, /scale: 'css'/, { withHelper: false });
  assertRejected({ "e2e/support/screenshots.ts": "export const MAX_SCREENSHOT_SIDE = 3000; const s = { scale: 'css' };" }, /MAX_SCREENSHOT_SIDE/, { withHelper: false });
  assertRejected({}, /helper is missing/, { withHelper: false });
});

test("accepts capture through the helpers", () => {
  const result = runPolicy({
    "e2e/a.spec.ts": `import { attachScreenshots, captureElement, capturePage } from './support/screenshots';
await attachScreenshots(testInfo, 'Board', await capturePage(page, testInfo.outputPath('board.png'), { fullPage: true }));
await captureElement(page.locator('#x'), testInfo.outputPath('x.png'));
`,
  });
  assert.equal(result.status, 0, result.stderr);
});

test("ignores comments and non-e2e sources", () => {
  const result = runPolicy({
    "e2e/a.spec.ts": "// page.screenshot({ fullPage: true })\n/* locator.screenshot() */\nconst url = 'http://example.test'; const x = 1;",
    "frontend/ts/b.ts": "page.screenshot({ fullPage: true });",
  });
  assert.equal(result.status, 0, result.stderr);
});
