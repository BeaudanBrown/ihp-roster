-- | Brings one connected calendar up to date with the person's published shifts.
module Application.CalendarSync.Job
    ( CalendarSyncRuntime (..)
    , calendarSyncJobKind
    , performCalendarSyncJob
    , performCalendarSyncJobWith
    , requestCalendarSyncForUsers
    ) where

import Application.Async.Boundary (throwAppJobError)
import Application.Async.Error (AppJobError (..))
import Application.Async.Payload (decodeAppJobPayloadV1)
import Application.Async.Queue
import Application.CalendarSync.Configuration (openConnectionClient)
import Application.CalendarSync.Incident (recordCalendarSyncFailure,
                                          recordCalendarSyncSuccess)
import Application.CalendarSync.Mutations
import Application.CalendarSync.Plan
import Application.CalendarSync.Provider
import Application.CalendarSync.Source (loadCalendarPlan)
import qualified Control.Exception.Safe as Exception
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import qualified Data.UUID as UUID
import Generated.Types
import IHP.ControllerPrelude
import System.Environment (lookupEnv)

data CalendarSyncRuntime = CalendarSyncRuntime
    { syncCurrentTime :: !(IO UTCTime)
    , syncAppBaseUrl  :: !Text
    , syncOpenClient  :: !(CalendarConnection -> IO (Either CalendarProviderFailure CalendarClient))
    }

data CalendarSyncJobPayload = CalendarSyncJobPayload
    { payloadConnectionId :: !UUID
    , payloadRecheck      :: !Bool
    -- ^ Sync even if no change was requested, because a hold has expired.
    , payloadRetryNumber  :: !Int
    }

instance Aeson.FromJSON CalendarSyncJobPayload where
    parseJSON = Aeson.withObject "CalendarSyncJobPayload" \object ->
        CalendarSyncJobPayload
            <$> object Aeson..: "calendarConnectionId"
            <*> object Aeson..: "recheck"
            <*> object Aeson..: "retryNumber"

instance Aeson.ToJSON CalendarSyncJobPayload where
    toJSON payload = Aeson.object
        [ "calendarConnectionId" Aeson..= payload.payloadConnectionId
        , "recheck" Aeson..= payload.payloadRecheck
        , "retryNumber" Aeson..= payload.payloadRetryNumber
        ]

calendarSyncJobKind :: Text
calendarSyncJobKind = "calendar_sync"

-- | Call inside the transaction that changes these people's shifts. The job has
-- no dedupe key: deduplicating against a running job could drop this change.
requestCalendarSyncForUsers :: (?modelContext :: ModelContext) => [Id User] -> IO ()
requestCalendarSyncForUsers userIds = do
    connectionIds <- requestCalendarRevisionsForUsers userIds
    forEach connectionIds \connectionId ->
        enqueueCalendarSync Nothing Nothing (changePayload connectionId 0)

performCalendarSyncJob :: (?modelContext :: ModelContext) => AppJob -> IO ()
performCalendarSyncJob appJob = do
    syncAppBaseUrl <- maybe "http://localhost:8000" cs <$> lookupEnv "APP_BASE_URL"
    performCalendarSyncJobWith
        CalendarSyncRuntime
            { syncCurrentTime = getCurrentTime
            , syncAppBaseUrl
            , syncOpenClient = openConnectionClient
            }
        appJob

performCalendarSyncJobWith :: (?modelContext :: ModelContext) => CalendarSyncRuntime -> AppJob -> IO ()
performCalendarSyncJobWith runtime appJob = do
    payload <- decodeAppJobPayloadV1 appJob
    let connectionId = Id payload.payloadConnectionId :: Id CalendarConnection
    when payload.payloadRecheck (requestCalendarRevision connectionId)
    now <- runtime.syncCurrentTime
    acquired <- acquireCalendarSyncLease now appJob.id connectionId
    if acquired
        then
            syncUntilCurrent runtime appJob payload connectionId
                `Exception.onException` releaseCalendarSyncLease appJob.id connectionId
        else followUpAfterLease now connectionId

