module Test.LeaveAccrualBacklogSourceSpec where

import Application.Helper.Xero.Types (XeroTimesheetRef (..))
import Application.LeaveAccrual.BacklogSource
import Application.LeaveAccrual.Calculate (LeaveEmploymentBasis (..))
import Application.LeaveAccrual.Types
import Application.TimesheetApproval (ExpectedApprovalIdentity (..),
                                      refreshProblemApproval)
import Application.WageEngine.Types (PaidTimeKind (..), PaidTimeSegment (..))
import Application.Xero.Timesheets.Reservation
import qualified Control.Monad
import qualified Data.Aeson as Aeson
import qualified Data.Set as Set
import Data.Time.LocalTime (TimeOfDay (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking (withContext)
import Test.Hspec
import Test.Support
import Test.Support.XeroTimesheet (EntrySpec (..), PreviewFixture (..),
                                   createPreviewFixture, fixtureStaffA)

tests :: Spec
tests =
    aroundAll withDatabaseTestContext do
        describe "Leave accrual backlog source" do
            it "reads the sealed calculation of a submitted part-time entry" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    source <- loadBacklogSource (scopeFor fixture)
                    case backlogSubmissions source of
                        [submission] -> do
                            map backlogEmploymentBasis (submissionEntries submission) `shouldBe` [Just LeavePartTime]
                            map (map (\segment -> segment.paidTimeKind) . backlogSegments) (submissionEntries submission) `shouldBe` [[Worked]]
                            submissionFlags submission `shouldBe` Set.empty
                        other -> expectationFailure (cs ("expected one submission, got " <> tshow (length other)))

            it "counts an entry once when a replacement submission supersedes the first" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    first <- submitAll fixture fixture.entries
                    markSubmitted first "draft-1"
                    second <- reserveAgain fixture fixture.entries "draft-1"
                    markSubmitted second "draft-1"
                    source <- loadBacklogSource (scopeFor fixture)
                    length (backlogSubmissions source) `shouldBe` 1
                    concatMap (map backlogEntryId . submissionEntries) (backlogSubmissions source)
                        `shouldBe` map (.id) fixture.entries
                    map (\submission -> submission.submissionRecord.id) (backlogSubmissions source) `shouldBe` [second.id]

            it "uses the calculation that was sent after the entry is re-approved" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    sentEntry <- maybe (expectationFailure "expected an entry" >> fail "missing entry") pure (listToMaybe fixture.entries)
                    expected <- ExpectedApprovalIdentity
                        <$> maybe (expectationFailure "expected calculation" >> fail "missing calculation") (pure . unpackId) sentEntry.activePayCalculationId
                        <*> maybe (expectationFailure "expected approval time" >> fail "missing approval time") pure sentEntry.approvedAt
                    refreshProblemApproval fixture.owner.id fixture.venue.id sentEntry.id expected
                        >>= (`shouldSatisfy` either (const False) (const True))
                    refreshed <- fetch sentEntry.id
                    refreshed.activePayCalculationId `shouldNotBe` sentEntry.activePayCalculationId
                    source <- loadBacklogSource (scopeFor fixture)
                    concatMap (map backlogFlags . submissionEntries) (backlogSubmissions source)
                        `shouldBe` [Set.empty]
                    concatMap (map (length . backlogSegments) . submissionEntries) (backlogSubmissions source)
                        `shouldBe` [1]

            it "flags and does not read hours for an entry whose sent calculation is missing" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    submission <- submitAll fixture fixture.entries
                    link <- query @XeroTimesheetSubmissionEntry |> filterWhere (#xeroTimesheetSubmissionId, unpackId submission.id) |> fetchOne
                    _ <- link |> set #entryApprovedAtAtPreview (addUTCTime (-86400) link.entryApprovedAtAtPreview) |> updateRecord
                    source <- loadBacklogSource (scopeFor fixture)
                    concatMap (map backlogFlags . submissionEntries) (backlogSubmissions source)
                        `shouldBe` [Set.singleton SentCalculationMissing]
                    concatMap (map backlogSegments . submissionEntries) (backlogSubmissions source) `shouldBe` [[]]

            it "flags uncertain submissions instead of dropping them" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    submission <- submitAll fixture fixture.entries
                    _ <- submission |> set #status XeroTimesheetSubmissionStatusEnumFailed |> updateRecord
                    source <- loadBacklogSource (scopeFor fixture)
                    map submissionFlags (backlogSubmissions source) `shouldBe` [Set.singleton UncertainSubmission]

            it "keeps submissions made through an earlier connection to the same organisation" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    later <- addConnection fixture fixture.connection.tenantId
                    later `shouldNotBe` fixture.connection
                    source <- loadBacklogSource (scopeFor fixture)
                    map submissionFlags (backlogSubmissions source) `shouldBe` [Set.singleton ConnectionChanged]
                    backlogExcludedOtherTenant source `shouldBe` 0

            it "leaves out submissions made through a different Xero organisation" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    _ <- addConnection fixture "another-organisation"
                    source <- loadBacklogSource (scopeFor fixture)
                    length (backlogSubmissions source) `shouldBe` 0
                    backlogExcludedOtherTenant source `shouldBe` 1

            it "restricts the read to the requested pay-period range" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    let tomorrow = addDays 400 fixture.periodEnd
                    source <- loadBacklogSource (scopeFor fixture) {scopeFromDate = Just tomorrow}
                    length (backlogSubmissions source) `shouldBe` 0

            it "restricts the read to one staff member" $ withContext do
                withCleanDb do
                    fixture <- singleEntryFixture
                    _ <- submitAll fixture fixture.entries
                    other <- createStaffRecord fixture.venue Nothing "Other" "Person"
                    source <- loadBacklogSource (scopeFor fixture) {scopeStaffId = Just other.id}
                    length (backlogSubmissions source) `shouldBe` 0

singleEntryFixture :: (?modelContext :: ModelContext) => IO PreviewFixture
singleEntryFixture =
    createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]

scopeFor :: PreviewFixture -> BacklogScope
scopeFor fixture =
    BacklogScope
        { scopeVenueId = fixture.venue.id
        , scopeStaffId = Nothing
        , scopeFromDate = Nothing
        , scopeToDate = Nothing
        }

submitAll :: (?modelContext :: ModelContext) => PreviewFixture -> [TimesheetEntry] -> IO XeroTimesheetSubmission
submitAll fixture sourceEntries = do
    outcome <- reserveXeroTimesheetSubmissionRun (runTemplate fixture) [reservation fixture sourceEntries] []
    case outcome of
        XeroTimesheetReservationsCreated _ [submission] ->
            submission |> set #status XeroTimesheetSubmissionStatusEnumSubmitted |> updateRecord
        _ -> error "expected one reservation"

reserveAgain :: (?modelContext :: ModelContext) => PreviewFixture -> [TimesheetEntry] -> Text -> IO XeroTimesheetSubmission
reserveAgain fixture sourceEntries draftId = do
    outcome <- reserveXeroTimesheetSubmissionRun (runTemplate fixture) [reservation fixture sourceEntries] [existingDraft fixture draftId]
    case outcome of
        XeroTimesheetReservationsCreated _ [submission] -> pure submission
        _ -> error "expected a replacement reservation"

markSubmitted :: (?modelContext :: ModelContext) => XeroTimesheetSubmission -> Text -> IO ()
markSubmitted submission draftId =
    Control.Monad.void (submission |> set #status XeroTimesheetSubmissionStatusEnumSubmitted |> set #xeroTimesheetId (Just draftId) |> updateRecord)

addConnection :: (?modelContext :: ModelContext) => PreviewFixture -> Text -> IO XeroConnection
addConnection fixture tenantId = do
    -- Only one connection per venue may be active, so a reconnection first
    -- disconnects the earlier one, as the real reconnect flow does.
    _ <- fixture.connection |> set #connectionStatus "disconnected" |> updateRecord
    connection <- createXeroConnectionRecord fixture.venue fixture.owner tenantId
    connection |> set #connectedAt (addUTCTime 86400 fixture.connection.connectedAt) |> updateRecord

runTemplate :: PreviewFixture -> XeroSubmissionRun
runTemplate fixture =
    newRecord @XeroSubmissionRun
        |> set #venueId (unpackId fixture.venue.id)
        |> set #xeroConnectionId (unpackId fixture.connection.id)
        |> set #submittedByUserId (unpackId fixture.owner.id)
        |> set #payPeriodStart fixture.periodStart
        |> set #payPeriodEnd fixture.periodEnd
        |> set #sourceKind ApprovedTimesheets
        |> set #status XeroSubmissionRunStatusEnumPending
        |> set #previewPayloadJson (Aeson.object [])
        |> set #readinessSnapshotJson (Aeson.object [])
        |> set #xeroDuplicateCheckJson (Aeson.object [])

reservation :: PreviewFixture -> [TimesheetEntry] -> XeroTimesheetReservation
reservation fixture sourceEntries =
    XeroTimesheetReservation
        { reservationConnectionId = unpackId fixture.connection.id
        , reservationStaffId = unpackId fixture.staffA.id
        , reservationXeroEmployeeId = "employee-a"
        , reservationPayPeriodStart = fixture.periodStart
        , reservationPayPeriodEnd = fixture.periodEnd
        , reservationRequestPayloadJson = Aeson.Array mempty
        , reservationSourceEntries = sourceEntries
        }

existingDraft :: PreviewFixture -> Text -> XeroTimesheetRef
existingDraft fixture draftId =
    XeroTimesheetRef
        { xeroTimesheetId = Just draftId
        , xeroTimesheetEmployeeId = "employee-a"
        , xeroTimesheetStartDate = fixture.periodStart
        , xeroTimesheetEndDate = fixture.periodEnd
        , xeroTimesheetStatus = Just "DRAFT"
        , xeroTimesheetHours = Nothing
        , xeroTimesheetRaw = Aeson.object []
        }
