module Web.LeaveRequests.Request
    ( LeaveResponseContext (..)
    , RequestedLeaveSubmission (..)
    , LeaveSubmissionResult (..)
    , LeaveReviewDecision (..)
    , LeaveReviewResult (..)
    , LeavePolicyConflicts (..)
    , StaffLeaveOrigin (..)
    , requestedLeaveReview
    , requestedLeaveResponseContext
    , requestedStaffLeaveOrigin
    , ensureLeaveProfileAccess
    , fetchDeletableLeaveRequest
    , submitRequestedLeave
    , submitRequestedStaffLeave
    ) where

import qualified Application.Helper.FrontendContract.Surface.LeaveRequests as Policy
import qualified Application.Helper.FrontendContract.Surface.LeaveRequests.Action as PolicyAction
import qualified Application.Helper.FrontendContract.Surface.Profile as ProfileSurface
import qualified Data.Function as Function
import qualified Application.Helper.FrontendContract.Surface.Profile.Action as ProfileAction
import Application.Helper.FrontendContract.Surface.Request (SurfaceRequestFieldError,
                                                            attachSurfaceRequestFieldErrors)
import qualified Application.Helper.FrontendContract.Surface.SelfServiceLeave as SelfServiceLeaveSurface
import qualified Application.Helper.FrontendContract.Surface.SelfServiceLeave.Action as SelfServiceLeaveAction
import Application.Helper.FrontendContract.Surface.Values (surfaceFieldValue)
import Data.Coerce (coerce)
import Web.Controller.Prelude
import Web.LeaveRequests.Mutations (LeaveReviewDecision (..),
                                    LeaveSubmissionResult (..),
                                    LeavePolicyConflicts (..), LeaveReviewResult (..),
                                    createApprovedLeaveRequest,
                                    reviewLeaveRequest, submitLeaveRequest)
import Web.LeaveRequests.SelfService (selfServiceLeaveFormFragmentId)

-- Response context is not authority: controllers invoke the existing access
-- policies before target lookup and parsing. Profile and Roster share one case.
-- Manager-created periods use their own route and 'StaffLeaveOrigin'.
data LeaveResponseContext
    = LeaveSelfServiceResponseContext
    deriving (Eq, Show)

-- | Where a manager submitted an unavailable period from. The page dialog and
-- Staff Edit share one action, mutation and policy flow.
data StaffLeaveOrigin
    = StaffLeaveFromPage
    | StaffLeaveFromStaffEdit
    deriving (Eq, Show)

data RequestedLeaveSubmission
    = LeaveSubmissionMissingStaff
    | LeaveSubmissionInvalid LeaveRequest
    | LeaveSubmissionEditDraft LeaveRequest
    | LeaveSubmissionFinished Staff LeaveRequest LeaveSubmissionResult

