# Xero Leave Accrual Through General Pay Items

Tracking: no GitHub issues; the owner chose to deliver this without the issue
tracker. Decision record:
[ADR 0012](../adr/0012-xero-accrues-leave-from-general-ordinary-pay-item.md).

## Intended Pay Breakdown

Every Award-calculated paid hour is published on **Ordinary Hours** at the
employee's own level and basis rate. Additional pay is published as
non-negative differences, derived from published Award dollar rates rather than
multipliers:

| Hour condition | Lines (rate per hour) |
| --- | --- |
| Weekday, own level | Ordinary Hours (`O_own`) |
| Saturday/Sunday/public holiday, own level | Ordinary Hours + Loading C (`C_own − O_own`) |
| Weekday, higher level X | Ordinary Hours + Higher Duties X Ordinary (`O_X − O_own`) |
| Condition C, higher level X | Ordinary Hours + Loading C + Higher Duties X C (`C_X − C_own`) |

- The rates use the employee's basis, so casual rates include casual loading.
  Casual and part-time entries use the same shape.
- An override shift whose level is lower than the employee's own level pays
  the own level (Award cl 22.3). It emits no difference line.
- Evening and early-morning additions, and the missed-meal-break addition,
  remain separate add-on lines. The missed-meal-break rate is 50% of the
  permanent ordinary rate at the paid level.
- Part-time public-holiday minimum top-up hours go on **Public Holiday Minimum
  Top-up** at the employee's own full public-holiday rate. A higher paid level
  adds a Higher Duties X Public Holiday line. These hours stay off Ordinary
  Hours, so Xero does not accrue leave on them.
- Casual minimum-engagement top-ups follow the normal breakdown.
- Splitting one line into several can change a cent-rounded total by about one
  cent.

The breakdown is sealed at approval as `hospitality-award-v2`. Sealed lines
carry their kind and level, and detailed exports and Xero consume the same
lines. `hospitality-award-v1` ledgers remain readable.

## Xero Items And Templates

Bepis keeps one fixed set of undated, rate-less earnings rates per Xero
organisation (about 38):

- Ordinary Hours;
- three own-level loadings;
- Higher Duties for Levels 1–6, each for ordinary, Saturday, Sunday and public
  holiday;
- Missed Meal Break for each of the seven levels;
- the two fixed additions;
- Public Holiday Minimum Top-up.

Each item is named `<label> - Bepis` and matched by exact name. Preparation
creates the items an approved period uses through the managed pay-item path,
with no per-item approval. It uses the venue's saved pay-item account; the
existing account modal appears only when no account has been saved (owner
decision, 2026-12-17). That one-time prompt is the only venue-user step.

For each selected Award-paid employee, submission:

1. reads the employee;
2. derives the period's per-item rates from sealed lines;
3. sets the Ordinary Earnings Rate to Ordinary Hours;
4. writes the missing or changed pay-template lines with entered rates, without
   removing any other line;
5. confirms the result;
6. then writes the timesheet.

Template lines are never removed. A line's rate is rewritten whenever the line
is used. Employees paid by imported Xero pay items are not modified. The write
sends the complete `EarningsLines` section and the Ordinary Earnings Rate only;
other sections are omitted so Xero keeps them.

## Never Block; Alert Super Admins

Nothing in this pipeline blocks or warns venue users. A new
`xero_pay_adjustment` operational incident is created per submission run. Its
email names the venue, the period and the number of findings, with no staff or
payroll content. The details are visible only on the super-admin support page.
Findings:

- one item needs two rates for an employee in one period. The template keeps the
  rate covering the most hours (ties take the higher rate). The incident
  carries the count; the dollar adjustment is computed but not emailed;
- Award cl 22.1: two or more higher-duties hours on an Operational day plus
  other lower-level hours that day. The Food and beverage attendant grade 2–3
  exception cannot be distinguished;
