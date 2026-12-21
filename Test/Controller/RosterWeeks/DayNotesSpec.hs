module Test.Controller.RosterWeeks.DayNotesSpec where

import qualified Control.Exception as Exception
import Data.Either (isLeft)
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude
import IHP.Hspec
import IHP.Test.Mocking
import Network.HTTP.Types.Status
import Network.Wai (responseStatus)
import Test.Hspec
import Test.Support
import Web.Controller.RosterWeeks ()
import Web.FrontController ()
import Web.RosterWeeks.DateRange (RosterWindowScope (..),
                                  rosterWindowScopeForAnchor)
import Web.RosterWeeks.DayNotes
import Web.Types

data NoteFixture = NoteFixture
    { fixtureVenue    :: Venue
    , fixtureManager  :: User
    , fixtureGroup    :: RosterGroup
    , fixtureScope    :: RosterWindowScope
    , fixtureDate     :: Day
    , fixtureRevision :: Int
    }

noteFixture :: (?modelContext :: ModelContext) => Text -> IO NoteFixture
noteFixture label = do
    venue <- createVenueWithConfig label
    manager <- createUserRecord (Text.toLower (Text.replace " " "-" label) <> "@example.com") "staff" True
    _ <- createVenueMembershipRecord venue manager Manager
    rosterGroup <- query @RosterGroup |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
    venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
    let date = testAnchorForOffset 26
        scope = rosterWindowScopeForAnchor venueConfig rosterGroup.id date
    pure NoteFixture
        { fixtureVenue = venue
        , fixtureManager = manager
        , fixtureGroup = rosterGroup
        , fixtureScope = scope
        , fixtureDate = scope.rosterWindowStart
        , fixtureRevision = venueConfig.rosterCalendarRevision
        }

noteParams :: NoteFixture -> Int -> [(ByteString, ByteString)]
noteParams fixture noteRevision =
    [ ("rosterGroupId", cs (tshow fixture.fixtureGroup.id))
    , ("rosterDayDate", cs (tshow fixture.fixtureDate))
    , ("rosterCalendarRevision", cs (tshow fixture.fixtureRevision))
    , ("noteRevision", cs (tshow noteRevision))
    ]

