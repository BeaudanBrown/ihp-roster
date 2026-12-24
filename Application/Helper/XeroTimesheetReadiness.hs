module Application.Helper.XeroTimesheetReadiness
    ( XeroReadinessBlocker (..)
    , XeroReadinessSeverity (..)
    , XeroTimesheetReadiness (..)
    , XeroTimesheetReadinessRequest (..)
    , fetchPeriodTimesheetEntries
    , fetchPreviousConnectionImportedEntryIds
    , readinessBlockerCodes
    , validateXeroTimesheetReadiness
    , xeroReadinessSeverityText
    , xeroWageFailureBlockers
    , fetchActiveXeroConnection
    , xeroEmployeePayrollCalendarId
    ) where

import Application.Error.Boundary (withSynchronousAppErrorFallback)
import Application.Error.Domain (projectDomainError)
import Application.Error.Types (AppResult)
import Application.Helper.TimesheetPayLedger (loadApprovedTimesheetPayCalculations)
import Application.Helper.TimesheetReview (fetchPeriodTimesheetEntries)
import Application.Helper.TimesheetSelection
import Application.Helper.Xero
import Application.Helper.XeroAdminTypes
import Application.WageEngine (AwardBreakdown (..), CalculationSource (..),
                               EarningsComponent (calculationSource, sourceCondition),
                               SourceCondition (ImportedFlatRateCondition),
                               WageCalculation (..), awardBreakdownForVersion)
import Application.WageSourceEnforcement (WageEntryFailure (..),
                                          enforceFinalWageEntries,
                                          renderWageEntryFailure)
import Application.Xero.LeaveAccrualActivation.Status (venueLeaveAccrualActive)
import Application.Xero.ReferenceTrust (xeroReferenceSnapshotMaxAge)
import Application.Xero.Timesheets.Buckets
import Application.Xero.Timesheets.Error (XeroPreparationError (..))
import Application.Xero.WorkflowState (xeroAccountCodeSelectionIsVerified,
                                       xeroPayItemRequirementIsIgnored,
                                       xeroPayItemRequirementIsProposed,
                                       xeroPayItemRequirementIsUsable)
import Control.Monad (guard)
import qualified Data.Aeson.Types as AesonTypes
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Application.Xero.Timesheets.Reconciliation (xeroTimesheetStatusIsApproved)
import Generated.Types
import IHP.ControllerPrelude

data XeroReadinessSeverity
    = XeroReadinessBlocker
    | XeroReadinessWarning
    deriving (Eq, Show)

xeroReadinessSeverityText :: XeroReadinessSeverity -> Text
xeroReadinessSeverityText XeroReadinessBlocker = "blocker"
xeroReadinessSeverityText XeroReadinessWarning = "warning"

data XeroReadinessBlocker = XeroReadinessBlockerDetail
    { xeroBlockerCode             :: !Text
    , xeroBlockerSeverity         :: !XeroReadinessSeverity
    , xeroBlockerMessage          :: !Text
    , xeroBlockerAffectedStaffId  :: !(Maybe UUID)
    , xeroBlockerTimesheetEntryId :: !(Maybe UUID)
    , xeroBlockerLocalBucketKey   :: !(Maybe Text)
    , xeroBlockerXeroObjectId     :: !(Maybe Text)
    , xeroBlockerActionHint       :: !(Maybe Text)
    }
    deriving (Eq, Show)

data XeroTimesheetReadiness = XeroTimesheetReadiness
    { xeroTimesheetReady          :: !Bool
    , xeroReadinessPeriodStart    :: !Day
    , xeroReadinessPeriodEnd      :: !Day
    , xeroReadinessBlockers       :: ![XeroReadinessBlocker]
    , xeroReadinessWarnings       :: ![XeroReadinessBlocker]
    , xeroReadinessStaffCount     :: !Int
    , xeroReadinessEntryCount     :: !Int
    , xeroReadinessPayBucketCount :: !Int
    }
    deriving (Eq, Show)

data XeroTimesheetReadinessRequest = XeroTimesheetReadinessRequest
    { readinessVenueId             :: !(Id Venue)
    , readinessPayrollCalendarId   :: !(Maybe Text)
    , readinessPayrollCalendarName :: !(Maybe Text)
    , readinessSelectedPeriodKey   :: !(Maybe Text)
    , readinessPeriodStart         :: !Day
    , readinessPeriodEnd           :: !Day
    , readinessPaymentDate         :: !(Maybe Day)
    , readinessXeroPayRunId        :: !(Maybe Text)
    , readinessXeroPayRunStatus    :: !(Maybe Text)
    , readinessRemoteTimesheets    :: ![XeroTimesheetRef]
    , readinessSkippedStaffIds     :: ![UUID]
    , readinessSelection           :: !TimesheetSelection
    }
    deriving (Eq, Show)

