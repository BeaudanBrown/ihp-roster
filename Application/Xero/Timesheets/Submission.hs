{-# LANGUAGE DeriveFunctor #-}
{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

module Application.Xero.Timesheets.Submission
    ( XeroSubmissionOutcome (..)
    , XeroSubmissionResult
    , XeroTimesheetReviewedSubmissionOutcome (..)
    , duplicateCheckSnapshotJson
    , fetchRemoteTimesheetsForDuplicateCheck
    , submitXeroDraftTimesheetsForPreparation
    , xeroTimesheetSubmissionRequestJson
    )
where

import Application.Error.Boundary (withSynchronousAppErrorFallback)
import Application.Error.Domain (projectDomainError)
import Application.Error.Runtime (ExternalRuntimeCategory (..),
                                  externalRuntimeInvariantFailure)
import Application.Error.Types (AppResult)
import Application.Helper.Xero
import Application.Helper.XeroTimesheetReadiness
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageSourceEnforcement (enforceFinalWageEntries,
                                          renderWageEntryFailures)
import Application.Xero.Connection
import Application.Xero.Incident (XeroPayAdjustmentFinding (..),
                                  reconcileXeroPayAdjustmentIncident,
                                  reconcileXeroSubmissionIncident)
import Application.Xero.LeaveAccrualActivation.Status (venueLeaveAccrualActive)
import Application.Xero.PayAdjustmentFindings
import Application.Xero.Timesheets.Error (XeroPreparationError (..))
import Application.Xero.Timesheets.Preview
import Application.Xero.Timesheets.ProviderWrite
import Application.Xero.Timesheets.Reconciliation (XeroTimesheetReconciliationDecision (..),
                                                   reconcileXeroTimesheet)
import Application.Xero.Timesheets.ReconciliationReview
import Application.Xero.Timesheets.Reservation
import Application.Xero.Timesheets.TemplateWrite
import Application.Xero.WorkflowState (xeroSubmissionIsInProgress,
                                       xeroSubmissionIsSuperseded,
                                       xeroSubmissionRunStatusFromStatuses)
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as AesonKeyMap
import qualified Data.List as List
import Data.Functor ((<&>))
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import qualified Data.Vector as Vector
import Generated.Types
import IHP.ControllerPrelude

-- The snapshot outcome reports reservation conflicts to the live preparation
-- flow; it does not require comparison against an earlier confirmation snapshot.
data XeroTimesheetReviewedSubmissionOutcome
    = XeroTimesheetReviewedSubmissionCompleted !XeroSubmissionRun
    | XeroTimesheetReviewedStateChanged !Aeson.Value
    deriving (Eq, Show)

data XeroSubmissionOutcome value
    = XeroSubmissionBlocked !Text
    | XeroSubmissionSucceeded value
    deriving (Eq, Functor, Show)

type XeroSubmissionResult value = AppResult (XeroSubmissionOutcome value)

submissionFailure :: Text -> XeroSubmissionResult value
submissionFailure = Right . XeroSubmissionBlocked

submissionSuccess :: value -> XeroSubmissionResult value
submissionSuccess = Right . XeroSubmissionSucceeded

data XeroTimesheetSubmissionPersistenceOutcome
    = XeroTimesheetSubmissionPersisted !XeroSubmissionRun
    | XeroTimesheetSubmissionReservationInProgress
    | XeroTimesheetSubmissionReservationBlocked !XeroTimesheetReconciliationDecision

data FreshSubmissionPlan = FreshSubmissionPlan
    { freshPlanRequest           :: !XeroTimesheetReadinessRequest
    , freshPlanReadiness         :: !XeroTimesheetReadiness
    , freshPlanDuplicateSnapshot :: !Aeson.Value
    , freshPlanPreviewRun        :: !XeroTimesheetPreviewRun
    , freshPlanReservations      :: ![XeroTimesheetReservation]
    , freshPlanFindings          :: ![(XeroPayAdjustmentFinding, Int)]
    }

submitXeroDraftTimesheetsForPreparation ::
    (?modelContext :: ModelContext) =>
    Id User ->
    Id XeroTimesheetPreparationRun ->
    XeroTimesheetReadinessRequest ->
    IO (XeroSubmissionResult XeroTimesheetReviewedSubmissionOutcome)
submitXeroDraftTimesheetsForPreparation submittedByUserId preparationRunId request =
    withFreshRemoteTimesheets request \xeroClient accessToken connection remoteTimesheets -> do
        buildFreshSubmissionPlan request connection remoteTimesheets >>= \case
            Left appError -> pure (Left appError)
            Right (XeroSubmissionBlocked message) -> pure (submissionFailure message)
            Right (XeroSubmissionSucceeded plan) ->
                readXeroTimesheetCreateProtocol >>= \case
                    Left message -> pure (submissionFailure message)
                    Right createProtocol -> persistAndSubmitPreview
                        createProtocol
                        submittedByUserId
                        preparationRunId
                        xeroClient
                        accessToken
                        connection
                        plan.freshPlanRequest
                        plan.freshPlanReadiness
                        plan.freshPlanDuplicateSnapshot
                        plan.freshPlanPreviewRun
                        plan.freshPlanReservations
                        plan.freshPlanFindings
                        >>= \case
                        Left message -> pure (submissionFailure message)
                        Right (XeroTimesheetSubmissionPersisted run) ->
                            pure (submissionSuccess (XeroTimesheetReviewedSubmissionCompleted run))
                        Right XeroTimesheetSubmissionReservationInProgress ->
                            pure (submissionSuccess (reservationStateChanged plan XeroSubmissionInProgress))
                        Right (XeroTimesheetSubmissionReservationBlocked decision) ->
                            pure (submissionSuccess (reservationStateChanged plan decision))
  where
    reservationStateChanged plan decision =
        XeroTimesheetReviewedStateChanged
            ( reconciliationReviewSnapshotJson
                ( map
                    (\reservation -> XeroTimesheetReconciliationReview reservation.reservationXeroEmployeeId decision)
                    plan.freshPlanReservations
                )
            )

withFreshRemoteTimesheets ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetReadinessRequest ->
    (XeroPayrollClient -> Text -> XeroConnection -> [XeroTimesheetRef] -> IO (XeroSubmissionResult a)) ->
    IO (XeroSubmissionResult a)
withFreshRemoteTimesheets request action =
    withSynchronousAppErrorFallback
        run
        (const (pure (Left (projectDomainError XeroPreparationStateUnavailable))))
  where
    run = readXeroConfig >>= \case
        Left message -> pure (submissionFailure message)
        Right xeroConfig ->
            fetchActiveSubmissionXeroConnection request.readinessVenueId >>= \case
                Nothing -> pure (submissionFailure "Active Xero connection was not found.")
                Just connection ->
                    refreshXeroConnectionAccess xeroConfig connection >>= \case
                        Left message -> pure (submissionFailure message)
                        Right (refreshedConnection, accessToken) -> do
                            xeroClient <- currentXeroPayrollClient
                            fetchRemoteTimesheetsForDuplicateCheck
                                xeroClient
                                accessToken
                                refreshedConnection.tenantId
                                request.readinessPayrollCalendarId
                                request.readinessPeriodStart
                                request.readinessPeriodEnd >>= \case
                                    Left _ -> pure (Left (projectDomainError XeroPreparationStateUnavailable))
                                    Right remoteTimesheets -> action xeroClient accessToken refreshedConnection remoteTimesheets

buildFreshSubmissionPlan ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetReadinessRequest ->
    XeroConnection ->
    [XeroTimesheetRef] ->
    IO (XeroSubmissionResult FreshSubmissionPlan)
buildFreshSubmissionPlan request connection remoteTimesheets = do
    let readinessRequest = request { readinessRemoteTimesheets = remoteTimesheets }
    validateXeroTimesheetReadiness readinessRequest >>= \case
        Left appError -> pure (Left appError)
        Right readiness
            | not readiness.xeroTimesheetReady ->
                pure (submissionFailure (maybe "Resolve Xero readiness blockers before submitting." (.xeroBlockerMessage) (listToMaybe readiness.xeroReadinessBlockers)))
            | otherwise ->
                fetchPreparedPreviewInput readinessRequest connection >>= \case
                    Left message -> pure (submissionFailure message)
                    Right previewInput -> do
                        failAbandonedXeroTimesheetSubmissionsForPeriod
                            (unpackId connection.id)
                            request.readinessPeriodStart
                            request.readinessPeriodEnd
                        enforceFinalWageEntries previewInput.previewTimesheetEntries >>= \case
                            Left failures -> pure (submissionFailure (renderWageEntryFailures "Xero submission blocked: " failures))
                            Right _ -> case buildXeroTimesheetPreviewRun previewInput of
                                Left message -> pure (submissionFailure message)
                                Right previewRun -> do
                                    reservations <- mapM (previewReservation connection previewInput.previewTimesheetEntries) previewRun.previewRunTimesheets
                                    reviews <- reviewXeroTimesheetReservations reservations remoteTimesheets
                                    -- ADR 0012 findings concern leave accrual, so a
                                    -- dormant venue raises none.
                                    leaveAccrualActive <- venueLeaveAccrualActive (unpackId request.readinessVenueId)
                                    let reviewSnapshot = reconciliationReviewSnapshotJson reviews
                                    pure $ submissionSuccess FreshSubmissionPlan
                                        { freshPlanRequest = readinessRequest
                                        , freshPlanReadiness = readiness
                                        , freshPlanDuplicateSnapshot = duplicateSnapshotWithReview remoteTimesheets reviewSnapshot
                                        , freshPlanPreviewRun = previewRun
                                        , freshPlanReservations = reservations
                                        , freshPlanFindings = if leaveAccrualActive then previewFindings previewInput else []
                                        }

reapprovalChangeCount :: Aeson.Value -> Int
reapprovalChangeCount = \case
    Aeson.Array events -> length (filter isChange (Vector.toList events))
    _ -> 0
  where
    isChange = \case
        Aeson.Object event -> AesonKeyMap.lookup "event" event == Just (Aeson.String "reapproval_total_changed")
        _ -> False

-- | Findings derivable from the sealed facts being submitted.
previewFindings :: XeroTimesheetPreviewInput -> [(XeroPayAdjustmentFinding, Int)]
previewFindings input =
    [ (WholeDayHigherDutiesFinding, wholeDayHigherDutiesDays findingEntries)
    , (PartTimeHoursWithoutLeaveFinding, if Seconds.toSeconds (partTimeHoursWithoutLeave findingEntries) > 0 then 1 else 0)
    ]
  where
    findingEntries =
        [ FindingEntry
            { findingStaffId = entry.staffId
            , findingOperationalDate = entry.operationalDate
            , findingIsPartTime = staffBasis entry == Just Permanent
            , findingCalculation = calculation
            }
        | entry <- input.previewTimesheetEntries
        , Just calculation <- [Map.lookup (unpackId entry.id) input.previewCalculationsByEntryId]
        ]
    staffBasis entry = do
        versionId <- entry.staffPayVersionId
        version <- find ((== versionId) . unpackId . (.id)) input.previewStaffPayVersions
        pure version.employmentBasis

persistAndSubmitPreview ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetCreateProtocol ->
    Id User ->
    Id XeroTimesheetPreparationRun ->
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetReadinessRequest ->
    XeroTimesheetReadiness ->
    Aeson.Value ->
    XeroTimesheetPreviewRun ->
    [XeroTimesheetReservation] ->
    [(XeroPayAdjustmentFinding, Int)] ->
    IO (Either Text XeroTimesheetSubmissionPersistenceOutcome)
persistAndSubmitPreview createProtocol submittedByUserId preparationRunId xeroClient accessToken connection request readiness duplicateSnapshot previewRun reservations planFindings = do
    let runTemplate =
            newRecord @XeroSubmissionRun
                |> set #venueId (unpackId request.readinessVenueId)
                |> set #xeroConnectionId (unpackId connection.id)
                |> set #submittedByUserId (unpackId submittedByUserId)
                |> set #payPeriodStart request.readinessPeriodStart
                |> set #payPeriodEnd request.readinessPeriodEnd
                |> set #xeroTimesheetPreparationRunId (Just preparationRunId)
                |> set #selectedPayrollCalendarId request.readinessPayrollCalendarId
                |> set #selectedPayrollCalendarName request.readinessPayrollCalendarName
                |> set #selectedPeriodKey request.readinessSelectedPeriodKey
                |> set #paymentDate request.readinessPaymentDate
                |> set #xeroPayRunId request.readinessXeroPayRunId
                |> set #xeroPayRunStatus request.readinessXeroPayRunStatus
                |> set #sourceKind ApprovedTimesheets
                |> set #status (if readiness.xeroTimesheetReady then XeroSubmissionRunStatusEnumPending else XeroSubmissionRunStatusEnumBlocked)
                |> set #previewPayloadJson (xeroTimesheetPreviewRunJson previewRun)
                |> set #readinessSnapshotJson (xeroReadinessSnapshotJson readiness)
                |> set #xeroDuplicateCheckJson duplicateSnapshot
                |> set #errorSummary (if readiness.xeroTimesheetReady then Nothing else Just (blockedReadinessSummary readiness))
    if not readiness.xeroTimesheetReady
        then Right . XeroTimesheetSubmissionPersisted <$> createRecord runTemplate
        else do
            reserveXeroTimesheetSubmissionRunWithProtocol createProtocol runTemplate reservations request.readinessRemoteTimesheets >>= \case
                XeroTimesheetReservationsCreated run reservedSubmissions -> do
                    -- ADR 0012: write v2 pay-template rates immediately
                    -- before the timesheets that Xero prices from them.
                    payItemRequirements <- query @XeroPayItemRequirementRecord |> filterWhere (#xeroConnectionId, unpackId connection.id) |> fetch
                    templateOutcome <-
                        writeEmployeePayTemplates
                            xeroClient
                            accessToken
                            connection
                            (ordinaryHoursEarningsRateId payItemRequirements)
                            previewRun.previewRunTimesheets
                    submitted <- mapM (submitExistingSubmission createProtocol xeroClient accessToken connection) reservedSubmissions
                    completedAt <- getCurrentTime
                    preparationRun <- fetchOneOrNothing preparationRunId
                    reconcileXeroPayAdjustmentIncident completedAt run
                        ( [ (TemplateWriteFailedFinding, templateOutcome.templateWritesUnconfirmed)
                          , (TemplateRateConflictFinding, templateOutcome.templateWriteRateConflicts)
                          , (ReapprovalTotalChangedFinding, maybe 0 (reapprovalChangeCount . (.eventsJson)) preparationRun)
                          ]
                            <> planFindings
                        )
                    let finalStatus = runStatusFromSubmissions submitted
                        errorSummary = submissionErrorSummary submitted
                        hasPendingSubmission = any (xeroSubmissionIsInProgress . (.status)) submitted
                    updatedRun <-
                        run
                            |> set #status finalStatus
                            |> set #submittedAt (Just completedAt)
                            |> set #completedAt (if hasPendingSubmission then Nothing else Just completedAt)
                            |> set #errorSummary errorSummary
                            |> updateRecord
                    pure (Right (XeroTimesheetSubmissionPersisted updatedRun))
                XeroTimesheetReservationsInProgress _ -> pure (Right XeroTimesheetSubmissionReservationInProgress)
                XeroTimesheetReservationBlocked decision -> pure (Right (XeroTimesheetSubmissionReservationBlocked decision))
                XeroTimesheetReservationInvalid message -> pure (Left message)

previewReservation ::
    (?modelContext :: ModelContext) =>
    XeroConnection ->
    [TimesheetEntry] ->
    XeroTimesheetPreview ->
    IO XeroTimesheetReservation
previewReservation connection reviewedEntries preview = do
    let sourceEntries = filter (\entry -> unpackId entry.id `elem` preview.previewSourceEntryIds) reviewedEntries
    let staffId = case preview.previewStaffIds of
            staffIdValue : _ -> staffIdValue
            []              -> externalRuntimeInvariantFailure ProviderRuntimeInvariant "Xero timesheet preview has no source staff id."
    pure
        XeroTimesheetReservation
            { reservationConnectionId = unpackId connection.id
            , reservationStaffId = staffId
            , reservationXeroEmployeeId = preview.previewXeroEmployeeId
            , reservationPayPeriodStart = preview.previewPayPeriodStart
            , reservationPayPeriodEnd = preview.previewPayPeriodEnd
            , reservationRequestPayloadJson = xeroTimesheetSubmissionRequestJson preview
            , reservationSourceEntries = sourceEntries
            }

submitExistingSubmission ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetCreateProtocol ->
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    IO XeroTimesheetSubmission
submitExistingSubmission createProtocol xeroClient accessToken connection reserved = withCurrentSubmissionDispatch reserved \submission ->
    case persistedWriteOperation submission of
        Left message -> do
            now <- getCurrentTime
            markSubmissionFailed submission now message
        Right operation -> executeXeroTimesheetWrite createProtocol initialWriteRecoveries xeroClient accessToken connection submission operation

persistedWriteOperation :: XeroTimesheetSubmission -> Either Text XeroTimesheetWriteOperation
persistedWriteOperation submission =
    xeroTimesheetWriteOperationFromPersistence
        (unpackId submission.id)
        submission.idempotencyKey
        submission.requestPayloadJson

initialWriteRecoveries :: [XeroTimesheetWriteFailureAction]
initialWriteRecoveries = [RefetchAfterMissingUpdate, RefetchAfterCreateConflict]

executeXeroTimesheetWrite ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetCreateProtocol ->
    [XeroTimesheetWriteFailureAction] ->
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    XeroTimesheetWriteOperation ->
    IO XeroTimesheetSubmission
executeXeroTimesheetWrite createProtocol allowedRecoveries xeroClient accessToken connection submission operation = do
    now <- getCurrentTime
    performXeroTimesheetWrite xeroClient accessToken connection submission operation >>= \case
        Right refs -> do
            approveAfterWrite <- venueLeaveAccrualActive submission.venueId
            finalRefs <-
                if approveAfterWrite
                    then approveWrittenTimesheet xeroClient accessToken connection submission refs
                    else pure refs
            markSubmissionSubmitted submission now finalRefs
        Left err ->
            case xeroTimesheetWriteFailureAction operation err of
                FailUncertainXeroTimesheetWrite -> markSubmissionFailed submission now (uncertainSubmissionError err)
                FailXeroTimesheetWrite -> markSubmissionFailed submission now (durableXeroClientErrorText err)
                recoveryAction@RefetchAfterMissingUpdate
                    | recoveryAction `elem` allowedRecoveries -> recover recoveryAction err now
                    | otherwise -> markSubmissionFailed submission now (durableXeroClientErrorText err)
                recoveryAction@RefetchAfterCreateConflict
                    | recoveryAction `elem` allowedRecoveries -> recover recoveryAction err now
                    | otherwise -> markSubmissionFailed submission now (durableXeroClientErrorText err)
  where
    recover recoveryAction err now =
        recoverAfterProviderResponse
            createProtocol
            (List.delete recoveryAction allowedRecoveries)
            xeroClient
            accessToken
            connection
            submission
            operation
            now
            err

performXeroTimesheetWrite ::
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    XeroTimesheetWriteOperation ->
    IO (Either XeroClientError [XeroTimesheetRef])
performXeroTimesheetWrite xeroClient accessToken connection submission operation =
    case decodePersistedXeroTimesheetDraft submission.requestPayloadJson of
        Left message -> pure (Left (XeroSemanticError message))
        Right draft ->
            case operation of
                InitialXeroTimesheetCreate protocol -> create protocol draft
                UpdateXeroTimesheetDraft timesheetId ->
                    xeroClient.payrollReplaceTimesheetDraft accessToken connection.tenantId submission.idempotencyKey timesheetId draft
                -- Xero refuses to replace an Approved timesheet, so revert it
                -- first (staging evidence 2026-12-21). Each call gets its own
                -- idempotency key derived from the operation's.
                ReopenApprovedXeroTimesheet timesheetId ->
                    xeroClient.payrollRevertTimesheetToDraft accessToken connection.tenantId (submission.idempotencyKey <> ":revert") timesheetId >>= \case
                        Left err -> pure (Left err)
                        Right _ ->
                            xeroClient.payrollReplaceTimesheetDraft accessToken connection.tenantId submission.idempotencyKey timesheetId draft
                ReplaceMissingXeroTimesheetDraft protocol -> create protocol draft
  where
    create XeroTimesheetCreateV1 = xeroClient.payrollCreateTimesheetDraftV1 accessToken connection.tenantId submission.idempotencyKey
    create XeroTimesheetCreateV2 = xeroClient.payrollCreateTimesheetDraftV2 accessToken connection.tenantId submission.idempotencyKey

recoverAfterProviderResponse ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetCreateProtocol ->
    [XeroTimesheetWriteFailureAction] ->
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    XeroTimesheetWriteOperation ->
    UTCTime ->
    XeroClientError ->
    IO XeroTimesheetSubmission
recoverAfterProviderResponse createProtocol remainingRecoveries xeroClient accessToken connection submission operation now writeError = do
    run <- fetch (Id submission.xeroSubmissionRunId :: Id XeroSubmissionRun)
    fetchRemoteTimesheetsForDuplicateCheck
        xeroClient
        accessToken
        connection.tenantId
        run.selectedPayrollCalendarId
        submission.payPeriodStart
        submission.payPeriodEnd >>= \case
            Left fetchError ->
                markSubmissionFailed
                    submission
                    now
                    (durableXeroClientErrorText writeError <> " Reconciliation fetch failed: " <> durableXeroClientErrorText fetchError)
            Right remoteTimesheets ->
                recoverFromReconciliation
                    createProtocol
                    remainingRecoveries
                    xeroClient
                    accessToken
                    connection
                    submission
                    operation
                    now
                    writeError
                    (reconcileSubmissionRemoteState submission remoteTimesheets)

recoverFromReconciliation ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetCreateProtocol ->
    [XeroTimesheetWriteFailureAction] ->
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    XeroTimesheetWriteOperation ->
    UTCTime ->
    XeroClientError ->
    XeroTimesheetReconciliationDecision ->
    IO XeroTimesheetSubmission
recoverFromReconciliation createProtocol remainingRecoveries xeroClient accessToken connection submission operation now writeError decision =
    case (operation, decision) of
        (UpdateXeroTimesheetDraft _, CreateXeroTimesheet) ->
            continueWith (ReplaceMissingXeroTimesheetDraft createProtocol)
        (ReopenApprovedXeroTimesheet _, CreateXeroTimesheet) ->
            continueWith (ReplaceMissingXeroTimesheetDraft createProtocol)
        (_, UpdateXeroDraft timesheetId) -> continueWith (UpdateXeroTimesheetDraft timesheetId)
        -- Recovery reconciles without local history, so an Approved remote
        -- is blocked rather than reopened; this arm only satisfies the type.
        (_, ReopenBepisApprovedXeroTimesheet _) -> failOriginal
        (_, blocked@BlockXeroNonDraft {}) -> block blocked
        (_, blocked@BlockDistinctXeroTimesheets {}) -> block blocked
        (_, blocked@BlockUnknownXeroStatus {}) -> block blocked
        (_, blocked@BlockMissingXeroTimesheetId {}) -> block blocked
        (InitialXeroTimesheetCreate {}, CreateXeroTimesheet) -> failOriginal
        (ReplaceMissingXeroTimesheetDraft {}, CreateXeroTimesheet) -> failOriginal
        (_, ReplaceMissingXeroDraft _) -> failOriginal
        (_, XeroSubmissionInProgress) -> failOriginal
  where
    continueWith nextOperation = do
        transitioned <- transitionSubmissionOperationAfterAttempt submission now writeError nextOperation
        executeXeroTimesheetWrite createProtocol remainingRecoveries xeroClient accessToken connection transitioned nextOperation
    block blockedDecision = markSubmissionBlockedAfterAttempt submission writeError (reconciliationBlockedMessage blockedDecision)
    failOriginal = markSubmissionFailed submission now (durableXeroClientErrorText writeError)

reconcileSubmissionRemoteState :: XeroTimesheetSubmission -> [XeroTimesheetRef] -> XeroTimesheetReconciliationDecision
reconcileSubmissionRemoteState submission remoteTimesheets =
    reconcileXeroTimesheet Nothing (remoteTimesheetsForSubmission submission remoteTimesheets)

remoteTimesheetsForSubmission :: XeroTimesheetSubmission -> [XeroTimesheetRef] -> [XeroTimesheetRef]
remoteTimesheetsForSubmission submission = filter matches
  where
    matches remote =
        remote.xeroTimesheetEmployeeId == submission.xeroEmployeeId
            && remote.xeroTimesheetStartDate == submission.payPeriodStart
            && remote.xeroTimesheetEndDate == submission.payPeriodEnd

transitionSubmissionOperationAfterAttempt ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetSubmission ->
    UTCTime ->
    XeroClientError ->
    XeroTimesheetWriteOperation ->
    IO XeroTimesheetSubmission
transitionSubmissionOperationAfterAttempt submission now writeError operation =
    let nextOperationSequence = submission.attemptCount + 1
     in submission
            |> set #status XeroTimesheetSubmissionStatusEnumPending
            |> set #idempotencyKey (operationIdempotencyKey submission nextOperationSequence operation)
            |> set #requestPayloadJson (xeroTimesheetRequestForOperation operation submission.requestPayloadJson)
            |> set #responsePayloadJson (Aeson.object ["error" Aeson..= durableXeroClientErrorText writeError])
            |> set #attemptCount nextOperationSequence
            |> set #lastError (Just (durableXeroClientErrorText writeError))
            |> set #submittedAt (Just now)
            |> updateRecord

operationIdempotencyKey :: XeroTimesheetSubmission -> Int -> XeroTimesheetWriteOperation -> Text
operationIdempotencyKey submission =
    xeroTimesheetWriteIdempotencyKey (unpackId submission.id)

xeroTimesheetSubmissionRequestJson :: XeroTimesheetPreview -> Aeson.Value
xeroTimesheetSubmissionRequestJson preview =
    Aeson.Array (Vector.fromList [preview.previewRequestObjectJson])

-- | Activated venues submit timesheets as Approved: approve the timesheet
-- just written. A failed approve is harmless and leaves today's state: the
-- timesheet stays a Draft (recorded as such) for the owner to approve in
-- Xero, and a resubmission updates the draft and approves it then.
approveWrittenTimesheet ::
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    XeroTimesheetSubmission ->
    [XeroTimesheetRef] ->
    IO [XeroTimesheetRef]
approveWrittenTimesheet xeroClient accessToken connection submission refs =
    case List.find (\ref -> ref.xeroTimesheetEmployeeId == submission.xeroEmployeeId) refs <|> listToMaybe refs of
        Just written
            | Just timesheetId <- written.xeroTimesheetId ->
                xeroClient.payrollApproveTimesheet accessToken connection.tenantId (submission.idempotencyKey <> ":approve") timesheetId <&> \case
                    Right approved -> approved : filter (\ref -> ref.xeroTimesheetId /= Just timesheetId) refs
                    Left _ -> refs
        _ -> pure refs

markSubmissionSubmitted :: (?modelContext :: ModelContext) => XeroTimesheetSubmission -> UTCTime -> [XeroTimesheetRef] -> IO XeroTimesheetSubmission
markSubmissionSubmitted submission now refs = do
    let maybeRef = List.find (\ref -> ref.xeroTimesheetEmployeeId == submission.xeroEmployeeId) refs <|> listToMaybe refs
    updated <-
        submission
            |> set #status XeroTimesheetSubmissionStatusEnumSubmitted
            |> set #responsePayloadJson (xeroTimesheetRefsResponseJson refs)
            |> set #xeroTimesheetId (maybeRef >>= (.xeroTimesheetId))
            |> set #xeroTimesheetStatus (maybeRef >>= (.xeroTimesheetStatus))
            |> set #attemptCount (submission.attemptCount + 1)
            |> set #lastError Nothing
            |> set #submittedAt (Just now)
            |> updateRecord
    void (reconcileXeroSubmissionIncident now updated)
    pure updated

uncertainSubmissionError :: XeroClientError -> Text
uncertainSubmissionError err =
    "Bepis could not confirm whether Xero received this timesheet. Check Xero, then start a fresh preparation to retry. Provider error: "
        <> durableXeroClientErrorText err

markSubmissionFailed :: (?modelContext :: ModelContext) => XeroTimesheetSubmission -> UTCTime -> Text -> IO XeroTimesheetSubmission
markSubmissionFailed submission now message = do
    updated <-
        submission
            |> set #status XeroTimesheetSubmissionStatusEnumFailed
            |> set #responsePayloadJson (Aeson.object ["error" Aeson..= message])
            |> set #attemptCount (submission.attemptCount + 1)
            |> set #lastError (Just message)
            |> set #submittedAt (Just now)
            |> updateRecord
    void (reconcileXeroSubmissionIncident now updated)
    pure updated

markSubmissionBlockedAfterAttempt :: (?modelContext :: ModelContext) => XeroTimesheetSubmission -> XeroClientError -> Text -> IO XeroTimesheetSubmission
markSubmissionBlockedAfterAttempt submission writeError message = do
    now <- getCurrentTime
    updated <-
        submission
            |> set #status XeroTimesheetSubmissionStatusEnumBlocked
            |> set #responsePayloadJson (Aeson.object ["error" Aeson..= message, "providerError" Aeson..= durableXeroClientErrorText writeError])
            |> set #attemptCount (submission.attemptCount + 1)
            |> set #lastError (Just message)
            |> updateRecord
    void (reconcileXeroSubmissionIncident now updated)
    pure updated

runStatusFromSubmissions :: [XeroTimesheetSubmission] -> XeroSubmissionRunStatusEnum
runStatusFromSubmissions = xeroSubmissionRunStatusFromStatuses . map (.status)

submissionErrorSummary :: [XeroTimesheetSubmission] -> Maybe Text
submissionErrorSummary submissions =
    submissions
        |> filter (not . xeroSubmissionIsSuperseded . (.status))
        |> mapMaybe (.lastError)
        |> List.nub
        |> \case
            []     -> Nothing
            errors -> Just (Text.intercalate "\n" errors)

reconciliationBlockedMessage :: XeroTimesheetReconciliationDecision -> Text
reconciliationBlockedMessage CreateXeroTimesheet = "Xero timesheet reconciliation unexpectedly requested creation."
reconciliationBlockedMessage (UpdateXeroDraft _) = "Xero timesheet reconciliation unexpectedly requested an update."
reconciliationBlockedMessage (ReopenBepisApprovedXeroTimesheet _) = "Xero timesheet reconciliation unexpectedly requested reopening an approved timesheet."
reconciliationBlockedMessage (ReplaceMissingXeroDraft _) = "Xero timesheet reconciliation unexpectedly requested replacement."
reconciliationBlockedMessage XeroSubmissionInProgress = "Xero timesheet submission is already in progress."
reconciliationBlockedMessage (BlockXeroNonDraft _ status) = "Xero timesheet submission blocked because the provider status is " <> status <> "."
reconciliationBlockedMessage (BlockDistinctXeroTimesheets timesheetIds) = "Xero timesheet submission blocked because multiple provider timesheets matched: " <> Text.intercalate ", " timesheetIds <> "."
reconciliationBlockedMessage (BlockUnknownXeroStatus _ maybeStatus) = "Xero timesheet submission blocked because the provider status is unknown: " <> fromMaybe "missing" maybeStatus <> "."
reconciliationBlockedMessage (BlockMissingXeroTimesheetId _) = "Xero timesheet submission blocked because the provider timesheet id is missing."

blockedReadinessSummary :: XeroTimesheetReadiness -> Text
blockedReadinessSummary readiness =
    readiness.xeroReadinessBlockers
        |> map (.xeroBlockerMessage)
        |> List.nub
        |> Text.intercalate "\n"

fetchRemoteTimesheetsForDuplicateCheck :: XeroPayrollClient -> Text -> Text -> Maybe Text -> Day -> Day -> IO (Either XeroClientError [XeroTimesheetRef])
fetchRemoteTimesheetsForDuplicateCheck xeroClient accessToken tenantId maybeCalendarId periodStart periodEnd =
    xeroClient.payrollFetchTimesheetsForPeriod accessToken tenantId maybeCalendarId periodStart periodEnd

duplicateCheckSnapshotJson :: [XeroTimesheetRef] -> Aeson.Value
duplicateCheckSnapshotJson refs =
    Aeson.object
        [ "remoteTimesheetCount" Aeson..= length refs
        , "remoteTimesheets" Aeson..= map xeroTimesheetRefJson refs
        ]

duplicateSnapshotWithReview :: [XeroTimesheetRef] -> Aeson.Value -> Aeson.Value
duplicateSnapshotWithReview refs reviewSnapshot =
    case duplicateCheckSnapshotJson refs of
        Aeson.Object object -> Aeson.Object (AesonKeyMap.insert "reconciliationReview" reviewSnapshot object)
        value -> value

xeroTimesheetRefsResponseJson :: [XeroTimesheetRef] -> Aeson.Value
xeroTimesheetRefsResponseJson refs =
    Aeson.object ["Timesheets" Aeson..= map xeroTimesheetRefJson refs]

xeroTimesheetRefJson :: XeroTimesheetRef -> Aeson.Value
xeroTimesheetRefJson ref =
    Aeson.object
        [ "TimesheetID" Aeson..= ref.xeroTimesheetId
        , "EmployeeID" Aeson..= ref.xeroTimesheetEmployeeId
        , "StartDate" Aeson..= ref.xeroTimesheetStartDate
        , "EndDate" Aeson..= ref.xeroTimesheetEndDate
        , "Status" Aeson..= ref.xeroTimesheetStatus
        , "Hours" Aeson..= ref.xeroTimesheetHours
        , "Raw" Aeson..= ref.xeroTimesheetRaw
        ]

fetchActiveSubmissionXeroConnection :: (?modelContext :: ModelContext) => Id Venue -> IO (Maybe XeroConnection)
fetchActiveSubmissionXeroConnection venueId =
    query @XeroConnection
        |> filterWhere (#venueId, unpackId venueId)
        |> filterWhere (#connectionStatus, "active" :: Text)
        |> orderByDesc #connectedAt
        |> fetchOneOrNothing
