# ADR 0012: Xero Accrues Leave From A General Ordinary Pay Item

Date: 2026-12-17

## Context

Part-time staff accrued no leave in Xero for Bepis-submitted timesheets. Xero
AU accrues "Based on Ordinary Earnings" leave only for hours on the employee's
Ordinary Earnings Rate, or on "Multiple of ordinary earnings rate" items marked
to accrue leave. Bepis submitted every hour on dated, full-rate, rate-per-unit
items per classification, basis and condition, and never set the Ordinary
Earnings Rate, which still pointed at a previous Deputy item.

Writing leave onto draft payslips would duplicate Xero's accrual and need payslip
write access. "Multiple" items let Xero recalculate award pay. Extending dated
per-level items would create over a hundred items every July. A zero-dollar
Ordinary Earnings Rate would accrue leave but pay leave taken at $0.

## Decision

Xero is the leave-accrual authority. `Application.LeaveAccrual` remains a
manually run diagnostic.

Award pay is published as the employee's own-level ordinary rate for every paid
hour plus non-negative differences: Saturday, Sunday and public-holiday
loadings at the employee's own level; higher-duties differences per higher
level and condition; the existing fixed additions; and a separate full-rate item
for part-time public-holiday minimum top-ups, which do not accrue leave. Casual
and part-time entries use the same shape. An override shift pays the higher of
the shift's level and the employee's own level (Award cl 22.3). The breakdown is
sealed at approval under a new calculation version, and exports and Xero consume
the same sealed lines.

Bepis maintains a fixed set of undated general Xero earnings rates that carry no
rate. Per-employee rates live on each employee's Xero pay template. At
submission Bepis sets the Ordinary Earnings Rate to the general ordinary item and
writes the template rates the period needs, without removing other lines.
Xero replaces each pay-template section that is sent, so each write sends the
employee's complete earnings section as read back from Xero, with Bepis's lines
changed or appended, and omits the other sections.
Employees paid by imported Xero pay items are not modified.

Weekly pay runs aligned to the roster week are assumed, and ADR 0008's weekly
rate rollover is unchanged. Nothing in this pipeline blocks a venue user.
Situations that need manual payroll correction are reported only to platform
super admins through an operational incident whose email carries no payroll
content.

## Consequences

- Xero connections need `payroll.employees`; existing venues reconnect once,
  when switched on.
- The change ships dormant and is switched on per venue by a platform super
  admin; see the workstream's Release section.
- About 38 items are created once per organisation, with no yearly duplication
  and no owner approval step for pay items.
- One rate per item per employee per pay run. A mid-period level or basis change
  or a non-weekly period crossing a rate change is submitted unchanged and needs
  manual adjustment. Xero prices timesheet lines from the template when they
  are added and does not reprice open drafts when a template changes, so
  concurrent drafts are not affected.
- Award cl 22.1 whole-day higher duties is detected and reported, not
  calculated, so timesheet entries remain independently calculated.
- Payslips show weekend and higher-level hours as ordinary hours plus separate
  difference lines.
- Sealed `hospitality-award-v1` calculations stay readable; preparation
  re-approves unsubmitted ones under the new version.

## Alternatives Considered

- Write `LeaveAccrualLines` onto each draft payslip.
- "Multiple of ordinary earnings rate" items with leave accrual enabled.
- Dated full-rate items for every level, condition and higher-duties pair.
- A zero-rate "leave-eligible hours" item as the Ordinary Earnings Rate.
- Rate rollover by Xero pay period rather than roster week.
- Blocking unsupported pay periods or failed template writes.

## Links

- Tickets: none; delivered without GitHub issues by owner decision.
- Workstreams: [`docs/workstreams/xero-leave-accrual.md`](../workstreams/xero-leave-accrual.md)
- Living docs: [`Application/Xero/SPEC.md`](../../Application/Xero/SPEC.md),
  [`Application/WageEngine/SPEC.md`](../../Application/WageEngine/SPEC.md),
  [`specs/hospitality-award-wage-compliance-matrix.md`](../../specs/hospitality-award-wage-compliance-matrix.md),
  [`Application/LeaveAccrual/README.md`](../../Application/LeaveAccrual/README.md),
  [ADR 0008](0008-date-native-roster-windows.md)
