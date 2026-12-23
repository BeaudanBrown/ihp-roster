module Test.CalendarRosterTriggersSpec where

import Application.CalendarSync.Configuration
import Application.CalendarSync.Provider
import Application.RosterShiftAssignment (RosterShiftAssignment (..))
import Application.RosterTemplates
import Control.Monad (void)
import Generated.Types hiding (createRosterTemplate)
import IHP.ControllerPrelude
import IHP.Test.Mocking
import Test.CalendarSyncSpec (Fixture (..), createFixture, eventTitles,
                              queuedJobs, returnToDraft, runJob)
import Test.Hspec
import Test.RosterTemplateApplicationSpec (completeWeekContent)
import Test.Support
import Web.Admin.RosterWindowStartDay (updateRosterWindowStartDayMutation)
import Web.RosterWeeks.TemplateApplication
import Web.Types

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "Calendar sync roster triggers" do
        it "publishes to calendars without contacting the provider" $ withContext do
            withCleanDb do
                fixture <- createFixture
                manager <- createManager fixture Manager
                returnToDraft fixture (Just farFuture)
                withUnreachableProvider do
                    setLive fixture manager [("isLive", "on")]
                days <- fetchDays fixture
                map (.publicationState) days `shouldBe` replicate 7 Published
                map (.calendarHoldUntil) days `shouldBe` replicate 7 Nothing

                requestedSyncs fixture `shouldReturn` 1
                [job] <- queuedJobs
                runJob fixture job
                length <$> eventTitles fixture `shouldReturn` 1

        it "requests nothing when publication is refused" $ withContext do
            withCleanDb do
                fixture <- createFixture
                manager <- createManager fixture Manager
                returnToDraft fixture (Just farFuture)
                -- Another week start makes the submitted revision stale.
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
                _ <- venueConfig |> set #rosterWeekStartsOn 2 |> updateRecord
                setLive fixture manager [("isLive", "on")]
                map (.calendarHoldUntil) <$> fetchDays fixture `shouldReturn` replicate 7 (Just farFuture)
                requestedSyncs fixture `shouldReturn` 0

        it "holds a week returned to Draft for two hours, counted once" $ withContext do
            withCleanDb do
                fixture <- createFixture
                manager <- createManager fixture Manager
                before <- getCurrentTime
                setLive fixture manager [("isLive", "false")]
                after <- getCurrentTime
                held <- fetchDays fixture
                map (.publicationState) held `shouldBe` replicate 7 Draft
                forEach held (`shouldBeHeldBetween` (before, after))
                requestedSyncs fixture `shouldReturn` 1

                setLive fixture manager [("isLive", "false")]
                map (.calendarHoldUntil) <$> fetchDays fixture `shouldReturn` map (.calendarHoldUntil) held

        it "syncs the person who fills a published open shift" $ withContext do
            withCleanDb do
                fixture <- createFixture
                manager <- createManager fixture Manager
                let staffId = fixture.shift.staffId
                openShift <- fixture.shift |> set #assignmentState "open" |> set #staffId Nothing |> updateRecord
                forEach staffId \assigned -> do
                    _ <- withUserAndCurrentVenue manager fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams (UpdateRosterSlotAction openShift.id)
                                (("staffId", cs (tshow assigned)) : windowParams)
                    (.staffId) <$> fetch openShift.id `shouldReturn` Just assigned
                requestedSyncs fixture `shouldReturn` 1

        it "holds a published week that a roster template replaces" $ withContext do
            withCleanDb do
                fixture <- createFixture
                manager <- createManager fixture Manager
                rosterGroup <- query @RosterGroup |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
                shiftType <- ensureVenueDefaultShiftType fixture.venue
                let actor = rosterTemplateActor manager fixture.venue True
                Right snapshot <- createRosterTemplate actor rosterGroup Week "Replacement" (completeWeekContent shiftType.id OpenAssignment)
                let request = RosterTemplateApplicationRequest
                        { applicationTemplateId = snapshot.snapshotTemplate.id
                        , applicationTargetRosterGroupId = rosterGroup.id
                        , applicationTargetWindowStart = fromGregorian 2027 2 1
                        , applicationTargetWindowEnd = fromGregorian 2027 2 8
                        , applicationShiftTypeMappings = mempty
                        }
                Right preview <- previewRosterTemplateApplication actor request
                before <- getCurrentTime
                Right _ <- applyRosterTemplateApplication actor request preview.applicationExpectedTargetRevision preview.applicationRosterCalendarRevision
                after <- getCurrentTime
                fetchDays fixture >>= \days -> forEach days (`shouldBeHeldBetween` (before, after))
                -- The worker's own shift was deleted, yet their calendar still has it.
                requestedSyncs fixture `shouldReturn` 1

        it "holds the days that a new roster start day returns to Draft" $ withContext do
            withCleanDb do
                fixture <- createFixture
                admin <- createManager fixture VenueAdmin
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
                before <- getCurrentTime
                result <- withPasskeyVerifiedUserAndCurrentVenue admin fixture.venue.id do
                    withCurrentControllerContext (updateRosterWindowStartDayMutation venueConfig 2)
                after <- getCurrentTime
                either (const False) (const True) result `shouldBe` True
                fetchDays fixture >>= \days -> forEach days (`shouldBeHeldBetween` (before, after))
                requestedSyncs fixture `shouldReturn` 1

        it "syncs a person removed from the venue" $ withContext do
            withCleanDb do
                fixture <- createFixture
                admin <- createManager fixture VenueAdmin
                forEach fixture.shift.staffId \staffId -> do
                    _ <- withPasskeyVerifiedUserAndCurrentVenue admin fixture.venue.id do
                        callAction (RemoveStaffAction (Id staffId))
                    (.isActive) <$> fetch (Id staffId :: Id Staff) `shouldReturn` False
                requestedSyncs fixture `shouldReturn` 1
  where
    farFuture = UTCTime (fromGregorian 2100 1 1) 0

    windowParams = [("anchorDate", "2027-02-01"), ("rosterCalendarRevision", "1")]

    setLive :: (ContextParameters WebApplication) => Fixture -> User -> [(ByteString, ByteString)] -> IO ()
    setLive fixture manager liveParam =
        void $ withUserAndCurrentVenue manager fixture.venue.id do
            callActionWithParams ToggleRosterWeekLiveStatusAction (windowParams <> liveParam)

    createManager :: (?modelContext :: ModelContext) => Fixture -> VenueRoleEnum -> IO User
    createManager fixture role = do
        manager <- createUserRecord "calendar-trigger-manager@example.com" "staff" True
        _ <- createVenueMembershipRecord fixture.venue manager role
        pure manager

    fetchDays :: (?modelContext :: ModelContext) => Fixture -> IO [RosterDay]
    fetchDays fixture = mapM (\day -> fetch day.id) fixture.days

    -- Counts new requests for the fixture's worker, each of which must also have
    -- queued a job.
    requestedSyncs :: (?modelContext :: ModelContext) => Fixture -> IO Int
    requestedSyncs fixture = do
        saved <- fetch fixture.connection.id
        let requested = saved.requestedRevision - fixture.connection.requestedRevision
        length <$> queuedJobs `shouldReturn` requested
        pure requested

    shouldBeHeldBetween day (before, after) =
        day.calendarHoldUntil `shouldSatisfy` \case
            Just heldUntil -> heldUntil >= addUTCTime 7199 before && heldUntil <= addUTCTime 7201 after
            Nothing        -> False

    withUnreachableProvider =
        withCalendarProviderForTest (ConfiguredCalendarProvider provider "test-key")
      where
        contacted = error "a roster change must not contact the calendar provider"
        provider = CalendarProvider
            { authorizationUrl = \_ _ -> contacted
            , exchangeCode = \_ _ -> contacted
            , openClient = \_ -> contacted
            , revokeAccess = \_ -> contacted
            }
