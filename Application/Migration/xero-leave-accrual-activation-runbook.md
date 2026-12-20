# Xero leave accrual activation (ADR 0012)

ADR 0012 ships dormant. Deploying it changes nothing for any venue: approvals
stay `hospitality-award-v1`, Xero submission is unchanged, and no venue is
asked to reconnect. A platform super admin then switches venues on one at a
time.

## What deployment does

- `1797768000.sql` adds `xero_leave_accrual_activations` (one row per
  switched-on venue). It is additive and needs no backfill.
- The same migration restores connections that the earlier staging-only
  revision `1797513600` marked `reauthorization_required`. It matches only
  rows with that revision's exact message that still lack `payroll.employees`.
  Production never ran `1797513600` before this one, so no production row
  changes. Tokens were never cleared, so restored connections work.
- New Xero connections request `payroll.employees`. Existing connections keep
  their scopes until their venue is switched on.

## What switching a venue on does

In one transaction, which is rolled back entirely on any error:

1. Records the activation. From then on, new approvals and drafts at the
   venue use `hospitality-award-v2` (ordinary hours plus differences).
2. Re-approves every approved `hospitality-award-v1` Award timesheet from
   the start of the venue's current roster week onwards, using current pay
   facts, through the audited approval engine. Each re-approval records the
   super admin as approver and `upgradeReason =
   xero_leave_accrual_activation` in its audit payload. Earlier weeks keep
   v1.
3. Cancels unfinished Xero upload runs for the venue, so owners restart
   Upload timesheets with the converted entries.
4. Marks the venue's active Xero connection `reauthorization_required` when
   it lacks `payroll.employees`. The owner sees the Reconnect prompt.
5. Records an `xero_leave_accrual_activated` audit event with counts.

Timesheets that cannot be converted (for example a stale award rate or a
changed pay setting that now blocks approval) keep v1 and are listed. When
the owner uploads, preparation retries them automatically.

Activation refuses while any Xero timesheet write for the venue is still
pending, and when the venue is already switched on.

The totals can change: v2 pays the employee's own level when a shift type's
level is lower (Award cl 22.3), and current pay facts are used. Changes over
5 cents are listed in the preview.

## Rehearse on a copy of production

Never point a rehearsal at a database that holds live Xero tokens which the
rehearsal host can decrypt, and disable outbound email. Activation itself
never calls Xero, but the copy must not run workers.

```bash
XeroLeaveAccrualActivation --preview --database DATABASE --actor SUPER_ADMIN_UUID
```

Preview rolls back every venue's transaction; it writes nothing. Output is
tab-separated: one `venue` line per dormant venue with `from=`,
`converted=`, `failed=`, `changed=`, `cancelledPreparations=` and
`reconnect=`, then `changed` lines (staff, day, entry, cents before, cents
after) and `failed` lines (staff, day, entry, reason).

Review every `failed` and `changed` line before switching that venue on.

To rehearse a switch-on on the copy:

```bash
XeroLeaveAccrualActivation --apply --database DATABASE --actor SUPER_ADMIN_UUID --venue VENUE_UUID
```

## Switch a venue on in production

1. Choose a time when the venue is not uploading timesheets.
2. Sign in as a super admin and switch to the venue on the Support page.
3. In **Xero Leave Accrual**, click **Preview switch-on**. Review the
   changed and failed lists.
4. Type the venue name and click **Switch on leave accrual**.
5. If the report says the owner must reconnect, reconnect Xero for the venue
   (Upload timesheets offers Reconnect Xero), or ask the owner to.
6. Upload timesheets as normal. Check the venue's first payslips in Xero.

## Recovery

There is no switch-off. Converted calculations are immutable ledger rows;
the v1 calculations remain in history. If a venue must go back:

- Do not delete the activation row while any v2 entry is unsubmitted.
- Correct individual timesheets by unapproving and reapproving them; with the
  activation row present they reseal as v2.
- A full revert needs a separately reviewed data repair and a backup.
