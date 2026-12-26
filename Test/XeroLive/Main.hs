-- | Runs Bepis's real Xero client against the AU demo company.
--
-- > xero-live-suite check   read only: what setup is missing
-- > xero-live-suite seed    create or repair the test data
-- > xero-live-suite run     seed, then every scenario
module Test.XeroLive.Main (main) where

import Application.Helper.Xero
import Application.Helper.XeroAdminTypes (XeroPayItemRequirement (..))
import Application.Helper.XeroPayItems (deriveXeroPayItemRequirements)
import Application.Xero.Admin.PayItems (verifiedRequirementRate,
                                        xeroPayItemRequestPayload)
import Application.Xero.GeneralPayItems
import Application.Xero.PayTemplate
import Application.Xero.SalaryTemplate
import qualified Application.Script.XeroPayItemProbe as Probe
import qualified Control.Exception as Exception
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IORef as IORef
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Text.IO as TextIO
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import Data.Scientific (Scientific)
import IHP.ControllerPrelude
import System.Exit (exitFailure)
import IHP.Test.Mocking (withContext)
import Test.Support (withDatabaseTestContext)
import Test.XeroLive.Payslips
import Test.XeroLive.Provider
import Test.XeroLive.Seed

main :: IO ()
main = getArgs >>= \case
    ["check"] -> withLive \live -> do
        seeded <- seedDemoCompany live False
        report "Missing setup" seeded.seededChanges
        strangers seeded
    ["seed"] -> withLive \live -> do
        seeded <- seedDemoCompany live True
        report "Changed" seeded.seededChanges
    ["run"] -> withLive \live -> do
        seeded <- seedDemoCompany live True
        report "Setup changed" seeded.seededChanges
        strangers seeded
        results <- withDatabaseTestContext $ withContext do
          payslips <- payslipScenarios live seeded (salaryTemplate live seeded)
          forM (scenarios live seeded <> payslips) \(name, scenario) -> do
            outcome <- Exception.try @Exception.SomeException scenario
            case outcome of
                Right notes  -> TextIO.putStrLn ("PASS " <> name) >> forM_ notes (TextIO.putStrLn . ("     " <>)) >> pure True
                Left failure -> TextIO.putStrLn ("FAIL " <> name <> "\n     " <> Text.take 900 (tshow failure)) >> pure False
        unless (and results) exitFailure
    _ -> TextIO.putStrLn "Usage: xero-live-suite check|seed|run" >> exitFailure
  where
    report label changes = do
        TextIO.putStrLn (label <> ": " <> (if null changes then "nothing" else tshow (length changes)))
        forM_ changes (TextIO.putStrLn . ("  - " <>))
    strangers seeded = report "Not demo data or the suite's (ignored; a reset removes it)" seeded.seededStrangers
    withLive action = do
        live <- openLive
        action live `Exception.finally` (IORef.readIORef live.liveRequests >>= \requests -> TextIO.putStrLn ("Requests: about " <> tshow requests))

expect :: Text -> Bool -> IO ()
expect message condition = unless condition (fail (cs message))

