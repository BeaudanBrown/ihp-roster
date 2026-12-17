module Application.Xero.Incident
    ( reconcileXeroConnectionIncident
    , reconcileXeroConnectionIncidentInCurrentTransaction
    , reconcileXeroReferenceSyncIncident
    , reconcileXeroSubmissionIncident
    , reconcileXeroSubmissionIncidentInCurrentTransaction
    , XeroPayAdjustmentFinding (..)
    , xeroPayAdjustmentFindingCode
    , reconcileXeroPayAdjustmentIncident
    ) where

import Application.OperationalIncident.Reconciliation
import Application.OperationalIncident.Types
import Application.Xero.ReferenceCategory (xeroReferenceSyncCategoryLabel)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as AesonTypes
import Control.Monad (void)
import qualified Data.Aeson.Key as Key
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude

-- Exact trigger map:
-- * connection: persisted reauthorization_required only;
-- * reference sync: the retry policy's terminal/exhausted branch only;
-- * submission: persisted failed/blocked after the bounded write/reconciliation path.
-- Pending/transient work is intentionally silent. Submission recovery is tied to
-- that operation becoming submitted, skipped or superseded, never connection health.
reconcileXeroConnectionIncident :: (?modelContext :: ModelContext) => UTCTime -> XeroConnection -> IO ReconciliationResult
reconcileXeroConnectionIncident now connection =
    reconcileOperationalIncident (xeroConnectionObservation now connection)

reconcileXeroConnectionIncidentInCurrentTransaction :: (?modelContext :: ModelContext) => UTCTime -> XeroConnection -> IO ReconciliationResult
reconcileXeroConnectionIncidentInCurrentTransaction now connection =
    reconcileOperationalIncidentInCurrentTransaction (xeroConnectionObservation now connection)

xeroConnectionObservation :: UTCTime -> XeroConnection -> IncidentObservation
xeroConnectionObservation now connection =
    IncidentObservation
        { category = "xero_reauthorization_required"
        , scopeKey = venueScope connection.venueId
        , stableIdentity = tshow (unpackId connection.id)
        , affectedSource = "xero"
        , venueId = Just connection.venueId
        , observedAt = now
        , isActive = connection.connectionStatus == "reauthorization_required"
        , severity = IncidentCritical
        , impactKey = "xero_connection_requires_reauthorization"
        , impactRank = 2
        , symptomCodes = ["reauthorization_required" | connection.connectionStatus == "reauthorization_required"]
        , safeMetadata = Aeson.object
            [ "connectionId" Aeson..= unpackId connection.id
            , "requiredAction" Aeson..= ("reconnect_xero" :: Text)
            ]
        }

