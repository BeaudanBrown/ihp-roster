module Test.StaffSalarySpec where

import Application.Helper.Audit.Vocabulary (AuditSourceChannel (SystemAuditSource))
import Application.Helper.TimesheetPayLedger (loadApprovedTimesheetPayCalculations)
import Application.Helper.FrontendContract.Surface.Profile (StaffProfileSectionValue (..))
import Application.PayAssignment
import Application.PayRateSelection (StaffEmploymentSelection (..))
import Application.StaffSalary
import Application.TimesheetApproval
import Application.WageEngine (WageCalculation (..), paidTimeDurationSeconds,
                               salariedCalculationVersion)
import qualified Application.VenueTime.Seconds as Seconds
import qualified Application.Xero.Timesheets.Preview as Preview
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking
import Test.Hspec
import Test.Support
import qualified Test.XeroTimesheetReadinessSpec as Readiness
import Web.Staff.ProfileSurfaceRequest (StaffProfileDetailsSubmission (..))
import Web.Staff.SalaryForm

tests :: Spec
tests = aroundAll withDatabaseTestContext $ describe "Staff salaries" do
    it "uses the latest salary covering a day, with an exclusive end" $ withContext do
        withCleanDb do
            fixture <- createFixture
            first <- createSalary fixture 70000 monday
            raised <- createSalary fixture 80000 (addDays 3 monday)
            ended <- raised |> set #effectiveTo (Just (addDays 5 monday)) |> updateRecord
            let covering day = (.id) <$> salaryCoveringDay (unpackId fixture.staff.id) day [first |> set #effectiveTo (Just (addDays 3 monday)), ended]
            covering (addDays (-1) monday) `shouldBe` Nothing
            covering monday `shouldBe` Just first.id
            covering (addDays 3 monday) `shouldBe` Just raised.id
            covering (addDays 5 monday) `shouldBe` Nothing

    it "approves salaried shifts as worked time without pay and keeps earlier shifts hourly" $ withContext do
        withCleanDb do
            fixture <- createFixture
            _ <- createSalary fixture 80000 (addDays 3 monday)
            before <- approve fixture =<< draftOn fixture (addDays 2 monday)
            after <- approve fixture =<< draftOn fixture (addDays 3 monday)
            -- A late approval of an earlier shift must still be hourly.
            late <- approve fixture =<< draftOn fixture (addDays 1 monday)

            modes <- forM [before, after, late] \entry -> do
                versionId <- maybe (fail "missing pay version") pure entry.staffPayVersionId
                (.payAssignmentMode) <$> fetch (Id versionId :: Id StaffPayVersion)
            modes `shouldBe` [AwardRate, Salaried, AwardRate]

            calculations <- loadApprovedTimesheetPayCalculations [before, after, late]
            hourly <- calculationFor calculations before
            hourly.earningsComponents `shouldSatisfy` (not . null)
            salaried <- calculationFor calculations after
            salaried.calculationVersion `shouldBe` salariedCalculationVersion
            salaried.earningsComponents `shouldBe` []
            Seconds.sum (map paidTimeDurationSeconds salaried.paidTimeSegments) `shouldSatisfy` (> Seconds.fromSeconds 0)

    it "never offers salaried hours to Xero" $ withContext do
        withCleanDb do
            fixture <- createFixture
            hourly <- approve fixture =<< draftOn fixture (addDays 1 monday)
            _ <- createSalary fixture 80000 (addDays 3 monday)
            salaried <- approve fixture =<< draftOn fixture (addDays 3 monday)
            input <- Preview.fetchPreviewInput fixture.request fixture.connection
            let offered = map (.id) input.previewTimesheetEntries
            offered `shouldSatisfy` elem hourly.id
            offered `shouldSatisfy` notElem salaried.id

    it "lets roster-only staff record Timesheets only while salaried" $ withContext do
        withCleanDb do
            fixture <- createFixture
            rosterOnly <- fixture.staff
                |> set #payAssignmentMode RosterOnly
                |> set #defaultAwardLevelId Nothing
                |> updateRecord
            filterTimesheetStaff [rosterOnly] >>= (`shouldBe` []) . map (.id)
            salary <- createSalary fixture 80000 (addDays 3 monday)
            filterTimesheetStaff [rosterOnly] >>= (`shouldBe` [rosterOnly.id]) . map (.id)
            staffRecordsTimesheetsOn [salary] (addDays 2 monday) rosterOnly `shouldBe` False
            staffRecordsTimesheetsOn [salary] (addDays 3 monday) rosterOnly `shouldBe` True

    it "rosters by the salary from its start date, whatever the old hourly setup" $ withContext do
        withCleanDb do
            fixture <- createFixture
            salary <- createSalary fixture 80000 (addDays 3 monday)
            retiredLevel <- maybe (fail "missing award level") pure fixture.staff.defaultAwardLevelId
            shiftType <- query @ShiftType |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
            let shift = ShiftPayAssignment shiftType.payAssignmentMode shiftType.overrideAwardLevelId shiftType.importedXeroPayItemId
                rosterOnlyShift = ShiftPayAssignment RosterOnly Nothing Nothing
                on day = staffPayAssignmentOn [salary] day fixture.staff
                -- No active award levels: every hourly reference is stale.
                current staff = payAssignmentReferencesCurrent [] [] staff shift
            (on (addDays 2 monday)).staffAssignmentAwardLevelId `shouldBe` Just retiredLevel
            current (on (addDays 2 monday)) `shouldBe` False
            current (on (addDays 3 monday)) `shouldBe` True
            resolvePayAssignment (on (addDays 3 monday)) shift `shouldBe` EffectiveSalaried
            resolvePayAssignment (on (addDays 3 monday)) rosterOnlyShift `shouldBe` EffectiveRosterOnly

    it "refuses a start date that would cover already approved hourly shifts" $ withContext do
        withCleanDb do
            fixture <- createFixture
            _ <- approve fixture =<< draftOn fixture (addDays 3 monday)
            let form = StaffSalaryForm
                    { salaryFormCanEdit = True
                    , salaryFormToday = monday
                    , salaryFormSalaries = []
                    , salaryFormRejectedText = Nothing
                    }
                submitFrom day = resolveSalarySubmission form fixture.staff StaffProfileDetailsSubmission
                    { submittedFirstName = "Ada"
                    , submittedLastName = "Lovelace"
                    , submittedPreferredName = ""
                    , submittedPhone = ""
                    , submittedIdealShiftsPerWeek = 0
                    , submittedEmergencyContactName = ""
                    , submittedEmergencyContactPhone = ""
                    , submittedProfileSection = StaffProfileDetailsSection
                    , submittedVenueRole = Nothing
                    , submittedEmploymentBasis = Just StaffEmploymentFullTime
                    , submittedPayRateSelection = Nothing
                    , submittedAnnualSalary = Just "80000"
                    , submittedSalaryStartDate = Just (tshow day)
                    , submittedRosterGroupIds = Nothing
                    }
            submitFrom (addDays 3 monday) >>= \case
                SalaryRejected rejected _ _ -> rejected.salaryFormRejectedText `shouldBe` Just ("80000", tshow (addDays 3 monday))
                SalaryAccepted _ _ -> expectationFailure "accepted a salary over approved hourly pay"
            submitFrom (addDays 30 monday) >>= \case
                SalaryAccepted change savesHourlyPay -> (change, savesHourlyPay) `shouldBe` (StartStaffSalary 80000 (addDays 30 monday), False)
                SalaryRejected _ _ message -> expectationFailure (cs message)

    it "ignores cancelled salaries" $ withContext do
        withCleanDb do
            fixture <- createFixture
            salary <- createSalary fixture 80000 monday
            now <- getCurrentTime
            _ <- salary
                |> set #cancelledAt (Just now)
                |> set #cancelledByUserId (Just (unpackId fixture.owner.id))
                |> updateRecord
            fetchActiveStaffSalaries [unpackId fixture.staff.id] >>= (`shouldBe` 0) . length

monday :: Day
monday = fromGregorian 2026 4 27

createFixture :: (?modelContext :: ModelContext) => IO Readiness.ReadinessFixture
createFixture = Readiness.createReadyMappedFixture "weekly" monday (addDays 6 monday)

createSalary :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Scientific -> Day -> IO StaffSalary
createSalary fixture amount effectiveFrom =
    newRecord @StaffSalary
        |> set #venueId (unpackId fixture.venue.id)
        |> set #staffId (unpackId fixture.staff.id)
        |> set #annualSalary amount
        |> set #effectiveFrom effectiveFrom
        |> set #createdByUserId (unpackId fixture.owner.id)
        |> createRecord

draftOn :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Day -> IO TimesheetEntry
draftOn fixture workedOn = do
    template <- query @TimesheetEntry
        |> filterWhere (#venueId, unpackId fixture.venue.id)
        |> fetchOne
    createTimesheetEntryRecord fixture.venue fixture.staff workedOn
        >>= updateRecord . set #shiftTypeId template.shiftTypeId

approve :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> TimesheetEntry -> IO TimesheetEntry
approve fixture draft =
    withTransaction (runApprovalEngineInCurrentTransaction fixture.owner.id InitialApproval (\payload -> payload) SystemAuditSource draft) >>= \case
        Right result -> pure result.approvalEngineEntry
        Left approvalError -> fail ("approval failed: " <> cs (tshow approvalError))

calculationFor :: Map.Map UUID (Either Text (Maybe WageCalculation)) -> TimesheetEntry -> IO WageCalculation
calculationFor calculations entry =
    case Map.lookup (unpackId entry.id) calculations of
        Just (Right (Just calculation)) -> pure calculation
        other -> fail ("missing sealed calculation: " <> cs (tshow other))