validateXeroTimesheetReadiness ::
    (?modelContext :: ModelContext) =>
    XeroTimesheetReadinessRequest ->
    IO (AppResult XeroTimesheetReadiness)
validateXeroTimesheetReadiness request =
    withSynchronousAppErrorFallback
        validate
        (const (pure (Left (projectDomainError XeroPreparationStateUnavailable))))
  where
    validate = do
        maybeConnection <- fetchActiveXeroConnection request.readinessVenueId
        now <- getCurrentTime
        allPeriodEntries <- fetchPeriodTimesheetEntries request.readinessVenueId request.readinessPeriodStart request.readinessPeriodEnd
        let selectedResult = case request.readinessSelection of
                AllEligible -> Right allPeriodEntries
                selection -> validateTimesheetSelection (unpackId request.readinessVenueId) request.readinessPeriodStart request.readinessPeriodEnd selection allPeriodEntries
            periodEntries = either (const []) IHP.ControllerPrelude.id selectedResult
            selectionBlockers = either (\failure -> [blockerWith "selection_changed" (renderTimesheetSelectionFailure failure)]) (const []) selectedResult
        notPaidStaffIds <- maybe (pure []) fetchNotPaidStaffMappingIds maybeConnection
        let baseSkippedStaffIds = List.nub (request.readinessSkippedStaffIds <> notPaidStaffIds)
            entriesBeforeCalendarFilter = filter (not . staffIsSkipped baseSkippedStaffIds . (.staffId)) periodEntries
            approvedEntriesBeforeCalendarFilter = approvedSubmittableEntries entriesBeforeCalendarFilter
            candidateStaffIds = List.nub (map (.staffId) approvedEntriesBeforeCalendarFilter)
        staffMappings <- maybe (pure []) (fetchVerifiedStaffMappings candidateStaffIds) maybeConnection
        mappedXeroEmployees <- maybe (pure []) (fetchMappedXeroEmployees staffMappings) maybeConnection
        let calendarSkippedStaffIds = employeePayrollCalendarSkippedStaffIds request approvedEntriesBeforeCalendarFilter staffMappings mappedXeroEmployees
            effectiveSkippedStaffIds = List.nub (baseSkippedStaffIds <> calendarSkippedStaffIds)
            calendarEligibleEntries = filter (not . staffIsSkipped effectiveSkippedStaffIds . (.staffId)) periodEntries
        previousConnectionEntryIds <-
            maybe
                (pure [])
                (\connection -> fetchPreviousConnectionImportedEntryIds connection (approvedSubmittableEntries calendarEligibleEntries))
                maybeConnection
        let entries = filter (not . (`elem` previousConnectionEntryIds) . unpackId . (.id)) calendarEligibleEntries
            approvedEntries = approvedSubmittableEntries entries
            includedStaffIds = List.nub (map (.staffId) approvedEntries)
        wageSourceResult <- enforceFinalWageEntries approvedEntries
        -- ADR 0012 ships dormant: only an activated venue must upgrade v1
        -- entries; a dormant venue keeps submitting them as before.
        leaveAccrualActive <- venueLeaveAccrualActive (unpackId request.readinessVenueId)
        singleRateEntryIds <-
            if leaveAccrualActive
                then fetchSingleRateAwardEntryIds approvedEntries
                else pure []
        -- Activated venues submit as Approved and reopen timesheets Bepis
        -- itself approved, so those are not blockers there.
        bepisApprovedTimesheetIds <-
            if leaveAccrualActive
                then fetchBepisApprovedXeroTimesheetIds request
                else pure []
        fetchXeroLocalEarningsBucketsForEntries request.readinessVenueId approvedEntries >>= \case
            Left appError -> pure (Left appError)
            Right bucketOutcome -> do
                let (bucketProblems, buckets, bucketEntryIdsByKey) = case bucketOutcome of
                        XeroBucketsAvailable available -> ([], available.xeroAvailableBucketValues, available.xeroAvailableBucketEntryIdsByKey)
                        XeroBucketsBlocked problems -> (problems, [], Map.empty)
                earningsMappings <- maybe (pure []) (fetchVerifiedEarningsMappings buckets) maybeConnection
                allPayItemRequirements <- maybe (pure []) fetchPayItemRequirements maybeConnection
                let bucketKeys = map (.localBucketKey) buckets
                    payItemRequirements = filter (\requirement -> requirement.requirementKey `elem` bucketKeys) allPayItemRequirements
                maybeCalendar <- fetchRequestPayrollCalendar request maybeConnection
                maybePayRun <- case (maybeConnection, request.readinessXeroPayRunId) of
                    (Just connection, Just payRunId) -> query @XeroPayRun
                        |> filterWhere (#venueId, unpackId request.readinessVenueId)
                        |> filterWhere (#xeroConnectionId, unpackId connection.id)
                        |> filterWhere (#xeroPayRunId, payRunId)
                        |> fetchOneOrNothing
                    _ -> pure Nothing
                maybeAccountCodeSelection <- maybe (pure Nothing) fetchVerifiedPayItemAccountCodeSelection maybeConnection
                let blockers =
                        concat
                            [ selectionBlockers
                            , connectionBlockers maybeConnection
                            , referenceSyncBlockers now maybeConnection
                            , calendarBlockers request maybeCalendar maybePayRun
                            , entryBlockers entries
                            , xeroWageFailureBlockers wageSourceResult
                            , singleRateAwardBlockers singleRateEntryIds
                            , publicationBucketBlockers bucketProblems
                            , earningsMappingBlockers bucketEntryIdsByKey buckets earningsMappings payItemRequirements
                            , payItemRequirementBlockers bucketEntryIdsByKey earningsMappings payItemRequirements maybeAccountCodeSelection
                            , duplicateBlockers request entries staffMappings (withoutBepisApproved bepisApprovedTimesheetIds request.readinessRemoteTimesheets)
                            ]
                    warnings =
                        concat
                            [ entryWarnings entries
                            , previousConnectionImportedEntryWarnings previousConnectionEntryIds
                            , staffMappingWarnings entries staffMappings
                            , duplicateWarnings request entries staffMappings request.readinessRemoteTimesheets
                            ]
                pure $ Right XeroTimesheetReadiness
                    { xeroTimesheetReady = null blockers
                    , xeroReadinessPeriodStart = request.readinessPeriodStart
                    , xeroReadinessPeriodEnd = request.readinessPeriodEnd
                    , xeroReadinessBlockers = blockers
                    , xeroReadinessWarnings = warnings
                    , xeroReadinessStaffCount = length includedStaffIds
                    , xeroReadinessEntryCount = length approvedEntries
                    , xeroReadinessPayBucketCount = length buckets
                    }

publicationBucketBlockers :: [XeroBucketProblem] -> [XeroReadinessBlocker]
publicationBucketBlockers = map blockerForProblem
  where
    blockerForProblem problem =
        (blockerWith "wage_publication_failed" (bucketErrorSafeMessage problem.xeroBucketProblemCause))
            { xeroBlockerTimesheetEntryId = Just problem.xeroBucketProblemEntryId
            , xeroBlockerActionHint = Just "Correct and reapprove this timesheet before preparing payroll."
            }

xeroWageFailureBlockers :: Either [WageEntryFailure] calculations -> [XeroReadinessBlocker]
xeroWageFailureBlockers (Right _) = []
xeroWageFailureBlockers (Left failures) = map blocker failures
  where
    blocker failure =
        XeroReadinessBlockerDetail
            { xeroBlockerCode = "wage_source_policy"
            , xeroBlockerSeverity = XeroReadinessBlocker
            , xeroBlockerMessage = renderWageEntryFailure failure
            , xeroBlockerAffectedStaffId = Nothing
            , xeroBlockerTimesheetEntryId = Just (failureEntryId failure)
            , xeroBlockerLocalBucketKey = Nothing
            , xeroBlockerXeroObjectId = Nothing
            , xeroBlockerActionHint = Just "Refresh authoritative wage sources or correct the entry before payroll."
            }
    failureEntryId = \case
        WageCalculationFailed entryId _ -> entryId
        WageSourcesBlocked entryId _    -> entryId

fetchActiveXeroConnection :: (?modelContext :: ModelContext) => Id Venue -> IO (Maybe XeroConnection)
fetchActiveXeroConnection venueId =
    query @XeroConnection
        |> filterWhere (#venueId, unpackId venueId)
        |> filterWhere (#connectionStatus, "active" :: Text)
        |> orderByDesc #connectedAt
        |> fetchOneOrNothing

fetchVerifiedStaffMappings :: (?modelContext :: ModelContext) => [UUID] -> XeroConnection -> IO [XeroStaffMapping]
fetchVerifiedStaffMappings staffIds connection =
    query @XeroStaffMapping
        |> filterWhere (#xeroConnectionId, unpackId connection.id)
        |> filterWhereIn (#staffId, staffIds)
        |> filterWhere (#mappingStatus, XeroStaffMappingStatusEnumVerified)
        |> fetch

fetchMappedXeroEmployees :: (?modelContext :: ModelContext) => [XeroStaffMapping] -> XeroConnection -> IO [XeroEmployee]
fetchMappedXeroEmployees mappings connection =
    query @XeroEmployee
        |> filterWhere (#xeroConnectionId, unpackId connection.id)
        |> filterWhereIn (#xeroEmployeeId, List.nub (mapMaybe (.xeroEmployeeId) mappings))
        |> filterWhere (#providerAvailable, True)
        |> fetch

fetchNotPaidStaffMappingIds :: (?modelContext :: ModelContext) => XeroConnection -> IO [UUID]
fetchNotPaidStaffMappingIds connection = do
    mappings <-
        query @XeroStaffMapping
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> filterWhere (#mappingStatus, NotApplicable)
            |> fetch
    pure (map (.staffId) (filter (isJust . (.updatedByUserId)) mappings))

fetchVerifiedEarningsMappings :: (?modelContext :: ModelContext) => [XeroLocalEarningsBucket] -> XeroConnection -> IO [XeroEarningsRateMapping]
fetchVerifiedEarningsMappings buckets connection =
    query @XeroEarningsRateMapping
        |> filterWhere (#xeroConnectionId, unpackId connection.id)
        |> filterWhereIn (#localBucketKey, map (.localBucketKey) buckets)
        |> filterWhere (#mappingStatus, XeroEarningsRateMappingStatusEnumVerified)
        |> fetch

fetchPayItemRequirements :: (?modelContext :: ModelContext) => XeroConnection -> IO [XeroPayItemRequirementRecord]
fetchPayItemRequirements connection =
    query @XeroPayItemRequirementRecord
        |> filterWhere (#xeroConnectionId, unpackId connection.id)
        |> fetch

fetchRequestPayrollCalendar :: (?modelContext :: ModelContext) => XeroTimesheetReadinessRequest -> Maybe XeroConnection -> IO (Maybe XeroPayrollCalendar)
fetchRequestPayrollCalendar request maybeConnection =
    case (request.readinessPayrollCalendarId, maybeConnection) of
        (Just calendarId, Just connection) ->
            query @XeroPayrollCalendar
                |> filterWhere (#venueId, unpackId request.readinessVenueId)
                |> filterWhere (#xeroConnectionId, unpackId connection.id)
                |> filterWhere (#xeroPayrollCalendarId, calendarId)
                |> filterWhere (#providerAvailable, True)
                |> fetchOneOrNothing
        _ -> pure Nothing

fetchVerifiedPayItemAccountCodeSelection :: (?modelContext :: ModelContext) => XeroConnection -> IO (Maybe XeroPayItemAccountCodeSelection)
fetchVerifiedPayItemAccountCodeSelection connection =
    query @XeroPayItemAccountCodeSelection
        |> filterWhere (#xeroConnectionId, unpackId connection.id)
        |> filterWhere (#selectionStatus, XeroPayItemAccountCodeSelectionStatusEnumVerified)
        |> fetchOneOrNothing


connectionBlockers :: Maybe XeroConnection -> [XeroReadinessBlocker]
connectionBlockers Nothing = [blocker "no_active_xero_connection" "Connect Xero before preparing payroll timesheets."]
connectionBlockers (Just connection)
    | connection.connectionStatus /= "active" =
        [blocker "xero_connection_not_active" "Reconnect Xero before preparing payroll timesheets."]
    | otherwise = []

referenceSyncBlockers :: UTCTime -> Maybe XeroConnection -> [XeroReadinessBlocker]
referenceSyncBlockers _ Nothing = [blocker "missing_reference_sync" "Connect Xero and wait for trusted reference data before preparing timesheets."]
referenceSyncBlockers now (Just connection) =
    case connection.lastSyncAt of
        Nothing -> [blocker "missing_reference_sync" "Wait for the initial Xero reference sync before preparing timesheets."]
        Just lastSyncAt
            | diffUTCTime now lastSyncAt < xeroReferenceSnapshotMaxAge -> []
            | otherwise -> [blocker "stale_reference_snapshot" "Xero reference data is out of date and could not be refreshed. Contact support before preparing timesheets."]

calendarBlockers :: XeroTimesheetReadinessRequest -> Maybe XeroPayrollCalendar -> Maybe XeroPayRun -> [XeroReadinessBlocker]
calendarBlockers request maybeCalendar maybePayRun =
    case (request.readinessPayrollCalendarId, maybeCalendar) of
        (Nothing, _) -> [blocker "missing_payroll_calendar_selection" "Select a Xero payroll calendar period."]
        (_, Nothing) -> [blocker "missing_selected_payroll_calendar" "The selected Xero payroll calendar has not been synced."]
        (_, Just calendar) -> selectedCalendarBlockers request calendar maybePayRun

selectedCalendarBlockers :: XeroTimesheetReadinessRequest -> XeroPayrollCalendar -> Maybe XeroPayRun -> [XeroReadinessBlocker]
selectedCalendarBlockers request calendar maybePayRun =
    let expectedKey = calendar.xeroPayrollCalendarId <> ":" <> tshow request.readinessPeriodStart <> ":" <> tshow request.readinessPeriodEnd
        keyBlockers =
            case request.readinessSelectedPeriodKey of
                Just selectedKey | selectedKey /= expectedKey ->
                    [ (blockerWith
                        "selected_period_key_mismatch"
                        "The selected Xero period key does not match the selected payroll calendar and dates. Choose the period again."
                      )
                        { xeroBlockerXeroObjectId = Just calendar.xeroPayrollCalendarId }
                    ]
                _ -> []
     in keyBlockers <> case maybePayRun of
            Just payRun
                | fmap Text.toUpper payRun.payRunStatus == Just "DRAFT"
                , payRun.xeroPayrollCalendarId == calendar.xeroPayrollCalendarId
                , payRun.payPeriodStart == request.readinessPeriodStart
                , payRun.payPeriodEnd == request.readinessPeriodEnd
                , payRun.payPeriodStart <= payRun.payPeriodEnd -> []
            _ -> [blocker "missing_draft_pay_run" "Choose a current draft pay run in Xero before submitting timesheets."]

employeePayrollCalendarSkippedStaffIds :: XeroTimesheetReadinessRequest -> [TimesheetEntry] -> [XeroStaffMapping] -> [XeroEmployee] -> [UUID]
employeePayrollCalendarSkippedStaffIds request approvedEntries mappings xeroEmployees =
    case request.readinessPayrollCalendarId of
        Nothing -> []
        Just selectedCalendarId ->
            includedStaffIds
                |> mapMaybe (staffSkippedForCalendar selectedCalendarId)
                |> List.nub
    where
        includedStaffIds = List.nub (map (.staffId) approvedEntries)
        staffSkippedForCalendar selectedCalendarId staffId = do
            employeeId <- List.find (mappingMatchesStaff staffId) mappings >>= (.xeroEmployeeId)
            employee <- List.find (\candidate -> candidate.xeroEmployeeId == employeeId) xeroEmployees
            guard (xeroEmployeePayrollCalendarId employee /= Just selectedCalendarId)
            Just staffId
        mappingMatchesStaff staffId mapping =
            mapping.staffId == staffId && isJust mapping.xeroEmployeeId

xeroEmployeePayrollCalendarId :: XeroEmployee -> Maybe Text
xeroEmployeePayrollCalendarId employee =
    join $ AesonTypes.parseMaybe parser employee.rawPayload
    where
        parser = AesonTypes.withObject "Xero employee" \object ->
            (object AesonTypes..:? "PayrollCalendarID") <|> (object AesonTypes..:? "payrollCalendarID") <|> (object AesonTypes..:? "payrollCalendarId")

-- | Award entries sealed as @hospitality-award-v1@ route to dated items that
-- accrue no leave. Preparation re-approves them as v2 through the audited
-- approval-repair path; mixed-version submissions are unsupported.
fetchSingleRateAwardEntryIds :: (?modelContext :: ModelContext) => [TimesheetEntry] -> IO [UUID]
fetchSingleRateAwardEntryIds [] = pure []
fetchSingleRateAwardEntryIds entries = do
    loaded <- loadApprovedTimesheetPayCalculations entries
    pure
        [ unpackId entry.id
        | entry <- entries
        , Just (Right (Just calculation)) <- [Map.lookup (unpackId entry.id) loaded]
        , awardBreakdownForVersion calculation.calculationVersion == Just SingleRateBreakdown
        , any ((== HospitalityAward) . (.calculationSource)) calculation.earningsComponents
        ]

singleRateAwardBlockers :: [UUID] -> [XeroReadinessBlocker]
singleRateAwardBlockers entryIds =
    [ (blockerWith "award_breakdown_outdated" "This approved timesheet uses the previous pay breakdown and must be re-approved before Xero submission.")
        { xeroBlockerTimesheetEntryId = Just entryId
        , xeroBlockerActionHint = Just "Preparation re-approves it automatically; if this remains, correct and reapprove the timesheet."
        }
    | entryId <- entryIds
    ]

fetchPreviousConnectionImportedEntryIds ::
    (?modelContext :: ModelContext) =>
    XeroConnection ->
    [TimesheetEntry] ->
    IO [UUID]
fetchPreviousConnectionImportedEntryIds _ [] = pure []
fetchPreviousConnectionImportedEntryIds connection entries = do
    currentConnectionItems <-
        query @XeroImportedPayItem
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> fetch
    loadedCalculations <- loadApprovedTimesheetPayCalculations entries
    let currentItemIds = map (tshow . unpackId . (.id)) currentConnectionItems
    pure
        [ unpackId entry.id
        | entry <- entries
        , entryUsesPreviousConnectionImportedItem currentItemIds loadedCalculations entry
        ]

entryUsesPreviousConnectionImportedItem ::
    [Text] ->
    Map.Map UUID (Either Text (Maybe WageCalculation)) ->
    TimesheetEntry ->
    Bool
entryUsesPreviousConnectionImportedItem currentItemIds loadedCalculations entry =
    case Map.lookup (unpackId entry.id) loadedCalculations of
        Just (Right (Just calculation)) -> any usesPreviousConnection calculation.earningsComponents
        _ -> False
  where
    usesPreviousConnection component =
        case component.sourceCondition of
            ImportedFlatRateCondition itemId -> itemId `notElem` currentItemIds
            _                                -> False

previousConnectionImportedEntryWarnings :: [UUID] -> [XeroReadinessBlocker]
previousConnectionImportedEntryWarnings [] = []
previousConnectionImportedEntryWarnings entryIds =
    [ ( blockerWith
            "imported_pay_item_previous_connection"
            ( tshow (length entryIds)
                <> " approved timesheet entr"
                <> (if length entryIds == 1 then "y uses" else "ies use")
                <> " an imported pay item from a previous Xero connection and will be excluded from Xero submission."
            )
      )
        { xeroBlockerSeverity = XeroReadinessWarning
        , xeroBlockerActionHint = Just "Import and assign a pay item from the current Xero connection, then correct and reapprove the affected timesheets to include them."
        }
    ]

entryBlockers :: [TimesheetEntry] -> [XeroReadinessBlocker]
entryBlockers [] = [blocker "missing_approved_entries" "There are no timesheet entries in the selected period."]
entryBlockers entries =
    [ blocker "missing_approved_entries" "There are no approved timesheet entries in the selected period."
    | not (any (.isApproved) entries)
    ]

entryWarnings :: [TimesheetEntry] -> [XeroReadinessBlocker]
entryWarnings entries =
    [ (blockerWith "entry_not_approved" "Unapproved entries remain in the pay period.")
        { xeroBlockerSeverity = XeroReadinessWarning
        }
    | not (all (.isApproved) entries)
    ]

staffMappingWarnings :: [TimesheetEntry] -> [XeroStaffMapping] -> [XeroReadinessBlocker]
staffMappingWarnings entries mappings =
    [ (blockerWith "staff_mapping_not_verified" "Every approved staff member must be matched.")
        { xeroBlockerSeverity = XeroReadinessWarning
        }
    | any missingVerifiedMapping approvedStaffIds
    ]
    where
        approvedEntries = approvedSubmittableEntries entries
        approvedStaffIds = List.nub (map (.staffId) approvedEntries)
        missingVerifiedMapping staffId =
            not (any (\mapping -> mapping.staffId == staffId && isJust mapping.xeroEmployeeId) mappings)

earningsMappingBlockers :: Map.Map Text [UUID] -> [XeroLocalEarningsBucket] -> [XeroEarningsRateMapping] -> [XeroPayItemRequirementRecord] -> [XeroReadinessBlocker]
earningsMappingBlockers bucketEntryIdsByKey buckets mappings requirements =
    buckets
        |> concatMap \bucket ->
            if Text.isPrefixOf "xero:imported-pay-item:" bucket.localBucketKey || bucketHasMapping bucket || bucketHasReadyRequirement bucket
                then []
                else blockersForBucketEntries bucketEntryIdsByKey bucket.localBucketKey
                    ( blockerWith
                        "earnings_mapping_not_verified"
                        (unmappedPayBucketMessage bucket (bucketRequirement bucket))
                    )
                        { xeroBlockerLocalBucketKey = Just bucket.localBucketKey
                        , xeroBlockerActionHint = Just (unmappedPayBucketHint (bucketRequirement bucket))
                        }
    where
        bucketRequirement bucket =
            List.find (\record -> record.requirementKey == bucket.localBucketKey) requirements
        bucketHasMapping bucket =
            any (\mapping -> mapping.localBucketKey == bucket.localBucketKey && isJust mapping.xeroEarningsRateId) mappings
        bucketHasReadyRequirement bucket =
            any
                (\record ->
                    record.requirementKey == bucket.localBucketKey
                        && not (xeroPayItemRequirementIsIgnored record.requirementStatus)
                )
                requirements

-- | Name the unmapped bucket and why it is unmapped; the generic rule alone
-- gives operators no way to find the offending pay item. A requirement that
-- reaches this blocker is necessarily ignored (usable ones are handled by
-- 'payItemRequirementBlockers').
unmappedPayBucketMessage :: XeroLocalEarningsBucket -> Maybe XeroPayItemRequirementRecord -> Text
unmappedPayBucketMessage bucket = \case
    Just record ->
        "Pay item \"" <> record.displayName <> "\" is ignored for this Xero connection, so approved hours in it have no Xero pay item."
    Nothing ->
        "No Xero pay item has been proposed for pay bucket " <> bucket.localBucketKey <> " on the current Xero connection."

unmappedPayBucketHint :: Maybe XeroPayItemRequirementRecord -> Text
unmappedPayBucketHint = \case
    Just _ ->
        "Stop ignoring this pay item, then match or create it in Xero, or assign an imported Xero pay item to the affected shifts."
    Nothing ->
        "The approved timesheets were sealed against an Award rate, classification or employment basis that no current pay item covers. Check the affected staff's Award classification and employment basis and that the rate is still active, or correct and reapprove the timesheets, then prepare them again."

payItemRequirementBlockers :: Map.Map Text [UUID] -> [XeroEarningsRateMapping] -> [XeroPayItemRequirementRecord] -> Maybe XeroPayItemAccountCodeSelection -> [XeroReadinessBlocker]
payItemRequirementBlockers bucketEntryIdsByKey earningsMappings requirements maybeAccountCodeSelection =
    accountCodeBlockers <> requirementBlockers
    where
        activeRequirements = filter (\record -> not (xeroPayItemRequirementIsIgnored record.requirementStatus) && not (requirementHasImportedMapping record)) requirements
        proposedRequirements = filter (\record -> xeroPayItemRequirementIsProposed record.requirementStatus) activeRequirements
        accountCodeReady =
            maybe False (\selection -> xeroAccountCodeSelectionIsVerified selection.selectionStatus && maybe False (not . Text.null . Text.strip) selection.accountCode) maybeAccountCodeSelection
        accountCodeBlockers =
            [ blocker "missing_pay_item_account_code" "Select a Xero pay item account code before creating proposed managed pay items."
            | not (null proposedRequirements || accountCodeReady)
            ]
        requirementBlockers =
            activeRequirements
                |> concatMap \record ->
                    if xeroPayItemRequirementIsUsable record.requirementStatus
                        then []
                        else blockersForBucketEntries bucketEntryIdsByKey record.requirementKey
                            ( blockerWith
                                "managed_pay_item_not_ready"
                                "Managed Xero pay item requirements must be matched or created before timesheet readiness."
                            )
                                { xeroBlockerLocalBucketKey = Just record.requirementKey
                                , xeroBlockerXeroObjectId = record.xeroEarningsRateId
                                }
        requirementHasImportedMapping record =
            any
                (\mapping -> mapping.localBucketKey == record.requirementKey && isJust mapping.xeroEarningsRateId)
                earningsMappings

blockersForBucketEntries :: Map.Map Text [UUID] -> Text -> XeroReadinessBlocker -> [XeroReadinessBlocker]
blockersForBucketEntries entryIdsByKey bucketKey baseBlocker =
    case Map.findWithDefault [] bucketKey entryIdsByKey of
        [] -> [baseBlocker]
        entryIds -> map (\entryId -> baseBlocker { xeroBlockerTimesheetEntryId = Just entryId }) entryIds

withoutBepisApproved :: [Text] -> [XeroTimesheetRef] -> [XeroTimesheetRef]
withoutBepisApproved bepisApproved =
    filter \remote -> not (maybe False (`elem` bepisApproved) remote.xeroTimesheetId && maybe False xeroTimesheetStatusIsApproved remote.xeroTimesheetStatus)

-- | Xero timesheet ids for this venue and period whose latest submission
-- recorded them as Approved, i.e. approved by Bepis itself.
fetchBepisApprovedXeroTimesheetIds :: (?modelContext :: ModelContext) => XeroTimesheetReadinessRequest -> IO [Text]
fetchBepisApprovedXeroTimesheetIds request =
    query @XeroTimesheetSubmission
        |> filterWhere (#venueId, unpackId request.readinessVenueId)
        |> filterWhere (#payPeriodStart, request.readinessPeriodStart)
        |> filterWhere (#payPeriodEnd, request.readinessPeriodEnd)
        |> filterWhere (#status, XeroTimesheetSubmissionStatusEnumSubmitted)
        |> fetch
        |> fmap (mapMaybe \submission -> if maybe False xeroTimesheetStatusIsApproved submission.xeroTimesheetStatus then submission.xeroTimesheetId else Nothing)

duplicateBlockers :: XeroTimesheetReadinessRequest -> [TimesheetEntry] -> [XeroStaffMapping] -> [XeroTimesheetRef] -> [XeroReadinessBlocker]
duplicateBlockers request entries mappings remoteTimesheets =
    matchingRemoteTimesheets request entries mappings remoteTimesheets
        |> filter (not . isUpdatableDraftTimesheet)
        |> map \remote ->
            (blockerWith
                "existing_xero_timesheet"
                "Xero already has a non-editable timesheet for this employee and period. Bepis cannot replace processed timesheets, even with another draft pay run. Use a custom workbook containing the Xero pay-items sheet for manual entry in Xero."
            )
                { xeroBlockerXeroObjectId = remote.xeroTimesheetId }

duplicateWarnings :: XeroTimesheetReadinessRequest -> [TimesheetEntry] -> [XeroStaffMapping] -> [XeroTimesheetRef] -> [XeroReadinessBlocker]
duplicateWarnings request entries mappings remoteTimesheets =
    matchingRemoteTimesheets request entries mappings remoteTimesheets
        |> filter isUpdatableDraftTimesheet
        |> map \remote ->
            (blockerWith
                "existing_xero_draft_timesheet"
                "Existing Xero draft timesheet will be updated."
            )
                { xeroBlockerSeverity = XeroReadinessWarning
                , xeroBlockerXeroObjectId = remote.xeroTimesheetId
                }

isUpdatableDraftTimesheet :: XeroTimesheetRef -> Bool
isUpdatableDraftTimesheet remote =
    isJust remote.xeroTimesheetId
        && maybe False ((== "draft") . Text.toCaseFold) remote.xeroTimesheetStatus

matchingRemoteTimesheets :: XeroTimesheetReadinessRequest -> [TimesheetEntry] -> [XeroStaffMapping] -> [XeroTimesheetRef] -> [XeroTimesheetRef]
matchingRemoteTimesheets request entries mappings remoteTimesheets =
    let includedStaffIds =
            approvedSubmittableEntries entries
                |> filter (not . staffIsSkipped request.readinessSkippedStaffIds . (.staffId))
                |> map (.staffId)
                |> List.nub
        mappedEmployeeIds =
            mappings
                |> filter (\mapping -> mapping.staffId `elem` includedStaffIds)
                |> mapMaybe (.xeroEmployeeId)
     in remoteTimesheets
            |> filter \remote ->
                remote.xeroTimesheetStartDate == request.readinessPeriodStart
                    && remote.xeroTimesheetEndDate == request.readinessPeriodEnd
                    && remote.xeroTimesheetEmployeeId `elem` mappedEmployeeIds

approvedSubmittableEntries :: [TimesheetEntry] -> [TimesheetEntry]
approvedSubmittableEntries =
    filter \entry -> entry.isApproved && isNothing entry.deletedAt

staffIsSkipped :: [UUID] -> UUID -> Bool
staffIsSkipped skippedStaffIds staffId =
    staffId `elem` skippedStaffIds

blocker :: Text -> Text -> XeroReadinessBlocker
blocker = blockerWith

blockerWith :: Text -> Text -> XeroReadinessBlocker
blockerWith code message =
    XeroReadinessBlockerDetail
        { xeroBlockerCode = code
        , xeroBlockerSeverity = XeroReadinessBlocker
        , xeroBlockerMessage = message
        , xeroBlockerAffectedStaffId = Nothing
        , xeroBlockerTimesheetEntryId = Nothing
        , xeroBlockerLocalBucketKey = Nothing
        , xeroBlockerXeroObjectId = Nothing
        , xeroBlockerActionHint = Nothing
        }

readinessBlockerCodes :: XeroTimesheetReadiness -> [Text]
readinessBlockerCodes readiness =
    map (.xeroBlockerCode) readiness.xeroReadinessBlockers
