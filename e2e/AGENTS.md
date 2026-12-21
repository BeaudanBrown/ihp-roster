# Playwright E2E Agent Guide

## Commands

Use the repository wrapper; it selects pinned Playwright and isolated runtime
state. Do not use bare `npx playwright`.

```bash
bash ./bin/in-env e2e
bash ./bin/in-env e2e-fast
bash ./bin/in-env e2e-typecheck
bash ./bin/in-env e2e-typecheck-test
bash ./bin/in-env e2e-support-import-check
bash ./bin/in-env e2e-screenshot-size-check
bash ./bin/in-env e2e e2e/auth.spec.ts --project=desktop-chromium --reporter=line
bash ./bin/in-env e2e --list
bash ./bin/in-env env PLAYWRIGHT_RETRIES=0 e2e e2e/auth.spec.ts
bash ./bin/in-env e2e-report
bash ./bin/in-env screenshot-page /RosterWeeks output/check.png --selector '#roster-week-shell'
bash ./bin/in-env pwcli --help
```

`e2e-typecheck` strictly checks the config, helpers, and specs with pinned Nix
TypeScript, Playwright, and Node declarations; its synthetic checker fixture is
owned by `e2e-typecheck-test`. The typecheck also enforces focused support-module
imports through `e2e-support-import-check`. `e2e` is the complete gate;
`e2e-fast` runs each source behavior on desktop and the canonical Pixel profile.
Focused/interactive runs default to one shard;
complete runs use isolated app/database shards. Do not treat a focused or fast
run as complete evidence. `--help` and `--list` start no tooling/runtime services.
Use `--reporter=line` for focused feedback without an HTML-report merge; default
runs retain durable HTML reports. GHC checks shared executable outputs each run,
then copies private runtime images rather than relinking unchanged executables.
Each shard also owns a fresh Playwright transform cache under its native run
state: parallel writers must not share Playwright's non-atomic cache files.
Failure retention and successful disposal follow the existing run owner.
`E2E_SERVER_MODE=dev e2e ...` uses GHCi with the same test-only entrypoint,
not the ordinary development server; it does not provide IDE hot reload.

Managed E2E owns disposable native PostgreSQL/runtime state. Inspect it through
`e2e-runtime` and `e2e-postgres`; never infer sockets, ports, database names, or
precreate managed roots. External mode requires an explicit mode/socket pair and
refuses destructive lifecycle operations. The shell owner stops owned children
with bounded escalation before disposing each shard database; no browser-level
row-cleanup SQL duplicates that ownership. Failure artifacts are copied under
`.devenv/e2e/`; use dry-run-first cleanup commands.

## Writing Tests

Put `*.spec.ts` under `e2e/`. Import the narrowest owner under `e2e/support/`:

- `runtime.ts` — unique values, startup navigation, and live recovery
- `session.ts` — cached and fresh ordinary login sessions
- `database.ts` — generic SQL execution only
- `mail.ts` — recipient-scoped MailHog matching and message parsing
- `passkeys.ts` — virtual authenticators, registration, and privileged sessions
- `roster.ts` — roster setup, fixture reset, dialogs, rows, and shifts
- `timesheets.ts` and `profile.ts` — their focused settings/profile workflows
- `responsive.ts` — navigation and viewport geometry assertions
- `exports.ts` — report navigation, downloads, and CSV parsing
- `screenshots.ts` — the only capture path: CSS-scale screenshots sliced under 2000 px (see Screenshots)
- `xero.ts` — native per-example Xero venue/provider fixtures and scoped job cleanup

Shared session state belongs only to `session.ts`; live recovery belongs only to
`runtime.ts`. Import modules directly—never add an index, compatibility facade,
or cross-domain helper collection.

Picker helpers such as `setFlatpickrDate` set values programmatically and cannot
prove a popup is clickable. When a change can affect overlay layering, select
at least one value through real clicks on the opened popup.

Wait for the destination shell as well as the URL. Assert concrete outcomes,
not sleeps: never use `page.waitForTimeout` to settle normal flows. Prefer stable
IDs/data attributes and behavior over Bootstrap classes, broad body text, or
pixel-perfect screenshots. Use `E2E_TIMEOUT` names; do not add numeric timeout
literals to specs/helpers.

For HTMX, assert shell/fragment changes and navigation behavior. For
`FrontendSurface`, assert generated mount config, subscriptions/request headers,
semantic refetch/resync, and the exact protection behavior affected by the
change; do not rely on deprecated client-ID DOM state.

## Screenshots

Capture only through `e2e/support/screenshots.ts` (`capturePage`,
`captureElement`, `attachScreenshots`); never call `.screenshot()` or pass
`fullPage` yourself. Model providers reject images with a side over 3000 px, and
a rejected image permanently breaks the conversation that opens it. Raw
screenshots are CSS size × `deviceScaleFactor`: `galaxy-s9-plus` uses 4, so a
360 px page full-page capture reached 1440×6108. The helpers always use CSS
scale and write pictures taller or wider than 2000 px as row-major slices
`<name>-1.png`, `<name>-2.png`, …; they return every written path.
`e2e-screenshot-size-check` (run by `e2e-typecheck` and `verify-fast`, self-tested in
`verify-tooling`) rejects direct captures under `e2e/`.

Read an image's PNG header (big-endian width/height at byte offsets 16 and 20)
and confirm both sides are at most 1500 px before viewing it. Prefer asserting
geometry over looking at pictures.

## Fixtures And Isolation

Fixtures live in `e2e/fixtures/seed.sql`, use fixed UUIDs and idempotent inserts,
and prefix dynamic emails/identifiers with `e2e-`. Use `uniqueE2EValue` for
worker-visible dynamic values. Every spec file must work in a separate shard DB
and must not rely on test order or shared mutation state.

Seeded ordinary users are `e2e-test@example.com`, `e2e-admin@example.com`, and
`e2e-worker@example.com`, with password `test-password-123`. Auth fixtures also
need venue config and memberships. Keep fixed-row mutations resettable at seed
start; clean dependent rows before users. Never clear shared MailHog globally—
match a unique recipient.

Do not weaken canonical wage/payroll fixture completeness or cross-venue
separation to simplify a test. Xero browser scenarios use `Test/E2EXero.hs`
through the test-only app/worker entrypoints: a closed local client, independent
per-example venues, and the shared sealed-payroll builder. Never restore real
provider fallback or repair credentials without that boundary. HTTP/provider
contracts and approval integrity belong in Hspec; browsers own interaction and
cross-process publication. Real external API probes are diagnostics, not CI
or production authority.

## Browser Exploration And Responsive Work

Use the stateful Playwright Agent CLI for exploration: start with
`pi-playwright doctor`, then the project `pwcli` adapter. Confirm
`dev-workspace-info --json`, seed only local development data, and use role auth
helpers. Never browse production/customer data or commit browser profiles,
storage state, traces, or exploratory artifacts. Convert useful flows into
normal deterministic specs.

Desktop, canonical mobile, narrow Android, and tablet projects protect different
layout/input behavior. Use `@canonical-mobile` only for device-independent
assertions; keep overflow, breakpoint, touch, wheel, snapping, and dialog-fit
checks profile-sensitive. Use structural assertions first and `screenshot-page`
for ad hoc visual diagnosis.

## Verification And Diagnosis

Before blaming Playwright, inspect `e2e-runtime runs`, its run log, and
`e2e-postgres status`. Distinguish app/test failures from startup/runtime
infrastructure failures. Run the focused file while iterating, then the required
fast or complete tier. Use profile commands only for performance investigations;
profile outputs are evidence, not regression gates.
