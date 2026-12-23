# IHP Roster Agent Guidelines

Keep this file project-wide. Read the nearest local `AGENTS.md` before changing
a subsystem; local files own editing patterns and focused verification.

## Sources Of Truth

When sources disagree, use this order:

1. Current code, `Application/Schema.sql`, generated types, migrations, and
   passing tests describe implemented behavior.
2. Subsystem-local `README.md`, `SPEC.md`, and `AGENTS.md` provide navigation
   and retained contracts beside the code they govern.
3. `specs/` holds cross-cutting product, domain, compliance, and acceptance
   intent.
4. `docs/workstreams/` holds unresolved future or partial design.
5. `docs/adr/` records durable decisions and supersessions.
6. GitHub Issues is the live implementation graph and status tracker.
7. `docs/archive/` is historical context only.

Start with the active GitHub issue and its native relationships, then read the
nearest local agent notes and subsystem README/SPEC. Read a workstream only for
future-facing work and an archive only when the issue or workstream links it.
Follow `docs/README.md` when retaining, moving, or removing prose; never create a
parallel Markdown task tracker.

## Epic Worktree Delegation

Delegation and work selection are explicit user decisions. When provisioning a
new epic worktree, derive a unique one- or two-word lowercase kebab-case name
from the epic goal and pass it as `--name` (for example,
`--name public-holidays`); do not use a generic numeric-only worktree name. In
a checkout with `.bepis-epic-worktree.json`, first run:

```bash
bash ./bin/in-env epic-worktree orient
```

A user may delegate one issue, an ordered set of issues, or an entire epic;
respect that scope and all approval boundaries imposed by the agent harness.
Do not silently broaden scope to repair unrelated failures. Pause for material
product ambiguity, conflicting contracts, destructive or customer-data-risking
work, consequential architectural choices, unavailable credentials, or blocking
infrastructure failures.

Present the ready/active/blocked frontier, select the most appropriate ready
issue, and begin it without waiting for routine confirmation. Continue through
implementation, verification, commit, issue closure, refreshed orientation, and
the next most appropriate ready issue by default. Stop for user input when the
user has asked to retain control of selection or progression, when interrupted
work must be resolved, when the parent epic is closed, or when an important or
unexpected technical/product decision needs user judgment. Do not treat labels
or assignments as locks, but respect native blockers and avoid duplicating active
work. Prefer unassigned ready work; before starting an assigned issue, inspect its
activity and proceed only when another actor is not actively implementing it.
Synchronization, integration, epic closure, and cleanup remain separate approval
boundaries.

Run commands through the current worktree's `bin/in-env`. Before runtime E2E in
a sibling checkout, confirm `dev-workspace-info --json` reports its expected
path and slot. After explicit synchronization approval for an unpushed completed
epic, prefer `epic-worktree-manage sync --strategy rebase --apply`, verify it,
then obtain separate integration approval before
`integrate --mode ff-only --approve`; do not combine integration, epic closure,
or cleanup.

## Product And Framework

Customer-facing copy says **Bepis**. IHP remains correct for framework
references; `ihp-roster` remains correct for repository and internal operations
names.

Before controller, view, form, database, auth, validation, or HSX work, read the
relevant IHP guide. Prefer the sibling checkout:

- guide: `../ihp/Guide/*.markdown`
- source: `../ihp/ihp/IHP/`
- generated application types: `build/Generated/Types.hs`

If `../ihp` is absent, locate the read-only Nix source with
`bash ./bin/in-env env | rg '^(IHP|IHP_LIB|IHP_DEV_CHECKOUT)='` and
`readlink -f "$IHP"/*`. Never edit Nix store files.

## Cross-Cutting Safety

Venue business authority comes from `venue_memberships`, not `users`. Founder
support authority is platform-level `users.platform_role = 'super_admin'` and
must remain separate from venue roles. Ordinary access stays scoped through the
current venue membership; support mode has a real current venue and no current
venue membership.

Bepis is live. Preserve customer data. Every schema-affecting change needs both
`Application/Schema.sql` and a customer-data-preserving upgrade path under
`Application/Migration/`, unless the issue explicitly records why no deployed
change is needed. Dropping data, columns, tables, or enum values requires an
explicit issue, operator runbook, backup/restore plan, and rollback/recovery
notes. Local `make db` resets development data and is never a deployment
strategy. Read `Application/AGENTS.md` and `Application/Migration/README.md`
before schema work.

Generated files must be changed through their owners. App JavaScript is authored
under `frontend/ts/`; checked-in `static/app*.js` is generated. Backend-owned
contracts generate `frontend/ts/generated/`. Read `frontend/AGENTS.md` and
`static/AGENTS.md` before frontend or asset changes. Do not add external CDN
runtime assets.

Authenticated navigation is owned by `Web/View/Layout.hs`; its order is
`roster`, `profile`, `timesheets`, `unavailability`, `xero`, `billing`, `admin`,
`support`, `logout`. Detailed controller, view, interaction, live-update, CSS,
Hspec, and Playwright rules belong to their local docs.

## Verification

Run commands through `bash ./bin/in-env <command>` unless already inside the
devenv shell.

- **While editing Haskell:** `typecheck` (app, scripts and tests, with the warning
  policy as errors), then `hspec-test --match "<describe text>"`.
- **Before every commit:** `verify-changed`. It checks everything that differs from
  `origin/staging`, using the rules in `Config/nix/verify-changed.tsv`, and stops
  at the first failure. Fix that, rerun the command it prints, then rerun
  `verify-changed`. `--list` shows the selection without running it.
- **Before merging finished work into `staging`:** `verify-full`, the only gate
  that runs the complete browser suite. Also run `verify-tooling` when
  `verify-changed` says so. Changes to Markdown alone need only `verify-changed`.
- **If `staging` moved meanwhile:** bring it in and run `verify-changed` on the
  result. Rerun `verify-full` only after merge conflicts or when both sides
  changed the same files.

When `verify-changed` says no rule matches a path, add a row naming the checks
that path needs. Use `-` only when no check applies, with a comment saying why.
When a check starts reading new files, update its rows: nothing else notices.

`verify-changed` does not run browser tests except spec files you edited. For page,
style or frontend changes, choose affected specs yourself: `e2e e2e/<name>.spec.ts`.
Schema and migration work also needs the checks in `Application/Migration/README.md`.

Do not start several outer `bin/in-env` entries at once: they race on generated
`.devenv` files. Run compiler, Hspec, E2E, generator, formatter, database and
`verify-*` commands one at a time; `hspec-test` and `e2e` already use many cores.
Before runtime E2E, validate worktree identity.

Other commands: `frontend-check`, `lint`, `format <paths>` (without paths it
reformats the whole repository), `hspec-coverage`, and `weeder-check` (dead code
against `Config/nix/weeder-baseline.tsv`). Keep Weeder roots category-narrow and
reason-bearing; never blanket-root handwritten application modules or retain
stale baseline entries.

`verify-full` owns repository/application authority; `verify-tooling` owns
synthetic checker/lifecycle fixtures. Focused and pure tests never replace
complete `hspec-test`. Report infrastructure failures separately from code
failures instead of broadening a task into runtime repair. Do not trade migration
correctness for verification speed.

When reporting, be extremely concise; sacrifice grammar for concision.