noteCount :: (?modelContext :: ModelContext) => IO Int
noteCount = query @RosterDayNote |> fetchCount

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "Roster day notes" do
        it "creates, edits, and removes a note while tracking revisions" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note lifecycle"
                let save revision body = saveRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate revision body
                save 0 "  Deliveries at 7am  " >>= (`shouldBe` DayNoteSaved)
                created <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                fmap (.body) created `shouldBe` Just "Deliveries at 7am"
                fmap (.revision) created `shouldBe` Just 1

                save 1 "Deliveries at 8am" >>= (`shouldBe` DayNoteSaved)
                edited <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                fmap (.body) edited `shouldBe` Just "Deliveries at 8am"
                fmap (.revision) edited `shouldBe` Just 2

                deleteRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate 2 >>= (`shouldBe` DayNoteRemoved)
                noteCount >>= (`shouldBe` 0)

        it "treats a blank save as a delete and a blank first save as a no-op" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note blank"
                let save revision body = saveRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate revision body
                save 0 "   " >>= (`shouldBe` DayNoteDeletedByEmptySave)
                noteCount >>= (`shouldBe` 0)
                save 0 "Keep" >>= (`shouldBe` DayNoteSaved)
                save 1 " \n " >>= (`shouldBe` DayNoteDeletedByEmptySave)
                noteCount >>= (`shouldBe` 0)

        it "reports stale revisions as conflicts and changes nothing" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note conflict"
                let save revision body = saveRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate revision body
                save 0 "First" >>= (`shouldBe` DayNoteSaved)
                save 0 "Racing create" >>= (`shouldBe` DayNoteConflict)
                save 1 "Second" >>= (`shouldBe` DayNoteSaved)
                save 1 "Stale edit" >>= (`shouldBe` DayNoteConflict)
                deleteRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate 1 >>= (`shouldBe` DayNoteDeleteConflict)
                note <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                fmap (.body) note `shouldBe` Just "Second"
                fmap (.revision) note `shouldBe` Just 2

        it "enforces the 1000 character limit and the window date range" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note limits"
                let save date revision body = saveRosterDayNote f.fixtureManager.id f.fixtureScope date revision body
                save f.fixtureDate 0 (Text.replicate 1001 "a") >>= (`shouldBe` DayNoteTooLong)
                save f.fixtureDate 0 (Text.replicate 1000 "a") >>= (`shouldBe` DayNoteSaved)
                save (addDays 30 f.fixtureDate) 0 "Outside" >>= (`shouldBe` DayNoteWindowMissing)
                noteCount >>= (`shouldBe` 1)

        it "keeps notes separate per day" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note per day"
                let nextDay = addDays 1 f.fixtureDate
                saveRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate 0 "Monday" >>= (`shouldBe` DayNoteSaved)
                saveRosterDayNote f.fixtureManager.id f.fixtureScope nextDay 0 "Tuesday" >>= (`shouldBe` DayNoteSaved)
                first <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                second <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id nextDay
                (fmap (.body) first, fmap (.body) second) `shouldBe` (Just "Monday", Just "Tuesday")

        it "rejects a note whose day belongs to another venue at the database boundary" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note venue guard"
                other <- createVenueWithConfig "Day note other venue"
                saveRosterDayNote f.fixtureManager.id f.fixtureScope f.fixtureDate 0 "Mine" >>= (`shouldBe` DayNoteSaved)
                note <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                result <- Exception.try @Exception.SomeException (note |> fromMaybe (error "note missing") |> set #venueId (unpackId other.id) |> updateRecord)
                result `shouldSatisfy` isLeft

        it "saves, shows, and deletes through the controller for a manager" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note controller"
                saved <- withUserAndCurrentVenue f.fixtureManager f.fixtureVenue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams SaveRosterDayNoteAction (noteParams f 0 <> [("noteBody", "Private cellar stock take")])
                saved `responseStatusShouldBe` status200
                note <- fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                fmap (.body) note `shouldBe` Just "Private cellar stock take"
                fmap (.createdByUserId) note `shouldBe` Just (unpackId f.fixtureManager.id)

                shown <- withUserAndCurrentVenue f.fixtureManager f.fixtureVenue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams ShowRosterDayNoteAction (take 3 (noteParams f 0))
                shown `responseStatusShouldBe` status200
                shown `responseBodyShouldContain` "Private cellar stock take"

                conflict <- withUserAndCurrentVenue f.fixtureManager f.fixtureVenue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams SaveRosterDayNoteAction (noteParams f 0 <> [("noteBody", "Stale")])
                conflict `responseBodyShouldContain` "changed by someone else"
                fmap (.body) <$> fetchDayNoteForDate f.fixtureVenue.id f.fixtureGroup.id f.fixtureDate
                    >>= (`shouldBe` Just "Private cellar stock take")

                _ <- withUserAndCurrentVenue f.fixtureManager f.fixtureVenue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams DeleteRosterDayNoteAction (noteParams f 1)
                noteCount >>= (`shouldBe` 0)

        it "rejects malformed requests and a stale calendar revision" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note parsing"
                let attempt params = withUserAndCurrentVenue f.fixtureManager f.fixtureVenue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams SaveRosterDayNoteAction params
                missing <- attempt [("rosterGroupId", cs (tshow f.fixtureGroup.id)), ("noteBody", "x")]
                responseStatus missing `shouldSatisfy` (`elem` [status400, status422])
                badDate <- attempt (filter ((/= "rosterDayDate") . fst) (noteParams f 0) <> [("rosterDayDate", "not-a-date"), ("noteBody", "x")])
                responseStatus badDate `shouldSatisfy` (`elem` [status400, status422])
                stale <- attempt (filter ((/= "rosterCalendarRevision") . fst) (noteParams f 0) <> [("rosterCalendarRevision", cs (tshow (f.fixtureRevision + 5))), ("noteBody", "x")])
                responseStatus stale `shouldSatisfy` (`notElem` [status200])
                noteCount >>= (`shouldBe` 0)

        it "denies non-managers and managers of another venue" $ withContext do
            withCleanDb do
                f <- noteFixture "Day note access"
                worker <- createUserRecord "day-note-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord f.fixtureVenue worker Worker
                otherVenue <- createVenueWithConfig "Day note intruder venue"
                intruder <- createUserRecord "day-note-intruder@example.com" "staff" True
                _ <- createVenueMembershipRecord otherVenue intruder Manager
                let attempt user venue = withUserAndCurrentVenue user venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams SaveRosterDayNoteAction (noteParams f 0 <> [("noteBody", "Should not land")])
                workerResponse <- attempt worker f.fixtureVenue
                responseStatus workerResponse `shouldSatisfy` (`elem` [status302, status403])
                crossResponse <- attempt intruder otherVenue
                responseStatus crossResponse `shouldSatisfy` (`elem` [status302, status400, status403, status404])
                noteCount >>= (`shouldBe` 0)