-- | The lease holder picks up our change. Look again when the lease would
-- expire, in case that worker died.
followUpAfterLease :: (?modelContext :: ModelContext) => UTCTime -> Id CalendarConnection -> IO ()
followUpAfterLease now connectionId = do
    maybeConnection <- fetchOneOrNothing connectionId
    forEach maybeConnection \connection ->
        forEach connection.syncLeaseExpiresAt \expiresAt ->
            when (expiresAt > now && connection.requestedRevision > connection.syncedRevision) do
                enqueueCalendarSync (Just expiresAt) (Just (calendarJobKey "lease" connectionId (tshow expiresAt))) (changePayload connectionId 0)

syncUntilCurrent :: (?modelContext :: ModelContext) => CalendarSyncRuntime -> AppJob -> CalendarSyncJobPayload -> Id CalendarConnection -> IO ()
syncUntilCurrent runtime appJob payload connectionId = do
    connection <- fetch connectionId
    when (connection.connectionStatus == CalendarConnected && connection.syncLeaseJobId == Just (unpackId appJob.id)) do
        -- Read the revision before the shifts: a later change then forces
        -- another pass instead of being marked as synced.
        let revision = connection.requestedRevision
        syncOnce runtime connection >>= \case
            Left failure -> handleFailure runtime appJob payload connection failure
            Right contactedProvider -> do
                now <- runtime.syncCurrentTime
                completed <- completeCalendarSync now appJob.id connectionId revision
                if completed
                    then recordCalendarSyncSuccess now connection contactedProvider
                    else syncUntilCurrent runtime appJob payload connectionId

-- | Returns whether the provider had to be contacted.
syncOnce :: (?modelContext :: ModelContext) => CalendarSyncRuntime -> CalendarConnection -> IO (Either CalendarProviderFailure Bool)
syncOnce runtime connection = do
    now <- runtime.syncCurrentTime
    plan <- loadCalendarPlan runtime.syncAppBaseUrl now connection
    forEach plan.planNextHoldExpiry \expiresAt ->
        enqueueCalendarSync
            (Just expiresAt)
            (Just (calendarJobKey "hold" connection.id (tshow expiresAt)))
            (CalendarSyncJobPayload (unpackId connection.id) True 0)
    if null plan.planChanges && isJust connection.externalCalendarId
        then pure (Right False)
        else runtime.syncOpenClient connection `andThen` \client ->
            ensureCalendar client connection `andThen` \calendarId ->
                fmap (const True) <$> applyChanges client connection calendarId plan.planChanges

