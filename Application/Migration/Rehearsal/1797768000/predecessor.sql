-- State after 1797513600 on staging: one connection it marked, one that
-- expired independently, and one that already grants pay-template access.
INSERT INTO venues (id, name) VALUES ('79776800-0000-0000-0000-000000000001', 'Leave accrual dormant fixture');
INSERT INTO xero_connections (id, venue_id, tenant_id, connection_status, scopes, encrypted_refresh_token, last_error)
VALUES
    ('79776800-0000-0000-0000-000000000011', '79776800-0000-0000-0000-000000000001', 'tenant-marked', 'reauthorization_required',
     'offline_access payroll.employees.read payroll.timesheets', 'kept-refresh-token',
     'Reconnect Xero to grant pay template access (payroll.employees).'),
    ('79776800-0000-0000-0000-000000000012', '79776800-0000-0000-0000-000000000001', 'tenant-expired', 'reauthorization_required',
     'offline_access payroll.employees.read payroll.timesheets', 'expired-refresh-token',
     'Xero needs to be reconnected because the refresh token expired or was revoked.'),
    ('79776800-0000-0000-0000-000000000013', '79776800-0000-0000-0000-000000000001', 'tenant-granted', 'active',
     'offline_access payroll.employees payroll.timesheets', 'granted-refresh-token', NULL);
