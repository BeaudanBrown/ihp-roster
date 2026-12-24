# Xero Specification

This file records durable implemented contracts. Current symbols and request
shapes are authoritative in `Application/Xero/`, `Web/Controller/Admin/Xero/`,
the schema, and focused Xero tests. Future behavior requires a current GitHub
issue and, when cross-system design remains unresolved, a new workstream.

## Authorization And Boundaries


- Xero management is restricted to current venue owners and super admins.
- Venue admins and managers must not manage Xero connection or payroll
  integration surfaces unless a future product decision changes access.
- OAuth connect/reconnect/callback/disconnect flows are low-frequency security
  flows and should remain native full-page/session flows unless a specific
  ticket requires in-place behavior.
- Xero reference-data and pay-item operations are venue-scoped.
- Imported-pay-item candidate filtering receives one opaque normalized
  name/account-code search projection in an exact Haskell-rendered config.
  Browser code validates that boundary, then performs only root-local generic
  matching and visibility; earnings-rate ids, checkbox
  fields, validation, and import mutations remain server-owned.
- The Xero page is a minimal connection shell. It may start reference sync,
  open the imported-pay-item dialog, or launch guided timesheet preparation,
  but it must not load or render standalone staff-mapping, earnings-mapping,
  calendar, readiness, pay-item, or legacy timesheet panels.
- Staff mappings distinguish `unmapped`, verified, explicitly not applicable,
  and stale states. Removing a linked staff member atomically clears the current
  Xero employee identity and verification metadata, releases that employee for
  another active staff member, and retains the previous mapping in the staff
  removal audit event. Historical submissions and sealed payroll facts remain
  unchanged. Owners and super admins may manage every linked active staff mapping
  from the standalone Staff mappings dialog. Opening it always requests or joins
  pending Staff-only reference work; successful Staff publication opens the
  editor, while failure closes the loading overlay and emits the standard safe
  error toast. Trials, inactive or archived staff, and staff without linked
  accounts are excluded. Selections persist immediately and the dialog creates
  no preparation run or decision. The guided workflow reuses the same mapping
  validation and persistence service. Managed pay items, readiness checks,
  preview, and submission remain preparation-owned. The staff-selection AppShell action
  is nominal: it carries staff identity plus one provider-owned employee
  selection and has no second text decision discriminator. The pre-wizard
  preview, submit, and retry endpoints are retired.
- App-owned Xero sync, staff/earnings mapping, account-code selection, managed
  pay-item requirement, preparation run/decision, submission run/source, and
  per-staff submission state persists as PostgreSQL enums. Production decisions
  use generated constructors and exhaustive projections from
  `Application.Xero.WorkflowState`; raw enum text appears only at database,
  HTML, telemetry, or other external wire boundaries. Xero-owned employee,
  account, pay-run, and timesheet status vocabulary remains open `Text` and is
  preserved unchanged, including unknown future provider values.
- Every reference-sync path uses the same background-safe persistence and
  reconciliation service. Callers request typed Staff, Pay items, Payroll
  calendars, or Accounts categories; complete refresh requests all four. A
  successful category is reconciled and published independently, so a later
  category failure does not discard usable reference data. Complete aggregate
  freshness advances only when every category requested by that full refresh
  succeeds. Production category and run writes hold the tenant lease, connection,
  and run row locks through durable publication. The runtime clock is checked
  after locking: expired/lost leases, superseded runs, and changed connection
  credentials cannot publish delayed results. A rejected write leaves category
  data/freshness and completion events untouched; outbox failure rolls back the
  category or final run/freshness/audit transaction together.
  A failed full-refresh attempt retries only its failed categories,
  while retaining the original aggregate request boundary. Jobs coalesce by
  compatible connection/category demand and are leased per Xero tenant. A Staff
  request joins an active full refresh whenever that job still includes pending
  or running Staff work. Provider requests remain sequential and paced to 50
  requests/minute; a category failure does not prevent later requested
  categories from being attempted. Earnings-rate reads use the
  paginated Payroll AU v2 `/earningsRates` endpoint, matching the existing v2
  earnings-rate creation boundary. Pagination continues until a partial page, rejects a
  repeated full page that adds no new ids, and stops at the runtime-configurable
  `XERO_EARNINGS_RATES_MAX_PAGES` safety limit (default 1000). Structured 429
  handling honors valid `Retry-After`, while transient
  failures use Xero-specific jittered continuations for at most 24 hours without
  changing unrelated job retry policy. Progress and errors contain phase/page
  facts only, never tokens or raw provider payloads. Final keepalive/reference
  failures use the shared private safe AppJob exception and unmodified IHP retry
  behavior; only the established Xero `Retry-After` contract creates an explicit
  delayed continuation.
