# Xero Leave Accrual Staging Test

Operator procedure for validating ADR 0012 end to end against the Xero AU Demo
Company on staging. Staging only; never run on production.

## 1. Seed Bepis

`SeedXeroLeaveStagingTest` creates a new venue, an owner login, three linked
staff and eight approved timesheets for one week. The seed switches the new
venue on for leave accrual before approving, and approval runs through the
production approval engine, so the sealed ledgers are `hospitality-award-v2`.
To test the switch-on itself, use the Support page's **Xero Leave Accrual**
panel on a separate venue that has v1 timesheets (see
`Application/Migration/xero-leave-accrual-activation-runbook.md`).
It never calls Xero and never changes existing venues, users or timesheets.

Requirements:

- the week start is a Monday that is a VIC statewide public holiday in the
  staging database, such as 2026-12-28 (Christmas Day substitute) or
  2027-03-08 (Labour Day); the seed checks this and refuses otherwise;
- FWC MAPD rates are fresh (within 8 days) and DataVic holidays within 45 days
  for every calendar year the week touches (28 Dec 2026 needs 2026 and 2027);
- `SEED_XERO_LEAVE_STAGING_TEST=confirm` is set; CI is refused.

On rozzy, the one-shot `rozzy-staging-seed-xero-leave-test` service runs
`/bin/SeedXeroLeaveStagingTest` from the pinned staging package with the
staging database and secrets:

```bash
sudo systemctl start rozzy-staging-seed-xero-leave-test
journalctl -u rozzy-staging-seed-xero-leave-test -n 40 --no-pager
```

The service reads its arguments from
`/var/lib/rozzy-staging-seed/args`, for example:

```
--week-start=2026-12-28 --owner-email=leave-test@example.com --password=<12+ chars>
```

The log lists the venue, owner login, the three staff and each seeded shift.

| Staff | Bepis | Purpose |
| --- | --- | --- |
| A Avery Leavetest | Part-time, Level 2 | holiday loading and top-up, ordinary with break, Level 4 higher duties, evening, Saturday, Sunday with missed meal break |
| B Blake Leavetest | Part-time, Level 3 | Level 1 shift paid at own Level 3 (cl 22.3) |
| C Casey Leavetest | Casual, Level 2 | 1 h Saturday shift topped up to 2 h; no leave |

## 2. Prepare the Xero Demo Company

1. Create employees Avery, Blake and Casey Leavetest. Give Avery a non-Bepis
   pay-template line (e.g. an allowance) and note each Ordinary Earnings Rate
   and leave balance.
2. Put all three on a weekly payroll calendar and create a draft pay run for
   the seeded week.

## 3. Connect and submit

Sign in to staging as the seeded owner, connect the Demo Company, open Staff
mappings and map the three staff. Then Upload timesheets for the seeded week,
choose an account if asked, select all and Confirm and submit.

## 4. Verify

Use the venue's Payroll Earnings CSV for the week as the expected answer and
follow the checks in the workstream's staging test checklist
([xero-leave-accrual](../workstreams/xero-leave-accrual.md)). Expected leave
from worked ordinary hours:

| Staff | Leave-bearing hours | Annual (÷13) | Personal (÷26) |
| --- | --- | --- | --- |
| Avery | 29 | 2.2308 | 1.1154 |
| Blake | 6 | 0.4615 | 0.2308 |
| Casey | 0 | 0 | 0 |

Support should show one `xero_pay_adjustment` incident reporting only
`part_time_hours_without_leave`.

## Cleanup

The seeded venue is ordinary staging data. Run the seed again with a new
`--venue-name` and `--owner-email` for another clean attempt; staging is
refreshed from production by its own reset procedure.
