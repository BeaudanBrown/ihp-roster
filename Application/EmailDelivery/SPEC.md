# Email Delivery Contract

## Boundary

`Application.EmailDelivery` is the single durable application-mail transport boundary.
Domains own mail kinds, semantic event keys, recipient eligibility, domain references,
templates, and delivery-time validity rules. The shared pipeline owns persistence,
recipient-address snapshots, permanent deduplication, transport, retry behavior, and
terminal delivery outcomes.

## Envelope

All delivery uses the `email_delivery` `AppJob` kind. Existing schema-v1
payloads and permanent dedupe identities remain unchanged. Each v1 envelope contains:

- a versioned domain mail kind;
- one snapshotted recipient account ID and address; and
- one durable domain-reference ID.

Rendered subjects, bodies, generated URLs, secret tokens, and SMTP credentials never
belong in the payload, job result, or application logs. `related_table`, `related_id`,
`venue_id`, and `requested_by_user_id` provide bounded operational provenance.

## Delivery semantics

- Each eligible account receives a separate job, including accounts sharing an address.
- Dedupe identity combines mail kind, domain semantic event key, account ID, and a
  normalized SHA-256 recipient-address digest. The unique email-job index makes this
  identity permanent across every terminal status.
- SMTP is at-least-once. A process failure after provider acceptance but before the
  success update may result in duplicate receipt.
- Transport exceptions are projected to the private safely printable AppJob boundary
  exception and use IHP's existing retry lifecycle, whose shared maximum is ten attempts.
  Raw SMTP diagnostics never enter `last_error`; unrelated queue jobs continue normally.
- Successful SMTP completes as `sent`. Disabled delivery completes as
  `delivery_disabled` and is never replayed when delivery is later enabled. A domain
  handler may complete obsolete/missing references as `delivery_skipped`.
- Results contain only delivery status, mail kind, domain-reference ID, and a bounded
  skip reason. Failure details remain in the queue's existing bounded error field.

## Payroll group mail

Version 2 is a closed payroll-group envelope containing the mail kind and retained
`payroll_report_runs` reference, not an invented account identity. The run owns the
immutable external recipient list and export artifact. Group enqueue shares the
permanent email-job dedupe index. Raw-MIME construction supports all recipients in
To and Reply-To; the SMTP call remains exclusively in `Application.EmailDelivery`.
Existing version-1 mail is unchanged.

Payroll sends revalidate cancellation/selection revisions and artifact expiry before
dispatch. Delivery-disabled outcomes are terminal. The adapter commits an uncertain
attempt before calling SMTP; a crash or transport exception never causes a blind
whole-list retry. The pinned SMTP interface cannot distinguish every failure phase,
so transport exceptions are conservatively acceptance-unknown. Pre-transport queue
failures retain normal IHP retries. Only explicit updated sends recover uncertain
or partially delivered reports; they generate new snapshots for the full current list.

Adverse provider events are sticky at the report level, including older events:
another recipient's delivered event cannot erase a group bounce. Exact Message-ID/
provider-ID correlation remains authoritative. Minimal, deduplicated operational
incidents alert active platform super admins; report addresses and payroll bytes
never enter operational alerts. The mail attachment cap is 29,000,000 decoded bytes,
leaving MIME/base64 headroom under Resend's 40 MB encoded message limit.
## External report envelopes (schema v3)

Schema v3 explicitly names a `venue-report-recipient` by immutable recipient,
venue, and report IDs; its permanent `email-delivery-v2` identity includes the
frozen report reference and normalized address digest. Neither a user account
nor a parallel job kind is created. The shared enqueue permits only the Daysheet
report mail kind. V1 invitation record IDs are not reinterpreted as accounts.

Before each attempt, shared dispatch checks job provenance and holds the scoped
recipient lock through resolution, delivery, and completion. Removed identities
stay cancelled even after the same address is re-added. Addition alone enqueues
nothing. Results/logs contain bounded statuses/reasons, never the destination or
rendered report. Provider correlation, safe transport errors, and retries remain
shared.