- Successful OAuth connection or same-tenant repair transactionally enqueues
  one coalescing reference-sync job and redirects directly to the Xero shell;
  reference refresh never depends on a browser page-load trigger. The daily
  maintenance sweep independently evaluates `lastSyncAt` for a six-day
  reference refresh and `lastRefreshedAt` for seven-day token keepalive. All
  reference requests reuse the durable connection dedupe and tenant lease;
  keepalive shares that tenant lease so simultaneous due jobs cannot race
  refresh-token rotation, while each job retains independent success/failure.
  Lease contention uses the existing keepalive worker retries; an expired or
  revoked token instead completes in reconnect-required state and does not loop.
- Import and preparation resolve typed snapshot trust before job state. A
  snapshot remains trusted for seven days and opens immediately even while its
  six-day maintenance refresh is queued, running, retrying, or failed. Missing,
  stale, or newly payroll-eligible missing-staff demand enqueues or joins the
  durable job. When that attempt receives a provider `Retry-After`, a still-trusted
  snapshot opens the mapping workflow rather than making preparation wait for the
  delayed background retry. Subscribed live waiting dialogs show canonical
  phase/page facts and resume from local reference rows only after typed
  sync-state invalidation. Failed attempts remain terminal in read-only status
  observations, but an explicit import/preparation opening may request a new
  coalescing refresh without founder support. Fresh attempts retain failed-job
  history, wait at least 30 seconds after the previous failure, and honor any
  retained provider retry time even after the automatic retry budget expires.
  Reconnection-required connections cannot retry through this path. Native IHP
  cancellation/failure and stale-job recovery remain unchanged; recovery retries
  reference synchronization only, never an uncertain payroll submission.
- Missing-staff demand resolves approval-pinned pay versions through the
  canonical explicit pay-assignment resolver. Successful snapshots stamp
  unresolved staff mappings as checked. When no mapping row exists yet, or an
  unresolved placeholder is created after that snapshot, the newer of the
  mapping refresh and connection snapshot times proves whether the approval has
  already been checked and prevents repeated preparation observations from
  enqueueing the same refresh. The persisted approval mutation time, not a
  future-dated payroll approval value or later mutable staff edit, determines
  whether another mapping refresh is required. Effective `roster_only` work
  does not request Xero data or block eligible payroll work.
  Suggested staff matches remain pending until explicit owner approval. In the
  preparation dialog, unmatched staff default to Not paid through Xero without
  an immediate write; Continue persists those defaults while approving all
  unchanged suggestions. Manual dropdown changes save immediately.
- Owners do not receive or access manual reference refresh. Founder support sees
  last success, aggregate queued/running/retry-chain state, retry timing,
  canonical progress and sanitized failure, and may request the same coalescing
  refresh. Reauthorization-required state takes precedence over stale-data
  support guidance.
- A complete successful snapshot atomically marks missing or provider-inactive
  employees, earnings rates, calendars, accounts, and imported pay items
  unavailable; reappearance restores provider availability without changing
  local identity. Failed pulls leave the prior availability snapshot untouched.
- Provider availability is separate from owner archival. Unavailable imported
  pay items stay queryable for immutable pay versions and sealed calculations,
  but are excluded from new imports and current assignment selectors. Current
  explicit `xero_rate` assignments require remediation; `roster_only` and
  `staff_default` do not. Approved entries pinned to unavailable rates block
  Xero preparation with the explicit correction/reapproval path.
