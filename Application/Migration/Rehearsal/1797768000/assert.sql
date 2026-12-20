DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM xero_connections WHERE id = '79776800-0000-0000-0000-000000000011'
        AND connection_status = 'active' AND last_error IS NULL AND encrypted_refresh_token = 'kept-refresh-token') THEN
        RAISE EXCEPTION 'A connection marked only by 1797513600 must be restored with its token';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM xero_connections WHERE id = '79776800-0000-0000-0000-000000000012'
        AND connection_status = 'reauthorization_required') THEN
        RAISE EXCEPTION 'An independently expired connection must still require reconnection';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM xero_connections WHERE id = '79776800-0000-0000-0000-000000000013'
        AND connection_status = 'active' AND last_error IS NULL) THEN
        RAISE EXCEPTION 'A connection with pay-template access must be unchanged';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM xero_connections WHERE id = '79776800-0000-0000-0000-000000000014'
        AND connection_status = 'reauthorization_required') THEN
        RAISE EXCEPTION 'A marked connection must stay marked when its venue has another active connection';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM xero_connections WHERE id = '79776800-0000-0000-0000-000000000015'
        AND connection_status = 'active') THEN
        RAISE EXCEPTION 'A venue''s replacement connection must stay active';
    END IF;
    IF EXISTS (SELECT 1 FROM xero_leave_accrual_activations) THEN
        RAISE EXCEPTION 'Deployment must not activate any venue';
    END IF;
END $$;
