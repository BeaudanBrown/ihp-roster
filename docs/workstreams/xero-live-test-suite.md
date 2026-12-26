# Xero Live Test Suite

Tracking: no GitHub issue yet.

Built: login, check, seed and scenarios 1 to 4 and 6 to 8, including payslip
amounts and leave ([runbook](../runbooks/xero-live-suite.md)). Not built:
scenario 5's wait for a posted pay run, and scenario 9. The owner chose to use
the one existing Xero development app rather than a second.

Goal: after a demo company reset, one command rebuilds the test data, runs
Bepis's real Xero code against it, and reports where Xero and Bepis disagree.

## What exists

| Layer | Covers | Misses |
| --- | --- | --- |
| `XeroContractSpec` + `XeroMock` | Requests and sample responses against the vendored OpenAPI files | Anything the OpenAPI files don't say |
| Hspec with fake clients, `Test/E2EXero.hs` | Bepis workflows, retries, browser screens | Whether the fakes behave like Xero |
| `XeroPayItemProbe` (3 modes) | Earnings-rate reads, pay template merge, timesheet status, live | Run by hand; each needs a prepared company |
| `SeedXeroLeaveStagingTest` | Bepis venue, staff, approved timesheets | Never calls Xero; staff mapping is manual |

Live behaviour found by hand, not stated in the OpenAPI files:
- PayTemplate sections are replaced when sent and kept when omitted.
- Leave lines need EmploymentBasis first.
- TaxScaleType is refused with TFN NOTQUOTED.
- One allowance without a type rejects a whole PayItems post.
- Approved timesheets can't be replaced until reverted to Draft.
- A pay run can't be posted while it pays someone who has no super line.
- An earnings line on the employee's ordinary rate can't be removed until the
  ordinary rate is moved to another line.
- Changing an employee's ordinary rate changes the leave on a draft payslip that
  already exists. Moved off Bepis's ordinary item before posting, an hourly week
  kept its pay and posted with no leave.
- An explicit `page=1` on an empty v2 timesheet list returns 400.

## Bepis's Xero surface: 24 client operations

| Area | Operations | Live check |
| --- | --- | --- |
| Connection (4) | code exchange, tenants, refresh, disconnect | Refresh and tenants every run. Exchange happens at connect. Disconnect last, optional |
| Reference reads (8) | employees, earnings rates (all, page), calendars, accounts, settings accounts, pay runs, leave types | Decode with Bepis's own parsers; compare with seeded facts |
| Pay items (1) | create earnings rate | Create general items once; a second run creates none |
| Timesheets (7) | list, detail, create v1, create v2, replace, approve, revert | Full life cycle, then payslip amounts |
| Pay templates (4) | read/write earnings, read/write salary | Only managed lines change; second write is a no-op |

## Shape

A Haskell command, `xero-live-suite`, using Bepis's own `XeroClient`. A separate
script in another language would test itself, not Bepis. Setup-only calls (create
employee, pay run, payslip read) live in a test-only module, so production code
gains no new abilities.

Four phases, each runnable alone:
1. **check** (read-only): demo company, AU, scopes, calendars, what is missing.
2. **seed**: read, compare, write differences, read back. Safe to rerun.
3. **run**: scenarios in order, each stating expected values before calling Xero.
4. **report**: pass/fail per operation and scenario, plus request count. No
   tokens, tax numbers or raw payloads.

Rules: look up by name, never by saved ID; read pay periods from the live
calendar; run one at a time under the existing per-tenant lease.

## Seed data

| Person | Purpose |
| --- | --- |
| Part-time L2 | Loadings, higher duties, evening, missed break |
| Part-time L3 | Lower-level shift at own rate |
| Casual L2 | Minimum engagement, no leave |
| Salaried weekly | Salary, leave, unrelated allowance and deduction survive |
| Salaried fortnightly | 76-hour leave setup |
| Broken on purpose | Not full-time, no super: Bepis must refuse or warn |

Everyone gets complete tax, income type and super BEFORE any pay run exists; a
draft did not pick up later super changes. Standard allowances get a type.

## Scenarios
1. Reference sync matches the seed.
2. General pay items created once.
3. Hourly timesheet: template, create, approve; payslip total and leave match.
4. Correction: revert, replace, approve; no duplicate.
5. Salary: waits for the earlier pay run, writes once, payslip is salary / 52.
6. Salary refusals: mid-period start, changed template, not full-time.
7. Fortnightly salary (never tested live).
8. Unmanaged pay template lines are identical after every write.
9. v2 timesheet create, which returned an unexplained 400 before.

## Permissions
- One Xero development app, with a separate login for the suite that adds
  `payroll.payruns` and `payroll.payslip`. Production scopes do not change.
- Because permissions may add up within one app, an offline contract test checks
  that Bepis's requested scopes cover every endpoint it uses.
- Xero's FAQ says client-credentials (no browser approval) needs a paid Single
  Organisation App; older Custom Connections could be tested free on the demo
  company but can no longer be bought. Assume browser approval.

## Limits
- Xero search results give 60 calls a minute, 5 at once, and 1,000 (free) or
  5,000 (paid) a day. A paced full run should fit; count calls from day one.
- Demo data is deleted after 28 days or on manual reset (Xero help page).
- A reset disconnects the app, changes the tenant ID and record IDs, and leaves
  payroll off until someone opens it in Xero. The suite then rebuilt its data and
  passed twice with no other manual step (26 December 2026).
- Posting works through the API, but each full run uses up two weekly periods and
  one fortnightly one.

## Order of work
1. Test connection with wider scopes; compare state before and after one reset.
2. `check` and `seed`.
3. Scenarios 1, 2, 8 (cheap, repeatable).
4. Scenarios 3, 4 with payslip checks; seed the matching Bepis venue and mapping.
5. Scenarios 5, 6, 7, 9.
6. Fold the three existing probe modes in; retire what is replaced.
7. Copy each live surprise into the offline mock so ordinary tests catch it.

Run it by hand before releases that touch Xero, and after a vendored API update.
Not in ordinary CI: existing probes refuse CI, and it needs a live login.

## Affected Living Documents
- [`Application/Xero/SPEC.md`](../../Application/Xero/SPEC.md), provider contracts
- [Pay template probe](../runbooks/xero-pay-template-probe.md)
- [Timesheet status probe](../runbooks/xero-timesheet-status-probe.md)
- [Leave staging test](../runbooks/xero-leave-staging-test.md)
