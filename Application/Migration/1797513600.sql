-- ADR 0012: Bepis writes employee pay templates, which needs the
-- payroll.employees scope. Active connections granted before it was requested
-- (payroll.employees.read only) are marked reauthorization_required so the
-- owner sees the existing Reconnect prompt on the Xero page.
--
-- Data-preserving: only connection_status changes. Tokens, mappings and
-- history are untouched, and reconnecting restores 'active' through the
-- normal OAuth callback. Scopes are space-separated; the pattern matches the
-- exact scope token, not payroll.employees.read.
UPDATE xero_connections
SET connection_status = 'reauthorization_required',
    last_error = 'Reconnect Xero to grant pay template access (payroll.employees).',
    updated_at = NOW()
WHERE connection_status = 'active'
  AND NOT (' ' || scopes || ' ') LIKE '% payroll.employees %';