scenarios :: Live -> Seeded -> [(Text, IO [Text])]
scenarios live seeded =
    [ ("1. Bepis reads the seeded reference data", referenceData)
    , ("2. General pay items exist exactly once", generalItems)
    , ("8a. An hourly pay template write keeps every other line", hourlyTemplate)
    , ("8b. A weekly salary write keeps every other line", salaryTemplate live seeded "Salaried Livesuite" WeeklySalaryPeriod 85000)
    , ("8c. A fortnightly salary write keeps every other line", salaryTemplate live seeded "Fortnightly Livesuite" FortnightlySalaryPeriod 91000)
    , ("6. Bepis notices an employee who isn't ready for a salary", notReady)
    ]
  where
    referenceData = do
        payroll <- currentXeroPayrollClient
        connection <- currentXeroConnectionClient
        tenants <- viaBepis live "tenants" (\token _ -> connection.connectionFetchConnectedTenants token)
        expect "the connected organisation is missing from Bepis's tenant list" (not (null tenants))
        employees <- viaBepis live "employees" payroll.payrollFetchEmployees
        forM_ seedPeople \person ->
            expect ("Bepis did not read " <> personName person) (personName person `elem` map (.xeroEmployeeName) employees)
        calendars <- viaBepis live "calendars" payroll.payrollFetchCalendars
        forM_ seeded.seededCalendars \(calendarType, identifier) ->
            expect ("Bepis misread the " <> calendarType <> " calendar") $
                any (\calendar -> calendar.xeroPayrollCalendarId == identifier && calendar.xeroPayrollCalendarType == Just calendarType && isJust calendar.xeroPayrollCalendarStartDate) calendars
        leaveTypes <- viaBepis live "leave types" payroll.payrollFetchLeaveTypes
        let (annual, personal) = leaveTypeCandidates leaveTypes
        expect "expected one obvious annual and personal leave type" (length annual == 1 && length personal == 1)
        accounts <- viaBepis live "accounts" payroll.payrollFetchAccounts
        settingsAccounts <- viaBepis live "payroll accounts" payroll.payrollFetchSettingsAccounts
        expect "no wages expense account" (any ((== Just "WAGESEXPENSE") . (.xeroAccountType)) settingsAccounts)
        runs <- viaBepis live "pay runs" (\token tenant -> payroll.payrollFetchPayRuns token tenant (XeroPayRunQuery Nothing Nothing (Just "PayRunPeriodStartDate DESC") (Just 1)))
        drafts <- viaBepis live "draft pay runs" (\token tenant -> payroll.payrollFetchPayRuns token tenant (XeroPayRunQuery Nothing (Just "PayRunStatus==DRAFT") (Just "PayRunPeriodStartDate DESC") (Just 1)))
        expect "the draft filter returned a posted pay run" (all ((== Just "DRAFT") . fmap Text.toUpper . (.xeroPayRunStatus)) drafts)
        today <- utctDay <$> getCurrentTime
        sheets <- viaBepis live "timesheets" (\token tenant -> payroll.payrollFetchTimesheetsForPeriod token tenant (lookup "WEEKLY" seeded.seededCalendars) (addDays (-28) today) today)
        pure ["read " <> tshow (length employees) <> " employees, " <> tshow (length accounts) <> " accounts, " <> tshow (length runs) <> " pay runs, " <> tshow (length sheets) <> " suite timesheets"]

    generalItems = do
        payroll <- currentXeroPayrollClient
        today <- utctDay <$> getCurrentTime
        accounts <- viaBepis live "payroll accounts" payroll.payrollFetchSettingsAccounts
        wages <- maybe (fail "no wages expense account") pure (find ((== Just "WAGESEXPENSE") . (.xeroAccountType)) accounts)
        let requirements = filter (isGeneralPayItemBucketKey . (.payItemRequirementKey)) (deriveXeroPayItemRequirements 1 today [] [] [] [] [] [])
            rates = viaBepis live "earnings rates" payroll.payrollFetchEarningsRates
            missingFrom found = filter (isNothing . verifiedRequirementRate found) requirements
        expect "Bepis's general pay item list changed size" (length requirements == length generalPayItems)
        before <- rates
        forM_ (missingFrom before) \requirement -> do
            key <- newKey
            viaBepis live ("create " <> requirement.payItemRequirementName) \token tenant ->
                payroll.payrollCreateEarningsRate token tenant key (xeroPayItemRequestPayload (Just wages.xeroAccountId) (fromMaybe "477" wages.xeroAccountCode) requirement)
        after <- rates
        expect ("still missing: " <> Text.intercalate ", " (map (.payItemRequirementName) (missingFrom after))) (null (missingFrom after))
        let copies requirement = length (filter ((== requirement.payItemRequirementName) . (.xeroEarningsRateName)) (filter (.xeroEarningsRateIsActive) after))
        expect ("duplicated: " <> Text.intercalate ", " [requirement.payItemRequirementName | requirement <- requirements, copies requirement /= 1]) (all ((== 1) . copies) requirements)
        pure ["created " <> tshow (length (missingFrom before)) <> " of " <> tshow (length requirements)]

    hourlyTemplate = do
        payroll <- currentXeroPayrollClient
        seeded.seededRestore "Parttime Livesuite"
        identifier <- employeeId seeded "Parttime Livesuite"
        found <- viaBepis live "earnings rates" payroll.payrollFetchEarningsRates
        let rateId item = maybe (fail (cs ("missing " <> generalPayItemName item))) (pure . Text.toLower . (.xeroEarningsRateId)) (find ((== generalPayItemName item) . (.xeroEarningsRateName)) found)
        ordinary <- rateId OrdinaryHoursItem
        evening <- rateId EveningAdditionItem
        rawBefore <- rawEmployee live identifier
        before <- viaBepis live "read template" (\token tenant -> payroll.payrollFetchEmployeePayTemplate token tenant identifier)
        let rates = Map.fromList [(ordinary, 28.5), (evening, 2.95)]
            plan = planEmployeePayTemplate ordinary rates before
        expect "the seeded template should need a write" plan.planNeedsWrite
        key <- newKey
        viaBepis live "write template" (\token tenant -> payroll.payrollWriteEmployeePayTemplate token tenant key identifier plan.planWrite)
        after <- viaBepis live "read template again" (\token tenant -> payroll.payrollFetchEmployeePayTemplate token tenant identifier)
        expect ("Bepis could not confirm its write: " <> tshow (confirmEmployeePayTemplate rates before plan after)) (confirmEmployeePayTemplate rates before plan after == PayTemplateConfirmed)
        expect "a second write would still be needed" (not (planEmployeePayTemplate ordinary rates after).planNeedsWrite)
        rawAfter <- rawEmployee live identifier
        othersUnchanged ["EarningsRateID"] [ordinary, evening] rawBefore rawAfter
        pure ["changed " <> tshow plan.planChangedLines <> ", added " <> tshow plan.planAddedLines]

    notReady = do
        payroll <- currentXeroPayrollClient
        seeded.seededRestore "Incomplete Livesuite"
        identifier <- employeeId seeded "Incomplete Livesuite"
        employee <- viaBepis live "read employee" (\token tenant -> payroll.payrollFetchSalaryEmployee token tenant identifier)
        expect "Bepis missed that super isn't set up" (salaryMissingSuperGuarantee employee)
        expect "Bepis would have written a salary for a part-time employee" $
            planSalaryTemplate WeeklySalaryPeriod 85000 (SalaryLeaveChoice "annual" "personal") employee == Left SalaryEmployeeNotFullTime
        pure []

