-- | Submits real approved Timesheets through Bepis's submission code, then
-- checks what Xero would actually pay. Each check posts the suite's old draft
-- and opens the next period on the suite's own calendar, because a draft keeps
-- the pay templates it was created from.
module Test.XeroLive.Payslips (payslipScenarios) where

import Application.Helper.Xero
import Application.Helper.XeroTimesheetReadiness (XeroTimesheetReadinessRequest (..))
import Application.Xero.GeneralPayItems
import qualified Application.Script.XeroPayItemProbe as Probe
import Application.Xero.SalaryTemplate (SalaryPayPeriod (..))
import Application.Xero.Timesheets.Submission
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IORef as IORef
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude
import System.Environment (getEnv)
import Test.Support.XeroAdmin (createPreparationRunForFixture)
import Test.Support.XeroTimesheet
import Test.XeroLive.Provider
import Test.XeroLive.Seed

data PayRun = PayRun
    { payRunId    :: !Text
    , payRunStart :: !Day
    , payRunEnd   :: !Day
    }

payslipScenarios :: (?modelContext :: ModelContext) => Live -> Seeded -> (Text -> SalaryPayPeriod -> Scientific -> IO [Text]) -> IO [(Text, IO [Text])]
payslipScenarios live seeded writeSalary = do
    submitted <- IORef.newIORef Nothing
    pure
        [ ("7a. A weekly salaried payslip", salariedPayslip "WEEKLY" "Salaried Livesuite" WeeklySalaryPeriod 85000 1634.62 2.9231 1.4615)
        , ("7b. A fortnightly salaried payslip", salariedPayslip "FORTNIGHTLY" "Fortnightly Livesuite" FortnightlySalaryPeriod 91000 3500 5.8462 2.9231)
        , ("3. An approved hourly week is paid and accrues leave", hourlyWeek submitted)
        , ("4. A corrected week replaces the first and is paid once", correctedWeek submitted)
        ]
  where
    lookupSeeded :: Text -> [(Text, Text)] -> IO Text
    lookupSeeded name = maybe (fail (cs ("not seeded: " <> name))) pure . lookup name

    salariedPayslip calendarType name period yearly salary annual personal = do
        calendarId <- lookupSeeded calendarType seeded.seededCalendars
        employee <- lookupSeeded name seeded.seededEmployees
        _ <- writeSalary name period yearly
        payRun <- openNextPayRun live calendarId
        -- The seeded allowance is on every payslip.
        checkPayslip live payRun employee (salary + 12.5) annual personal
        pure ["pay period from " <> tshow payRun.payRunStart]

    hourlyWeek submitted = do
        requireDisposableDatabase
        calendarId <- lookupSeeded "WEEKLY" seeded.seededCalendars
        employee <- lookupSeeded "Parttime Livesuite" seeded.seededEmployees
        seeded.seededRestore "Parttime Livesuite"
        payRun <- openNextPayRun live calendarId
        removeOwnTimesheets live calendarId employee payRun
        fixture <- createPreviewFixtureFromPlan $ standardPreviewFixturePlan 1 ApproveBeforeXero [fixtureStaffA] "weekly" payRun.payRunStart
            [ EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
            , EntrySpec 3 fixtureStaffA (TimeOfDay 18 0 0) (TimeOfDay 22 0 0)
            , EntrySpec 5 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
            ]
        -- 12 h at 25, three evening hours at 2, four Saturday hours at 6.25.
        requireSealed fixture.entries 331
        linked <- linkFixture live calendarId employee payRun fixture
        submit linked
        timesheetId <- onlyApprovedTimesheet live calendarId employee payRun
        checkPayslip live payRun employee (331 + 12.5) 0.9231 0.4615
        IORef.writeIORef submitted (Just (linked, calendarId, employee, payRun, timesheetId))
        pure ["12 hours, $331.00 plus the $12.50 allowance"]

    correctedWeek submitted = IORef.readIORef submitted >>= \case
        Nothing -> fail "needs scenario 3 to pass first"
        Just (fixture, calendarId, employee, payRun, timesheetId) -> do
            template <- maybe (fail "no fixture entry") pure (listToMaybe fixture.entries)
            shiftType <- fetch (Id template.shiftTypeId :: Id ShiftType)
            extra <- createFixtureEntry fixture.venue fixture.owner (requiredFixtureStaff fixture) shiftType payRun.payRunStart
                (EntrySpec 1 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 12 0 0))
            requireSealed (extra : fixture.entries) 406
            submit fixture
            replaced <- onlyApprovedTimesheet live calendarId employee payRun
            unless (replaced == timesheetId) (fail "Bepis created a second timesheet instead of correcting the first")
            checkPayslip live payRun employee (406 + 12.5) 1.1538 0.5769
            pure ["15 hours, $406.00 plus the $12.50 allowance, same timesheet"]

    submit fixture = do
        preparation <- createPreparationRunForFixture fixture ReadyForPreview
        submitXeroDraftTimesheetsForPreparation fixture.owner.id preparation.id fixture.request >>= \case
            Right (XeroSubmissionSucceeded (XeroTimesheetReviewedSubmissionCompleted run))
                | run.status == XeroSubmissionRunStatusEnumSubmitted -> pure ()
                | otherwise -> fail (cs ("submission ended as " <> tshow run.status))
            other -> fail (cs ("submission did not complete: " <> tshow other))

