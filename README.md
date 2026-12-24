# Bepis

Bepis is an IHP roster, leave, timesheet, export, and venue-operations app.
Start with `AGENTS.md`; before editing a subsystem, read its nearest local
`AGENTS.md` and README/SPEC.

## Repository Map

- `Application/Schema.sql` — canonical fresh-database schema
- `Application/Migration/` — deployed database upgrade paths
- `Application/Helper/` — shared application services and helpers
- `Web/Types.hs`, `Web/Routes.hs`, `Web/FrontController.hs` — web wiring
- `Web/Controller/` — controllers
- `Web/View/` — HSX views and layout
- `frontend/ts/` — authored browser TypeScript
- `frontend/ts/generated/` — backend-generated TypeScript contracts
- `static/` — checked-in generated JS, CSS, and vendor assets
- `Test/` — Hspec tests
- `e2e/` — Playwright tests
- `Config/nix/` — development, verification, and deployment configuration
- `docs/` — retention policy, architecture, ADRs, workstreams, and archive
- `specs/` — cross-cutting product, domain, compliance, and acceptance intent

## Commands

Run commands through the project environment:

```bash
# Before each commit, before merging, and checker self-tests
bash ./bin/in-env verify-changed
bash ./bin/in-env verify-full
bash ./bin/in-env verify-tooling

# Focused gates
bash ./bin/in-env typecheck
bash ./bin/in-env hspec-test
bash ./bin/in-env e2e
bash ./bin/in-env e2e-typecheck
bash ./bin/in-env lint
bash ./bin/in-env format
bash ./bin/in-env documentation-repository-check

# Frontend generation and checks
bash ./bin/in-env frontend-build
bash ./bin/in-env frontend-check
bash ./bin/in-env frontend-contracts-check
bash ./bin/in-env frontend-surface-adapters-check
bash ./bin/in-env typed-contract-authority-check
bash ./bin/in-env frontend-watch
bash ./bin/in-env generated-code-sync

# Schema-derived types
bash ./bin/in-env regen-types

# Clean production app-library build evidence
bash ./bin/in-env production-build-profile --cores 12
```

`verify-changed` always runs the quick repository checks, then the slower ones
that `Config/nix/verify-changed.tsv` selects for the paths that differ from
`origin/staging`. `verify-tooling` runs synthetic checker and harness self-tests,
optionally only the named groups. `verify-full` is the unconditional serial
repository-authority gate: quick checks, core Haskell (typecheck, complete Hspec,
Weeder), generated/frontend checks, production inspection/deployment, then
complete eight-shard Playwright.
Local subsystem docs list narrower commands and test-selection rules.

`frontend-check` runs contract drift, strict frontend and Playwright TypeScript
validation including unused-code checks, frontend unit/DOM tests, and generated
JS drift. `e2e-typecheck` is the focused static Playwright authority; browser
execution remains owned by `e2e`.
Fingerprinted per-worktree
verification caches retain successful compilation dependencies but never omit a
validation subject. `dev-start` and
`just dev` first use content fingerprints to generate only stale schema-derived
Haskell types, frontend contracts, Haskell Surface adapters, and JavaScript, then
run one workspace-owned generated watcher plus the frontend asset watcher.
Focused Haskell commands use the same fast schema/compiler provenance marker, so
ignored `build/Generated/` output cannot survive a branch switch unnoticed.
Foreground observability is opt-in via `IHP_ROSTER_DEV_OBSERVABILITY=1`;
`dev-stop` cleans up detached dev processes. There is no Vite dev server or true
HMR requirement. Contract-source edits regenerate both Haskell adapters and
`frontend/ts/generated/contracts.ts`; the asset watcher then rebundles dependent
JS. `generated-code-sync` (or `just regen-all`) unconditionally regenerates all
code. Frontend unit tests and Playwright E2E are not pre-commit hooks; the
tracked pre-commit hook only guards generated JS drift. Production/live NixOS
runtime serves checked-in generated static JS and does not require
Node/esbuild/TypeScript/frontend test tooling.

`verify-changed` and `verify-full` include `devenv-script-freshness-check`, ensuring
registered commands execute current checkout sources rather than stale snapshots.

## Development

```bash
bash ./bin/in-env dev-start
bash ./bin/in-env dev-wait
bash ./bin/in-env dev-workspace-info
bash ./bin/in-env dev-stop
bash ./bin/in-env dev-db-reset
bash ./bin/in-env seed-dev app
bash ./bin/in-env psql -d app
```

