module Test.CalendarSyncSpec where

import Application.Async.Queue (activeAppJobStatuses)
import Application.CalendarSync.Job
import Application.CalendarSync.Plan
import Application.CalendarSync.Provider
import qualified Control.Exception as Exception
import Control.Monad (replicateM_, void)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking (withContext)
import Test.Hspec
import Test.Support

tests :: Spec
tests = do
    planTests
    syncTests

-- Monday 1 February 2027, 11:00 in Melbourne.
clock :: UTCTime
clock = UTCTime (fromGregorian 2027 2 1) 0

hours :: Integer -> NominalDiffTime
hours count = fromInteger (count * 3600)

planTests :: Spec
planTests = describe "Calendar sync plan" do
    it "writes a new shift once and then makes no further change" do
        let wanted = wantedAt slotA 24
        (planCalendarChanges clock [wanted] []).planChanges `shouldBe` [WriteEvent Nothing wanted]
        (planCalendarChanges clock [wanted] [writtenFrom wanted]).planChanges `shouldBe` []

    it "updates the same event when its content changes" do
        let wanted = wantedAt slotA 24
        let moved = wantedAt slotA 26
        (planCalendarChanges clock [moved] [writtenFrom wanted]).planChanges `shouldBe` [WriteEvent (Just "event-1") moved]

    it "removes an upcoming event but never a finished one" do
        let upcoming = writtenFrom (wantedAt slotA 24)
        let finished = writtenFrom (wantedAt slotB (-24))
        (planCalendarChanges clock [] [upcoming, finished]).planChanges `shouldBe` [RemoveEvent upcoming]

    it "does not rewrite a finished shift" do
        let finished = writtenFrom (wantedAt slotA (-24))
        (planCalendarChanges clock [wantedAt slotA (-25)] [finished]).planChanges `shouldBe` []

    it "keeps a held event until its hold expires and reports when that is" do
        let expiry = addUTCTime (hours 2) clock
        let held = (writtenFrom (wantedAt slotA 24)) { existingHeldUntil = Just expiry }
        let during = planCalendarChanges clock [] [held]
        during.planChanges `shouldBe` []
        during.planNextHoldExpiry `shouldBe` Just expiry
        let after = planCalendarChanges expiry [] [held]
        after.planChanges `shouldBe` [RemoveEvent held]
        after.planNextHoldExpiry `shouldBe` Nothing

    it "updates a shift that moved from a held day to a published one" do
        let held = (writtenFrom (wantedAt slotA 24)) { existingHeldUntil = Just (addUTCTime (hours 2) clock) }
        let moved = wantedAt slotA 48
        (planCalendarChanges clock [moved] [held]).planChanges `shouldBe` [WriteEvent (Just "event-1") moved]
  where
    slotA = UUID.fromWords 0 0 0 1
    slotB = UUID.fromWords 0 0 0 2
    wantedAt slotId offset = WantedShift
        { wantedRosterDayId = UUID.nil
        , wantedEvent = CalendarEvent slotId "Bar · Venue" "Front" (addUTCTime (hours offset) clock) (addUTCTime (hours (offset + 6)) clock) "Australia/Melbourne"
        }
    writtenFrom wanted = ExistingEvent
        { existingRosterSlotId = wanted.wantedEvent.eventRosterSlotId
        , existingProviderEventId = "event-1"
        , existingFingerprint = calendarEventFingerprint wanted.wantedEvent
        , existingEndsAt = wanted.wantedEvent.eventEndsAt
        , existingHeldUntil = Nothing
        }

data FakeCalendar = FakeCalendar
    { fakeEvents   :: !(IORef (Map.Map Text CalendarEvent))
    , fakeCalls    :: !(IORef [Text])
    , fakeFailures :: !(IORef [CalendarProviderFailure])
    -- ^ Returned by the next calls, one each, before they take effect.
    , fakeOnCall   :: !(IORef (IO ()))
    -- ^ Runs once, during the next call.
    , fakeClock    :: !(IORef UTCTime)
    }

newFakeCalendar :: IO FakeCalendar
newFakeCalendar = FakeCalendar <$> newIORef Map.empty <*> newIORef [] <*> newIORef [] <*> newIORef (pure ()) <*> newIORef clock