`Status.deliveryProgress` projects independent closed queue/provider facts for
customer-facing history. Queue success never implies provider acceptance or inbox
delivery. Acknowledgement failure/retry can coexist with retained SMTP acceptance;
removal cancels remaining attempts without erasing known provider outcomes. Raw
provider errors and payloads are never returned by this projection.

The installed `Application.Daysheet.ReportDelivery` resolver verifies the frozen
reference's venue/report, exact captured recipient membership and immutable
address before returning selected HTML/plain-text content. It reads the sealed
selected document and definition-capture identity, never live Daysheet values or
current calculations. Missing references skip; malformed retained content fails
closed rather than reconstructing a report. The explicit resolver injection seam
remains for controlled transport tests. Recipient management UI integration
belongs to the Daysheet designer/daily workflow.

Removal waits for an already in-flight delivery holding its lock. Provider
acceptance cannot be recalled; at-least-once delivery remains possible across a
provider-accepted/local-completion failure. Cancellation governs subsequent
attempts, not messages already accepted by the provider.

## Feedback mail kind

`feedback_submitted_v1` selects every active platform super-admin account at enqueue
time. Its recipient address is authoritative after enqueue and is not revalidated at
delivery. Feedback persistence and all recipient jobs commit in one transaction.

The job stores the feedback row ID rather than feedback content. Delivery loads the
feedback, venue, submitter, and venue timezone, then renders explicit HTML and plain
text with escaped feedback content, triage diagnostics, an explicitly labelled
venue-local timestamp, and the Feedback review URL. Sender and reply-to remain
system-controlled. Moderation does not enqueue submitter notifications.

## Wage-source incident mail

FWC and DataVic health checks now reconcile one source-scoped operational incident
instead of sending independently for failure, missing, stale and annual symptoms.
The retained health-check result contains bounded diagnostic snapshots for Support,
while the incident event is the durable mail reference. Final refresh failures still
qualify only after the tenth attempt. Successful refreshes enqueue immediate recovery
reconciliation plus a check just after the 8-day or 45-day freshness boundary; the
host refresh sweeps also enqueue reconciliation independently of each refresh attempt.

Symptoms are aggregated before dispatch. Provider failure remains distinct from
usable payroll coverage, and a verified holiday override may mitigate affected-year
coverage without resolving DataVic provider failure. Higher declared payroll impact
can create one escalation; unchanged polls create no reminders. DataVic coverage uses
the Melbourne-local previous, current and next years. Annual FWC evaluation begins
with the earliest affected active venue calendar and is the only condition deferred
when no active venue exists. Active platform super admins are snapshotted per event;
a queued event remains deliverable after later source or recipient changes.

Legacy wage-source mail kinds remain dispatchable for already queued jobs. The cutover
migration seeds only a bounded incident sentinel from historical jobs, preserving all
old queue history while suppressing blind deployment re-alerts until recovery and a
genuine recurrence.

## Award drift and billing mail kinds

Award-drift envelopes reference the retained current `fwc_mapd_awards` snapshot and
reconstruct its comparison with the immediately preceding snapshot at delivery.
Billing lifecycle envelopes reference a `billing_events` row whose bounded JSON array
retains category and period facts; operational failure envelopes reference their
source `AppJob`. Neither envelope stores rendered content or provider details.

Both domains revalidate current eligibility at delivery while preserving the
snapshotted destination address. Award drift requires an active platform super admin.
Billing requires an active super admin or active unarchived venue-owner membership;
operational failures remain support-only. Their former feature transport job kinds are
retired audibly by migration and have no runtime handlers.

## Roster notification and RSA reminder mail kinds

Roster envelopes reference one immutable `roster_notification_runs` row per
snapshotted account and address. Delivery validates the envelope relationship,
venue, run identity, snapshot version, and exact recipient entry. It renders only
that recipient's assigned shifts and the snapshot's Open shifts, so later roster
changes cannot reveal another staff member's schedule. Related shared-job states
continue to drive run summaries; successful, disabled, and terminal-failure
outcomes publish the existing status resource.

