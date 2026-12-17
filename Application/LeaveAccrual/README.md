# Leave Accrual

Part-time leave accrual for timesheets submitted to Xero. This is a manually
run, read-only diagnostic. Xero is the accrual authority: from
`hospitality-award-v2` onward Bepis publishes every Award hour on Ordinary
Hours, the employee's Ordinary Earnings Rate, so Xero accrues leave itself
([ADR 0012](../../docs/adr/0012-xero-accrues-leave-from-general-ordinary-pay-item.md)).
The diagnostic remains for the pre-release backlog and for auditing Xero's
accrual against Bepis hours.

## Start Here

- `Calculate.hs` - pure calculation. Segments in, counted hours, exclusions,
  leave and flags out. No database, provider or clock access.
- `Types.hs` - diagnostic flags and their stable CSV codes.
- `BacklogSource.hs` - read-only Bepis loader: current submissions, each entry
  once, with the sealed calculation that was actually sent.
- `XeroEvidence.hs` - pure comparison of what Bepis sent with what Xero holds.
- `Backlog.hs` - orchestration over injected Xero access, row assembly, CSV.
- `BacklogRun.hs` - the only place that obtains tokens and builds provider calls.

## Rules

- Only part-time (`permanent`) entries accrue. Casual hours never do.
- Only worked ordinary, Saturday, Sunday and public-holiday time counts.
  Minimum-payment top-ups, imported flat-rate items and additions are excluded
  and reported, never counted.
- Counted hours are capped at 11.5 per Operational date and 38 per roster week.
  The excess is reported as excluded, with a flag, so a person decides whether
  it was overtime.
- Annual leave is 1/13 hour, personal/carer's leave 1/26 hour, per counted hour,
  rounded to four decimals per pay period.
- Bepis hours win. Xero only decides whether a submission is processed and
  raises review flags. Xero reports a posted-pay-run timesheet as `Completed`
  through the v2 API (confirmed live); `PROCESSED` is accepted for v1.
- Provider access is GET only: one timesheet list per 100 timesheets for the
  whole range, one employee list, and a timesheet's lines only when totals
  disagree. Requests are made one at a time, spaced apart.

See `Application/Xero/SPEC.md` for the integration contracts this builds on.
