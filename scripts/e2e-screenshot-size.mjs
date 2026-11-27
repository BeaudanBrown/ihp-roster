import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import path from "node:path";

// Model providers reject images with a side over 3000 px, and a rejected image
// permanently breaks the conversation that opens it. Playwright screenshots are
// CSS size x deviceScaleFactor (4 on galaxy-s9-plus), so e2e code must capture
// through the helpers in e2e/support/screenshots.ts (CSS scale, sliced at
// 2000 px). This lexical policy forbids every other screenshot path under e2e/.
const args = process.argv.slice(2);
const rootIndex = args.indexOf("--root");
const root = path.resolve(rootIndex >= 0 ? args[rootIndex + 1] : process.cwd());
const helperFile = "e2e/support/screenshots.ts";
const sourceExtension = /\.(?:[cm]?[jt]s|[jt]sx)$/;
const helperCallers = ["capturePage"];
const maxSideLimit = 2000;
const failures = [];

function walk(relativeDirectory) {
  const absoluteDirectory = path.join(root, relativeDirectory);
  if (!existsSync(absoluteDirectory)) return [];
  return readdirSync(absoluteDirectory).sort().flatMap((name) => {
    const relativePath = path.posix.join(relativeDirectory, name);
    return statSync(path.join(root, relativePath)).isDirectory() ? walk(relativePath) : [relativePath];
  });
}

function report(file, line, reason) {
  failures.push(`${file}:${line}: ${reason}`);
}

// Blanks comments (keeping offsets and newlines) so prose cannot trigger or
// hide a finding. Strings and templates are kept: a hit inside one fails safe.
function withoutComments(source) {
  let output = "";
  let quote = null;
  for (let index = 0; index < source.length; index += 1) {
    const char = source[index];
    const next = source[index + 1];
    if (quote !== null) {
      output += char;
      if (char === "\\") {
        output += next ?? "";
        index += 1;
      } else if (char === quote) {
        quote = null;
      }
    } else if (char === "/" && next === "/") {
      while (index < source.length && source[index] !== "\n") {
        output += " ";
        index += 1;
      }
      index -= 1;
    } else if (char === "/" && next === "*") {
      const end = source.indexOf("*/", index + 2);
      const stop = end < 0 ? source.length : end + 2;
      output += source.slice(index, stop).replace(/[^\n]/g, " ");
      index = stop - 1;
    } else {
      if (char === '"' || char === "'" || char === "`") quote = char;
      output += char;
    }
  }
  return output;
}

function lineOf(source, offset) {
  return source.slice(0, offset).split("\n").length;
}

// The name of the call whose argument list contains offset, or null.
function enclosingCall(source, offset) {
  let depth = 0;
  for (let index = offset - 1; index >= 0; index -= 1) {
    const char = source[index];
    if (char === ")") depth += 1;
    else if (char === "(") {
      if (depth === 0) return source.slice(0, index).match(/([A-Za-z_$][\w$]*)\s*$/)?.[1] ?? null;
      depth -= 1;
    }
  }
  return null;
}

const files = walk("e2e").filter((file) => sourceExtension.test(file) && file !== helperFile);
for (const file of files) {
  const source = withoutComments(readFileSync(path.join(root, file), "utf8"));
  for (const match of source.matchAll(/\.\s*screenshot(?![\w$-])|\[\s*["'`]screenshot["'`]\s*\]/g)) {
    report(file, lineOf(source, match.index), "direct .screenshot is forbidden; use capturePage/captureElement from e2e/support/screenshots.ts (CSS size, sliced at " + maxSideLimit + " px)");
  }
  for (const match of source.matchAll(/\bfullPage\b/g)) {
    if (!helperCallers.includes(enclosingCall(source, match.index))) {
      report(file, lineOf(source, match.index), "fullPage outside capturePage is forbidden; use capturePage(page, path, { fullPage: true })");
    }
  }
}

if (!existsSync(path.join(root, helperFile))) {
  report(helperFile, 1, "screenshot helper is missing");
} else {
  const helper = readFileSync(path.join(root, helperFile), "utf8");
  const cap = Number(helper.match(/MAX_SCREENSHOT_SIDE\s*=\s*(\d+)/)?.[1]);
  if (!(cap > 0 && cap <= maxSideLimit)) report(helperFile, 1, `MAX_SCREENSHOT_SIDE must be a number no greater than ${maxSideLimit}`);
  if (!/scale:\s*["']css["']/.test(helper)) report(helperFile, 1, "captures must use scale: 'css' so deviceScaleFactor cannot enlarge images");
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`e2e-screenshot-size: ${failure}`);
  process.exitCode = 1;
} else {
  console.log(`e2e-screenshot-size: ok (${files.length} e2e files use only the capped screenshot helpers)`);
}
