-- | Revision and lease primitives. Each is one atomic statement because workers
-- and roster changes race on the same connection row.
module Application.CalendarSync.Mutations
    ( acquireCalendarSyncLease
    , completeCalendarSync
    , consumeCalendarOauthState
    , markCalendarSyncFailing
    , releaseCalendarSyncLease
    , requestCalendarRevision
    , requestCalendarRevisionsForUsers
    ) where

import qualified Database.PostgreSQL.Simple as PG
import Generated.Types
import IHP.ControllerPrelude

-- | Longer than the AppJob timeout, so a live job never loses its lease.
calendarSyncLeaseSeconds :: NominalDiffTime
calendarSyncLeaseSeconds = 6 * 60

-- | Must run in the transaction that changes the shifts. Rows are locked in ID
-- order so that two publications sharing staff cannot deadlock.
requestCalendarRevisionsForUsers :: (?modelContext :: ModelContext) => [Id User] -> IO [Id CalendarConnection]
requestCalendarRevisionsForUsers [] = pure []
requestCalendarRevisionsForUsers userIds = do
    lockedIds :: [PG.Only UUID] <- unsafeSqlQuery
        "SELECT id FROM calendar_connections WHERE user_id = ANY(?) AND connection_status = 'calendar_connected' ORDER BY id FOR UPDATE"
        (PG.Only (map unpackId userIds))
    let connectionIds = [Id connectionId | PG.Only connectionId <- lockedIds]
    forEach connectionIds requestCalendarRevision
    pure connectionIds

requestCalendarRevision :: (?modelContext :: ModelContext) => Id CalendarConnection -> IO ()
requestCalendarRevision connectionId =
    unsafeSqlExecDiscardResult
        "UPDATE calendar_connections SET requested_revision = requested_revision + 1, updated_at = NOW() WHERE id = ?"
        (PG.Only (unpackId connectionId))

-- | Fails when the connection is not connected, is already up to date, or is
-- being synced by another job.
acquireCalendarSyncLease :: (?modelContext :: ModelContext) => UTCTime -> Id AppJob -> Id CalendarConnection -> IO Bool
acquireCalendarSyncLease now appJobId connectionId = do
    acquired :: [PG.Only UUID] <- unsafeSqlQuery
        "UPDATE calendar_connections SET sync_lease_job_id = ?, sync_lease_expires_at = ?, updated_at = NOW() WHERE id = ? AND connection_status = 'calendar_connected' AND requested_revision > synced_revision AND (sync_lease_expires_at IS NULL OR sync_lease_expires_at <= ? OR sync_lease_job_id = ?) RETURNING id"
        (unpackId appJobId, addUTCTime calendarSyncLeaseSeconds now, unpackId connectionId, now, unpackId appJobId)
    pure (not (null acquired))

-- | Records the revision and releases the lease together, but only if nothing
-- was requested meanwhile. A job turned away by this lease may therefore exit:
-- its request makes this fail and the lease holder sync again.
completeCalendarSync :: (?modelContext :: ModelContext) => UTCTime -> Id AppJob -> Id CalendarConnection -> Int -> IO Bool
completeCalendarSync now appJobId connectionId revision = do
    completed :: [PG.Only UUID] <- unsafeSqlQuery
        "UPDATE calendar_connections SET synced_revision = ?, last_synced_at = ?, sync_failing_since = NULL, sync_lease_job_id = NULL, sync_lease_expires_at = NULL, updated_at = NOW() WHERE id = ? AND sync_lease_job_id = ? AND requested_revision = ? RETURNING id"
        (revision, now, unpackId connectionId, unpackId appJobId, revision)
    pure (not (null completed))

releaseCalendarSyncLease :: (?modelContext :: ModelContext) => Id AppJob -> Id CalendarConnection -> IO ()
releaseCalendarSyncLease appJobId connectionId =
    unsafeSqlExecDiscardResult
        "UPDATE calendar_connections SET sync_lease_job_id = NULL, sync_lease_expires_at = NULL, updated_at = NOW() WHERE id = ? AND sync_lease_job_id = ?"
        (unpackId connectionId, unpackId appJobId)

-- | Removes the attempt and returns its encrypted code verifier, so that each
-- state can be used only once, by the person who started it.
consumeCalendarOauthState :: (?modelContext :: ModelContext) => UTCTime -> Id User -> CalendarProviderEnum -> Text -> IO (Maybe Text)
consumeCalendarOauthState now userId provider stateDigest = do
    consumed :: [PG.Only Text] <- unsafeSqlQuery
        "DELETE FROM calendar_oauth_states WHERE state_digest = ? AND user_id = ? AND provider = ?::calendar_provider_enum AND expires_at > ? RETURNING encrypted_code_verifier"
        (stateDigest, unpackId userId, inputValue provider, now)
    pure (listToMaybe [encryptedCodeVerifier | PG.Only encryptedCodeVerifier <- consumed])

-- | Keeps the time of the first failure since the last completed sync.
markCalendarSyncFailing :: (?modelContext :: ModelContext) => UTCTime -> Id CalendarConnection -> IO ()
markCalendarSyncFailing now connectionId =
    unsafeSqlExecDiscardResult
        "UPDATE calendar_connections SET sync_failing_since = COALESCE(sync_failing_since, ?), updated_at = NOW() WHERE id = ?"
        (now, unpackId connectionId)