RSA reminder envelopes reference one `staff_documents` row and snapshot its linked
account and address. The domain rechecks that the expiring/expired event remains due
and that the staff member remains linked to that account. Successful and disabled
outcomes atomically mark the reminder sent; expired reminders also mark the document
expired. SMTP exceptions leave those facts unchanged and use shared retries.

Migration `1788001800.sql` retires only active legacy roster/RSA transport jobs with
`retired_during_email_pipeline_migration`. Terminal history is retained, and neither
legacy producer, handler, nor delivery callback remains.

## Invitation mail kinds

Venue and venue-onboarding invitations enqueue atomically with their invitation row.
Because the recipient has no account yet, the envelope's recipient-identity field uses
the invitation record ID while the domain reference points to that same retained row;
the destination address is snapshotted normally. Payloads contain no generated URL or
separate secret token. Acceptance URLs are generated only during delivery.

Delivery serializes against acceptance, renewal, and revocation with the existing row
locks. It revalidates the snapshotted address, invitation status, consumption,
replacement/revocation, and expiry before rendering. Obsolete envelopes complete as
`delivery_skipped`; valid sent and disabled envelopes atomically update the invitation's
bounded delivery facts with the shared job outcome. Provider exceptions use shared
retries, and final failure stores only a generic bounded invitation error.

Migration `1788002400.sql` audibly retires only active
`venue_invitation_delivery` and `venue_onboarding_invitation_delivery` jobs while
retaining terminal history. Their direct send helpers, producers, and registry handlers
no longer exist.

## Account-security mail kinds

Email verification, password reset, passkey setup, and passkey recovery persist their
token and enqueue one envelope atomically. Payloads reference only token-row/account IDs
and the snapshotted destination; raw tokens and generated URLs never enter `app_jobs`.
Password/passkey rows retain authenticated-encrypted delivery material only until shared
completion. Migration `1788003000.sql` adds nullable, constrained columns without
backfilling or changing existing active-token validity.

Delivery holds the token row lock while revalidating one-time consumption, expiry,
account activation, current address, verification state, self-issuance provenance, and
administrator/venue authority. It generates the URL from the retained token row only
then. Enabled obsolete jobs are `delivery_skipped`; disabled jobs are
`delivery_disabled`; sent, skipped, disabled, consumed, replaced, revoked, and final
failure paths clear recoverable password/passkey delivery material. Direct account-mail
transport and domain-specific transport fakes no longer exist.

## Host watchdog direct delivery

The Rozzy host watchdog is the sole worker-independent exception to queued
application delivery. Its systemd-owned local outbox snapshots active platform
super-admin recipients through security-definer database functions exposed only
to the peer-authenticated `bepis_watchdog` role. It sends the same bounded
operational transition through Resend with a stable event/recipient idempotency
key, then mirrors the incident event and aggregate direct dispatch outcome into
Support. It never reads customer/payroll records or application provider secrets,
and cannot send business notifications. Database or Resend failure retains the
same local event for retry; it does not create reminders or a fallback channel.
The same boundary projects only Rozzy's latest backup-snapshot and isolated
restore-verification timestamps plus bounded unit result labels. Backup contents,
snapshot identifiers, repository credentials and routine success email remain
outside the application database.

## Closed transport architecture and operations

The production mail-kind producer registry is closed and checked against the dispatch
guards in `Application.EmailDelivery`. `email-transport-check` rejects any production
`IHP.Mail` transport import or `sendMail` use outside that module, stale or unknown
`EmailDeliveryRequest` mail-kind producers, and all retired feature transport job-kind
literals. `IHP.MailPrelude` remains available to HTML/plain-text template modules.

Migration `1788003600.sql` is the final bounded reconciliation for every known legacy
mail job kind. It retires active rows only, retains terminal history, and is paired
with removal enforcement so those kinds cannot re-enter production source. Runtime
configuration, sanitized inspection, rollout, controlled live evidence, and
rollback/recovery procedures are maintained in `Application/EmailDelivery/README.md`.