employeeId :: Seeded -> Text -> IO Text
employeeId seeded name = maybe (fail (cs ("not seeded: " <> name))) pure (lookup name seeded.seededEmployees)

rawEmployee :: Live -> Text -> IO Aeson.Object
rawEmployee live identifier = do
    reply <- liveGet live ("/Employees/" <> identifier)
    maybe (fail "employee not found") pure (listToMaybe (objects "Employees" reply))

newKey :: IO Text
newKey = ("bepis-live-" <>) . UUID.toText <$> UUIDv4.nextRandom

planned :: Either SalaryPlanProblem value -> IO value
planned = either (fail . cs . salaryPlanProblemText) pure

-- | Write a salary with Bepis's own planner and client, from the seeded state.
salaryTemplate :: Live -> Seeded -> Text -> SalaryPayPeriod -> Scientific -> IO [Text]
salaryTemplate live seeded name period salary = do
    seeded.seededRestore name
    payroll <- currentXeroPayrollClient
    identifier <- employeeId seeded name
    leaveTypes <- viaBepis live "leave types" payroll.payrollFetchLeaveTypes
    choice <- case leaveTypeCandidates leaveTypes of
        ([annual], [personal]) -> pure (SalaryLeaveChoice annual.xeroLeaveTypeId personal.xeroLeaveTypeId)
        _                      -> fail "ambiguous leave types"
    rawBefore <- rawEmployee live identifier
    before <- viaBepis live "read employee" (\token tenant -> payroll.payrollFetchSalaryEmployee token tenant identifier)
    plan <- planned (planSalaryTemplate period salary choice before)
    expect "the seeded salary should differ from the new one" plan.salaryPlanNeedsWrite
    key <- newKey
    viaBepis live "write salary" (\token tenant -> payroll.payrollWriteSalaryTemplate token tenant key identifier (XeroSalaryTemplateWrite plan.salaryPlanEarningsLines plan.salaryPlanLeaveLines))
    after <- viaBepis live "read employee again" (\token tenant -> payroll.payrollFetchSalaryEmployee token tenant identifier)
    expect "Bepis could not confirm its salary write" (salaryPlanConfirmed plan after)
    again <- planned (planSalaryTemplate period salary choice after)
    expect "a second write would still be needed" (not again.salaryPlanNeedsWrite)
    rawAfter <- rawEmployee live identifier
    othersUnchanged ["EarningsRateID", "LeaveTypeID"] (maybeToList before.salaryEmployeeOrdinaryRateId <> [choice.annualLeaveTypeId, choice.personalLeaveTypeId]) rawBefore rawAfter
    pure []

-- | Compared on Xero's raw reply, not through Bepis's own parsing.
othersUnchanged :: [Text] -> [Text] -> Aeson.Object -> Aeson.Object -> IO ()
othersUnchanged idKeys managed before after =
    forM_ ["EarningsLines", "DeductionLines", "SuperLines", "ReimbursementLines", "LeaveLines"] \section -> do
        let others employee = case KeyMap.lookup "PayTemplate" employee of
                Just (Aeson.Object template) -> filter (not . isManaged) (objects section template)
                _                            -> []
            isManaged line = any (\key -> maybe False ((`elem` map Text.toLower managed) . Text.toLower) (Probe.textField key line)) idKeys
            same = length (others before) == length (others after) && all (`elem` others after) (others before)
        expect (section <> " that Bepis doesn't manage changed") same