- Offline request contracts use checksum-pinned, unmodified official Identity,
  Payroll AU v1/v2, and Accounting OpenAPI files from one upstream commit.
  Representative used-operation requests and responses are also validated against
  their referenced schemas; any observed provider divergence remains narrow and
  documented rather than weakening the vendored contract. Payroll AU v2 Earnings
  Rates reads and creation lack official upstream operations; their separately
  named local supplement records documentation provenance, pagination, and
  explicit response-shape assumptions.
- Synced payroll calendars are retained reference data. Calendar and period
  choice is explicit on each guided preparation run; no global
  `xero_payroll_calendar_selections` fallback is read or written.
- A selected preparation period includes only mapped Xero employees whose
  synced payroll-calendar assignment exactly matches that period's calendar.
  Employees assigned to another calendar or to no calendar are excluded from
  that period rather than sent to Xero's Timesheets API. The modal summary,
  readiness counts, preview, and submission all use this same eligible set.
  Preparation summary units use locked approved pay facts. Xero selects entries
  by Operational date and allocates every component's units to that Operational
  date in the provider period array while retaining the component-date-derived
  earnings-rate line. Provider period dates remain submission-range authority;
  they do not redefine Bepis pay-window ownership. Hourly quantities aggregate
  without quarter-hour rounding, commenced-hour quantities remain whole, and
  protocol serialization uses 12 decimal places.
- Managed Xero earnings-rate names put human payroll details first, e.g. `Saturday Penalty - Level 1 - CAS - Bepis - 1-July-2025`; legacy `Bepis - HIGA - ...` managed names remain matchable to avoid duplicate pay items. Pay-item approval recreates any missing current-run proposal decisions before applying them, so incomplete decision persistence cannot trap the modal on the approval step.
- Preview/submission consumes every positive sealed earnings component exactly
  once. Managed requirements reserve separate `RATEPERUNIT` evening and
  early-morning commenced-hour additions and a separate missed-meal-break 50%
  addition per classification/effective rate. Base ordinary, weekend and public
  holiday components remain hourly; minimum top-ups merge into those hourly
  buckets. Imported components resolve through the imported-item id locked in
  the approved staff/shift pay version and require no managed Award mapping.
  Imported-item venue, connection and remote earnings-rate identity are database
  immutable; refresh may update display/rate/freshness metadata but cannot reroute
  a sealed component to another Xero earning rate. Approved entries pinned to an
  imported item from a previous venue connection are preserved but excluded from
  readiness counts, preview, and submission with one visible warning. Other
  eligible entries continue; a period containing only excluded entries remains
  blocked from creating an empty submission.
- Readiness, managed pay-item proposals, preview, and submission resolve overlapping projected rates through the same latest venue-effective-rate rule as payroll calculations. Raw FWC operative dates are normalized to the venue week before constructing bucket keys.
- Managed award pay-item effective-date keys/names use the Bepis venue-effective
  rate date from the pay engine, not necessarily the raw FWC/MAPD operative
  date. Projection provenance comes only from the typed WageEngine source
  identity renderer. Effective-date recovery matches the stable projection-row
  portion of a sealed source identity, so a later append-only MAPD refresh may
  repoint that row without invalidating approved facts; the exact sealed raw
  source identity and rate remain unchanged in the resulting key.
  `Application.Xero.PayrollSourceKey` owns that exact source/rate suffix.
- Xero remains payroll, tax, and STP authority. Bepis does not calculate tax.
- Leave accrual (ADR 0012): `hospitality-award-v2` components route to a fixed
  catalogue of undated, rate-less general earnings rates
  (`Application.Xero.GeneralPayItems`), created through the managed pay-item
  path only when a sealed bucket uses one and matched by exact name. The owner
  chooses a pay-item account only when none is saved. Before the timesheet
  writes, submission reads each employee (Payroll AU v1), sets the Ordinary
  Earnings Rate to Ordinary Hours, and posts the employee's complete
  `EarningsLines` section as read back, changing or appending only general-item
  lines with `ENTEREARNINGSRATE` rates; other sections are omitted so Xero keeps
  them, and lines are never removed. One rate per item per employee per run:
  the rate covering the most units wins. The write is confirmed by reading the
  employee again. Nothing blocks venue users; unconfirmed writes, rate
  conflicts, cl 22.1 whole-day higher-duties days, re-approvals that changed a
  total beyond rounding, and part-time hours without leave become one
  `xero_pay_adjustment` warning incident per submission run, with counts only.
  Preparation re-approves selected `hospitality-award-v1` Award entries through
  the audited approval-repair path; mixed-version submissions are unsupported.
  Connections need `payroll.employees`. All of this applies only to venues
  switched on through `Application.Xero.LeaveAccrualActivation`; other venues
  seal `hospitality-award-v1`, raise no findings and write no templates.
