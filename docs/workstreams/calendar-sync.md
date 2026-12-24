# Calendar Sync

GitHub issues: none yet. Proposed issues are drafted at the end of this file.

Sync core: `Application/CalendarSync/`.

Affected living contracts: `specs/02-domain-model.md`,
`specs/03-access-control-and-auth.md`, `Application/Async/README.md`,
`specs/11-first-client-document-pack/01-privacy-policy-draft.md`,
`specs/11-first-client-document-pack/06-subprocessor-register-template.md`.

## Unresolved Intent

Staff can connect a personal Google account so their published shifts appear in
Google Calendar within seconds of publication. Sync is one-way, from Bepis to
the calendar. Google is the first provider; the design must allow others.

### Product behaviour

- A staff member connects and disconnects from their own profile. Bepis creates
  one "Bepis shifts" calendar for them, covering every venue and roster group.
- Connecting adds published shifts from the start of today onwards.
- Bepis creates the calendar before saving a connection, so an account without a
  calendar service is refused rather than shown as connected.
- Publishing a roster, or filling or reassigning an open shift on a published
  roster, syncs the affected staff. This is independent of the manager's
  roster notification email.
- Returning a roster to Draft leaves its events in place for 2 hours.
  Republishing within that time reconciles them. Otherwise Bepis removes the
  upcoming events.
- Shifts that have ended are never changed or removed by sync.
- An event has the title "Shift type · Venue", the shift times, and the roster
  group and a Bepis link in its description. It never names coworkers or includes
  roster day notes.
  Reminders follow the person's own calendar settings.
- Edits made to an event in the calendar are overwritten the next time that
  shift syncs. Bepis does not watch for them.
- If the person deletes the whole calendar or revokes access, Bepis marks the
  connection as needing reconnection and shows them a badge. It does not
  recreate the calendar silently or email them.
- Disconnecting, after a confirmation, deletes the Bepis calendar, including past
  shifts, then revokes
  access and erases the stored tokens.
- When a first connection fails, Bepis hands back the access it was given. It
  keeps the access when reconnecting fails, because providers withdraw access for
  the whole app and an existing connection may depend on it.
- Leaving a venue removes that venue's upcoming shifts immediately, without the
  2-hour hold. Deactivating a user disconnects their calendar.
- Managers cannot see who has connected.
- Super admins are emailed only about system-wide failures, such as rejected
  client credentials, a disabled provider API, unreadable stored access, or three
  or more calendars failing for 30 minutes. They get one email when a problem
  starts and one when it ends. One person revoking
  access is not an incident.
- There is no per-venue switch. The feature is hidden where provider
  credentials are not configured.

### Out of scope

Signing in with Google, reading a person's own events, clash detection, manager
or whole-roster calendars, calendar subscription links, and other providers.

## Boundaries And Constraints

### Google

- Request only `https://www.googleapis.com/auth/calendar.app.created`. It can
  manage calendars Bepis creates and cannot read the person's other events. The
  Cloud Console classified it as non-sensitive on 2026-12-23, so production
  needs brand verification but not sensitive-scope review.
- Bepis does not request the Google account's email address, so the profile
  cannot show which account is connected.
- Testing-mode grants expire after 7 days. Production must use a separate Cloud
  project that is External and In production.
- The API is free within Standard Tier limits: 10,000 requests a minute per
  project and 600 per user.

### Security and tenancy

- A connection belongs to a user, not a venue. Shifts are included only through
  an active staff record and active venue membership.
- Only the real signed-in user may connect or disconnect. Support impersonation
  must not start, complete or remove a connection.
- OAuth state is random, short-lived, single-use and bound to the user. Use PKCE
  and check the granted scope before activating a connection.
- Encrypt tokens with authenticated encryption, following
  `Application/AccountSecurityEmail/TokenCipher.hs`. The Xero cipher is
  unauthenticated AES-CTR and should not be copied. Use a dedicated key.
- Tokens, provider payloads and event contents never enter logs, telemetry, job
  payloads, `last_error` or user-facing copy.
- Staging must use its own client and encryption key. The staging database
  refresh must delete copied calendar connections, OAuth states, event links and
  queued sync jobs before the staging worker starts.

### Provider boundary

The core decides what should be in a calendar and owns holds, comparison,
retries, connection status and event links. It has no provider-specific types.

A provider adapter supplies only: build the authorisation URL, exchange a code,
refresh access, revoke access, create and delete a calendar, and upsert and
delete an event. It maps provider failures to a small closed set: retry later,
reconnection required, calendar missing, account without calendars, application
misconfigured (with which problem an operator must fix), and rejected request.

Use an ordinary Haskell record of operations and a provider enum. Do not build a
plugin system. A future subscription link would read the core's shift list
directly and would not need an adapter.

### Data

| Record | Purpose |
| --- | --- |
| `calendar_connections` | User, provider, encrypted tokens, calendar ID, status, requested and synced revisions |
| `calendar_oauth_states` | Pending connection attempts |
| `calendar_event_links` | Connection, roster slot, provider event ID, fingerprint of the last content written |
| `roster_days` hold time | When events for an unpublished day may be removed |

One active connection is allowed per user and provider. All changes are additive.

