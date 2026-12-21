{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Pure reconciliation decisions for one Xero employee and exact pay period.
-- Callers own database/provider reads and must scope the supplied remote references.
module Application.Xero.Timesheets.Reconciliation
    ( ExistingXeroTimesheetSubmission (..)
    , XeroTimesheetReconciliationDecision (..)
    , reconcileXeroTimesheet
    , reconcileXeroTimesheetAllowingReopen
    , xeroTimesheetStatusIsApproved
    ) where

import Application.Helper.Xero.Types (XeroTimesheetRef (..))
import Application.Xero.WorkflowState (xeroSubmissionIsInProgress,
                                       xeroSubmissionIsSubmitted)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Generated.Types
import IHP.Prelude

data ExistingXeroTimesheetSubmission = ExistingXeroTimesheetSubmission
    { existingSubmissionStatus          :: !XeroTimesheetSubmissionStatusEnum
    , existingSubmissionTimesheetId     :: !(Maybe Text)
    , existingSubmissionTimesheetStatus :: !(Maybe Text)
    }
    deriving (Eq, Show)

data XeroTimesheetReconciliationDecision
    = CreateXeroTimesheet
    | UpdateXeroDraft !Text
    -- | The timesheet is Approved because Bepis approved it (the latest
    -- submission recorded that id with an Approved status). Xero refuses to
    -- replace an Approved timesheet, so the write reverts it to Draft first,
    -- then replaces and approves it again. A timesheet approved by hand in
    -- Xero is never reopened: its submission still records Draft.
    | ReopenBepisApprovedXeroTimesheet !Text
    | ReplaceMissingXeroDraft !Text
    | XeroSubmissionInProgress
    | BlockXeroNonDraft !Text !Text
    | BlockDistinctXeroTimesheets ![Text]
    | BlockUnknownXeroStatus !Text !(Maybe Text)
    | BlockMissingXeroTimesheetId !(Maybe Text)
    deriving (Eq, Show)

-- | Never reopens an Approved timesheet: venues not switched on, and
-- recovery that reconciles without local history.
reconcileXeroTimesheet ::
    Maybe ExistingXeroTimesheetSubmission ->
    [XeroTimesheetRef] ->
    XeroTimesheetReconciliationDecision
reconcileXeroTimesheet = reconcileWith False

-- | Switched-on venues submit as Approved, so a timesheet Bepis itself
-- approved is reopened (reverted, replaced and approved again).
reconcileXeroTimesheetAllowingReopen ::
    Maybe ExistingXeroTimesheetSubmission ->
    [XeroTimesheetRef] ->
    XeroTimesheetReconciliationDecision
reconcileXeroTimesheetAllowingReopen = reconcileWith True

reconcileWith ::
    Bool ->
    Maybe ExistingXeroTimesheetSubmission ->
    [XeroTimesheetRef] ->
    XeroTimesheetReconciliationDecision
reconcileWith _ (Just local) _
    | xeroSubmissionIsInProgress local.existingSubmissionStatus = XeroSubmissionInProgress
reconcileWith allowReopen local remoteReferences =
    case List.find (isNothing . (.xeroTimesheetId)) remoteReferences of
        Just remoteReference -> BlockMissingXeroTimesheetId remoteReference.xeroTimesheetStatus
        Nothing -> reconcileIdentifiedRemoteTimesheets allowReopen local (groupRemoteStatuses remoteReferences)

reconcileIdentifiedRemoteTimesheets ::
    Bool ->
    Maybe ExistingXeroTimesheetSubmission ->
    Map Text (Maybe Text) ->
    XeroTimesheetReconciliationDecision
reconcileIdentifiedRemoteTimesheets allowReopen local groupedStatuses =
    case Map.toAscList groupedStatuses of
        [] -> decisionWhenRemoteMissing local
        [(timesheetId, Just status)]
            | allowReopen
            , xeroTimesheetStatusIsApproved status
            , Just previous <- local
            , bepisApproved previous timesheetId -> ReopenBepisApprovedXeroTimesheet timesheetId
        [(timesheetId, status)] -> decisionForOneRemote timesheetId status
        distinctTimesheets -> BlockDistinctXeroTimesheets (map fst distinctTimesheets)

bepisApproved :: ExistingXeroTimesheetSubmission -> Text -> Bool
bepisApproved previous timesheetId =
    xeroSubmissionIsSubmitted previous.existingSubmissionStatus
        && previous.existingSubmissionTimesheetId == Just timesheetId
        && maybe False xeroTimesheetStatusIsApproved previous.existingSubmissionTimesheetStatus

xeroTimesheetStatusIsApproved :: Text -> Bool
xeroTimesheetStatusIsApproved = statusEquals "APPROVED"

decisionWhenRemoteMissing :: Maybe ExistingXeroTimesheetSubmission -> XeroTimesheetReconciliationDecision
decisionWhenRemoteMissing (Just local)
    | xeroSubmissionIsSubmitted local.existingSubmissionStatus =
        case local.existingSubmissionTimesheetId of
            Just priorTimesheetId -> decisionForMissingPriorTimesheet priorTimesheetId local.existingSubmissionTimesheetStatus
            Nothing -> BlockMissingXeroTimesheetId local.existingSubmissionTimesheetStatus
decisionWhenRemoteMissing _ = CreateXeroTimesheet

decisionForMissingPriorTimesheet :: Text -> Maybe Text -> XeroTimesheetReconciliationDecision
decisionForMissingPriorTimesheet = decisionForProviderStatus ReplaceMissingXeroDraft

decisionForOneRemote :: Text -> Maybe Text -> XeroTimesheetReconciliationDecision
decisionForOneRemote = decisionForProviderStatus UpdateXeroDraft

decisionForProviderStatus ::
    (Text -> XeroTimesheetReconciliationDecision) ->
    Text ->
    Maybe Text ->
    XeroTimesheetReconciliationDecision
decisionForProviderStatus _ timesheetId Nothing = BlockUnknownXeroStatus timesheetId Nothing
decisionForProviderStatus draftDecision timesheetId (Just status)
    | statusEquals "DRAFT" status = draftDecision timesheetId
    | isKnownNonDraftStatus status = BlockXeroNonDraft timesheetId status
    | otherwise = BlockUnknownXeroStatus timesheetId (Just status)

-- | Payroll AU v1 reports APPROVED, PROCESSED, REJECTED and REQUESTED. The
-- v2 timesheet reads the application already uses report Draft, Approved and
-- Completed; Completed is v2's name for a timesheet in a posted pay run.
isKnownNonDraftStatus :: Text -> Bool
isKnownNonDraftStatus status =
    any (`statusEquals` status) ["APPROVED", "PROCESSED", "REJECTED", "REQUESTED", "COMPLETED"]

statusEquals :: Text -> Text -> Bool
statusEquals expected actual = Text.toCaseFold expected == Text.toCaseFold actual

canonicalRemoteStatus :: Maybe Text -> Maybe Text -> Maybe Text
canonicalRemoteStatus left right =
    if remoteStatusPriority left <= remoteStatusPriority right then left else right

remoteStatusPriority :: Maybe Text -> (Int, Text)
remoteStatusPriority Nothing = (1, "")
remoteStatusPriority (Just status)
    | statusEquals "DRAFT" status = (3, status)
    | isKnownNonDraftStatus status = (2, status)
    | otherwise = (0, status)

groupRemoteStatuses :: [XeroTimesheetRef] -> Map Text (Maybe Text)
groupRemoteStatuses =
    foldl'
        ( \grouped remoteReference ->
            case remoteReference.xeroTimesheetId of
                Nothing -> grouped
                Just timesheetId ->
                    Map.insertWith canonicalRemoteStatus timesheetId remoteReference.xeroTimesheetStatus grouped
        )
        Map.empty
