{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | The audited per-venue switch to ADR 0012 leave accrual.
--
-- Production ships dormant. A super admin previews, then activates, one
-- venue at a time from the support page (or the operator script). Activation,
-- in one transaction:
--
-- 1. records the activation row, so new approvals and drafts at this venue
--    use @hospitality-award-v2@;
-- 2. re-approves every approved @hospitality-award-v1@ Award entry from the
--    start of the venue's current roster week onwards through the audited
--    approval engine, using current pay facts;
-- 3. cancels unfinished Xero preparation runs, whose saved selections name
--    the replaced calculations;
-- 4. marks an active Xero connection lacking @payroll.employees@ for
--    reconnection, so the owner grants pay-template access.
--
-- Preview runs the identical transaction and rolls it back, so the report is
-- exactly what activation would do at that moment. Entries that cannot be
-- converted are reported and left on v1; preparation still upgrades them
-- lazily. Activation refuses while any Xero timesheet write for the venue is
-- pending, because those writes carry calculation identities.
module Application.Xero.LeaveAccrualActivation
    ( LeaveAccrualActivationMode (..)
    , LeaveAccrualActivationReport (..)
    , LeaveAccrualEntryConversion (..)
    , LeaveAccrualEntryFailure (..)
    , LeaveAccrualActivationError (..)
    , runLeaveAccrualActivation
    , runLeaveAccrualActivationAt
    , leaveAccrualConversionFromDate
    , leaveAccrualActivationErrorMessage
    , payrollEmployeesScopeGranted
    ) where

import Application.Helper.Audit (recordAuditEvent)
import Application.Helper.Audit.Vocabulary (AuditEventType (XeroLeaveAccrualActivatedAudit),
                                            AuditSourceChannel)
import Application.Helper.FrontendContract.Surface.Admin.Resource (xeroConnectionResource)
import Application.Helper.LiveUpdate.DurablePublisher (persistDurableInvalidationInCurrentTransaction)
import Application.Helper.TimeRules (currentOperationalDayForVenueOutcome)
import Application.Helper.WeekBoundaries (startOfWeekFor)
import Application.TimesheetApproval
import Application.WageEngine (AwardBreakdown (..), CalculationSource (..),
                               WageCalculationVersion (..),
                               awardBreakdownForVersion)
import Application.Xero.Incident (reconcileXeroConnectionIncidentInCurrentTransaction)
import Application.Xero.LeaveAccrualActivation.Status (fetchVenueLeaveAccrualActivation)
import Application.Error.Domain (DomainError (..), actionRequiredErrorProjection,
                                 projectDomainError)
import Application.Error.Runtime (ExternalRuntimeCategory (..),
                                  externalRuntimeInvariantFailure,
                                  throwExternalRuntime)
import Application.Error.Transaction (withAppResultTransaction)
import qualified Control.Exception as Exception
import Control.Monad (void)
import qualified Data.IORef as IORef
import GHC.Generics (Generic)
import qualified Data.Aeson as Aeson
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude

data LeaveAccrualActivationMode
    = PreviewLeaveAccrualActivation
    | ApplyLeaveAccrualActivation
    deriving (Eq, Show)

data LeaveAccrualEntryConversion = LeaveAccrualEntryConversion
    { conversionEntryId    :: !UUID
    , conversionStaffName  :: !Text
    , conversionWorkedOn   :: !Day
    , conversionPriorTotal :: !Rational
    , conversionNewTotal   :: !Rational
    }
    deriving (Eq, Show)

data LeaveAccrualEntryFailure = LeaveAccrualEntryFailure
    { failureEntryId   :: !UUID
    , failureStaffName :: !Text
    , failureWorkedOn  :: !Day
    , failureReason    :: !Text
    }
    deriving (Eq, Show)

data LeaveAccrualActivationReport = LeaveAccrualActivationReport
    { reportMode                  :: !LeaveAccrualActivationMode
    , reportConversionFromDate    :: !Day
    , reportConversions           :: ![LeaveAccrualEntryConversion]
    , reportFailures              :: ![LeaveAccrualEntryFailure]
    , reportCancelledPreparations :: !Int
    , reportReconnectRequired     :: !Bool
    }
    deriving (Eq, Show)

data LeaveAccrualActivationError
    = LeaveAccrualAlreadyActive !XeroLeaveAccrualActivation
    | LeaveAccrualVenueTimeUnavailable
    | LeaveAccrualProviderWritePending
    | LeaveAccrualVenueBusy
    deriving (Eq, Show)

leaveAccrualActivationErrorMessage :: LeaveAccrualActivationError -> Text
leaveAccrualActivationErrorMessage = \case
    LeaveAccrualAlreadyActive _ -> "Leave accrual is already active for this venue."
    LeaveAccrualVenueTimeUnavailable -> "The venue's timezone is not supported, so its current roster week cannot be determined."
    LeaveAccrualProviderWritePending -> "A Xero timesheet submission for this venue is still in progress. Wait for it to finish, then try again."
    LeaveAccrualVenueBusy -> "Timesheets at this venue are being changed right now. Try again in a moment."

-- | Why the activation transaction ended without committing. Each value is
-- projected only to roll the transaction back through
-- 'withAppResultTransaction'; callers read the typed outcome instead.
data LeaveAccrualActivationRollback
    = PreviewRolledBack
    | ActivationRefused
    deriving (Eq, Generic, Show)

instance DomainError LeaveAccrualActivationRollback where
    appErrorProjection PreviewRolledBack = actionRequiredErrorProjection "Leave accrual preview rolled back."
    appErrorProjection ActivationRefused = actionRequiredErrorProjection "Leave accrual activation was refused."

runLeaveAccrualActivation ::
    (?modelContext :: ModelContext) =>
    LeaveAccrualActivationMode ->
    Id User ->
    Id Venue ->
    AuditSourceChannel ->
    IO (Either LeaveAccrualActivationError LeaveAccrualActivationReport)
runLeaveAccrualActivation mode actorUserId venueId auditSourceChannel = do
    now <- getCurrentTime
    runLeaveAccrualActivationAt now mode actorUserId venueId auditSourceChannel

-- | 'runLeaveAccrualActivation' at an explicit instant, which fixes the
-- roster week being converted.
runLeaveAccrualActivationAt ::
    (?modelContext :: ModelContext) =>
    UTCTime ->
    LeaveAccrualActivationMode ->
    Id User ->
    Id Venue ->
    AuditSourceChannel ->
    IO (Either LeaveAccrualActivationError LeaveAccrualActivationReport)
runLeaveAccrualActivationAt now mode actorUserId venueId auditSourceChannel = do
    -- The typed outcome survives the rollback that a preview or refusal needs.
    outcomeRef <- IORef.newIORef Nothing
    transaction <-
        Exception.try @HasqlSessionError $ withAppResultTransaction do
            unsafeSqlExecDiscardResult "SET LOCAL lock_timeout = '10s'" ()
            activateInCurrentTransaction now >>= \case
                Left refusal -> do
                    IORef.writeIORef outcomeRef (Just (Left refusal))
                    pure (Left (projectDomainError ActivationRefused))
                Right report -> do
                    IORef.writeIORef outcomeRef (Just (Right report))
                    pure case mode of
                        PreviewLeaveAccrualActivation -> Left (projectDomainError PreviewRolledBack)
                        ApplyLeaveAccrualActivation -> Right ()
    recorded <- IORef.readIORef outcomeRef
    case (transaction, recorded) of
        (Left sessionError, _)
            | isLockTimeout sessionError -> pure (Left LeaveAccrualVenueBusy)
            | otherwise -> throwExternalRuntime sessionError
        (Right _, Just outcome) -> pure outcome
        (Right _, Nothing) -> externalRuntimeInvariantFailure PersistedRuntimeInvariant "leave accrual activation produced no outcome"
  where
    -- Every helper takes the transaction's ?modelContext as a constraint.
    -- Without the signatures they would capture the outer, non-transactional
    -- context and write through the pool, escaping the preview rollback.
    activateInCurrentTransaction :: (?modelContext :: ModelContext) => UTCTime -> IO (Either LeaveAccrualActivationError LeaveAccrualActivationReport)
    activateInCurrentTransaction now = do
        -- Serialise activations for one venue before reading anything.
        (_ :: [Only UUID]) <- unsafeSqlQuery
            "SELECT id FROM venue_config WHERE venue_id = ? FOR UPDATE"
            (Only (unpackId venueId))
        existing <- fetchVenueLeaveAccrualActivation (unpackId venueId)
        venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venueId) |> fetchOne
        pendingWrites <-
            query @XeroTimesheetSubmission
                |> filterWhere (#venueId, unpackId venueId)
                |> filterWhere (#status, XeroTimesheetSubmissionStatusEnumPending)
                |> fetchExists
        case (existing, leaveAccrualConversionFromDate venueConfig now) of
            (Just activation, _) -> pure (Left (LeaveAccrualAlreadyActive activation))
            (_, Left ()) -> pure (Left LeaveAccrualVenueTimeUnavailable)
            _ | pendingWrites -> pure (Left LeaveAccrualProviderWritePending)
            (Nothing, Right fromDate) -> Right <$> activateFrom now fromDate

    activateFrom :: (?modelContext :: ModelContext) => UTCTime -> Day -> IO LeaveAccrualActivationReport
    activateFrom now fromDate = do
        -- The activation row comes first: the approval engine reads it, so
        -- every re-approval below seals hospitality-award-v2.
        activation <-
            newRecord @XeroLeaveAccrualActivation
                |> set #venueId (unpackId venueId)
                |> set #activatedByUserId (unpackId actorUserId)
                |> set #activatedAt now
                |> set #conversionFromDate fromDate
                |> createRecord

        candidates <- fetchConversionCandidates fromDate
        staffById <- fetchStaffNames candidates
        results <- mapM (convertEntry staffById) candidates
        let conversions = [conversion | Right conversion <- results]
            failures = [failure | Left failure <- results]

        cancelledPreparations <- cancelOpenPreparations now
        reconnectRequired <- requireReconnectWhenScopeMissing now

        let report = LeaveAccrualActivationReport
                { reportMode = mode
                , reportConversionFromDate = fromDate
                , reportConversions = conversions
                , reportFailures = failures
                , reportCancelledPreparations = cancelledPreparations
                , reportReconnectRequired = reconnectRequired
                }
            summary = Aeson.object
                [ "convertedEntryIds" Aeson..= map (.conversionEntryId) conversions
                , "failedEntryIds" Aeson..= map (.failureEntryId) failures
                , "changedTotalEntryIds" Aeson..= map (.conversionEntryId) (filter conversionTotalChanged conversions)
                , "cancelledPreparationRuns" Aeson..= cancelledPreparations
                , "reconnectRequired" Aeson..= reconnectRequired
                ]
        _ <- activation
            |> set #convertedEntryCount (length conversions)
            |> set #failedEntryCount (length failures)
            |> set #summary summary
            |> updateRecord
        void $ recordAuditEvent
            (unpackId venueId)
            (unpackId actorUserId)
            XeroLeaveAccrualActivatedAudit
            "xero_leave_accrual_activations"
            (unpackId activation.id)
            (Aeson.object
                [ "conversionFromDate" Aeson..= fromDate
                , "convertedEntryCount" Aeson..= length conversions
                , "failedEntryCount" Aeson..= length failures
                , "changedTotalEntryCount" Aeson..= length (filter conversionTotalChanged conversions)
                , "cancelledPreparationRuns" Aeson..= cancelledPreparations
                , "reconnectRequired" Aeson..= reconnectRequired
                ])
            auditSourceChannel
        pure report

    -- Approved, not deleted, on or after the roster-week start, whose active
    -- calculation is a sealed hospitality-award-v1 Award calculation.
    fetchConversionCandidates :: (?modelContext :: ModelContext) => Day -> IO [TimesheetEntry]
    fetchConversionCandidates fromDate = do
        entries <-
            query @TimesheetEntry
                |> filterWhere (#venueId, unpackId venueId)
                |> filterWhere (#isApproved, True)
                |> filterWhere (#deletedAt, Nothing)
                |> filterWhereGreaterThanOrEqualTo (#operationalDate, fromDate)
                |> orderByAsc #operationalDate
                |> orderByAsc #startsAt
                |> fetch
        let calculationIds = mapMaybe (.activePayCalculationId) entries
        calculations <-
            if null calculationIds
                then pure []
                else query @TimesheetPayCalculation |> filterWhereIn (#id, calculationIds) |> fetch
        let calculationsById = Map.fromList [(calculation.id, calculation) | calculation <- calculations]
            isV1Award calculationId = case Map.lookup calculationId calculationsById of
                Just calculation ->
                    awardBreakdownForVersion (WageCalculationVersion calculation.calculationVersion) == Just SingleRateBreakdown
                        && calculation.calculationSource == calculationSourceText HospitalityAward
                Nothing -> False
        pure [entry | entry <- entries, Just calculationId <- [entry.activePayCalculationId], isV1Award calculationId]

    fetchStaffNames :: (?modelContext :: ModelContext) => [TimesheetEntry] -> IO (Map.Map UUID Text)
    fetchStaffNames entries = do
        staff <-
            if null entries
                then pure []
                else query @Staff |> filterWhereIn (#id, List.nub (map (Id . (.staffId)) entries)) |> fetch
        pure (Map.fromList [(unpackId member.id, staffDisplayName member) | member <- staff])

    convertEntry :: (?modelContext :: ModelContext) => Map.Map UUID Text -> TimesheetEntry -> IO (Either LeaveAccrualEntryFailure LeaveAccrualEntryConversion)
    convertEntry staffById entry = do
        let staffName = Map.findWithDefault "Unknown staff" entry.staffId staffById
            failure reason = Left LeaveAccrualEntryFailure
                { failureEntryId = unpackId entry.id
                , failureStaffName = staffName
                , failureWorkedOn = entry.operationalDate
                , failureReason = reason
                }
        case (entry.activePayCalculationId, entry.approvedAt) of
            (Just priorCalculationId, Just approvedAt) -> do
                priorTotal <- calculationTotal priorCalculationId
                let expected = ExpectedApprovalIdentity (unpackId priorCalculationId) approvedAt
                runApprovalEngineInCurrentTransaction actorUserId (RefreshProblemApproval expected) addActivationSource auditSourceChannel entry >>= \case
                    Left approvalError -> pure (failure (approvalFailureReason approvalError))
                    Right result -> do
                        newTotal <- calculationTotal (Id result.approvalEngineNewCalculationId)
                        pure $ Right LeaveAccrualEntryConversion
                            { conversionEntryId = unpackId entry.id
                            , conversionStaffName = staffName
                            , conversionWorkedOn = entry.operationalDate
                            , conversionPriorTotal = priorTotal
                            , conversionNewTotal = newTotal
                            }
            _ -> pure (failure "The approval is incomplete.")

    -- Marks the approval audit so it reads as an activation upgrade.
    addActivationSource = \case
        Aeson.Object payload -> Aeson.Object (payload <> "upgradeReason" Aeson..= ("xero_leave_accrual_activation" :: Text))
        payload -> payload

    cancelOpenPreparations :: (?modelContext :: ModelContext) => UTCTime -> IO Int
    cancelOpenPreparations now = do
        runs <-
            query @XeroTimesheetPreparationRun
                |> filterWhere (#venueId, unpackId venueId)
                |> filterWhere (#completedAt, Nothing)
                |> filterWhere (#xeroSubmissionRunId, Nothing)
                |> filterWhereNotIn (#status, [XeroTimesheetPreparationRunStatusEnumSubmitted, XeroTimesheetPreparationRunStatusEnumFailed, Cancelled])
                |> fetch
        forM_ runs \run ->
            run
                |> set #status Cancelled
                |> set #errorSummary (Just "Xero timesheet preparation was reset when leave accrual was switched on. Start Upload timesheets again.")
                |> set #completedAt (Just now)
                |> updateRecordDiscardResult
        pure (length runs)

    requireReconnectWhenScopeMissing :: (?modelContext :: ModelContext) => UTCTime -> IO Bool
    requireReconnectWhenScopeMissing now = do
        connections <-
            query @XeroConnection
                |> filterWhere (#venueId, unpackId venueId)
                |> filterWhere (#connectionStatus, "active" :: Text)
                |> fetch
        let missing = filter (not . payrollEmployeesScopeGranted . (.scopes)) connections
        forM_ missing \connection -> do
            -- Tokens are kept: reconnecting grants the new scope and the
            -- OAuth callback restores 'active'.
            updated <- connection
                |> set #connectionStatus "reauthorization_required"
                |> set #lastError (Just "Reconnect Xero to grant pay template access.")
                |> updateRecord
            void (reconcileXeroConnectionIncidentInCurrentTransaction now updated)
            void (persistDurableInvalidationInCurrentTransaction "xero.connection.leave_accrual_activation" (Set.fromList [xeroConnectionResource updated.venueId]))
        pure (not (null missing))

-- | The start of the venue's current roster week, in the venue's timezone
-- and operational day.
leaveAccrualConversionFromDate :: VenueConfig -> UTCTime -> Either () Day
leaveAccrualConversionFromDate venueConfig now =
    case currentOperationalDayForVenueOutcome venueConfig now of
        Left _ -> Left ()
        Right today -> Right (startOfWeekFor venueConfig.rosterWeekStartsOn today)

-- | Exact scope token match, so @payroll.employees.read@ does not count.
payrollEmployeesScopeGranted :: Text -> Bool
payrollEmployeesScopeGranted scopes = "payroll.employees" `elem` Text.words scopes

conversionTotalChanged :: LeaveAccrualEntryConversion -> Bool
conversionTotalChanged conversion =
    abs (conversion.conversionNewTotal - conversion.conversionPriorTotal) > 5 / 100

calculationTotal :: (?modelContext :: ModelContext) => Id TimesheetPayCalculation -> IO Rational
calculationTotal calculationId =
    query @TimesheetPayEarningsComponent
        |> filterWhere (#timesheetPayCalculationId, unpackId calculationId)
        |> fetch
        |> fmap (sum . map (roundCents . toRational . (.exactAmount)))
  where
    roundCents value = fromInteger (round (value * 100) :: Integer) / 100

approvalFailureReason :: TimesheetApprovalError -> Text
approvalFailureReason = \case
    ApprovalStillBlocked -> "Current pay facts block approval (for example award rates, public holidays or the staff member's pay settings)."
    ApprovalControlStale -> "The timesheet changed while converting."
    ApprovalProviderWriteActive -> "A Xero submission for this timesheet is in progress."
    ApprovalRefreshLockTimedOut -> "The timesheet was busy."
    ApprovalEntryUnavailable -> "The timesheet is no longer available."

staffDisplayName :: Staff -> Text
staffDisplayName staff = Text.strip (fromMaybe staff.firstName staff.preferredName <> " " <> staff.lastName)

calculationSourceText :: CalculationSource -> Text
calculationSourceText = \case
    HospitalityAward -> "hospitality_award"
    ExternalImportedPayItem -> "external_imported_pay_item"
    SalariedTime -> "salaried"

isLockTimeout :: HasqlSessionError -> Bool
isLockTimeout (HasqlSessionError sessionError) = "55P03" `Text.isInfixOf` tshow sessionError