- a re-approval during preparation that changes an entry total beyond rounding;
- a failed or unconfirmed employee, template or item write. The timesheet is
  still submitted;
- part-time hours that accrue no leave: public-holiday minimum top-ups, and
  hours on imported pay items.

## Release

- The release ships dormant (owner decision, 2026-12-20): every venue keeps
  `hospitality-award-v1` approvals and the original submission path until a
  super admin switches it on from the Support page (**Xero Leave Accrual**)
  or with `XeroLeaveAccrualActivation`. Procedure:
  [`Application/Migration/xero-leave-accrual-activation-runbook.md`](../../Application/Migration/xero-leave-accrual-activation-runbook.md).
- Switching a venue on re-approves its approved `v1` Award entries from the
  start of the current roster week as `v2` in one audited transaction, cancels
  unfinished uploads, and marks a connection lacking `payroll.employees` for
  reconnection. Preview runs the same transaction and rolls it back.
- A switched-on venue also submits timesheets to Xero as **Approved** (owner
  decision, 2026-12-21): each create or replace is followed by Payroll AU v2
  `POST /Timesheets/{id}/Approve`. A failed approve leaves the timesheet a
  Draft, which is the dormant behaviour. A correction to a timesheet Bepis
  approved reverts it to Draft, replaces it and approves it again
  (`reopen-v1`); a timesheet approved by hand, or Completed/Processed in a
  posted pay run, is never reopened. Owners still post the pay run in Xero.
- Entries that cannot be converted keep `v1`; preparation still re-approves
  selected `v1` entries at an activated venue. Mixed-version submissions are
  unsupported.
- Migration `1797768000` adds the activation table and restores the
  connections that the staging-only `1797513600` marked for reconnection.
- Previously created dated items remain in Xero untouched.
- Validate on staging against the Xero AU Demo Company with fake data, then
  switch venues on one at a time.
- The pre-release leave backlog is corrected manually outside this work.

## Implementation Status

Implemented on `t3/xero-leave-sync-research` and
`t3/xero-timesheet-leave-transition`:

- v2 breakdown, sealed at approval; backfill keeps v1.
- general item catalogue, creation and one-time account prompt;
- employee read, complete earnings-section write and confirmation before each
  timesheet;
- preparation re-approval of selected v1 Award entries, with a finding when a
  total changes beyond five cents;
- `xero_pay_adjustment` incident with all five findings;
- dormant release: per-venue activation (`xero_leave_accrual_activations`),
  Support page preview and switch-on, `XeroLeaveAccrualActivation` operator
  script, and migration `1797768000`.

Remaining before switching a production venue on: staging validation against
the AU Demo Company, and a preview against a production-database copy.

### Staging Test Checklist

1. Reconnect the demo venue's Xero connection (the migration marks it).
2. Approve part-time weekday, Saturday, Sunday, public-holiday (with a short
   shift for the top-up), higher-duties and evening shifts.
3. Run preparation on a draft pay run. With no saved account, the account
   modal appears once; otherwise it does not.
4. In Xero, check the general items exist, each employee's Ordinary Earnings
   Rate is Ordinary Hours, template rates match Bepis, and other lines remain.
5. Check the draft payslip totals match Bepis and leave accrues only on
   Ordinary Hours.
6. Check Support shows the expected `xero_pay_adjustment` incident.

## Provider Evidence

Established manually in the Xero AU Demo Company (UI, weekly calendar,
2026-12-17):

- Rate-per-unit earnings rates can be created with no rate.
- Pay-template entered rates price timesheet hours on rate-less items.
- "Based on Ordinary Earnings" leave accrues only from hours on the Ordinary
  Earnings Rate item, not from loading or higher-duties lines.
- Leave taken is paid at the template rate of the Ordinary Earnings Rate item.
- Changing a template rate does not reprice timesheet lines already on an open
  draft payslip.
- A timesheet approved after a template change, into an existing draft pay run,
  is priced at the new template rate without resetting the payslip. Writing the
  template immediately before the timesheet is therefore sufficient.