- Venue-scoped Xero operational incidents use three exact terminal triggers:
  persisted `reauthorization_required`; the reference-sync retry policy's terminal
  or exhausted branch; and a persisted per-operation timesheet submission in
  `failed` or reconciliation `blocked` after its bounded write path. Queued,
  pending, retry-wait, ordinary connection errors, and other transient failures
  are silent. Connection incidents resolve only from the authoritative active or
  disconnected connection row; complete reference publication resolves reference
  exhaustion. Each submission id remains a distinct actionable incident and
  resolves only when that same operation becomes submitted, skipped, or superseded
  by an explicit fresh preparation—connection recovery never resolves it and no
  path auto-resubmits payroll. Recurrence emits a new event; unchanged observations
  emit no reminders. Metadata is limited to local operation/connection ids,
  attempt count and action code, never staff, payroll/customer content, tokens or
  raw provider errors. Recipients use the shared active platform-super-admin
  snapshot, not venue membership.
- Readiness, persisted preview, preparation-owned submission, retry, and guided preparation
  use the shared strict wage-source enforcement boundary. Any included entry's
  calculation or source failure blocks the complete operation; imported overrides
  bypass FWC/DataVic freshness only with a valid imported pay item.


## Reference Data


- `Application/Xero/*` modules own API/service/read-model logic. Ordinary page
  reads load connection state only; preparation-specific reads run after the
  workflow is launched.
- `Web/View/Admin/Xero/TimesheetPreparation.hs` owns workflow/dialog
  orchestration. Its `StaffMappings` module owns mapping attention, selection,
  and rendering through three focused interfaces; its `Review` module owns the
  complete review and preview projections through two rendering interfaces.
  Controllers continue to consume only the established top-level view interface.
- `Web/Controller/Admin/Xero/*` owns params, redirects, toasts, HTMX/OOB
  responses, and permission response choices.
- Probe scripts are diagnostics; do not make production behavior depend on
  ad hoc probe output. The Payroll AU v2 Earnings Rates gap probe is operator-only,
  read-only, refuses CI, requires an exact tenant-id gate, and emits structural
  response facts rather than customer/provider payloads. The pay-template merge
  probe is the only write probe. It only considers connections named like a
  demo company, writes only after Xero reports a demo organisation and an
  explicit write acknowledgement is given, always restores the employee's
  original template, and emits line counts and verdicts only
  ([runbook](../../docs/runbooks/xero-pay-template-probe.md)).


The exact paging, lease, retry, and trust implementation is authoritative in
`ReferenceSyncJob.hs`, `Admin/ReferenceSyncPolicy.hs`, and `ReferenceTrust/`.

## Payroll Preparation And Submission

