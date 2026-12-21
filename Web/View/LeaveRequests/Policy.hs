module Web.View.LeaveRequests.Policy where

import qualified Application.Helper.FrontendContract.Surface.LeaveRequests.Action as PolicyAction
import Application.Helper.FrontendContract.Surface.Runtime (defaultFrontendSurfaceActionRoute, renderFrontendSurfaceActionFormWithHiddenFields)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Application.Helper.FrontendContract.Surface.Profile as ProfileSurface
import qualified Application.Helper.FrontendContract.Surface.Profile.Action as ProfileAction
import Application.Helper.FrontendContract.Surface.Values (surfaceFieldNameFrom)
import Web.LeaveRequests.Request (LeavePolicyConflicts (..))
import Web.LeaveRequests.SelfService (createSelfServiceLeaveRequestPath)
import Web.View.LeaveRequests.New (StaffLeaveFormOrigin (..), staffLeaveOriginFieldValue)
import Web.View.Prelude

-- Native responses retain the site layout as well as the scoped form target.
newtype LeavePolicyPage = LeavePolicyPage Html
instance View LeavePolicyPage where
    html (LeavePolicyPage content) = [hsx|<section class="app-panel p-3" hx-disable="true">{content}</section>|]

data PolicyOperation = SubmitSelfServiceDraft | SubmitStaffDraft StaffLeaveFormOrigin | ReinstateRequest

-- Managers see projected counts; staff learn only that a limit applies.
data PolicyAudience = ManagerPolicyAudience | StaffPolicyAudience

-- One table row covers consecutive affected days with identical cells. Both
-- row dates are inclusive affected days, unlike the request's exclusive end.
data PolicyRow = PolicyRow
    { policyRowFirstDay :: !Day
    , policyRowLastDay :: !Day
    , policyRowBlackout :: !Text
    , policyRowCapacity :: !Text
    } deriving (Eq, Show)

policyHeading :: Text
policyHeading = "Venue limits exceeded"

policyRows :: PolicyAudience -> LeaveRequest -> LeavePolicyConflicts -> [PolicyRow]
policyRows audience draft conflicts = foldr merge [] [PolicyRow day day (blackoutCell day) (capacityCell day) | day <- affectedDays]
  where
    lastRequestedDay = addDays (-1) draft.endDate
    blackouts = sortOn (.startDate) conflicts.conflictBlackouts
    capacityByDay = Map.fromList [(day, (count, dailyMax)) | (day, count, dailyMax) <- conflicts.conflictCapacity]
    affectedDays = Set.toAscList $ Set.fromList $
        Map.keys capacityByDay
            <> [day | blackout <- blackouts, day <- [max draft.startDate blackout.startDate .. min lastRequestedDay blackout.endDate]]
    blackoutCell day = case [blackout.reason | blackout <- blackouts, blackout.startDate <= day, day <= blackout.endDate] of
        [] -> emptyPolicyCell
        reasons -> Text.intercalate "; " reasons
    capacityCell day = case Map.lookup day capacityByDay of
        Nothing -> emptyPolicyCell
        Just (count, dailyMax) -> case audience of
            ManagerPolicyAudience -> tshow count <> " (maximum " <> tshow dailyMax <> ")"
            StaffPolicyAudience -> "Daily maximum reached"
    merge row (next : rest)
        | next.policyRowFirstDay == addDays 1 row.policyRowLastDay
        , next.policyRowBlackout == row.policyRowBlackout
        , next.policyRowCapacity == row.policyRowCapacity = row { policyRowLastDay = next.policyRowLastDay } : rest
    merge row rest = row : rest

emptyPolicyCell :: Text
emptyPolicyCell = "—"

policyRowDates :: PolicyRow -> Text
policyRowDates row
    | row.policyRowFirstDay == row.policyRowLastDay = formatDateDisplay row.policyRowFirstDay
    | otherwise = formatDateDisplay row.policyRowFirstDay <> " – " <> formatDateDisplay row.policyRowLastDay

renderPolicyTable :: [PolicyRow] -> Html
renderPolicyTable rows = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle mb-0">
            <thead>
                <tr><th scope="col">Date</th><th scope="col">Blackout</th><th scope="col">Unavailable staff</th></tr>
            </thead>
            <tbody>{forEach rows renderRow}</tbody>
        </table>
    </div>
