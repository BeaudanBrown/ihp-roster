module Test.Controller.CalendarConnectionsSpec where

import Application.CalendarSync.Configuration
import Application.CalendarSync.Job (calendarSyncJobKind)
import Application.CalendarSync.Provider
import Application.CalendarSync.TokenCipher
import Application.EmailDelivery (emailDeliveryJobKind)
import Control.Monad (void)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import Generated.Types
import IHP.ControllerPrelude
import IHP.Hspec
import IHP.Test.Mocking
import Network.HTTP.Types.Status
import Network.Wai
import Test.Hspec
import Test.Support
import Test.Support.Environment (withEnvironmentVariable)
import Web.Types

data FakeProvider = FakeProvider
    { calls         :: !(IORef [Text])
    , exchangeFails :: !(IORef (Maybe CalendarProviderFailure))
    , deleteFails   :: !(IORef (Maybe CalendarProviderFailure))
    , createFails   :: !(IORef (Maybe CalendarProviderFailure))
    , existing      :: !(IORef Bool)
    }

withFakeProvider :: (FakeProvider -> IO value) -> IO value
withFakeProvider action = do
    fake <- FakeProvider <$> newIORef [] <*> newIORef Nothing <*> newIORef Nothing <*> newIORef Nothing <*> newIORef True
    let record name = modifyIORef' fake.calls (<> [name])
    let failing ref value = maybe (Right value) Left <$> readIORef ref
    let client = CalendarClient
            { createCalendar = record "create" >> failing fake.createFails "calendar-new"
            , calendarExists = \_ -> Right <$> readIORef fake.existing
            , deleteCalendar = \calendarId -> record ("delete " <> calendarId) >> failing fake.deleteFails ()
            , upsertEvent = \_ _ _ -> pure (Right "event-1")
            , deleteEvent = \_ _ -> pure (Right ())
            }
    let provider = CalendarProvider
            { authorizationUrl = \stateToken challenge -> "https://provider.test/authorize?state=" <> stateToken <> "&challenge=" <> challenge
            , exchangeCode = \code _ -> record ("exchange " <> code) >> failing fake.exchangeFails (CalendarGrant "refresh-1" client)
            , openClient = \refreshToken -> record ("open " <> refreshToken) >> pure (Right client)
            , revokeAccess = \refreshToken -> record ("revoke " <> refreshToken) >> pure (Right ())
            }
    withCalendarProviderForTest (ConfiguredCalendarProvider provider "test-key") (action fake)

createWorker :: (?modelContext :: ModelContext) => Text -> IO (User, Venue)
createWorker email = do
    venue <- createVenueWithConfig ("Venue for " <> email)
    worker <- createUserRecord email "staff" True
    _ <- createVenueMembershipRecord venue worker Worker
    pure (worker, venue)

location :: Response -> Text
location response = maybe "" TextEncoding.decodeUtf8 (lookup "Location" (responseHeaders response))

