module Test.StaffSalarySpec where

import Application.Helper.Audit.Vocabulary (AuditSourceChannel (SystemAuditSource))
import Application.Helper.Export.HourlyBreakdown (wageCentsForEntryBySlot)
import Application.Helper.Export.PayrollWorkbook
import Application.Helper.Export.PayrollWorkbookModel
import Application.Helper.Export.WorkbookGeneration
import Application.Helper.TimesheetPayLedger (loadApprovedTimesheetPayCalculations)
import Application.Helper.FrontendContract.Surface.Profile (StaffProfileSectionValue (..))
import Application.Helper.RosterGroups (createVenueRosterGroupWithDefaults,
                                        fetchStaffRosterGroupIds)
import Application.Helper.RosterWagePrediction (wageTotalWithSalaryText)
import Application.PayAssignment
import Application.PayRateSelection (StaffEmploymentSelection (..))
import Application.SalaryCost
import Application.StaffSalary
import Application.TimesheetApproval
import Application.WageEngine (WageCalculation (..), paidTimeDurationSeconds,
                               salariedCalculationVersion)
import Application.WagePublication (datedEarningsComponents)
import qualified Application.VenueTime.Seconds as Seconds
import qualified Application.Xero.Timesheets.Preview as Preview
import Data.Either (isLeft)
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import qualified Data.Text as Text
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
                    , salaryFormXeroUpdates = Nothing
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
            let refusedFrom day expected = submitFrom day >>= \case
                    SalaryRejected rejected _ message -> do
                        rejected.salaryFormRejectedText `shouldBe` Just ("80000", tshow day)
                        message `shouldSatisfy` Text.isPrefixOf expected
                    SalaryAccepted _ _ -> expectationFailure "accepted an unusable start date"
            refusedFrom monday "Some hourly shifts from this date are already approved."
            refusedFrom (addDays 30 monday) "Salaries start on the first day of a Xero pay period. Use 1 June 2026"
            submitFrom (addDays 28 monday) >>= \case
                SalaryAccepted change savesHourlyPay -> (change, savesHourlyPay) `shouldBe` (StartStaffSalary 80000 (addDays 28 monday), False)
                SalaryRejected _ _ message -> expectationFailure (cs message)

    it "costs a week as a fifty-second, splits part weeks by day and shares groups" $ withContext do
        withCleanDb do
            fixture <- createFixture
            let staffId = unpackId fixture.staff.id
                venueId = unpackId fixture.venue.id
                week scope = fmap (.salaryTotalAmount) <$> fetchSalaryTotal venueId True monday (addDays 7 monday) scope
            week VenueSalaryCost >>= (`shouldBe` Nothing)
            venueHasSalaries venueId >>= (`shouldBe` False)
            _ <- createSalary fixture 72800 (addDays 5 monday)
            -- 72,800 a year is 1,400 a week and 200 a day.
            week VenueSalaryCost >>= (`shouldBe` Just 400)
            fetchSalaryTotal venueId True (addDays 7 monday) (addDays 14 monday) VenueSalaryCost >>= (`shouldBe` Just (SalaryTotal 1400 True))
            groupIds <- map unpackId <$> fetchStaffRosterGroupIds fixture.staff
            week (FilteredSalaryCost [] groupIds) >>= (`shouldBe` Just 400)
            second <- createVenueRosterGroupWithDefaults fixture.venue "Second group" 1 True
            _ <- newRecord @StaffRosterGroup |> set #staffId staffId |> set #rosterGroupId (unpackId second.id) |> createRecord
            week (FilteredSalaryCost [] groupIds) >>= (`shouldBe` Just 200)
            week (FilteredSalaryCost [] [unpackId second.id]) >>= (`shouldBe` Just 200)
            week (FilteredSalaryCost [unpackId second.id] []) >>= (`shouldBe` Nothing)
            week (PersonalSalaryCost staffId) >>= (`shouldBe` Just 400)

    it "exports salaried hours as Salaried and costs only on the optional sheet" $ withContext do
        withCleanDb do
            fixture <- createFixture
            -- Exports leave out staff without a login.
            login <- createUserRecord "salaried-export@example.com" "staff" True
            _ <- fixture.staff |> set #userId (Just (unpackId login.id)) |> updateRecord
            _ <- createSalary fixture 72800 (addDays 3 monday)
            hourly <- approve fixture =<< draftOn fixture (addDays 1 monday)
            salaried <- approve fixture =<< draftOn fixture (addDays 3 monday)
            config <- query @VenueConfig |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
            let generate families = generateWorkbookForVenue fixture.venue.id (config |> set #rosterWeekStartsOn 1) [hourly, salaried]
                    defaultPayrollWorkbookDefinition { payrollWorkbookDefinitionSheetFamilies = families } monday (addDays 6 monday) >>= \case
                        Right (Just generated) -> pure generated
                        Right Nothing -> fail "no workbook"
                        Left failure -> fail (cs (tshow failure))
            standard <- generate defaultPayrollWorkbookDefinition.payrollWorkbookDefinitionSheetFamilies
            let factsFor entry = filter ((== unpackId entry.id) . (.payrollFactEntryId)) standard.facts.payrollFactModelFacts
            nub (map (.payrollFactPayBucket.payrollPayBucketLabel) (factsFor salaried)) `shouldBe` ["Salaried"]
            sum (map (.payrollFactWageCents) (factsFor salaried)) `shouldBe` 0
            sum (map (.payrollFactWorkedHours) (factsFor salaried)) `shouldSatisfy` (> 0)
            sum (map (.payrollFactWageCents) (factsFor hourly)) `shouldSatisfy` (> 0)
            map (.name) standard.workbook.sheets `shouldSatisfy` notElem "Salaries"
            calculations <- loadApprovedTimesheetPayCalculations [hourly, salaried]
            salariedCalculation <- calculationFor calculations salaried
            hourlyCalculation <- calculationFor calculations hourly
            wageCentsForEntryBySlot salaried salariedCalculation `shouldBe` Right Map.empty
            datedEarningsComponents salariedCalculation `shouldBe` []
            -- Missing hourly earnings must still block an export.
            wageCentsForEntryBySlot hourly hourlyCalculation { earningsComponents = [] } `shouldSatisfy` isLeft
            optional <- generate [PayrollWorkbookSalaries, PayrollWorkbookXeroPayItems]
            let salarySheets = filter ((== "Salaries") . (.name)) optional.workbook.sheets
            -- Four of seven days at 200 a day.
            [cell.value | sheet <- salarySheets, cell <- sheet.cells, cell.column == 4] `shouldBe`
                [PayrollWorkbookText "Salary cost", PayrollWorkbookNumber 800, PayrollWorkbookNumber 800]

    it "words totals with, without and only salaries" $ withContext do
        wageTotalWithSalaryText "salaries" 100 Nothing `shouldBe` "$100.00"
        wageTotalWithSalaryText "salaries" 100 (Just (SalaryTotal 50 True)) `shouldBe` "$100.00 + salaries $50.00 = $150.00"
        wageTotalWithSalaryText "salaries" 100 (Just (SalaryTotal 50 False)) `shouldBe` "$100.00 excluding salaries"
        wageTotalWithSalaryText "salary" 0 (Just (SalaryTotal 50 True)) `shouldBe` "$50.00 salary"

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