-- Preserve the valid draft beside the existing mutation result for blackout
-- feedback. Mutations alone own staff locks, overlap rejection and publication.
submitRequestedLeave :: (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => IO RequestedLeaveSubmission
submitRequestedLeave =
    fetchCurrentUserStaff >>= \case
        Nothing -> pure LeaveSubmissionMissingStaff
        Just staff ->
            submitLeaveDraft submitLeaveRequest staff $
                toDraft <$> SelfServiceLeaveAction.parseCreateSelfServiceLeaveRequestActionParams
  where
    toDraft fields = SurfaceLeaveRequest
        { surfaceLeaveStartDate = surfaceFieldValue @SelfServiceLeaveSurface.StartDate fields
        , surfaceLeaveEndDate = surfaceFieldValue @SelfServiceLeaveSurface.EndDate fields
        , surfaceLeaveNotes = surfaceFieldValue @SelfServiceLeaveSurface.Notes fields
        }

-- | A manager adding time for a staff member. The target is authorized before
-- any other field is parsed: a foreign or missing target is refused (or reported
-- missing) before malformed dates can reveal anything, preserving the
-- access-before-target-before-parse ordering.
submitRequestedStaffLeave :: (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => IO RequestedLeaveSubmission
submitRequestedStaffLeave =
    case paramOrNothing @(Id Staff) "staffId" of
        Nothing -> pure (LeaveSubmissionInvalid (attachSurfaceRequestFieldErrors missingStaffErrors blankDraft))
        Just staffId -> do
            staff <- fetch staffId
            ensureRecordInCurrentVenue staff.venueId
            submitLeaveDraft createApprovedLeaveRequest staff $
                toDraft <$> ProfileAction.parseCreateStaffLeaveRequestActionParams
  where
    blankDraft = newRecord @LeaveRequest |> set #venueId (unpackId currentVenueId)
    missingStaffErrors = case ProfileAction.parseCreateStaffLeaveRequestActionParams of
        Left errors -> errors
        Right _     -> []
    toDraft fields = SurfaceLeaveRequest
        { surfaceLeaveStartDate = surfaceFieldValue @ProfileSurface.StartDate fields
        , surfaceLeaveEndDate = surfaceFieldValue @ProfileSurface.EndDate fields
        , surfaceLeaveNotes = surfaceFieldValue @ProfileSurface.Notes fields
        }

submitLeaveDraft ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    (Maybe Text -> LeaveRequest -> IO LeaveSubmissionResult) ->
    Staff ->
    Either [SurfaceRequestFieldError] SurfaceLeaveRequest ->
    IO RequestedLeaveSubmission
submitLeaveDraft create staff parsed = do
    let baseLeaveRequest = newRecord @LeaveRequest
            |> set #venueId (unpackId currentVenueId)
            |> set #staffId (coerce staff.id)
            |> set #status LeaveRequestStatusEnumPending
    let leaveRequest = case parsed of
            Left errors -> attachSurfaceRequestFieldErrors errors baseLeaveRequest
            Right submitted -> buildLeaveRequestFromSurface submitted baseLeaveRequest
    leaveRequest |> ifValid \case
        Left invalid -> pure (LeaveSubmissionInvalid invalid)
        Right valid -> case requestedPolicyDecision of
            EditDraft -> pure (LeaveSubmissionEditDraft valid)
            InvalidDecision -> pure (LeaveSubmissionFinished staff valid LeaveSubmissionInvalidConfirmation)
            CheckPolicy token -> LeaveSubmissionFinished staff valid <$> create token valid

-- | The origin the typed manager action declared. An unparsable request has no
-- origin; callers fall back to the page, which is a harmless default because
-- the same failure already responds with the parse errors.
requestedStaffLeaveOrigin :: (?request :: Request) => StaffLeaveOrigin
requestedStaffLeaveOrigin = case ProfileAction.parseCreateStaffLeaveRequestActionParams of
    Right fields -> case surfaceFieldValue @ProfileSurface.OriginField fields of
        ProfileSurface.LeaveStaffOriginStaffEdit -> StaffLeaveFromStaffEdit
        ProfileSurface.LeaveStaffOriginPage      -> StaffLeaveFromPage
    Left _ -> StaffLeaveFromPage

data RequestedPolicyDecision = CheckPolicy (Maybe Text) | EditDraft | InvalidDecision

requestedPolicyDecision :: (?request :: Request) => RequestedPolicyDecision
requestedPolicyDecision
    | not PolicyAction.resolveLeavePolicyActionParamsPresent = CheckPolicy Nothing
    | otherwise = case PolicyAction.parseResolveLeavePolicyActionParams of
        Left _ -> InvalidDecision
        Right fields
            | surfaceFieldValue @Policy.ReturnToEdit fields -> EditDraft
            | otherwise -> CheckPolicy (Just (surfaceFieldValue @Policy.PolicyToken fields))

requestedLeaveReview :: (?context :: ControllerContext, ?request :: Request, ?modelContext :: ModelContext) => LeaveReviewDecision -> LeaveRequest -> IO LeaveReviewResult
requestedLeaveReview decision leaveRequest = case requestedPolicyDecision of
    CheckPolicy token -> reviewLeaveRequest token decision leaveRequest
    _ -> pure LeaveReviewInvalidConfirmation

data SurfaceLeaveRequest = SurfaceLeaveRequest
    { surfaceLeaveStartDate :: !Day
    , surfaceLeaveEndDate   :: !Day
    , surfaceLeaveNotes     :: !Text
    }

requestedLeaveResponseContext :: LeaveResponseContext
requestedLeaveResponseContext = LeaveSelfServiceResponseContext

ensureLeaveProfileAccess :: (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => LeaveResponseContext -> IO ()
ensureLeaveProfileAccess = \case
    LeaveSelfServiceResponseContext -> ensureProfileCompleted

fetchDeletableLeaveRequest :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Id LeaveRequest -> Maybe (Id Staff) -> Day -> IO (Maybe LeaveRequest)
fetchDeletableLeaveRequest leaveRequestId ownerStaffId today =
    baseQuery |> restrictOwner |> fetchOneOrNothing
  where
    baseQuery = query @LeaveRequest
        |> filterWhere (#id, leaveRequestId)
        |> filterWhere (#venueId, unpackId currentVenueId)
        |> filterWhere (#deletedAt, Nothing)
        |> filterWhereGreaterThan (#endDate, today)
    restrictOwner = case ownerStaffId of
        Nothing -> Function.id
        Just staffId -> filterWhere (#staffId, unpackId staffId)

buildLeaveRequestFromSurface :: SurfaceLeaveRequest -> LeaveRequest -> LeaveRequest
buildLeaveRequestFromSurface submitted leaveRequest = leaveRequest
    |> set #startDate submitted.surfaceLeaveStartDate
    |> set #endDate submitted.surfaceLeaveEndDate
    |> set #notes (Just submitted.surfaceLeaveNotes)
    |> validateLeaveRequest

validateLeaveRequest :: LeaveRequest -> LeaveRequest
validateLeaveRequest leaveRequest =
    let normalized = leaveRequest
            |> normalizeMaybeTextField #notes
            |> validateField #notes (validateMaybe (boundedText 1000))
     in normalized |> validateField #endDate (validateEndDate normalized.startDate)
  where
    validateEndDate startDate endDate =
        if isLeaveDateRangeValid startDate endDate
            then Success
            else Failure "Available again must be at least one day after unavailable from"
