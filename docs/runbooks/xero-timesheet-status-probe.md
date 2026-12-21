# Xero Timesheet Status Probe

## Purpose

Bepis refuses every Xero timesheet that is not a Draft (`BlockXeroNonDraft` in
`Application/Xero/Timesheets/Reconciliation.hs`). That is Bepis's own rule. The
probe measures what Payroll AU actually does, so the decision to submit
timesheets as Approved (and to resubmit after a change) rests on evidence.
The vendored spec has `POST /Timesheets/{id}/Approve`, `POST
/Timesheets/{id}/RevertToDraft` and `DELETE /Timesheets/{id}`, but says nothing
about editing a timesheet that is already Approved.

## What It Does

Against the Xero AU Demo Company only:

1. **Finds the connection.** An active connection whose stored organisation
   name contains "Demo Company", which Xero also reports as a demo company
   (`IsDemoCompany`). It stops if there is no match or more than one.
2. **Chooses a target.** The newest draft pay run, and an active employee on
   that run's calendar with an ordinary earnings rate and no timesheet for the
   period. Employees whose last name is `Leavetest` (the staging leave test's)
   are skipped unless `--employee-id` names one.
3. **Runs the steps** on one throwaway timesheet, created with Payroll AU v1
   like the application (v2 creation is gated off), approved and reverted
   through the v2 endpoints, sending 1, 2 and 3 hours so
   each step's effect is visible in the hours Xero reports afterwards:
   create draft, Approve, replace lines while Approved, RevertToDraft, replace
   lines while Draft, Approve again.
4. **Cleans up.** It always reverts (if Approved) and deletes the timesheet,
   then confirms it is gone, even after a failure.
5. **Prints** HTTP statuses, timesheet statuses and hours, four yes/no
   findings, the cleanup result, and a conclusion. No names, identifiers or
   amounts. Xero validation messages appear only after the demo check passed.

## Safety

- Refuses CI and any organisation Xero does not report as a demo company.
- Requires `XERO_ALLOW_LIVE_WRITE_PROBE=timesheet-status`. The pay-template
  probe's value does not enable it.
- Uses the stored access token and never rotates it.
- Needs `payroll.timesheets` on the connection.

## Operator Steps (Staging)

1. Bump the staging app pin in `bepis-dotfiles` to a commit containing the
   probe and switch rozzy.
2. Connect the Demo Company on a staging venue and open **Staff mappings**,
   which starts a sync that refreshes the stored access token. The probe never
   refreshes it, and a token lasts 30 minutes, so run it within about 25
   minutes. (Opening the Xero page alone does not refresh it.)
3. In Xero, make sure the Demo Company has a **draft pay run** and at least one
   spare employee on that calendar with no timesheet for its period.
4. Run and read:

   ```bash
   sudo systemctl start rozzy-staging-xero-timesheet-status-probe
   journalctl -u rozzy-staging-xero-timesheet-status-probe -n 60 --no-pager
   ```

From a development checkout:
`XERO_ALLOW_LIVE_WRITE_PROBE=timesheet-status bash ./bin/in-env xero-pay-item-probe app --probe-timesheet-status=auto`.

## Reading The Result

| Conclusion | Meaning for Bepis |
| --- | --- |
| an Approved timesheet's lines can be replaced directly | The non-Draft block is Bepis's own rule; resubmission could replace in place and approve again. |
| cannot be replaced, but RevertToDraft then replace then Approve works | Resubmission needs a revert step before the replace. |
| inconclusive | Read the step lines, check the Demo Company, rerun. |

A replace counts only when Xero returns 2xx **and** the hours it then reports
equal the hours sent, so a call accepted but ignored is not mistaken for
success. A Processed timesheet (in a posted pay run) is not probed; keep
blocking it regardless.

Paste the output into the workstream's Provider Evidence section.
