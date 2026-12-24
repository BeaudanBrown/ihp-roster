{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Applies an owner-approved salary to an employee's Xero pay template.
--
-- The owner approves what they saw in Xero. A job then waits for the pay run
-- before the start date to be posted, reads Xero again, and writes only if
-- nothing relevant changed. Off unless @XERO_SALARY_WRITES=true@.
module Application.Xero.SalaryUpdate
    ( SalaryReview (..)
    , approveSalaryUpdate
    , enqueueApprovedSalaryUpdates
    , enqueueSalaryUpdate
    , fetchSalaryReview
    , performSalaryUpdateJob
    , salaryFingerprintHash
    , salaryPayPeriodStartError
    , salaryTimingText
    , salaryUpdateJobKind
    , salaryWritesEnabled
    ) where

import Application.Async.Boundary (throwAppJobError)
import Application.Async.Error (AppJobError (..))
import Application.Async.Payload (requireAppJobPayloadV1)
import Application.Async.Queue
import Application.Helper.Audit (recordAuditEvent)
import Application.Helper.Audit.Vocabulary
import Application.Helper.FrontendContract.Surface.Profile.Resource (staffProfileResource)
import Application.Helper.LiveUpdate.BackgroundMutation (withDurableLiveMutationWithoutContext)
import Application.Helper.SurfaceResource
import Application.Helper.TimeRules (currentOperationalDayForVenueOutcome)
import Application.Helper.Xero
import Application.Helper.XeroTimesheetReadiness (fetchActiveXeroConnection, xeroEmployeePayrollCalendarId)
import Application.Xero.Connection
import Application.Xero.LeaveAccrualActivation (payrollEmployeesScopeGranted)
import Application.Xero.ReferenceSyncJob (acquireXeroReferenceSyncLease,
                                          releaseXeroReferenceSyncLease)
import Application.Xero.SalaryTemplate
import qualified Control.Exception as Exception
import Control.Monad (void)
import qualified "crypton" Crypto.Hash as Hash
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import Generated.Types
import IHP.ControllerPrelude
import System.Environment (lookupEnv)

salaryWritesEnabled :: IO Bool
salaryWritesEnabled = (== Just "true") <$> lookupEnv "XERO_SALARY_WRITES"

-- | Xero as it is right now, for one salary.
data SalaryReview = SalaryReview
    { reviewConnection :: !XeroConnection
    , reviewEmployee   :: !XeroSalaryEmployee
    , reviewPeriod     :: !SalaryPayPeriod
    , reviewLeaveTypes :: ![XeroLeaveTypeRef]
    , reviewTiming     :: !SalaryTiming
    }

data ReviewFailure
    -- | Someone has to change something first.
    = ReviewBlocked !Text
    -- | Xero could not be read; trying again may work.
    | ReviewUnavailable !Text

salaryFingerprintHash :: XeroSalaryEmployee -> Text
salaryFingerprintHash employee =
    tshow (Hash.hash (LBS.toStrict (Aeson.encode (salaryTemplateFingerprint employee))) :: Hash.Digest Hash.SHA256)

fetchSalaryReview :: (?modelContext :: ModelContext) => StaffSalary -> IO (Either Text SalaryReview)
fetchSalaryReview salary = either (Left . failureText) Right <$> loadSalaryReview salary
  where
    failureText (ReviewBlocked message)     = message
    failureText (ReviewUnavailable message) = message

loadSalaryReview :: (?modelContext :: ModelContext) => StaffSalary -> IO (Either ReviewFailure SalaryReview)
loadSalaryReview salary =
    fetchActiveXeroConnection (Id salary.venueId) >>= \case
        Nothing -> blocked "Connect Xero first."
        Just connection
            | not (payrollEmployeesScopeGranted connection.scopes) -> blocked "Reconnect Xero so Bepis can update employee pay."
            | otherwise -> do
                mapping <- query @XeroStaffMapping
                    |> filterWhere (#xeroConnectionId, unpackId connection.id)
                    |> filterWhere (#staffId, salary.staffId)
                    |> filterWhere (#mappingStatus, XeroStaffMappingStatusEnumVerified)
                    |> fetchOneOrNothing
                case mapping >>= (.xeroEmployeeId) of
                    Nothing -> blocked "Match this person to their Xero employee on the Xero page first."
                    Just employeeId -> readXeroConfig >>= \case
                        Left _ -> unavailable
                        Right xeroConfig -> refreshXeroConnectionAccess xeroConfig connection >>= \case
                            Left _ -> unavailable
                            Right (refreshed, accessToken) -> readXero refreshed accessToken employeeId
  where
    blocked = pure . Left . ReviewBlocked
    unavailable = pure (Left (ReviewUnavailable "Bepis couldn’t read this employee from Xero. Try again in a few minutes."))

    readXero connection accessToken employeeId = do
        client <- currentXeroPayrollClient
        let tenantId = connection.tenantId
        client.payrollFetchSalaryEmployee accessToken tenantId employeeId >>= \case
            Left _ -> unavailable
            Right employee -> client.payrollFetchCalendars accessToken tenantId >>= \case
                Left _ -> unavailable
                Right calendars -> client.payrollFetchLeaveTypes accessToken tenantId >>= \case
                    Left _ -> unavailable
                    Right leaveTypes -> fetchPayRunPages client accessToken tenantId 1 [] >>= \case
                        Left _ -> unavailable
                        Right payRuns -> do
                            today <- venueToday (Id salary.venueId)
                            pure (buildReview connection employee calendars leaveTypes payRuns today)

    buildReview connection employee calendars leaveTypes payRuns today = do
        calendar <- maybe (Left (ReviewBlocked "This employee has no pay calendar in Xero. Set one, then try again.")) Right $
            find (\candidate -> Just (Text.toLower candidate.xeroPayrollCalendarId) == fmap Text.toLower employee.salaryEmployeeCalendarId) calendars
        period <- maybe (Left (ReviewBlocked "Bepis can only set up salaries for weekly or fortnightly pay. Set this salary up in Xero yourself.")) Right $
            salaryPayPeriod calendar.xeroPayrollCalendarType
        calendarStart <- maybe (Left (ReviewBlocked "This employee’s Xero pay calendar has no start date.")) Right calendar.xeroPayrollCalendarStartDate
        if salaryStartsPayPeriod period calendarStart salary.effectiveFrom
            then Right ()
            else Left (ReviewBlocked ("This salary doesn’t start on the first day of a pay period. " <> nextStartText period calendarStart salary.effectiveFrom))
        Right SalaryReview
            { reviewConnection = connection
            , reviewEmployee = employee
            , reviewPeriod = period
            , reviewLeaveTypes = filter (.xeroLeaveTypePaid) leaveTypes
            , reviewTiming = salaryTiming calendar.xeroPayrollCalendarId today salary.effectiveFrom payRuns
            }

nextStartText :: SalaryPayPeriod -> Day -> Day -> Text
nextStartText period calendarStart day =
    "Use " <> dayText (nextPayPeriodStart period calendarStart day) <> " or another first day."

dayText :: Day -> Text
dayText = cs . formatTime defaultTimeLocale "%-d %B %Y"

fetchPayRunPages :: XeroPayrollClient -> Text -> Text -> Int -> [XeroPayRunRef] -> IO (Either XeroClientError [XeroPayRunRef])
fetchPayRunPages client accessToken tenantId page found =
    client.payrollFetchPayRuns accessToken tenantId XeroPayRunQuery
        { xeroPayRunIfModifiedSince = Nothing
        , xeroPayRunWhere = Nothing
        , xeroPayRunOrder = Just "PayRunPeriodStartDate DESC"
        , xeroPayRunPage = Just page
        } >>= \case
            Left failure -> pure (Left failure)
            Right runs
                | length runs < 100 -> pure (Right (found <> runs))
                | page >= 50 -> pure (Left (XeroSemanticError "Xero pay run pagination reached its safety limit"))
                | otherwise -> fetchPayRunPages client accessToken tenantId (page + 1) (found <> runs)

venueToday :: (?modelContext :: ModelContext) => Id Venue -> IO Day
venueToday venueId = do
    now <- getCurrentTime
    config <- query @VenueConfig |> filterWhere (#venueId, unpackId venueId) |> fetchOne
    pure (either (const (utctDay now)) (\day -> day) (currentOperationalDayForVenueOutcome config now))

salaryTimingText :: SalaryTiming -> Text
salaryTimingText = \case
    SalaryReady -> "Bepis will update Xero in the next few minutes."
    SalaryWaitingForPayRun -> "Bepis will update Xero once the pay run before the start date is posted."
    SalaryDraftAlreadyCreated -> "Xero already has a draft pay run for the first salaried pay period, using the old pay. Delete that draft in Xero. Bepis will then update their pay, and you can create the pay run again."
    SalaryPeriodAlreadyPaid -> "Xero has already posted a pay run on or after the start date, so Bepis won’t change it. Update their pay in Xero yourself."

-- | A salary must start with a pay period, because Xero would otherwise pay a
-- whole period of it. Checked early only when the calendar is already synced.
salaryPayPeriodStartError :: (?modelContext :: ModelContext) => Staff -> Day -> IO (Maybe Text)
salaryPayPeriodStartError staff start =
    fetchActiveXeroConnection (Id staff.venueId) >>= \case
        Nothing -> pure Nothing
        Just connection -> do
            mapping <- query @XeroStaffMapping
                |> filterWhere (#xeroConnectionId, unpackId connection.id)
                |> filterWhere (#staffId, unpackId staff.id)
                |> filterWhere (#mappingStatus, XeroStaffMappingStatusEnumVerified)
                |> fetchOneOrNothing
            employee <- case mapping >>= (.xeroEmployeeId) of
                Nothing -> pure Nothing
                Just employeeId -> query @XeroEmployee
                    |> filterWhere (#xeroConnectionId, unpackId connection.id)
                    |> filterWhere (#xeroEmployeeId, employeeId)
                    |> fetchOneOrNothing
            calendar <- case employee >>= xeroEmployeePayrollCalendarId of
                Nothing -> pure Nothing
                Just calendarId -> query @XeroPayrollCalendar
                    |> filterWhere (#xeroConnectionId, unpackId connection.id)
                    |> filterWhere (#xeroPayrollCalendarId, calendarId)
                    |> fetchOneOrNothing
            pure $ case (calendar >>= salaryPayPeriod . (.calendarType), calendar >>= (.startDate)) of
                (Just period, Just calendarStart)
                    | not (salaryStartsPayPeriod period calendarStart start) ->
                        Just ("Salaries start on the first day of a Xero pay period. " <> nextStartText period calendarStart start)
                _ -> Nothing

-- | Records what the owner approved. Call inside a transaction.
approveSalaryUpdate :: (?modelContext :: ModelContext) => Id User -> StaffSalary -> SalaryReview -> SalaryLeaveChoice -> IO StaffSalaryXeroUpdate
approveSalaryUpdate actorUserId salary review choice = do
    now <- getCurrentTime
    existing <- query @StaffSalaryXeroUpdate |> filterWhere (#staffSalaryId, unpackId salary.id) |> fetchOneOrNothing
    let approved record = record
            |> set #venueId salary.venueId
            |> set #staffSalaryId (unpackId salary.id)
            |> set #xeroConnectionId (unpackId review.reviewConnection.id)
            |> set #xeroEmployeeId review.reviewEmployee.salaryEmployeeId
            |> set #annualLeaveTypeId choice.annualLeaveTypeId
            |> set #personalLeaveTypeId choice.personalLeaveTypeId
            |> set #approvedFingerprint (salaryFingerprintHash review.reviewEmployee)
            |> set #approvedByUserId (unpackId actorUserId)
            |> set #approvedAt now
            |> set #status "approved"
            |> set #note (Just (salaryTimingText review.reviewTiming))
            |> set #appliedAt Nothing
            |> set #updatedAt now
    update <- maybe (createRecord (approved (newRecord @StaffSalaryXeroUpdate))) (updateRecord . approved) existing
    void (enqueueSalaryUpdate Nothing update)
    pure update

salaryUpdateJobKind :: Text
salaryUpdateJobKind = "xero_salary_update"

enqueueSalaryUpdate :: (?modelContext :: ModelContext) => Maybe UTCTime -> StaffSalaryXeroUpdate -> IO EnqueueAppJobResult
enqueueSalaryUpdate runAt update = enqueueAppJob AppJobRequest
    { jobKind = salaryUpdateJobKind
    , payload = Aeson.object []
    , payloadSchemaVersion = 1
    , requestedByUserId = Nothing
    , venueId = Just update.venueId
    , relatedTable = Just "staff_salary_xero_updates"
    , relatedId = Just (unpackId update.id)
    , dedupeKey = Just ("xero-salary-update-" <> tshow update.id)
    , runAt
    }

-- | Daily safety net: jobs reschedule themselves, but a failed one stops.
enqueueApprovedSalaryUpdates :: (?modelContext :: ModelContext) => IO Int
enqueueApprovedSalaryUpdates = do
    enabled <- salaryWritesEnabled
    if not enabled then pure 0 else do
        updates <- query @StaffSalaryXeroUpdate |> filterWhere (#status, "approved" :: Text) |> fetch
        results <- forM updates (enqueueSalaryUpdate Nothing)
        pure (length [() | EnqueuedAppJob _ <- results])

data SalaryUpdateResult
    = SalaryUpdateApplied
    | SalaryUpdateWaiting !Text
    | SalaryUpdateNeedsApproval !Text
    | SalaryUpdateCancelled

performSalaryUpdateJob :: (?modelContext :: ModelContext) => AppJob -> IO ()
performSalaryUpdateJob appJob = do
    requireAppJobPayloadV1 appJob
    when (appJob.relatedTable /= Just "staff_salary_xero_updates") (throwAppJobError JobInvalidProvenance)
    updateId <- maybe (throwAppJobError JobInvalidProvenance) pure appJob.relatedId
    enabled <- salaryWritesEnabled
    fetchOneOrNothing (Id updateId :: Id StaffSalaryXeroUpdate) >>= \case
        Just update | enabled && update.status == "approved" -> do
            salary <- fetch (Id update.staffSalaryId :: Id StaffSalary)
            connection <- fetch (Id update.xeroConnectionId :: Id XeroConnection)
            now <- getCurrentTime
            leased <- acquireXeroReferenceSyncLease now appJob connection.tenantId
            result <- if leased
                then runSalaryUpdate update salary
                    `Exception.finally` releaseXeroReferenceSyncLease appJob connection.tenantId
                else pure (SalaryUpdateWaiting "Bepis is waiting for another Xero update to finish.")
            finishSalaryUpdate appJob update salary result
        _ -> void (completeJob appJob)

runSalaryUpdate :: (?modelContext :: ModelContext) => StaffSalaryXeroUpdate -> StaffSalary -> IO SalaryUpdateResult
runSalaryUpdate update salary = do
    inForce <- salaryStillApproved update
    if not inForce then pure SalaryUpdateCancelled else loadSalaryReview salary >>= \case
        Left (ReviewUnavailable _) -> throwAppJobError JobTransportUnavailable
        Left (ReviewBlocked message) -> pure (SalaryUpdateNeedsApproval message)
        Right review
            | unpackId review.reviewConnection.id /= update.xeroConnectionId || review.reviewEmployee.salaryEmployeeId /= update.xeroEmployeeId ->
                pure (SalaryUpdateNeedsApproval "This person’s Xero match changed after you approved this. Check it and approve again.")
            | otherwise -> case planSalaryTemplate review.reviewPeriod salary.annualSalary choice review.reviewEmployee of
                Left problem -> pure (SalaryUpdateNeedsApproval (salaryPlanProblemText problem))
                Right plan
                    -- Also covers a write that worked but whose reply was lost.
                    | not plan.salaryPlanNeedsWrite -> pure SalaryUpdateApplied
                    | salaryFingerprintHash review.reviewEmployee /= update.approvedFingerprint ->
                        pure (SalaryUpdateNeedsApproval "This person’s pay changed in Xero after you approved this. Check it and approve again.")
                    | otherwise -> case review.reviewTiming of
                        SalaryReady -> writePlan review plan
                        SalaryPeriodAlreadyPaid -> pure (SalaryUpdateNeedsApproval (salaryTimingText SalaryPeriodAlreadyPaid))
                        waiting -> pure (SalaryUpdateWaiting (salaryTimingText waiting))
  where
    choice = SalaryLeaveChoice { annualLeaveTypeId = update.annualLeaveTypeId, personalLeaveTypeId = update.personalLeaveTypeId }

    writePlan review plan = readXeroConfig >>= \case
        Left _ -> throwAppJobError JobConfigurationUnavailable
        Right xeroConfig -> refreshXeroConnectionAccess xeroConfig review.reviewConnection >>= \case
            Left _ -> throwAppJobError JobTransportUnavailable
            Right (connection, accessToken) -> do
                client <- currentXeroPayrollClient
                idempotencyKey <- ("bepis-salary-" <>) . UUID.toText <$> UUIDv4.nextRandom
                -- Reading Xero takes seconds, long enough to cancel a salary.
                stillInForce <- salaryStillApproved update
                if not stillInForce then pure SalaryUpdateCancelled else do
                    written <- client.payrollWriteSalaryTemplate accessToken connection.tenantId idempotencyKey update.xeroEmployeeId XeroSalaryTemplateWrite
                        { salaryTemplateWriteEarningsLines = plan.salaryPlanEarningsLines
                        , salaryTemplateWriteLeaveLines = plan.salaryPlanLeaveLines
                        }
                    case written of
                        Left (XeroHttpResponseError status _ _) | status == 400 ->
                            pure (SalaryUpdateNeedsApproval "Xero rejected the change. Check this employee’s details in Xero, then approve again.")
                        Left (XeroSemanticError _) ->
                            pure (SalaryUpdateNeedsApproval "Xero rejected the change. Check this employee’s details in Xero, then approve again.")
                        Left _ -> throwAppJobError JobTransportUnavailable
                        Right () -> client.payrollFetchSalaryEmployee accessToken connection.tenantId update.xeroEmployeeId >>= \case
                            Left _ -> throwAppJobError JobTransportUnavailable
                            Right after
                                | salaryPlanConfirmed plan after -> pure SalaryUpdateApplied
                                | otherwise -> pure (SalaryUpdateNeedsApproval "Xero didn’t save every change. Check this employee’s pay template in Xero before the next pay run.")

salaryStillApproved :: (?modelContext :: ModelContext) => StaffSalaryXeroUpdate -> IO Bool
salaryStillApproved update = do
    today <- venueToday (Id update.venueId)
    salary <- fetch (Id update.staffSalaryId :: Id StaffSalary)
    staff <- fetch (Id salary.staffId :: Id Staff)
    pure (isNothing salary.cancelledAt && maybe True (> today) salary.effectiveTo && staff.isActive && isNothing staff.archivedAt)

finishSalaryUpdate :: (?modelContext :: ModelContext) => AppJob -> StaffSalaryXeroUpdate -> StaffSalary -> SalaryUpdateResult -> IO ()
finishSalaryUpdate appJob startedFrom salary result = do
    now <- getCurrentTime
    void $ withDurableLiveMutationWithoutContext "xero.salary_update" do
        void (completeJob appJob)
        current <- fetch startedFrom.id
        -- An owner may have approved again while this ran. Leave that approval
        -- alone and check it from the start.
        updated <- if current.approvedAt /= startedFrom.approvedAt || current.status /= "approved"
            then do
                when (current.status == "approved") (void (enqueueSalaryUpdate Nothing current))
                pure current
            else case result of
                SalaryUpdateApplied -> do
                    applied <- current |> set #status "applied" |> set #appliedAt (Just now) |> set #note Nothing |> set #updatedAt now |> updateRecord
                    void $ recordAuditEvent applied.venueId applied.approvedByUserId StaffSalaryXeroAppliedAudit "staff" salary.staffId
                        (Aeson.object ["staffSalaryId" Aeson..= applied.staffSalaryId]) SystemAuditSource
                    pure applied
                SalaryUpdateWaiting note -> do
                    waiting <- current |> set #note (Just note) |> set #updatedAt now |> updateRecord
                    -- Hourly near the start date, so the next pay run is not
                    -- created from the old pay first.
                    let fortnightBefore = UTCTime (addDays (-14) salary.effectiveFrom) 0
                    void (enqueueSalaryUpdate (Just (max (addUTCTime 3600 now) fortnightBefore)) waiting)
                    pure waiting
                SalaryUpdateNeedsApproval note ->
                    current |> set #status "needs_approval" |> set #note (Just note) |> set #updatedAt now |> updateRecord
                SalaryUpdateCancelled ->
                    current |> set #status "cancelled" |> set #note Nothing |> set #updatedAt now |> updateRecord
        pure (liveMutationResult updated [staffProfileResource salary.staffId])

completeJob :: (?modelContext :: ModelContext) => AppJob -> IO AppJob
completeJob appJob = appJob |> set #status JobStatusSucceeded |> updateRecord
