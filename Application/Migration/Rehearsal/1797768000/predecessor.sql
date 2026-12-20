-- State after 1797513600 on staging: a connection it marked, one that
-- expired independently, one that already grants pay-template access, and a
-- marked connection whose venue has since connected another organisation.
INSERT INTO venues (id, name) VALUES
    ('79776800-0000-0000-0000-000000000001', 'Leave accrual marked fixture'),
    ('79776800-0000-0000-0000-000000000002', 'Leave accrual expired fixture'),
    ('79776800-0000-0000-0000-000000000003', 'Leave accrual granted fixture'),
    ('79776800-0000-0000-0000-000000000004', 'Leave accrual replaced fixture');
INSERT INTO xero_connections (id, venue_id, tenant_id, connection_status, scopes, encrypted_refresh_token, last_error)
VALUES
    ('79776800-0000-0000-0000-000000000011', '79776800-0000-0000-0000-000000000001', 'tenant-marked', 'reauthorization_required',
     'offline_access payroll.employees.read payroll.timesheets', 'kept-refresh-token',
     'Reconnect Xero to grant pay template access (payroll.employees).'),
    ('79776800-0000-0000-0000-000000000012', '79776800-0000-0000-0000-000000000002', 'tenant-expired', 'reauthorization_required',
     'offline_access payroll.employees.read payroll.timesheets', 'expired-refresh-token',
     'Xero needs to be reconnected because the refresh token expired or was revoked.'),
    ('79776800-0000-0000-0000-000000000013', '79776800-0000-0000-0000-000000000003', 'tenant-granted', 'active',
     'offline_access payroll.employees payroll.timesheets', 'granted-refresh-token', NULL),
    ('79776800-0000-0000-0000-000000000014', '79776800-0000-0000-0000-000000000004', 'tenant-old', 'reauthorization_required',
     'offline_access payroll.employees.read payroll.timesheets', 'old-refresh-token',
     'Reconnect Xero to grant pay template access (payroll.employees).'),
    ('79776800-0000-0000-0000-000000000015', '79776800-0000-0000-0000-000000000004', 'tenant-new', 'active',
     'offline_access payroll.employees payroll.timesheets', 'new-refresh-token', NULL);