reconcileXeroReferenceSyncIncident :: (?modelContext :: ModelContext) => UTCTime -> XeroConnection -> Set.Set XeroReferenceSyncCategoryEnum -> IO ReconciliationResult
reconcileXeroReferenceSyncIncident now connection failedCategories = withTransaction do
    existing <-
        query @OperationalIncident
            |> filterWhere (#category, "xero_reference_sync_exhausted" :: Text)
            |> filterWhere (#scopeKey, venueScope connection.venueId)
            |> filterWhere (#stableIdentity, tshow (unpackId connection.id))
            |> fetchOneOrNothing
    let priorCategories = maybe Set.empty (referenceCategoriesFromMetadata . (.safeMetadata)) existing
        affectedCategories = if Set.null failedCategories then Set.empty else priorCategories <> failedCategories
        categoryLabels = map xeroReferenceSyncCategoryLabel (Set.toAscList affectedCategories)
    reconcileOperationalIncidentInCurrentTransaction
        IncidentObservation
            { category = "xero_reference_sync_exhausted"
            , scopeKey = venueScope connection.venueId
            , stableIdentity = tshow (unpackId connection.id)
            , affectedSource = "xero"
            , venueId = Just connection.venueId
            , observedAt = now
            , isActive = not (Set.null failedCategories)
            , severity = IncidentWarning
            , impactKey = "xero_reference_sync_requires_intervention:" <> Text.intercalate "," categoryLabels
            , impactRank = length categoryLabels
            , symptomCodes = ["reference_sync_retries_exhausted" | not (Set.null failedCategories)]
            , safeMetadata = Aeson.object
                [ "connectionId" Aeson..= unpackId connection.id
                , "affectedCategories" Aeson..= categoryLabels
                , "requiredAction" Aeson..= ("inspect_xero_reference_sync" :: Text)
                ]
            }

referenceCategoriesFromMetadata :: Aeson.Value -> Set.Set XeroReferenceSyncCategoryEnum
referenceCategoriesFromMetadata =
    Set.fromList
        . mapMaybe referenceCategoryFromLabel
        . fromMaybe []
        . AesonTypes.parseMaybe (Aeson.withObject "Xero reference incident metadata" (\object -> object Aeson..:? "affectedCategories" Aeson..!= []))

referenceCategoryFromLabel :: Text -> Maybe XeroReferenceSyncCategoryEnum
referenceCategoryFromLabel = \case
    "staff" -> Just XeroStaff
    "pay_items" -> Just PayItems
    "payroll_calendars" -> Just PayrollCalendars
    "accounts" -> Just Accounts
    _ -> Nothing

reconcileXeroSubmissionIncident :: (?modelContext :: ModelContext) => UTCTime -> XeroTimesheetSubmission -> IO ReconciliationResult
reconcileXeroSubmissionIncident now submission =
    reconcileOperationalIncident (xeroSubmissionObservation now submission)

reconcileXeroSubmissionIncidentInCurrentTransaction :: (?modelContext :: ModelContext) => UTCTime -> XeroTimesheetSubmission -> IO ReconciliationResult
reconcileXeroSubmissionIncidentInCurrentTransaction now submission =
    reconcileOperationalIncidentInCurrentTransaction (xeroSubmissionObservation now submission)

xeroSubmissionObservation :: UTCTime -> XeroTimesheetSubmission -> IncidentObservation
xeroSubmissionObservation now submission =
    let active = submission.status `elem` [XeroTimesheetSubmissionStatusEnumFailed, XeroTimesheetSubmissionStatusEnumBlocked]
        symptom = case submission.status of
            XeroTimesheetSubmissionStatusEnumFailed -> ["submission_retries_exhausted"]
            XeroTimesheetSubmissionStatusEnumBlocked -> ["submission_reconciliation_blocked"]
            _ -> []
     in IncidentObservation
            { category = "xero_submission_requires_intervention"
            , scopeKey = venueScope submission.venueId
            , stableIdentity = tshow (unpackId submission.id)
            , affectedSource = "xero"
            , venueId = Just submission.venueId
            , observedAt = now
            , isActive = active
            , severity = IncidentCritical
            , impactKey = "xero_submission_operation_requires_intervention"
            , impactRank = 2
            , symptomCodes = symptom
            , safeMetadata = Aeson.object
                [ "submissionId" Aeson..= unpackId submission.id
                , "attemptCount" Aeson..= submission.attemptCount
                , "requiredAction" Aeson..= ("check_xero_then_start_fresh_preparation" :: Text)
                ]
            }

-- | Situations in a v2 submission that need manual payroll correction
-- (ADR 0012). Never shown to venue users; super admins see the details on
-- the support page and receive an email naming only the venue, period and
-- finding count.
data XeroPayAdjustmentFinding
    = TemplateRateConflictFinding
    | WholeDayHigherDutiesFinding
    | ReapprovalTotalChangedFinding
    | TemplateWriteFailedFinding
    | PartTimeHoursWithoutLeaveFinding
    deriving (Eq, Ord, Show, Enum, Bounded)

xeroPayAdjustmentFindingCode :: XeroPayAdjustmentFinding -> Text
xeroPayAdjustmentFindingCode = \case
    TemplateRateConflictFinding -> "template_rate_conflict"
    WholeDayHigherDutiesFinding -> "award_22_1_whole_day_higher_duties"
    ReapprovalTotalChangedFinding -> "reapproval_total_changed"
    TemplateWriteFailedFinding -> "template_write_unconfirmed"
    PartTimeHoursWithoutLeaveFinding -> "part_time_hours_without_leave"

-- | One incident per submission run. Each run is a distinct identity, so a
-- later run never resolves or escalates an earlier one.
reconcileXeroPayAdjustmentIncident :: (?modelContext :: ModelContext) => UTCTime -> XeroSubmissionRun -> [(XeroPayAdjustmentFinding, Int)] -> IO ()
reconcileXeroPayAdjustmentIncident now run findings
    | totalFindings <= 0 = pure ()
    | otherwise =
        void $ reconcileOperationalIncident IncidentObservation
            { category = "xero_pay_adjustment"
            , scopeKey = venueScope run.venueId
            , stableIdentity = tshow (unpackId run.id)
            , affectedSource = "xero"
            , venueId = Just run.venueId
            , observedAt = now
            , isActive = True
            , severity = IncidentWarning
            , impactKey = "xero_pay_adjustment_required"
            , impactRank = 1
            , symptomCodes = map (xeroPayAdjustmentFindingCode . fst) positive
            , safeMetadata = Aeson.object
                [ "submissionRunId" Aeson..= unpackId run.id
                , "payPeriodStart" Aeson..= run.payPeriodStart
                , "payPeriodEnd" Aeson..= run.payPeriodEnd
                , "findingCount" Aeson..= totalFindings
                , "findingCounts" Aeson..= Aeson.object
                    [ (Key.fromText (xeroPayAdjustmentFindingCode finding), Aeson.toJSON count)
                    | (finding, count) <- positive
                    ]
                , "requiredAction" Aeson..= ("review_xero_pay_adjustments" :: Text)
                ]
            }
  where
    positive = Map.toAscList (Map.filter (> 0) (Map.fromListWith (+) findings))
    totalFindings = sum (map snd positive)

venueScope :: UUID -> Text
venueScope venueId = "venue:" <> tshow venueId