|]
  where
    renderRow row = [hsx|<tr><td>{policyRowDates row}</td><td>{row.policyRowBlackout}</td><td>{row.policyRowCapacity}</td></tr>|]

-- Staff-facing rejection, attached to the retained draft's form. It offers no
-- override and reveals no counts.
renderPolicyRejection :: LeaveRequest -> LeavePolicyConflicts -> Html
renderPolicyRejection draft conflicts = [hsx|
    <p class="fw-semibold mb-1">{policyHeading}</p>
    {renderPolicyTable (policyRows StaffPolicyAudience draft conflicts)}
|]

-- Plain-text form of the staff rejection for flash messages.
policyRejectionText :: LeaveRequest -> LeavePolicyConflicts -> Text
policyRejectionText draft conflicts = policyHeading <> ". " <> Text.intercalate "; " (map rowText (policyRows StaffPolicyAudience draft conflicts))
  where
    rowText row = policyRowDates row <> ": " <> Text.intercalate ", " (filter (/= emptyPolicyCell) [row.policyRowBlackout, row.policyRowCapacity])

renderPolicyConfirmation :: PolicyOperation -> Staff -> LeaveRequest -> LeavePolicyConflicts -> Text -> Html
renderPolicyConfirmation operation staff draft conflicts token = [hsx|
    <h5>{policyHeading}</h5>
    <p><strong>{staff.firstName} {staff.lastName}</strong> · {renderDateRangeText draft}</p>
    <div class="mb-3">{renderPolicyTable (policyRows ManagerPolicyAudience draft conflicts)}</div>
    <div class="d-flex flex-wrap gap-2">{backControl}{decisionForm False approveLabel "btn btn-primary"}</div>
|]
  where
    -- Each flow resubmits to its own route with its own typed fields, so a
    -- confirmation can only ever replay the operation it previewed.
    (route, approveLabel, draftFields) = case operation of
        ReinstateRequest -> (pathTo (ApproveLeaveRequestAction draft.id), "Approve anyway", mempty)
        SubmitSelfServiceDraft -> (createSelfServiceLeaveRequestPath, "Add anyway", selfServiceDraftFields)
        SubmitStaffDraft origin -> (pathTo CreateStaffLeaveRequestAction, "Add anyway", staffDraftFields origin)
    selfServiceDraftFields = [hsx|
        <input type="hidden" name="startDate" value={tshow draft.startDate}/>
        <input type="hidden" name="endDate" value={tshow draft.endDate}/>
        <input type="hidden" name="notes" value={fromMaybe "" draft.notes}/>
    |]
    staffDraftFields origin =
        let fields = ProfileAction.createStaffLeaveRequestActionFields draft.staffId draft.startDate draft.endDate (fromMaybe "" draft.notes) (staffLeaveOriginFieldValue origin)
         in [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @ProfileSurface.StaffId fields} value={tshow draft.staffId}/>
            <input type="hidden" name={surfaceFieldNameFrom @ProfileSurface.OriginField fields} value={inputValue (staffLeaveOriginFieldValue origin)}/>
            <input type="hidden" name={surfaceFieldNameFrom @ProfileSurface.StartDate fields} value={tshow draft.startDate}/>
            <input type="hidden" name={surfaceFieldNameFrom @ProfileSurface.EndDate fields} value={tshow draft.endDate}/>
            <input type="hidden" name={surfaceFieldNameFrom @ProfileSurface.Notes fields} value={fromMaybe "" draft.notes}/>
        |]
    backControl = case operation of
        ReinstateRequest -> [hsx|<a class="btn btn-outline-secondary" href={LeaveRequestsAction}>Back to review</a>|]
        _ -> decisionForm True "Back to edit" "btn btn-outline-secondary"
    decisionForm :: Bool -> Text -> Text -> Html
    decisionForm edit label buttonClass = renderFrontendSurfaceActionFormWithHiddenFields
        (PolicyAction.resolveLeavePolicyAction (PolicyAction.resolveLeavePolicyActionFields token edit))
        (defaultFrontendSurfaceActionRoute route)
        [hsx|{draftFields}<button type="submit" class={buttonClass}>{label}</button>|]
