{-# LANGUAGE TypeApplications #-}

module Web.View.LeaveRequests.New
    ( LeaveRequestFieldNames (..)
    , StaffLeaveFormOrigin (..)
    , renderLeaveRequestFormFieldsWithNames
    , renderStaffLeaveRequestDialog
    , staffLeaveRequestFormId
    , staffLeaveStaffSelectId
    , staffLeaveOriginFieldValue
    , eligibleStaffLeaveTargets
    ) where

import qualified Application.Helper.FrontendContract.Surface.Profile as Surface
import qualified Application.Helper.FrontendContract.Surface.Profile.Action as ProfileAction
import Application.Helper.FrontendContract.Surface.Runtime (defaultFrontendSurfaceActionRoute,
                                                            renderFrontendSurfaceActionForm,
                                                            FrontendSurfaceActionRoute (..))
import Application.Helper.FrontendContract.Surface.Values (surfaceFieldNameFrom)
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import Web.View.Prelude

-- | Where the form was rendered. The typed `origin` field carries it back so
-- the response can refresh the right fragments and re-render the right dialog.
data StaffLeaveFormOrigin
    = StaffLeaveFormPage
    | StaffLeaveFormStaffEdit
    deriving (Eq, Show)

staffLeaveOriginFieldValue :: StaffLeaveFormOrigin -> Surface.LeaveStaffOriginValue
staffLeaveOriginFieldValue StaffLeaveFormPage      = Surface.LeaveStaffOriginPage
staffLeaveOriginFieldValue StaffLeaveFormStaffEdit = Surface.LeaveStaffOriginStaffEdit

staffLeaveRequestFormId :: Text
staffLeaveRequestFormId = "staff-leave-request-form"

staffLeaveStaffSelectId :: Text
staffLeaveStaffSelectId = "staff-leave-staff-id"

-- | Staff a manager may add unavailable time for: the same rule the page's
-- staff panel and the submit mutation use, so the picker and server agree.
eligibleStaffLeaveTargets :: [Staff] -> [Staff]
eligibleStaffLeaveTargets staffMembers =
    sortOn (\staff -> (Text.toCaseFold staff.lastName, Text.toCaseFold staff.firstName))
        (filter (\staff -> staff.isActive && isNothing staff.archivedAt) staffMembers)

-- | Manager dialog on the Unavailability page: pick a staff member, then the
-- usual dates and notes. Nothing is preselected, so a submit cannot silently
-- land on the wrong person.
renderStaffLeaveRequestDialog :: (?context :: ControllerContext, ?request :: Request) => [Staff] -> Maybe (Id Staff) -> LeaveRequest -> Html
renderStaffLeaveRequestDialog staffMembers selectedStaffId leaveRequest =
    renderDialogOverlay (defaultDialogOverlayConfig
            "Add Unavailable Time"
            (renderStaffLeaveRequestForm StaffLeaveFormPage staffMembers selectedStaffId leaveRequest)
            (defaultOverlayButtons staffLeaveRequestFormId))

renderStaffLeaveRequestForm :: (?context :: ControllerContext, ?request :: Request) => StaffLeaveFormOrigin -> [Staff] -> Maybe (Id Staff) -> LeaveRequest -> Html
renderStaffLeaveRequestForm origin staffMembers selectedStaffId leaveRequest =
    renderFrontendSurfaceActionForm
        (ProfileAction.createStaffLeaveRequestAction fields)
        ((defaultFrontendSurfaceActionRoute (pathTo CreateStaffLeaveRequestAction))
            { actionRouteStandardUrl = Just (pathTo CreateStaffLeaveRequestAction)
            , actionRouteExtraAttrs = [("id", staffLeaveRequestFormId), ("class", "mt-3")]
            })
        [hsx|
            <div class="app-form-width">
                <div class="mb-3">
                    <label for={staffLeaveStaffSelectId} class="form-label">Staff member</label>
                    <select id={staffLeaveStaffSelectId}
                            name={surfaceFieldNameFrom @Surface.StaffId fields}
                            class={classes [("form-select", True), ("is-invalid", leaveHasErrorFor leaveRequest "staffId")]}
                            required="required">
                        <option value="" selected={isNothing selectedStaffId} disabled="disabled">Choose staff member</option>
                        {forEach (eligibleStaffLeaveTargets staffMembers) (renderStaffOption selectedStaffId)}
                    </select>
                    {renderLeaveFieldError leaveRequest "staffId"}
                </div>
            </div>
            <input type="hidden" name={surfaceFieldNameFrom @Surface.OriginField fields} value={inputValue (staffLeaveOriginFieldValue origin)}/>
            {renderLeaveRequestFormFieldsWithNames fieldNames leaveRequest}
        |]
  where
    fields = ProfileAction.createStaffLeaveRequestActionFields
        (maybe UUID.nil unpackId selectedStaffId)
        leaveRequest.startDate
        leaveRequest.endDate
        (fromMaybe "" leaveRequest.notes)
        (staffLeaveOriginFieldValue origin)
    fieldNames =
        LeaveRequestFieldNames
            { leaveRequestStartDateFieldName = surfaceFieldNameFrom @Surface.StartDate fields
            , leaveRequestEndDateFieldName = surfaceFieldNameFrom @Surface.EndDate fields
            , leaveRequestNotesFieldName = surfaceFieldNameFrom @Surface.Notes fields
            }

renderStaffOption :: Maybe (Id Staff) -> Staff -> Html
renderStaffOption selectedStaffId staff = [hsx|
    <option value={tshow staff.id} selected={selectedStaffId == Just staff.id}>{staffLeaveLabel staff}</option>
|]

staffLeaveLabel :: Staff -> Text
staffLeaveLabel staff = Text.strip (staff.firstName <> " " <> staff.lastName)

data LeaveRequestFieldNames = LeaveRequestFieldNames
    { leaveRequestStartDateFieldName :: Text
    , leaveRequestEndDateFieldName   :: Text
    , leaveRequestNotesFieldName     :: Text
    }

renderLeaveRequestFormFieldsWithNames :: LeaveRequestFieldNames -> LeaveRequest -> Html
renderLeaveRequestFormFieldsWithNames fieldNames leaveRequest = [hsx|
    <div class="app-form-width">
        <div class="mb-3">
            <label for="startDate" class="form-label">Unavailable From</label>
            <input
                id="startDate"
                name={fieldNames.leaveRequestStartDateFieldName}
                type="date"
                class={classes [("form-control", True), ("is-invalid", leaveHasErrorFor leaveRequest fieldNames.leaveRequestStartDateFieldName)]}
                value={tshow leaveRequest.startDate}
                required="required"
            />
            {renderLeaveFieldError leaveRequest fieldNames.leaveRequestStartDateFieldName}
        </div>

        <div class="mb-3">
            <label for="endDate" class="form-label">Available Again</label>
            <input
                id="endDate"
                name={fieldNames.leaveRequestEndDateFieldName}
                type="date"
                class={classes [("form-control", True), ("is-invalid", leaveHasErrorFor leaveRequest fieldNames.leaveRequestEndDateFieldName)]}
                value={tshow leaveRequest.endDate}
                required="required"
            />
            <div class="form-text">Available again must be at least one day after unavailable from.</div>
            {renderLeaveFieldError leaveRequest fieldNames.leaveRequestEndDateFieldName}
        </div>

        <div class="mb-3">
            <label for="notes" class="form-label">Notes</label>
            <textarea
                id="notes"
                name={fieldNames.leaveRequestNotesFieldName}
                rows="3"
                class={classes [("form-control", True), ("is-invalid", leaveHasErrorFor leaveRequest fieldNames.leaveRequestNotesFieldName)]}
            >{fromMaybe "" leaveRequest.notes}</textarea>
            {renderLeaveFieldError leaveRequest fieldNames.leaveRequestNotesFieldName}
        </div>
    </div>
|]

renderLeaveFieldError :: LeaveRequest -> Text -> Html
renderLeaveFieldError leaveRequest fieldName =
    case lookup fieldName leaveRequest.meta.annotations of
        Just (TextViolation msg) -> [hsx|<div class="invalid-feedback d-block">{msg}</div>|]
        -- HtmlViolation text is markup already escaped by its HSX producer.
        Just (HtmlViolation msg) -> [hsx|<div class="invalid-feedback d-block">{preEscapedToHtml msg}</div>|]
        Nothing -> mempty

leaveHasErrorFor :: LeaveRequest -> Text -> Bool
leaveHasErrorFor leaveRequest fieldName = isJust (lookup fieldName leaveRequest.meta.annotations)
