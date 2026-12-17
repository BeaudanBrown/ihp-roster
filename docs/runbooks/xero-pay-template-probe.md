# Xero Pay-Template Merge Probe

## Purpose

Establishes whether a Payroll AU v1 `POST /Employees/{EmployeeID}` with a
partial `PayTemplate` merges lines or replaces the employee's whole template.
[ADR 0012](../adr/0012-xero-accrues-leave-from-general-ordinary-pay-item.md)
template writes cannot ship until this is known. See
[`docs/workstreams/xero-leave-accrual.md`](../workstreams/xero-leave-accrual.md#provider-evidence).

## Safety Boundaries

- Run only on staging against the Xero AU **demo company** with fake data. The
  probe reads `GET /Organisation` and refuses to write unless Xero reports
  `IsDemoCompany: true`, in addition to the exact tenant-id gate.
- Each run performs one employee write. The output contains line counts and
  verdicts only, with no names, identifiers or amounts. Xero validation messages
  are printed only after the demo gate has passed.
- The probe uses the stored access token and never rotates tokens. Open the Xero
  page first if the token is near expiry.
- The probe refuses CI and requires all of: `XERO_ALLOW_LIVE_PROBE=1`, an
  exact `XERO_ALLOW_LIVE_PROBE_TENANT_ID`, and
  `XERO_ALLOW_LIVE_WRITE_PROBE=pay-template`.
- The connection must have granted `payroll.employees`. Bepis now requests it;
  reconnect the staging demo connection once after deploying this change.

## Demo Company Preparation

In Xero, choose one demo employee whose pay template has at least two earnings
lines, a super line, a deduction or reimbursement line, and assigned leave
types. Record the employee UUID and the UUID of one earnings rate on that
template, for example a rate-less "Test Ordinary" item. Keep the identifiers
outside Git.

## Procedure

Run each phase from the staging checkout. Add the phase's arguments to the
common prefix:

```bash
XERO_ALLOW_LIVE_PROBE=1 \
XERO_ALLOW_LIVE_PROBE_TENANT_ID='<demo tenant id>' \
XERO_ALLOW_LIVE_WRITE_PROBE=pay-template \
bash ./bin/in-env xero-pay-item-probe app \
  --connection-id='<bepis connection uuid>' --employee-id='<employee uuid>' \
  <phase arguments>
```

1. `--probe-pay-template=ordinary-rate-noop`: rewrites only the existing
   Ordinary Earnings Rate. Expect `PRESERVED`.
2. `--probe-pay-template=partial-earnings-line --earnings-rate-id='<uuid>' --rate=28.50`:
   sends one entered-rate earnings line.
   - `MERGED` means template writes may send only the lines Bepis manages.
   - `REPLACED` means stop and continue to step 3.
3. Only after `REPLACED`, restore the employee's template in Xero by hand, then
   run `--probe-pay-template=full-template-round-trip --earnings-rate-id='<uuid>' --rate=29.00`.
   It writes the whole template read back from Xero with one rate changed.
   - `MERGED` means template writes must read, modify and write back the whole
     template.
   - Anything else means the ADR 0012 template design needs revisiting.

`INCONCLUSIVE` means the other lines survived but Xero did not report the
requested rate. Inspect the employee in Xero before drawing a conclusion.

## Recording Evidence

Record the date, the release commit, and each phase's verdict and category
counts in the workstream's Provider Evidence section. Do not record identifiers
or payroll values.
