-- Salaried staff record Timesheets but are paid a fixed salary through Xero.
-- The value is added alone because PostgreSQL cannot use a new enum value until
-- the transaction that adds it has committed.
ALTER TYPE pay_assignment_mode_enum ADD VALUE 'salaried';