-- | The fixtures write venues and pay facts, so only the database that the
-- wrapper just created for this run will do.
requireDisposableDatabase :: IO ()
requireDisposableDatabase = do
    name <- cs <$> getEnv "TEST_DATABASE_NAME"
    url <- cs <$> getEnv "DATABASE_URL"
    unless ("xero_live_" `Text.isPrefixOf` name && ("/" <> name <> "?") `Text.isInfixOf` url) $
        fail "REFUSING: not the suite's disposable database."

requireSealed :: (?modelContext :: ModelContext) => [TimesheetEntry] -> Rational -> IO ()
requireSealed entries expected = do
    components <- query @TimesheetPayEarningsComponent
        |> filterWhereIn (#timesheetPayCalculationId, mapMaybe (fmap unpackId . (.activePayCalculationId)) entries)
        |> fetch
    let total = sum (map (toRational . (.exactAmount)) components)
    unless (total == expected) (fail (cs ("Bepis sealed " <> tshow (fromRational total :: Double) <> ", expected " <> tshow (fromRational expected :: Double))))

-- | Point the offline fixture at the real organisation. Entries were approved
-- before this, so submission also exercises binding them to real pay items.
linkFixture :: (?modelContext :: ModelContext) => Live -> Text -> Text -> PayRun -> PreviewFixture -> IO PreviewFixture
linkFixture live calendarId employee payRun fixture = do
    config <- readXeroConfig >>= either (fail . cs) pure
    now <- getCurrentTime
    token <- encryptXeroToken config.tokenEncryptionKey live.liveToken
    -- The suite's refresh token stays out of the database, so Bepis cannot
    -- rotate it.
    connection <- fixture.connection
        |> set #tenantId live.liveTenant
        |> set #scopes requiredXeroScopesText
        |> set #encryptedAccessToken (Just token)
        |> set #accessTokenExpiresAt (Just (addUTCTime (15 * 60) now))
        |> updateRecord
    let connectionId = unpackId connection.id
    payroll <- currentXeroPayrollClient
    rates <- viaBepis live "earnings rates" payroll.payrollFetchEarningsRates
    forM_ generalPayItems \item -> do
        rate <- maybe (fail (cs ("missing " <> generalPayItemName item))) pure (find ((== generalPayItemName item) . (.xeroEarningsRateName)) rates)
        let placeholder = "earnings-" <> generalPayItemBucketKey item
        forM_ ["xero_earnings_rates", "xero_earnings_rate_mappings", "xero_pay_item_requirement_records"] \table ->
            unsafeSqlExec (fromString ("UPDATE " <> table <> " SET xero_earnings_rate_id = ? WHERE xero_connection_id = ? AND xero_earnings_rate_id = ?")) (rate.xeroEarningsRateId, connectionId, placeholder)
    query @XeroStaffMapping |> filterWhere (#xeroConnectionId, connectionId) |> fetch >>= mapM_ (updateRecord . set #xeroEmployeeId (Just employee))
    query @XeroEmployee |> filterWhere (#xeroConnectionId, connectionId) |> fetch >>= mapM_
        (updateRecord . set #xeroEmployeeId employee . set #rawPayload (Aeson.object ["EmployeeID" Aeson..= employee, "PayrollCalendarID" Aeson..= calendarId]))
    query @XeroPayrollCalendar |> filterWhere (#xeroConnectionId, connectionId) |> fetch >>= mapM_
        (updateRecord . set #xeroPayrollCalendarId calendarId . set #rawPayload (Aeson.object ["PayrollCalendarID" Aeson..= calendarId]))
    query @XeroPayRun |> filterWhere (#xeroConnectionId, connectionId) |> fetch >>= mapM_
        (updateRecord . set #xeroPayRunId payRun.payRunId . set #xeroPayrollCalendarId calendarId)
    pure fixture
        { connection
        , request = fixture.request
            { readinessPayrollCalendarId = Just calendarId
            , readinessSelectedPeriodKey = Just (calendarId <> ":" <> tshow payRun.payRunStart <> ":" <> tshow payRun.payRunEnd)
            , readinessXeroPayRunId = Just payRun.payRunId
            }
        }

payRunsOf :: Live -> Text -> IO [XeroPayRunRef]
payRunsOf live calendarId = do
    payroll <- currentXeroPayrollClient
    runs <- viaBepis live "draft pay runs" \token tenant ->
        payroll.payrollFetchPayRuns token tenant (XeroPayRunQuery Nothing (Just "PayRunStatus==DRAFT") (Just "PayRunPeriodStartDate DESC") (Just 1))
    pure (filter ((== Text.toLower calendarId) . Text.toLower . (.xeroPayRunCalendarId)) runs)

-- | Never reuses a draft, so a payslip can't pass on an earlier run's data.
openNextPayRun :: Live -> Text -> IO PayRun
openNextPayRun live calendarId = do
    old <- payRunsOf live calendarId
    forM_ old \run ->
        livePost live ("/PayRuns/" <> run.xeroPayRunId) (Aeson.toJSON [Aeson.object ["PayRunStatus" Aeson..= ("POSTED" :: Text)]])
    stillDraft <- if null old then pure [] else payRunsOf live calendarId
    unless (null stillDraft) (fail "Xero did not post the suite's old draft pay run")
    _ <- livePost live "/PayRuns" (Aeson.toJSON [Aeson.object ["PayrollCalendarID" Aeson..= calendarId]])
    payRunsOf live calendarId >>= \case
        [run] | run.xeroPayRunId `notElem` map (.xeroPayRunId) old -> pure (PayRun run.xeroPayRunId run.xeroPayRunPeriodStart run.xeroPayRunPeriodEnd)
        runs -> fail (cs ("expected one new draft pay run, found " <> tshow (length runs)))

timesheetsOf :: Live -> Text -> Text -> PayRun -> IO [XeroTimesheetRef]
timesheetsOf live calendarId employee payRun = do
    payroll <- currentXeroPayrollClient
    sheets <- viaBepis live "timesheets" \token tenant ->
        payroll.payrollFetchTimesheetsForPeriod token tenant (Just calendarId) payRun.payRunStart payRun.payRunEnd
    pure (filter ((== Text.toLower employee) . Text.toLower . (.xeroTimesheetEmployeeId)) sheets)

-- | Only this made-up employee, on the suite's own calendar and period.
removeOwnTimesheets :: Live -> Text -> Text -> PayRun -> IO ()
removeOwnTimesheets live calendarId employee payRun = do
    sheets <- timesheetsOf live calendarId employee payRun
    forM_ sheets \sheet -> do
        timesheetId <- maybe (fail "a timesheet has no id") pure sheet.xeroTimesheetId
        unless (isStatus "DRAFT" sheet) $
            liveAction live "revert old timesheet" \token tenant key -> Probe.timesheetActionRequest token tenant key timesheetId "RevertToDraft"
        liveAction live "delete old timesheet" \token tenant key -> Probe.timesheetDeleteRequest token tenant key timesheetId
    remaining <- timesheetsOf live calendarId employee payRun
    unless (null remaining) (fail "an old suite timesheet could not be removed")

isStatus :: Text -> XeroTimesheetRef -> Bool
isStatus wanted sheet = (Text.toUpper <$> sheet.xeroTimesheetStatus) == Just wanted

onlyApprovedTimesheet :: Live -> Text -> Text -> PayRun -> IO Text
onlyApprovedTimesheet live calendarId employee payRun = timesheetsOf live calendarId employee payRun >>= \case
    [sheet] | isStatus "APPROVED" sheet -> maybe (fail "a timesheet has no id") pure sheet.xeroTimesheetId
    sheets -> fail (cs ("expected one approved timesheet, found " <> tshow (map (.xeroTimesheetStatus) sheets)))

checkPayslip :: Live -> PayRun -> Text -> Scientific -> Scientific -> Scientific -> IO ()
checkPayslip live payRun employee wages annual personal = do
    reply <- liveGet live ("/PayRuns/" <> payRun.payRunId)
    summary <- need "payslip" $
        find ((== Just (Text.toLower employee)) . fmap Text.toLower . Probe.textField "EmployeeID") (concatMap (objects "Payslips") (objects "PayRuns" reply))
    payslipId <- need "payslip id" (Probe.textField "PayslipID" summary)
    detail <- liveGet live ("/Payslip/" <> payslipId) >>= \envelope -> case KeyMap.lookup "Payslip" envelope of
        Just (Aeson.Object payslip) -> pure payslip
        _                           -> fail "unreadable payslip"
    items <- liveGet live "/PayItems" >>= \envelope -> case KeyMap.lookup "PayItems" envelope of
        Just (Aeson.Object found) -> pure (objects "LeaveTypes" found)
        _                         -> fail "unreadable pay items"
    let leaveNamed prefix = sum
            [ units
            | line <- objects "LeaveAccrualLines" detail
            , Just leaveType <- [find (\item -> Probe.textField "LeaveTypeID" item == Probe.textField "LeaveTypeID" line) items]
            , maybe False (prefix `Text.isPrefixOf`) (Probe.textField "Name" leaveType)
            , Just units <- [Probe.numberField "NumberOfUnits" line]
            ]
        paid = Probe.numberField "Wages" summary
        problems = catMaybes
            [ if paid == Just wages then Nothing else Just ("wages " <> tshow paid <> ", expected " <> tshow wages)
            , leaveProblem "annual leave" (leaveNamed "Annual") annual
            , leaveProblem "personal leave" (leaveNamed "Personal") personal
            ]
    unless (null problems) (fail (cs ("payslip: " <> Text.intercalate "; " problems)))
  where
    need :: Text -> Maybe value -> IO value
    need label = maybe (fail (cs ("no " <> label))) pure
    leaveProblem :: Text -> Scientific -> Scientific -> Maybe Text
    leaveProblem label actual expected
        | abs (actual - expected) <= 0.0001 = Nothing
        | otherwise = Just (label <> " " <> tshow actual <> ", expected " <> tshow expected)