Established through the API on staging (Payroll AU v1, demo company,
2026-12-17, probe at `ca9b8afc`). The test employee had 4 earnings, 1
deduction, 1 super, 1 reimbursement and 2 leave lines, and 2 leave balances.

- `POST /Employees/{id}` with only `OrdinaryEarningsRateID` left the pay
  template unchanged.
- A `PayTemplate` containing only one `EarningsLines` entry replaced the whole
  earnings section: the other 3 earnings lines were removed.
- That entry was stored with `ENTEREARNINGSRATE` and the requested rate.
- Deduction, super, reimbursement and leave lines, the Ordinary Earnings Rate
  and leave balance types were all unchanged.
- Writing back the complete original template did not compare exactly equal.
  That probe version could not tell lost lines apart from field normalisation.

A second run on the same employee (probe at `4367253c`) sent the complete
earnings section exactly as read, with one line's rate changed to
`ENTEREARNINGSRATE`. The result was exact: every other earnings line kept every
field, the target line had the requested rate, and the other sections, the
Ordinary Earnings Rate and leave balance types were unchanged. The
full-template restore was also exact. That comparison treats letter case in
strings, and numbers sent back as strings, as equal. So the first run's
mismatch was field normalisation, not lost lines.

Timesheet status, through the API on staging (demo company, 2026-12-21, probe
`--probe-timesheet-status=auto` at `ad502605`), one throwaway timesheet for a
spare employee on the 15-21 Dec draft pay run:

| Step | Xero |
| --- | --- |
| Create draft (v1) | 200, Draft, 1 h |
| Approve (v2) | 200, Approved |
| Replace lines while Approved (v1) | 400, "The timesheet is not a Draft timesheet" |
| RevertToDraft (v2) | 200, Draft |
| Replace lines while Draft (v1) | 200, Draft, 3 h |
| Approve again (v2) | 200, Approved, 3 h |

So Bepis's non-Draft block matches Xero, an Approved timesheet is corrected by
revert, replace, approve, and v1 create/replace interoperate with v2
approve/revert on the same timesheet id. A first run creating with v2 returned
HTTP 400 without a readable reason; v2 creation stays gated.

Xero therefore replaces each `PayTemplate` section that is sent and keeps the
sections that are omitted. A template write reads the employee, then sends the
complete `EarningsLines` section as read back from Xero. It changes or appends
only the lines Bepis manages, and omits every other section. The
Ordinary Earnings Rate may be sent in the same request or separately.

## Sequencing Constraints

- Template writes send the complete earnings section; this was proven on
  staging on 2026-12-17.
- The sealed `v2` breakdown precedes item creation and template writes, which
  consume it.
- The reconnect migration and `v1` re-approval ship in the same release as the
  template writes.

## Out Of Scope

- Fortnightly or monthly pay runs, and per-pay-period rate rollover.
- Calculating Award cl 22.1 whole-day higher duties.
- Overtime.
- Automatic reconciliation of Xero accrued leave against the diagnostic.
- Payslip writes.
- Rates for family and domestic violence leave.

## Affected Living Documents

- [`Application/Xero/SPEC.md`](../../Application/Xero/SPEC.md): pay items,
  templates, preparation, scopes.
- [`Application/WageEngine/SPEC.md`](../../Application/WageEngine/SPEC.md): `v2`
  breakdown, cl 22.3.
- [`specs/hospitality-award-wage-compliance-matrix.md`](../../specs/hospitality-award-wage-compliance-matrix.md):
  the Saturday, Sunday and public-holiday rows, plus new cl 22 rows.
- [`Application/OperationalIncident/SPEC.md`](../../Application/OperationalIncident/SPEC.md):
  the new category.
- [`Application/LeaveAccrual/README.md`](../../Application/LeaveAccrual/README.md):
  its diagnostic role.
- [ADR 0008](../adr/0008-date-native-roster-windows.md): the weekly assumption.