- Each preparation run explicitly selects one synced calendar and period. Only
  mapped employees assigned by Xero to that calendar are eligible. The period
  selector is populated from a fresh, fully paginated Xero draft-pay-run query.
  Only runs on available synced calendars are offered, newest period first, with
  one option per calendar/date range even when multiple draft runs match. No
  approved local shifts are required for a period to appear. Historical cached
  pay runs are not a fallback when the live query fails or returns no drafts.
  Continue is disabled without a selectable period. Reconnect-required runs
  offer native reconnection instead of progressing to staff or period selection.
  Actual pay-run dates are authoritative, including nonstandard periods; they
  are not inferred from calendar frequency. Opening preparation, selecting a
  period and confirming submission refresh the draft list. Submission requires
  a matching draft run to remain available; posting/deletion blocks progression.
  This is a Bepis workflow gate, not authority to edit a processed timesheet or
  a way to target an individual same-period run. Selecting
  a period initializes an explicit approved-entry selection; changing periods
  resets it. Immediately after period selection, any unapproved Timesheets in that
  period trigger a warning confirmation with a concise affected-entry list; the
  owner must explicitly continue knowing those entries will be excluded. Rows
  can be approved individually or with Approve all through the ordinary
  Timesheet approval workflow; the dialog redraws in place while rows remain,
  keeping refused rows with their reason. Once none remain the request
  continues exactly as the review's Continue does (the next preparation step,
  normally the shift checklist).
  While the run is unfinished and its saved selection is still period
  selection's all-approved default, successful approvals re-apply that default
  (`withApprovedCandidateSelection`, preview reset, preparation refreshed) under
  the run lock, so the checklist preselects them; an edited or finished
  selection is never changed by the review. Any
  required account setup follows, then the shift checklist opens directly with no
  separate Choose shifts launcher. The checklist remains the final submission
  confirmation: its Confirm and submit action validates and saves the selection,
  then submits without another confirmation dialog. Older Continue
  actions remain save-only; retired submission endpoints reopen preparation and
  cannot write to Xero. Approval repairs or changed selections require fresh
  checklist confirmation rather than authorizing changed facts implicitly.
  No eligible shifts opens an empty checklist, not the submission-blocked dialog;
  Confirm and submit remains disabled and empty submissions remain invalid.
  Confirmation shows a blocking loading modal until the request completes;
  failed requests restore the checklist so the user can retry.
  Selection drives readiness, preparation, preview and reservation,
  and legacy preparations without a selection require review. Changed source
  identities must be reviewed again rather than silently omitted or retried.
  Selecting a period checks current Xero pay runs without downloading remote
  timesheet history. After concise owner
  confirmation, submission performs one fresh reconciliation read and
  immediately creates or updates safe drafts from that state; unsafe provider
  states block before writes. Confirmation does not carry an earlier remote
  snapshot to compare for equality. Reservation-conflict outcomes still return
  current reconciliation notices, and persisted reconciliation snapshots remain
  available as submission history. Every remote reconciliation read uses the Payroll
  AU v2 timesheet endpoint scoped to the selected payroll calendar and period.
  The initial read omits the optional `page` query parameter because live Xero
  returns 400 for an explicitly requested empty page 1; later full-result pages
  use page 2 onward. Collection results are summary values and never imply that
  omitted lines are empty. By-id diagnostics use Payroll AU v2 and normalize its
  dated scalar lines; persisted historical v1 detail arrays are normalized by
  period position.
- Confirmation authorizes complete replacement of selected employees' editable
  drafts: unselected content for those employees is removed. Employees without
  selected entries remain untouched. Processed timesheets remain non-editable
  even when another draft pay run exists; the optional Xero pay-items workbook
  supports manual entry without suggesting deletion or automatic adjustment.
- Readiness, proposals, preview, and submission use the same venue-effective
  rate resolution and strict wage-source boundary. Any included calculation or
  source failure blocks the complete operation.
- Submission consumes approved, sealed Timesheet/pay facts. Approval seals the
  Operational date, Bepis roster-window boundary/start day, component date,
  source, exact amount, local earnings bucket, and provider EarningsRateID when
  an active Xero connection has an available mapping. When approval predates an
  available mapping, preparation derives the bucket only from those sealed facts
  and records one append-only, connection-scoped late binding after a verified
  mapping or managed pay item becomes available. Approval-time routing takes
  precedence; an existing late binding is never rewritten by later reference or
  mapping changes. Every positive sealed earnings component is consumed exactly
  once; imported components retain their approval-pinned imported-item identity.
  Provider availability changes cannot reroute sealed or late-bound components.
  Unapproval retains the prior calculation and binding as audit history;
  reapproval creates independently routed components. Submission source links
  retain immutable audit snapshots but do not lock Timesheet entries; corrected entries reset approval and
  enter Xero only after reapproval and a fresh preparation.