The hold belongs on the roster day rather than a week. Publication is stored per
day, and changing a venue's roster start day can return days to Draft and redraw
week boundaries (`normalizePublishedRosterWindows`). Every path that changes
publication state must set or clear the hold.

A hold counts only while its day is Draft. The database deliberately does not
enforce that: after a rollback, an older application version that knows nothing
of holds must still be able to publish.

### Sync correctness

- A roster change increments `requested_revision` on each affected connection
  and enqueues a job in the same transaction. A provider outage therefore never
  blocks publication, and a committed change cannot lose its sync request.
- Do not use the `app_jobs` dedupe key for sync requests. It suppresses a new
  request while a matching job is running, delayed or backing off. Enqueue one
  job per request instead; a job exits when its connection is already up to date.
- Only one job syncs a connection at a time. Use a short expiring lease, not a
  database lock held during network calls. A job that finds the lease taken
  reschedules itself.
- A job records the revision it read before loading shifts, and marks only that
  revision as synced.
- For each connection, compare wanted shifts with event links, then upsert or
  delete the difference. Unchanged fingerprints make no provider call.
- Retry provider outages for about two days, well beyond the job runner's own
  limit. Later changes always request a fresh sync.
- Every sync leaves links for a held day untouched, whatever triggered it. Hold
  expiry enqueues a normal sync that rechecks current state. Inactive staff or
  memberships bypass the hold.
- Derive event IDs from the roster slot ID so that a retried create cannot
  duplicate an event. Confirm in staging how Google treats reuse of a deleted
  event's ID. The adapter uses a new ID if Google will neither reuse nor restore
  the old one.
- Creating a calendar cannot be made idempotent in the same way. A crash between
  creation and saving its ID can leave an empty extra calendar, which the person
  can delete.

## Integration Seams

- Publication and open-shift changes: `Web/RosterWeeks/Mutations.hs`. Applying a
  roster template also returns a published week to Draft:
  `Web/RosterWeeks/TemplateApplication/Persistence.hs`.
- Roster start day changes: `Web/Admin/RosterWindowStartDay.hs`.
- Staff removal: `Web/Staff/Mutations.hs`. Accepting an invitation always creates
  a new user, who cannot have a calendar yet, so it needs no trigger. A future
  way for an existing user to join a venue would, as would user deactivation,
  which the application does not offer today.
- Renaming a venue, roster group or shift type does not request a sync. Events
  take the new name when the person's calendar next syncs.
- Jobs: `Application/Async/`. System-wide failures:
  `Application/OperationalIncident/`.
- Profile UI and badge: `Web/View/Profiles/` and `Web/View/Layout.hs`.
- Callback path: `/oauth/google-calendar/callback`.
- Configuration: `GOOGLE_CALENDAR_CLIENT_ID`, `GOOGLE_CALENDAR_CLIENT_SECRET`,
  `GOOGLE_CALENDAR_REDIRECT_URI` and `GOOGLE_CALENDAR_TOKEN_ENCRYPTION_KEY`,
  layered onto the app and worker like the Xero environment file.
- Deployment wiring and the staging refresh belong to `bepis-dotfiles`.

## Production Google Setup

1. Create a separate `Bepis` Cloud project under `accounts@bepis.lol` and enable
   the Google Calendar API.
2. Set the audience to External. Add the homepage, privacy policy and terms
   links, and `bepis.lol` as an authorised domain verified in Search Console.
3. Add only the `calendar.app.created` scope.
4. Create a Web application client with the production callback URL.
5. Store its credentials and a new encryption key separately from staging's.
6. Publish the app and complete brand verification after the updated privacy
   policy is live.

## Draft Issues

Remove this section once these exist in GitHub, which then owns their status.

1. **Calendar data and sync core.** Add the schema and its data-preserving
   migration, provider boundary, wanted-shift selection, holds, comparison and
   job. Test with a fake provider: repeated and concurrent syncs, changes during
   a sync, retries, hold expiry, a second venue syncing during a hold, ended
   shifts and inactive staff. No user-visible change.
2. **Google adapter and connection flow.** Depends on 1. Add configuration,
   OAuth, token encryption, the adapter, profile connect and disconnect, and the
   reconnection badge. Cover impersonation, denied consent, replayed state,
   revoked access and a deleted calendar.
3. **Roster and staff triggers.** Depends on 1. Request syncs from every seam
   listed above. Prove that a provider outage cannot block publication and that
   each path to Draft sets the hold.
4. **Staging deployment.** Depends on 2 and 3. In `bepis-dotfiles`, wire the
   secret to the app and worker and clear calendar data on staging refresh. Test
   with a real Google account, including the 7-day expiry.
5. **System-wide failure incidents.** Depends on 2. Email super admins when
   client credentials are rejected or many connections fail together. Review the
   threshold using staging evidence.
6. **Production readiness.** Depends on 4 and 5. Update the privacy policy and
   subprocessor register, complete the production Google setup, and deploy.

## Reconciliation

Delete this file when no unresolved design remains. Move sync and provider
contracts to a `SPEC.md` beside the owning code, editing hazards to its
`AGENTS.md`, and the provider boundary rationale to an ADR if it proves
consequential.