`just dev` runs foreground development. `just ddev` is the explicit public
Stripe-test mode: it opens `https://dev.bepis.lol` with `dev-tunnel`, creates a
temporary webhook endpoint at the application's single pinned Stripe API
version, and runs the app in the foreground with that public origin for Checkout
and email links. Epic worktree provisioning links the primary checkout's local
`.ghci` and `.env` when present, without copying their contents or replacing
existing worktree configuration; missing primary configuration does not block
provisioning. Routine workspace setup uses validated registry identity resolution
without expensive process, resource, or HLS inspection; explicit
`epic-worktree inspect` retains those diagnostics. `ddev` deletes the endpoint
on exit, requires a valid local Stripe test
configuration, and exposes the current workspace until Ctrl-C. Foreground
development does not open a browser by default; set `IHP_BROWSER` to an explicit
browser command to opt in. `just db` ensures and hot-resets the workspace database;
`just seed-dev` performs that reset itself before loading complete development
fixtures, so combining them is redundant. Both serialize maintenance, preserve
the running IHP/GHCi process, and wait for one reconnected durable listener before
returning. Long-lived development processes inherit the workspace's equal-weight
cgroup slice.
A plain Git worktree can run `verify-changed` without an epic or runtime
reservation. `dev-start` reserves stable, isolated ports on first use; each
worktree has its own managed PostgreSQL directory and socket. Inspect an
assignment with `dev-workspace-info --json`. Stop a stack before removing its
worktree. A later allocation can reclaim a removed worktree’s ports only when
its runtime is demonstrably gone; it never removes PostgreSQL data.

Epic metadata is only required for epic workflow commands. Owners upgrading an
existing checkout group should follow the
[worktree registry cutover](docs/runbooks/worktree-runtime-cutover.md) before
starting services with the new tooling.

Bepis is live. Schema changes require both `Application/Schema.sql` and a safe
IHP migration under `Application/Migration/`. Local `make db` resets development
data and is not a production/staging upgrade path. Use the advisory
[migration rehearsal runbook](docs/runbooks/migration-rehearsal.md) to verify a
named deployed predecessor through the pinned IHP runner before final
production-clone staging acceptance.

### Development credentials

`secretspec.toml` declares the development settings that hold credentials; it
never contains values. Run commands through `sec`, for example `sec just dev`,
and use `sec check` to see which settings are present without printing them.
Operators' values come from their vault (`sec set XERO_CLIENT_ID ...`). Agents
get mocks, or sandbox credentials the operator has placed outside the workspace.

The app also runs without `sec`; Xero is then simply not configured. `.envrc`
loads `.env` afterwards, so remove a setting from `.env` once `sec` supplies it.
Staging and production keep using their NixOS environment files.

To connect a worktree to a Xero demo company, register
`http://localhost:7999/XeroOAuthCallback` on the development app once and use it as
`XERO_REDIRECT_URI`. Run `just xero-connect` beside the running app, then connect
from the Xero page at `http://localhost:<app port>`. It passes one callback to that
worktree and stops. From another machine, forward both 7999 and the app port. Each
worktree has its own database, so each needs its own sign-in.

## Generated Boundaries

Do not hand-edit generated browser output under `static/app*.js` or generated
contracts under `frontend/ts/generated/`. Use the frontend commands above and
follow `frontend/AGENTS.md` and `static/AGENTS.md`. Runtime assets are local and
loaded through `assetPath`.

Generated screenshots, raw profiles, reports, databases, and build outputs stay
in ignored runtime/output locations. Reviewed bounded machine-readable baselines
consumed by deterministic regression tooling live beside that tooling under
`Config/nix/baselines/`; disposable analysis belongs under `.pi/tmp/`.

## Documentation And Work

- `docs/README.md` — documentation retention model
- `docs/architecture/README.md` — subsystem boundaries and queries
- `docs/adr/README.md` — durable decisions
- `docs/workstreams/` — unresolved design linked to GitHub issues
- `docs/runbooks/production-build-profiling.md` — safe NAS/grill build profiling
- `docs/runbooks/migration-rehearsal.md` — advisory CI/operator upgrade evidence
- GitHub Issues — only live implementation router and status tracker

## License

Apache License 2.0. See [LICENSE](./LICENSE) and
[THIRD_PARTY_NOTICES.md](./THIRD_PARTY_NOTICES.md).