stateFrom :: Response -> Text
stateFrom = Text.takeWhile (/= '&') . snd . Text.breakOnEnd "state=" . location

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "CalendarConnectionsController" do
        it "hides the feature where no provider is configured" $ withContext do
            withCleanDb do
                (worker, venue) <- createWorker "calendar-hidden@example.com"
                withEnvironmentVariable "GOOGLE_CALENDAR_CLIENT_ID" Nothing do
                    page <- withUserAndCurrentVenue worker venue.id (callAction EditProfileAction)
                    page `responseBodyShouldNotContain` "Google Calendar"
                    _ <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    query @CalendarOauthState |> fetchCount `shouldReturn` 0

        it "connects once per attempt and requests the first sync" $ withContext do
            withCleanDb do
                withFakeProvider \_ -> do
                    (worker, venue) <- createWorker "calendar-connect@example.com"
                    page <- withUserAndCurrentVenue worker venue.id (callAction EditProfileAction)
                    page `responseBodyShouldContain` "Not connected"

                    started <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    location started `shouldSatisfy` Text.isPrefixOf "https://provider.test/authorize"
                    saved <- query @CalendarOauthState |> fetchOne
                    saved.stateDigest `shouldNotBe` stateFrom started

                    let finish = withUserAndCurrentVenue worker venue.id do
                            callActionWithParams GoogleCalendarCallbackAction [("state", cs (stateFrom started)), ("code", "code-1")]
                    _ <- finish
                    connection <- query @CalendarConnection |> fetchOne
                    connection.userId `shouldBe` unpackId worker.id
                    (connection.encryptedRefreshToken >>= decryptCalendarSecret "test-key" worker.id) `shouldBe` Just "refresh-1"
                    query @AppJob |> filterWhere (#jobKind, calendarSyncJobKind) |> fetchCount `shouldReturn` 1

                    _ <- finish
                    query @CalendarConnection |> fetchCount `shouldReturn` 1
                    query @AppJob |> filterWhere (#jobKind, calendarSyncJobKind) |> fetchCount `shouldReturn` 1

        it "rejects another person's attempt, an expired one, and a declined one" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-owner@example.com"
                    (intruder, intruderVenue) <- createWorker "calendar-intruder@example.com"
                    let start = stateFrom <$> withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    let callback user venueId params = withUserAndCurrentVenue user venueId (callActionWithParams GoogleCalendarCallbackAction params)

                    stolen <- start
                    _ <- callback intruder intruderVenue.id [("state", cs stolen), ("code", "code-1")]
                    now <- getCurrentTime
                    attempt <- query @CalendarOauthState |> fetchOne
                    _ <- attempt |> set #expiresAt (addUTCTime (-1) now) |> updateRecord
                    _ <- callback worker venue.id [("state", cs stolen), ("code", "code-1")]
                    declined <- start
                    _ <- callback worker venue.id [("state", cs declined), ("error", "access_denied")]
                    _ <- callback worker venue.id [("state", cs declined), ("code", "code-1")]

                    readIORef fake.calls `shouldReturn` []
                    query @CalendarConnection |> fetchCount `shouldReturn` 0

        it "refuses an account without Google Calendar and gives its access back" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-unsupported@example.com"
                    writeIORef fake.createFails (Just CalendarNotOffered)
                    started <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    _ <- withUserAndCurrentVenue worker venue.id do
                        callActionWithParams GoogleCalendarCallbackAction [("state", cs (stateFrom started)), ("code", "code-1")]
                    readIORef fake.calls `shouldReturn` ["exchange code-1", "create", "revoke refresh-1"]
                    query @CalendarConnection |> fetchCount `shouldReturn` 0

        it "hands back unused access and alerts super admins until connecting works" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    _ <- createUserRecordWithPlatformRole "calendar-alert-admin@example.com" "staff" (Just SuperAdmin) True
                    (worker, venue) <- createWorker "calendar-api-disabled@example.com"
                    let attempt = do
                            started <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                            void $ withUserAndCurrentVenue worker venue.id do
                                callActionWithParams GoogleCalendarCallbackAction [("state", cs (stateFrom started)), ("code", "code-1")]
                    writeIORef fake.createFails (Just (CalendarApplicationMisconfigured CalendarApiNotEnabled))
                    attempt
                    readIORef fake.calls `shouldReturn` ["exchange code-1", "create", "revoke refresh-1"]
                    query @CalendarConnection |> fetchCount `shouldReturn` 0
                    attempt
                    incident <- query @OperationalIncident |> fetchOne
                    (incident.category, incident.state) `shouldBe` ("calendar_api_not_enabled", "open")
                    query @AppJob |> filterWhere (#jobKind, emailDeliveryJobKind) |> fetchCount `shouldReturn` 1

                    writeIORef fake.createFails Nothing
                    attempt
                    (.state) <$> fetch incident.id `shouldReturn` "resolved"

        it "leaves a broken connection untouched when reconnecting fails" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-reconnect-outage@example.com"
                    broken <- connect worker CalendarReconnectionRequired
                    writeIORef fake.existing False
                    writeIORef fake.createFails (Just (CalendarRetryLater Nothing))
                    started <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    _ <- withUserAndCurrentVenue worker venue.id do
                        callActionWithParams GoogleCalendarCallbackAction [("state", cs (stateFrom started)), ("code", "code-1")]
                    readIORef fake.calls `shouldReturn` ["exchange code-1", "create"]
                    fetch broken.id `shouldReturn` broken

        it "does not let support impersonation see or change a connection" $ withContext do
            withCleanDb do
                withFakeProvider \_ -> do
                    (worker, venue) <- createWorker "calendar-impersonated@example.com"
                    founder <- createUserRecordWithPlatformRole "calendar-founder@example.com" "staff" (Just SuperAdmin) True
                    page <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                        _ <- callActionWithParams StartSupportImpersonationAction [("userId", cs (inputValue worker.id))]
                        _ <- callAction StartCalendarConnectionAction
                        callAction EditProfileAction
                    page `responseStatusShouldBe` status200
                    page `responseBodyShouldNotContain` "Google Calendar"
                    query @CalendarOauthState |> fetchCount `shouldReturn` 0

        it "shows a badge when access breaks and rebuilds a deleted calendar on reconnection" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-reconnect@example.com"
                    broken <- connect worker CalendarReconnectionRequired
                    page <- withUserAndCurrentVenue worker venue.id (callAction EditProfileAction)
                    page `responseBodyShouldContain` ">Reconnect<"
                    page `responseBodyShouldContain` "aria-label=\"Google Calendar needs reconnecting\""

                    writeIORef fake.existing False
                    started <- withUserAndCurrentVenue worker venue.id (callAction StartCalendarConnectionAction)
                    _ <- withUserAndCurrentVenue worker venue.id do
                        callActionWithParams GoogleCalendarCallbackAction [("state", cs (stateFrom started)), ("code", "code-2")]
                    repaired <- fetch broken.id
                    repaired.connectionStatus `shouldBe` CalendarConnected
                    repaired.externalCalendarId `shouldBe` Just "calendar-new"
                    repaired.requestedRevision `shouldBe` broken.requestedRevision + 1

        it "deletes the calendar, then revokes access and erases the token" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-disconnect@example.com"
                    connection <- connect worker CalendarConnected
                    _ <- withUserAndCurrentVenue worker venue.id (callAction DisconnectCalendarAction)
                    readIORef fake.calls `shouldReturn` ["open refresh-1", "delete calendar-1", "revoke refresh-1"]
                    saved <- fetch connection.id
                    saved.connectionStatus `shouldBe` CalendarDisconnected
                    saved.encryptedRefreshToken `shouldBe` Nothing

        it "stays connected when the provider cannot be reached to disconnect" $ withContext do
            withCleanDb do
                withFakeProvider \fake -> do
                    (worker, venue) <- createWorker "calendar-disconnect-outage@example.com"
                    connection <- connect worker CalendarConnected
                    writeIORef fake.deleteFails (Just (CalendarRetryLater Nothing))
                    _ <- withUserAndCurrentVenue worker venue.id (callAction DisconnectCalendarAction)
                    saved <- fetch connection.id
                    saved.connectionStatus `shouldBe` CalendarConnected
                    readIORef fake.calls `shouldReturn` ["open refresh-1", "delete calendar-1"]
  where
    connect :: (?modelContext :: ModelContext) => User -> CalendarConnectionStatusEnum -> IO CalendarConnection
    connect worker status = do
        encryptedRefreshToken <- encryptCalendarSecret "test-key" worker.id "refresh-1"
        newRecord @CalendarConnection
            |> set #userId (unpackId worker.id)
            |> set #provider GoogleCalendar
            |> set #connectionStatus status
            |> set #externalCalendarId (Just "calendar-1")
            |> set #encryptedRefreshToken (Just encryptedRefreshToken)
            |> createRecord
