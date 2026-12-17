# Xero Pay-Template Merge Probe

## Purpose

Establishes whether a Payroll AU v1 `POST /Employees/{EmployeeID}` with a
partial `PayTemplate` merges lines or replaces the employee's whole template.
[ADR 0012](../adr/0012-xero-accrues-leave-from-general-ordinary-pay-item.md)
template writes cannot ship until this is known. See
[`docs/workstreams/xero-leave-accrual.md`](../workstreams/xero-leave-accrual.md#provider-evidence).

## What It Does

One command:

1. **Finds the connection.** It considers only active connections whose stored
   organisation name contains "Demo Company". Xero must also report each one
   as a demo company (`IsDemoCompany`) through its own stored token. The probe
   stops if there is no match, or more than one.
2. **Chooses an employee.** It reads up to 20 active demo employees, paced
   under Xero's rate limit. It picks the one whose pay template has a
   rate-per-unit earnings line to rewrite, preferring the Ordinary Earnings
   Rate line, and the most other lines whose survival can be observed.
3. **Measures two writes**, each against a fresh read:
   - an Ordinary-Earnings-Rate-only write;
   - a one-line entered-rate earnings write at a rate that differs from the
     current one.
4. **Restores.** It always writes back the saved template and Ordinary Earnings
   Rate, even after a failure, and confirms the result matches the original.
   If the partial write had replaced the template, this restore is also the
   whole-template write-back test.
5. **Prints a summary block** containing only counts, verdicts and a conclusion.

## Safety Boundaries

- Writes go only to an organisation that Xero reports as a demo company.
  Connections not named like a demo company are never sent to Xero, so a
  production-cloned staging database cannot use a customer's credentials.
- Requires `XERO_ALLOW_LIVE_WRITE_PROBE=pay-template` and refuses CI.
- Uses the stored access token and never rotates it, so it cannot race the
  application's own token refresh.
- Output contains no names, identifiers or amounts. Xero validation messages
  appear only after the demo check has passed.

## Operator Steps

1. Deploy to staging. In Bepis, connect or reconnect the Xero AU Demo Company
   so `payroll.employees` is granted.
2. Open that venue's Xero page, so the stored access token is fresh. A token
   lasts 30 minutes.
3. Make sure at least one demo employee's pay template has a rate-per-unit
   earnings line and one other line, such as super, a deduction, leave, or a
   second earnings line. Xero's default AU demo employees normally qualify; if
   none does, the probe says what to add.
4. Run:

   ```bash
   XERO_ALLOW_LIVE_WRITE_PROBE=pay-template \
     bash ./bin/in-env xero-pay-item-probe app --probe-pay-template=auto
   ```

   Pass `--connection-id=<uuid>` only if several demo connections exist, and
   `--employee-id=<uuid>` to force a specific employee.

5. Paste the summary block into the workstream's Provider Evidence section.

## Reading The Conclusion

- *may send only the lines Bepis manages*: the partial write merged.
- *must read, modify and write back the whole template*: the partial write
  replaced the template, but the full write-back restored it exactly.
- *need revisiting*: neither form is safe.
- *inconclusive*: rerun, or inspect the employee in Xero.

If the summary shows `DIFFERS` or `FAILED` for the restore, the command exits
non-zero. Check that employee in Xero.