fakeRuntime :: FakeCalendar -> CalendarSyncRuntime
fakeRuntime fake = CalendarSyncRuntime
    { syncCurrentTime = readIORef fake.fakeClock
    , syncAppBaseUrl = "https://bepis.test"
    , syncOpenClient = \_ -> pure (Right client)
    }
  where
    client = CalendarClient
        { createCalendar = call "create-calendar" (pure "calendar-1")
        , calendarExists = \_ -> call "calendar-exists" (pure True)
        , deleteCalendar = \_ -> call "delete-calendar" (pure ())
        , upsertEvent = \_ knownEventId event -> call "upsert" do
            let eventId = fromMaybe ("event-" <> tshow event.eventRosterSlotId) knownEventId
            modifyIORef' fake.fakeEvents (Map.insert eventId event)
            pure eventId
        , deleteEvent = \_ eventId -> call "delete" (modifyIORef' fake.fakeEvents (Map.delete eventId))
        }
    call :: Text -> IO value -> IO (Either CalendarProviderFailure value)
    call name effect = do
        modifyIORef' fake.fakeCalls (<> [name])
        interruption <- readIORef fake.fakeOnCall
        writeIORef fake.fakeOnCall (pure ())
        interruption
        readIORef fake.fakeFailures >>= \case
            failure : remaining -> writeIORef fake.fakeFailures remaining >> pure (Left failure)
            []                  -> Right <$> effect

data Fixture = Fixture
    { worker     :: !User
    , venue      :: !Venue
    , days       :: ![RosterDay]
    , shift      :: !RosterSlot
    , connection :: !CalendarConnection
    , fake       :: !FakeCalendar
    }

-- | A connected worker with one published shift on Tuesday 2 February.
createFixture :: (?modelContext :: ModelContext) => IO Fixture
createFixture = do
    worker <- createUserRecord "calendar-worker@example.com" "staff" True
    (venue, days, shift) <- createVenueShift worker "Calendar venue"
    connection <- newRecord @CalendarConnection
        |> set #userId (unpackId worker.id)
        |> set #provider GoogleCalendar
        |> set #encryptedRefreshToken (Just "ciphertext")
        |> createRecord
    fake <- newFakeCalendar
    pure Fixture { .. }

createVenueShift :: (?modelContext :: ModelContext) => User -> Text -> IO (Venue, [RosterDay], RosterSlot)
createVenueShift worker name = do
    venue <- createVenueWithConfig name
    _ <- createVenueMembershipRecord venue worker Worker
    staff <- query @Staff |> filterWhere (#venueId, unpackId venue.id) |> filterWhere (#userId, Just (unpackId worker.id)) |> fetchOne
    rosterGroup <- query @RosterGroup |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
    window <- createRosterWindowRecordForRosterGroupAt venue rosterGroup (fromGregorian 2027 2 1) True
    days <- fetchTestRosterWindowDays window
    slotName <- createSlotNameRecord venue "Calendar lane"
    case drop 1 days of
        tuesday : _ -> do
            shift <- createCompleteRosterSlotRecord tuesday slotName staff 0
                >>= updateRecord . setTestRosterSlotBoundaries tuesday.operationalDate (TimeOfDay 9 0 0) (TimeOfDay 17 0 0)
            pure (venue, days, shift)
        [] -> error "calendar fixture needs a full roster window"

-- | Requests a sync and runs the job that the request enqueued.
syncNow :: (?modelContext :: ModelContext) => Fixture -> IO ()
syncNow fixture = do
    requestCalendarSyncForUsers [fixture.worker.id]
    queuedJobs >>= \jobs -> case List.reverse jobs of
        newest : _ -> runJob fixture newest
        []         -> expectationFailure "Expected the request to queue a job"

runOnlyQueuedJob :: (?modelContext :: ModelContext) => Fixture -> IO ()
runOnlyQueuedJob fixture = queuedJobs >>= \case
    [job] -> runJob fixture job
    jobs  -> expectationFailure ("Expected one queued job, found " <> cs (tshow (length jobs)))

runJob :: (?modelContext :: ModelContext) => Fixture -> AppJob -> IO ()
runJob fixture job = do
    performCalendarSyncJobWith (fakeRuntime fixture.fake) job
    finishJob job

finishJob :: (?modelContext :: ModelContext) => AppJob -> IO ()
finishJob job = void (job |> set #status JobStatusSucceeded |> updateRecord)

queuedJobs :: (?modelContext :: ModelContext) => IO [AppJob]
queuedJobs =
    query @AppJob
        |> filterWhere (#jobKind, calendarSyncJobKind)
        |> filterWhereIn (#status, activeAppJobStatuses)
        |> orderByAsc #createdAt
        |> fetch

-- | Every incident event so far, as its category and transition.
incidentTransitions :: (?modelContext :: ModelContext) => IO [(Text, Text)]
incidentTransitions = do
    events <- query @OperationalIncidentEvent |> orderByAsc #createdAt |> fetch
    forM events \event -> do
        incident <- fetch (Id event.operationalIncidentId :: Id OperationalIncident)
        pure (incident.category, event.transition)

updateDays :: (?modelContext :: ModelContext) => Fixture -> (RosterDay -> RosterDay) -> IO ()
updateDays fixture change =
    forEach fixture.days \day -> do
        current <- fetch day.id
        void (change current |> updateRecord)

returnToDraft :: (?modelContext :: ModelContext) => Fixture -> Maybe UTCTime -> IO ()
returnToDraft fixture heldUntil = updateDays fixture \day -> day |> set #publicationState Draft |> set #calendarHoldUntil heldUntil

republish :: (?modelContext :: ModelContext) => Fixture -> IO ()
republish fixture = updateDays fixture \day -> day |> set #publicationState Published |> set #calendarHoldUntil Nothing

eventTitles :: Fixture -> IO [Text]
eventTitles fixture = map (.eventTitle) . Map.elems <$> readIORef fixture.fake.fakeEvents

callsDuring :: Fixture -> IO () -> IO [Text]
callsDuring fixture action = do
    writeIORef fixture.fake.fakeCalls []
    action
    readIORef fixture.fake.fakeCalls

syncTests :: Spec
syncTests = aroundAll withDatabaseTestContext do
    describe "Calendar sync job" do
        it "creates one calendar, writes the shift, and repeats without provider calls" $ withContext do
            withCleanDb do
                fixture <- createFixture
                callsDuring fixture (syncNow fixture) `shouldReturn` ["create-calendar", "upsert"]
                events <- Map.elems <$> readIORef fixture.fake.fakeEvents
                map (.eventStartsAt) events `shouldBe` [UTCTime (fromGregorian 2027 2 1) (22 * 3600)]
                forEach events \event -> do
                    event.eventTitle `shouldSatisfy` Text.isSuffixOf " · Calendar venue"
                    event.eventDescription `shouldSatisfy` Text.isInfixOf "https://bepis.test/"

                callsDuring fixture (syncNow fixture) `shouldReturn` []
                saved <- fetch fixture.connection.id
                saved.syncedRevision `shouldBe` saved.requestedRevision
                saved.syncLeaseJobId `shouldBe` Nothing

        it "ignores Draft days, closed days and other people's shifts" $ withContext do
            withCleanDb do
                fixture <- createFixture
                returnToDraft fixture Nothing
                syncNow fixture
                eventTitles fixture `shouldReturn` []
                republish fixture
                updateDays fixture (set #isClosed True)
                syncNow fixture
                eventTitles fixture `shouldReturn` []
                updateDays fixture (set #isClosed False)
                otherWorker <- createUserRecord "calendar-other@example.com" "staff" True
                _ <- createVenueMembershipRecord fixture.venue otherWorker Worker
                otherStaff <- query @Staff |> filterWhere (#userId, Just (unpackId otherWorker.id)) |> fetchOne
                _ <- fixture.shift |> set #staffId (Just (unpackId otherStaff.id)) |> updateRecord
                syncNow fixture
                eventTitles fixture `shouldReturn` []

        it "keeps events through a hold even when another venue triggers the sync" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                let expiry = addUTCTime (hours 2) clock
                returnToDraft fixture (Just expiry)
                _ <- createVenueShift fixture.worker "Second venue"
                syncNow fixture
                length <$> eventTitles fixture `shouldReturn` 2

                recheck <- queuedJobs
                map (.runAt) recheck `shouldBe` [expiry]
                writeIORef fixture.fake.fakeClock expiry
                runOnlyQueuedJob fixture
                titles <- eventTitles fixture
                titles `shouldSatisfy` all (Text.isSuffixOf " · Second venue")
                length titles `shouldBe` 1

        it "leaves the calendar alone when a week is republished unchanged" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                returnToDraft fixture (Just (addUTCTime (hours 2) clock))
                callsDuring fixture (syncNow fixture) `shouldReturn` []
                republish fixture
                callsDuring fixture (syncNow fixture) `shouldReturn` []

        it "ignores a hold left behind on a published day" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                updateDays fixture (set #calendarHoldUntil (Just (addUTCTime (hours 2) clock)))
                _ <- fixture.shift |> set #deletedAt (Just clock) |> updateRecord
                syncNow fixture
                eventTitles fixture `shouldReturn` []

        it "removes upcoming shifts at once when the person leaves, despite a hold" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                returnToDraft fixture (Just (addUTCTime (hours 2) clock))
                membership <- query @VenueMembership |> filterWhere (#userId, unpackId fixture.worker.id) |> fetchOne
                _ <- membership |> set #isActive False |> set #archivedAt (Just clock) |> updateRecord
                syncNow fixture
                eventTitles fixture `shouldReturn` []

        it "keeps finished shifts as history" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                writeIORef fixture.fake.fakeClock (addUTCTime (hours 72) clock)
                returnToDraft fixture Nothing
                callsDuring fixture (syncNow fixture) `shouldReturn` []
                length <$> eventTitles fixture `shouldReturn` 1

        it "syncs again when a shift changes while the provider is being called" $ withContext do
            withCleanDb do
                fixture <- createFixture
                -- The first call creates the calendar, so this also proves that
                -- saving its ID does not overwrite the newer revision.
                writeIORef fixture.fake.fakeOnCall do
                    _ <- fixture.shift |> set #deletedAt (Just clock) |> updateRecord
                    requestCalendarSyncForUsers [fixture.worker.id]
                callsDuring fixture (syncNow fixture) `shouldReturn` ["create-calendar", "upsert", "delete"]
                eventTitles fixture `shouldReturn` []

        it "lets only one job sync a calendar at a time" $ withContext do
            withCleanDb do
                fixture <- createFixture
                writeIORef fixture.fake.fakeOnCall (syncNow fixture)
                callsDuring fixture (syncNow fixture) `shouldReturn` ["create-calendar", "upsert"]
                saved <- fetch fixture.connection.id
                saved.syncedRevision `shouldBe` saved.requestedRevision

        it "takes over once a dead worker's lease expires" $ withContext do
            withCleanDb do
                fixture <- createFixture
                let expiry = addUTCTime 60 clock
                _ <- fixture.connection
                    |> set #syncLeaseJobId (Just (UUID.fromWords 0 0 0 9))
                    |> set #syncLeaseExpiresAt (Just expiry)
                    |> updateRecord
                callsDuring fixture (syncNow fixture) `shouldReturn` []
                writeIORef fixture.fake.fakeClock expiry
                callsDuring fixture (runOnlyQueuedJob fixture) `shouldReturn` ["create-calendar", "upsert"]

        it "retries after an outage and resumes without duplicating events" $ withContext do
            withCleanDb do
                fixture <- createFixture
                writeIORef fixture.fake.fakeFailures [CalendarRetryLater (Just 90)]
                syncNow fixture
                eventTitles fixture `shouldReturn` []
                map (.runAt) <$> queuedJobs `shouldReturn` [addUTCTime 90 clock]
                runOnlyQueuedJob fixture
                length <$> eventTitles fixture `shouldReturn` 1

        it "alerts once while credentials are rejected and again when they work" $ withContext do
            withCleanDb do
                fixture <- createFixture
                let rejected = CalendarApplicationMisconfigured CalendarCredentialsInvalid
                writeIORef fixture.fake.fakeFailures [rejected, rejected]
                syncNow fixture
                runOnlyQueuedJob fixture
                incidentTransitions `shouldReturn` [("calendar_credentials_invalid", "opened")]
                runOnlyQueuedJob fixture
                incidentTransitions `shouldReturn` [("calendar_credentials_invalid", "opened"), ("calendar_credentials_invalid", "recovered")]
                (.syncFailingSince) <$> fetch fixture.connection.id `shouldReturn` Nothing

        it "asks for reconnection if unreadable access is never repaired" $ withContext do
            withCleanDb do
                fixture <- createFixture
                let unreadable = CalendarApplicationMisconfigured CalendarStoredAccessUnreadable
                writeIORef fixture.fake.fakeFailures (replicate 55 unreadable)
                syncNow fixture
                replicateM_ 53 (runOnlyQueuedJob fixture)
                (.connectionStatus) <$> fetch fixture.connection.id `shouldReturn` CalendarConnected
                runOnlyQueuedJob fixture
                (.connectionStatus) <$> fetch fixture.connection.id `shouldReturn` CalendarReconnectionRequired
                incidentTransitions `shouldReturn` [("calendar_access_unreadable", "opened")]

        it "alerts only when several calendars keep failing, until none are" $ withContext do
            withCleanDb do
                fixture <- createFixture
                others <- forM ["second", "third"] \name -> do
                    user <- createUserRecord ("calendar-" <> name <> "@example.com") "staff" True
                    newRecord @CalendarConnection
                        |> set #userId (unpackId user.id)
                        |> set #provider GoogleCalendar
                        |> set #encryptedRefreshToken (Just "ciphertext")
                        |> set #syncFailingSince (Just clock)
                        |> createRecord
                writeIORef fixture.fake.fakeFailures (replicate 2 (CalendarRetryLater Nothing))
                syncNow fixture
                incidentTransitions `shouldReturn` []
                writeIORef fixture.fake.fakeClock (addUTCTime (31 * 60) clock)
                runOnlyQueuedJob fixture
                incidentTransitions `shouldReturn` [("calendar_syncs_failing", "opened")]
                runOnlyQueuedJob fixture
                length <$> incidentTransitions `shouldReturn` 1
                forEach others \other -> void (other |> set #syncFailingSince Nothing |> updateRecord)
                syncNow fixture
                incidentTransitions `shouldReturn` [("calendar_syncs_failing", "opened"), ("calendar_syncs_failing", "recovered")]

        it "stops and asks for reconnection when access is revoked" $ withContext do
            withCleanDb do
                fixture <- createFixture
                writeIORef fixture.fake.fakeFailures [CalendarAccessRevoked]
                syncNow fixture
                saved <- fetch fixture.connection.id
                saved.connectionStatus `shouldBe` CalendarReconnectionRequired
                incidentTransitions `shouldReturn` []
                requestCalendarSyncForUsers [fixture.worker.id]
                length <$> queuedJobs `shouldReturn` 0

        it "forgets a calendar the person deleted instead of recreating it" $ withContext do
            withCleanDb do
                fixture <- createFixture
                syncNow fixture
                _ <- fixture.shift |> set #deletedAt (Just clock) |> updateRecord
                writeIORef fixture.fake.fakeFailures [CalendarMissing]
                callsDuring fixture (syncNow fixture) `shouldReturn` ["delete"]
                saved <- fetch fixture.connection.id
                saved.connectionStatus `shouldBe` CalendarReconnectionRequired
                saved.externalCalendarId `shouldBe` Nothing
                query @CalendarEventLink |> fetchCount `shouldReturn` 0

        it "rolls back the sync request with the change that caused it" $ withContext do
            withCleanDb do
                fixture <- createFixture
                result <- Exception.try (withTransaction do
                    requestCalendarSyncForUsers [fixture.worker.id]
                    Exception.throwIO (userError "forced rollback")) :: IO (Either Exception.SomeException ())
                either (const True) (const False) result `shouldBe` True
                saved <- fetch fixture.connection.id
                saved.requestedRevision `shouldBe` fixture.connection.requestedRevision
                length <$> queuedJobs `shouldReturn` 0