- Explicit owner/super-admin preparation progression automatically attempts one
  repair per selected entry with an approval-related blocker. Passive view and
  live-fragment reads never trigger approval repair. No per-entry `Refresh approval`
  cards are rendered; unresolved causes remain visible once per distinct message.
  Recovery locks the preparation and validates its saved selection, carries the
  expected active calculation and approval timestamp, waits at most five seconds
  for locks, rejects stale identities and active provider writes, and recalculates
  against current pay facts and Xero mappings. A successful refresh retains the
  prior ledger, updates approval actor/time and the saved selection identity in
  the same transaction, and records `TimesheetApprovedAudit` with prior/new
  calculation IDs and source `xero_preparation_refresh`; incomplete replacements
  roll back completely. Healthy and unselected approvals are not refreshed. A
  concurrent duplicate control that waits and then observes that first complete,
  audited refresh returns the same healthy approval as an idempotent no-op; every
  other expected-identity mismatch is stale.
  Reservation takes sorted Timesheet row locks and revalidates approval identity
  before becoming the sole creator of provider-write reservations.
- An effective staff-level imported Xero rate maps that staff member's imported
  components to the one approval-pinned Xero earnings rate; an explicit shift
  override still follows the shared pay-assignment precedence. Imported-rate
  selectors present the human Xero name before account-code metadata.
- Xero quantities preserve canonical sealed units and precision. Every positive
  component is placed in the provider period position for the Timesheet entry's
  local start day, keeping an overnight shift whole while actual component dates
  remain authoritative for rates, conditions, public holidays, breaks, and DST.
  Preview fails closed if that ownership day is outside the selected period. Xero
  remains payroll, tax, and STP authority; Bepis does not calculate tax.
- A venue switched on for leave accrual submits as Approved: after each create
  or replace, Payroll AU v2 Approve. A failed approve leaves the submission a
  Draft (dormant behaviour). Reconciliation at such a venue reopens a timesheet
  only when Bepis's latest submission recorded that id as Approved: revert to
  Draft, replace (v1), approve (`reopen-v1`). Hand-approved, Completed and
  Processed timesheets stay blocked; recovery without local history never
  reopens. Dormant venues never approve or reopen.
- A fresh preparation may update a matching Xero draft after local entries are
  corrected and reapproved. Bepis does not delete or clear a prior Xero draft when
  an employee no longer has approved local entries; owners resolve obsolete drafts
  in Xero. Each persisted provider mutation receives a bounded idempotency key
  derived from its immutable local submission identity and operation sequence.
  Re-entering that exact persisted operation reuses its key; a fresh preparation
  or recovery transition to a different provider operation receives a new key.
  New keys include the create/replace protocol so incompatible writes cannot
  share a key; historical `create`, `update`, and `replace` operations remain
  readable as v1 without rewriting their payload or key. Legacy employee/period
  keys fail closed after deployment and require fresh preparation rather than
  risking reuse across independent draft updates.
- Provider outcomes that cannot be confirmed are recorded as failed with explicit
  check-Xero guidance; persisted payloads are never replayed. Fresh preparation is
  the only retry path. Before sending each reserved employee, the batch re-reads
  the row under a short lock and commits `submitted_at` while still pending. It
  skips an already claimed, failed or superseded reservation. Provider IO starts
  after commit. Only an unclaimed reservation can be abandoned after two minutes;
  age is not evidence that an already dispatched request was rejected by Xero.
- **Deploy or roll back the dispatch guard:** pause new payroll submissions on
  every instance and drain existing requests. Before resuming, account for all
  pending rows from the outgoing binary. Do not assume a legacy row with null
  `submitted_at` was never sent, or let an older binary age out a new claim.
  Unresolved operations require incident reconciliation, not a rolling overlap.
- **Interrupted claimed submission:** the owner must not submit the affected
  employee/period again. Record the submission/run IDs, tenant, employee,
  period, operation key, timestamp and last known outcome in the incident.
  Prove the old worker stopped and establish the exact operation's final
  disposition from provider evidence. An empty list or matching draft alone
  does not prove that an outstanding create or replacement was rejected or
  applied. If evidence is inconclusive, keep the claim and escalate to Xero.
  Once confirmed, use a separately approved data repair: under a short row
  lock verify the same pending row, operation key and claim timestamp before
  recording the confirmed result (including the provider ID if applied, or
  failure if definitively rejected). Preserve attempt history, linked entries,
  evidence and timestamps; reconcile the parent run and incident in the same
  repair. Never clear the timestamp to resend the old payload. Any later write
  starts from a fresh preparation. There is no unattended unlock or repair UI.
