-- ADR 0012 ships dormant: each venue is switched to hospitality-award-v2
-- and Xero leave accrual from the support page. Additive table, no backfill;
-- an absent row means the venue keeps hospitality-award-v1 behaviour.
CREATE TABLE xero_leave_accrual_activations (
    id UUID DEFAULT uuid_generate_v4() PRIMARY KEY NOT NULL,
    venue_id UUID NOT NULL,
    activated_by_user_id UUID NOT NULL,
    activated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    conversion_from_date DATE NOT NULL,
    converted_entry_count INT DEFAULT 0 NOT NULL,
    failed_entry_count INT DEFAULT 0 NOT NULL,
    summary JSONB DEFAULT '{}'::JSONB NOT NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW() NOT NULL,
    UNIQUE(venue_id),
    FOREIGN KEY (venue_id) REFERENCES venues (id) ON DELETE RESTRICT,
    FOREIGN KEY (activated_by_user_id) REFERENCES users (id) ON DELETE RESTRICT,
    CHECK (converted_entry_count >= 0),
    CHECK (failed_entry_count >= 0)
);

-- 1797513600 marked every connection lacking payroll.employees for
-- reconnection at deploy time. Reconnection now happens per venue at
-- activation, so restore exactly the rows that migration changed and that
-- nothing has touched since: same status, same message, still lacking the
-- scope. Databases that never ran 1797513600 match no rows. Tokens were
-- never cleared by that migration, so the connection remains usable. A venue
-- may hold only one active connection, so a venue that has since connected
-- another is left as it is.
UPDATE xero_connections marked
SET connection_status = 'active',
    last_error = NULL,
    updated_at = NOW()
WHERE marked.connection_status = 'reauthorization_required'
  AND marked.last_error = 'Reconnect Xero to grant pay template access (payroll.employees).'
  AND NOT (' ' || marked.scopes || ' ') LIKE '% payroll.employees %'
  AND NOT EXISTS (
      SELECT 1 FROM xero_connections active
      WHERE active.venue_id = marked.venue_id
        AND active.connection_status = 'active'
  );