ensureCalendar :: (?modelContext :: ModelContext) => CalendarClient -> CalendarConnection -> IO (Either CalendarProviderFailure Text)
ensureCalendar client connection =
    case connection.externalCalendarId of
        Just calendarId -> pure (Right calendarId)
        Nothing -> client.createCalendar `andThen` \calendarId -> do
            void (connection |> set #externalCalendarId (Just calendarId) |> updateRecord)
            pure (Right calendarId)

-- | Records each change as soon as the provider accepts it, so a retry resumes
-- where this attempt stopped.
applyChanges :: (?modelContext :: ModelContext) => CalendarClient -> CalendarConnection -> Text -> [CalendarChange] -> IO (Either CalendarProviderFailure ())
applyChanges _ _ _ [] = pure (Right ())
applyChanges client connection calendarId (change : remaining) =
    applyChange `andThen` \() -> applyChanges client connection calendarId remaining
  where
    applyChange = case change of
        RemoveEvent existing ->
            client.deleteEvent calendarId existing.existingProviderEventId `andThen` \() -> do
                links <- linksForSlot existing.existingRosterSlotId
                deleteRecords links
                pure (Right ())
        WriteEvent knownEventId wanted ->
            client.upsertEvent calendarId knownEventId wanted.wantedEvent `andThen` \providerEventId -> do
                links <- linksForSlot wanted.wantedEvent.eventRosterSlotId
                let describe :: CalendarEventLink -> CalendarEventLink
                    describe link = link
                        |> set #rosterDayId wanted.wantedRosterDayId
                        |> set #providerEventId providerEventId
                        |> set #contentFingerprint (calendarEventFingerprint wanted.wantedEvent)
                        |> set #eventEndsAt wanted.wantedEvent.eventEndsAt
                case links of
                    link : _ -> void (describe link |> updateRecord)
                    [] -> void
                        ( newRecord @CalendarEventLink
                            |> set #calendarConnectionId (unpackId connection.id)
                            |> set #rosterSlotId wanted.wantedEvent.eventRosterSlotId
                            |> describe
                            |> createRecord
                        )
                pure (Right ())
    linksForSlot rosterSlotId =
        query @CalendarEventLink
            |> filterWhere (#calendarConnectionId, unpackId connection.id)
            |> filterWhere (#rosterSlotId, rosterSlotId)
            |> fetch

handleFailure :: (?modelContext :: ModelContext) => CalendarSyncRuntime -> AppJob -> CalendarSyncJobPayload -> CalendarConnection -> CalendarProviderFailure -> IO ()
handleFailure runtime appJob payload connection failure = case failure of
    CalendarRetryLater retryAfter -> recordFailure >> retryLater retryAfter (throwAppJobError JobTransportUnavailable)
    -- Restoring the key repairs this, but if nobody does, only reconnecting can.
    CalendarApplicationMisconfigured CalendarStoredAccessUnreadable -> recordFailure >> retryLater Nothing requireReconnection
    CalendarApplicationMisconfigured _ -> recordFailure >> retryLater Nothing (throwAppJobError JobConfigurationUnavailable)
    CalendarAccessRevoked -> requireReconnection
    CalendarNotOffered -> requireReconnection
    CalendarMissing -> do
        -- Reconnecting must build a new calendar rather than reuse this one.
        links <- query @CalendarEventLink |> filterWhere (#calendarConnectionId, unpackId connection.id) |> fetch
        deleteRecords links
        current <- fetch connection.id
        void (current |> set #externalCalendarId Nothing |> updateRecord)
        requireReconnection
    CalendarRequestRejected -> recordFailure >> throwAppJobError JobValidationRejected
  where
    recordFailure = do
        now <- runtime.syncCurrentTime
        recordCalendarSyncFailure now connection failure

    requireReconnection = do
        current <- fetch connection.id
        -- The person may have reconnected while this job used the old access.
        when (current.connectionStatus == CalendarConnected && current.encryptedRefreshToken == connection.encryptedRefreshToken) do
            void (current |> set #connectionStatus CalendarReconnectionRequired |> updateRecord)
        releaseCalendarSyncLease appJob.id connection.id

    -- IHP gives up within minutes, which is shorter than a provider outage.
    retryLater :: Maybe NominalDiffTime -> IO () -> IO ()
    retryLater retryAfter whenExhausted
        | payload.payloadRetryNumber >= maximumRetries = whenExhausted
        | otherwise = do
            now <- runtime.syncCurrentTime
            let retryNumber = payload.payloadRetryNumber + 1
            let delay = max (retryDelay payload.payloadRetryNumber) (fromMaybe 0 retryAfter)
            enqueueCalendarSync
                (Just (addUTCTime delay now))
                (Just (calendarJobKey "retry" connection.id (tshow retryNumber)))
                (changePayload connection.id retryNumber)
            releaseCalendarSyncLease appJob.id connection.id

-- | Together with 'retryDelay', keeps trying for about two days.
maximumRetries :: Int
maximumRetries = 54

retryDelay :: Int -> NominalDiffTime
retryDelay retryNumber = min 3600 (30 * 2 ^ min 7 retryNumber)

changePayload :: Id CalendarConnection -> Int -> CalendarSyncJobPayload
changePayload connectionId = CalendarSyncJobPayload (unpackId connectionId) False

calendarJobKey :: Text -> Id CalendarConnection -> Text -> Text
calendarJobKey purpose connectionId suffix =
    "calendar-sync-" <> purpose <> ":" <> UUID.toText (unpackId connectionId) <> ":" <> suffix

enqueueCalendarSync :: (?modelContext :: ModelContext) => Maybe UTCTime -> Maybe Text -> CalendarSyncJobPayload -> IO ()
enqueueCalendarSync runAt jobDedupeKey payload =
    void $ enqueueAppJob AppJobRequest
        { jobKind = calendarSyncJobKind
        , payload = Aeson.toJSON payload
        , payloadSchemaVersion = 1
        , requestedByUserId = Nothing
        , venueId = Nothing
        , relatedTable = Just "calendar_connections"
        , relatedId = Just payload.payloadConnectionId
        , dedupeKey = jobDedupeKey
        , runAt
        }

andThen :: IO (Either failure value) -> (value -> IO (Either failure next)) -> IO (Either failure next)
andThen action continue = action >>= either (pure . Left) continue