- OAuth/connection operations and typed payroll operations are separate projected
  clients. Payroll callers provide typed earnings-rate and timesheet drafts; the
  adapter owns v1 array and v2 object serialization. Whole-draft replacement stays
  on Payroll AU v1. New draft creation defaults to v1. Enabling v2 requires the
  explicit `XERO_TIMESHEET_CREATE_PROTOCOL=v2` rollout setting only after approved
  disposable AU Demo Company create/read/v1-replace evidence. Rollback is removal
  or `v1`; it affects only future reservations, while each persisted operation
  retains its original protocol and no remote data is deleted or recreated.

Canonical calculation and bucket behavior lives in `Timesheets/Prepare.hs`,
`Timesheets/Buckets.hs`, `Timesheets/LateBindings.hs`, `Timesheets/Preview.hs`,
`Timesheets/Submission.hs`, and
their focused/golden tests.

## Salaried Staff

- Xero pays the salary and accrues leave. Salaried hours are approved in Bepis
  but never submitted, because an approved Xero timesheet overrides the pay
  template.
- Salary writes are off unless `XERO_SALARY_WRITES=true` is set for the app,
  the worker and the maintenance sweep. In production, set it once in
  `additionalEnvVars`.
- An owner approves the change against the pay template read from Xero at that
  moment. If the employee's relevant Xero setup differs later, Bepis writes
  nothing and asks for approval again.
- A salary starts on the first day of a weekly or fortnightly pay period. The
  write waits until the previous pay run is posted, and never happens once a
  posted pay run covers the start date.
- A write replaces the salary, ordinary pay, annual leave and personal leave
  lines. All other earnings and leave lines are sent back as read, and other
  template sections are omitted so Xero keeps them.
- Super is never written. The approval page warns when the employee has no super
  guarantee line, because Xero won't post their payslip without one.
- Ending a salary does not change Xero; the owner updates it there.

## Leave Backlog Diagnostic

- A super-admin-only Support action streams a CSV of the leave part-time staff
  should have accrued on timesheets already submitted to Xero, for the venue
  selected in support mode, with optional date range and staff. It writes
  nothing to Xero or Bepis and stores no file.
- Calculation rules, flags and provider call pattern are owned by
  `Application/LeaveAccrual/README.md`. Provider access is GET-only with the
  existing scopes; no OAuth scope change or venue reconnect is required.
- Bepis hours are authoritative; Xero evidence decides only whether a submission
  is processed (v2 `Completed`, v1 `PROCESSED`) and raises review flags.

## Live And Mutation Boundary

- Internal Xero services do not directly broadcast process-local browser
  updates. Background credential and reference-sync services atomically publish
  their typed durable resources; listeners own process-local delivery.
- `Web/Admin/Xero/Mutations.hs` is the request-facing invalidation boundary and
  returns typed touched-resource results.
- Background reference-sync requests and jobs publish the dedicated typed
  reference-sync-state resource for queued, progress, retry, skipped, success,
  and failure transitions without requiring request or current-user context.
  The retained shell depends only on its connection resource. Its nested
  read-only diagnostics fragment and dialog-local preparation and pay-item import
  wait fragments depend on the sync-state resource; reconnect/version-gap resync
  refetches the same canonical venue-scoped state. Opening either workflow may
  request sync once, while every later wait-fragment read remains side-effect-free.
  Progress, retry, failure, and trusted completion replace the mounted dialog
  fragment only after sync-state invalidation. Trusted preparation completion
  performs one separate preparation mutation, synchronized across replacements
  of the waiting fragment; trusted import completion renders
  candidates directly from local reference rows.

## Provider Contracts

Official checksum-pinned OpenAPI sources and the explicitly named Payroll AU v2
supplement are the provider-contract evidence. Probe scripts are operator-only
diagnostics, must refuse CI/customer ambiguity, and emit structural facts rather
than tokens or payloads.

## Verification

```bash
bash ./bin/in-env http-polling-policy-check
bash ./bin/in-env typecheck
bash ./bin/in-env hspec-test --match "Xero"
bash ./bin/in-env e2e e2e/xero-timesheet-preparation.spec.ts e2e/xero-pay-item-import.spec.ts e2e/xero-import-filter.spec.ts
```
