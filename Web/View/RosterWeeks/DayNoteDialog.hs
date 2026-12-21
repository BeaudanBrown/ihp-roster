{-# LANGUAGE TypeApplications #-}

module Web.View.RosterWeeks.DayNoteDialog
    ( renderRosterDayNoteDialog
    ) where

import qualified Application.Helper.FrontendContract.Surface.Roster as Surface
import qualified Application.Helper.FrontendContract.Surface.Roster.Action as RosterAction
import Application.Helper.FrontendContract.Surface.Runtime (FrontendSurfaceActionRoute (..),
                                                            defaultFrontendSurfaceActionRoute,
                                                            renderFrontendSurfaceActionForm)
import Application.Helper.FrontendContract.Surface.Values (surfaceFieldNameFrom)
import Application.Helper.View.Overlay
import Application.VenueTime.Model (storedInstantLocalTime)
import qualified Data.Text as Text
import Web.RosterWeeks.DayNotes (DayNoteView (..), dayNoteMaxLength)
import Web.RosterWeeks.Dom (rosterDayNoteBodyInputId,
                            rosterDayNoteDeleteFormId,
                            rosterDayNoteFormId)
import Web.View.Prelude

-- | The shared dialog for reading and editing one day's note. The save form owns
-- the textarea; Delete is a separate generated form so it cannot submit text.
renderRosterDayNoteDialog ::
    (?context :: ControllerContext) =>
    Id RosterGroup ->
    Day ->
    Int ->
    Maybe DayNoteView ->
    Html
renderRosterDayNoteDialog rosterGroupId operationalDate calendarRevision maybeNote =
    renderKeyboardDialogOverlay DialogOverlayConfig
        { dialogOverlayTitle = "Note — " <> formatDay operationalDate
        , dialogOverlayBody = body
        , dialogOverlayStartButtons = deleteButtons
        , dialogOverlayButtons =
            [ dialogOverlayCloseButton "Cancel"
            , dialogOverlaySubmitButton "Save" rosterDayNoteFormId
            ]
        , dialogOverlayDialogClass = ""
        , dialogOverlayDismissalGuard = Just DialogDismissalGuardConfigValue
            { dismissalGuardFormId = rosterDayNoteFormId
            , dismissalGuardImmediately = False
            , dismissalGuardConfirmationTitle = "Discard unsaved note?"
            , dismissalGuardKeepEditingLabel = "Keep editing"
            , dismissalGuardDiscardLabel = "Discard changes"
            }
        }
  where
    storedRevision = maybe 0 (.dayNoteRevision) maybeNote
    currentBody = maybe "" (.dayNoteBody) maybeNote
    saveFields = RosterAction.saveRosterDayNoteActionFields (unpackId rosterGroupId) operationalDate calendarRevision storedRevision currentBody
    deleteFields = RosterAction.removeRosterDayNoteActionFields (unpackId rosterGroupId) operationalDate calendarRevision storedRevision
    saveUrl = pathTo SaveRosterDayNoteAction
    deleteUrl = pathTo RemoveRosterDayNoteAction
    body = [hsx|
        {renderFrontendSurfaceActionForm
            (RosterAction.saveRosterDayNoteAction saveFields)
            ((defaultFrontendSurfaceActionRoute saveUrl)
                { actionRouteStandardUrl = Just saveUrl
                , actionRouteExtraAttrs = [("id", rosterDayNoteFormId)]
                })
            saveFormBody}
        {when (isJust maybeNote) deleteForm}
        {forEach maybeNote renderAttribution}
    |]
    saveFormBody = [hsx|
        <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterGroupId saveFields} value={tshow rosterGroupId} />
        <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterDayDate saveFields} value={tshow operationalDate} />
        <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterCalendarRevision saveFields} value={tshow calendarRevision} />
        <input type="hidden" name={surfaceFieldNameFrom @Surface.NoteRevision saveFields} value={tshow storedRevision} />
        <label class="form-label" for={rosterDayNoteBodyInputId}>Note for managers</label>
        <textarea id={rosterDayNoteBodyInputId}
                  class="form-control"
                  rows="6"
                  maxlength={tshow dayNoteMaxLength}
                  name={surfaceFieldNameFrom @Surface.NoteBody saveFields}
                  autofocus="autofocus">{currentBody}</textarea>
        <div class="form-text d-flex justify-content-between">
            <span>Only managers can see this note.</span>
            <span>Up to {tshow dayNoteMaxLength} characters</span>
        </div>
    |]
    deleteButtons = case maybeNote of
        Nothing -> []
        Just _ ->
            [ OverlayButton
                { overlayButtonLabel = "Delete note"
                , overlayButtonClass = "btn btn-outline-danger"
                , overlayButtonAction = OverlaySubmitFormAction rosterDayNoteDeleteFormId
                }
            ]
    deleteForm = renderFrontendSurfaceActionForm
        (RosterAction.removeRosterDayNoteAction deleteFields)
        ((defaultFrontendSurfaceActionRoute deleteUrl)
            { actionRouteStandardUrl = Just deleteUrl
            , actionRouteExtraAttrs = [("id", rosterDayNoteDeleteFormId)]
            })
        [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterGroupId deleteFields} value={tshow rosterGroupId} />
            <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterDayDate deleteFields} value={tshow operationalDate} />
            <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterCalendarRevision deleteFields} value={tshow calendarRevision} />
            <input type="hidden" name={surfaceFieldNameFrom @Surface.NoteRevision deleteFields} value={tshow storedRevision} />
        |]
    renderAttribution note = [hsx|
        <p class="small app-muted mt-2 mb-0">Last edited by {note.dayNoteUpdatedByText} at {formatEditedAt note.dayNoteUpdatedAt}</p>
    |]

formatDay :: Day -> Text
formatDay = cs . formatTime defaultTimeLocale "%a %-d %b %Y"

formatEditedAt :: UTCTime -> Text
formatEditedAt instant =
    case storedInstantLocalTime "Australia/Melbourne" instant of
        Right localTime -> cs (formatTime defaultTimeLocale "%-d %b %Y %H:%M" localTime)
        Left _          -> cs (formatTime defaultTimeLocale "%-d %b %Y %H:%M UTC" instant)
