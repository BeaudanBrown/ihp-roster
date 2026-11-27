module Web.Exports.Review
    ( ExportReviewRequest (..)
    , withExportReview
    , approveExportReviewTimesheet
    , approveAllExportReviewTimesheets
    ) where

import Application.Helper.Export.Types (ExportJobType, exportJobTypeToText)
import qualified Application.Helper.FrontendContract.AppShell as Shell
import Application.Helper.FrontendContract.AppShell.Request
import Application.Helper.FrontendContract.AppShell.Runtime
import Application.Helper.FrontendContract.Surface.Request (surfaceRequestFieldErrorsMessage)
import Application.Helper.FrontendContract.Surface.Values
import Application.Helper.TimesheetReview
import Application.Helper.View.Overlay (dialogOverlayMountId)
import Application.Helper.View.TimesheetReview
import IHP.ViewPrelude (Html)
import Web.Controller.Prelude
import Web.Exports.Responses (adminExportsPath, respondWithExportMessage)
import Web.Timesheets.EntryWorkflow (approveTimesheetsForPayrollReview)

-- | The export period and the continuation the review protects. Filtered
-- continues to the shift checklist; otherwise the file is generated.
data ExportReviewRequest = ExportReviewRequest
    { exportReviewFiltered        :: !Bool
    , exportReviewStart           :: !Day
    , exportReviewEnd             :: !Day
    , exportReviewType            :: !ExportJobType
    , exportReviewConfigurationId :: !(Maybe UUID)
    }

-- Warnings are dialogs, never standalone documents. A native request returns
-- to its selected week; only the explicit continuation may generate the file.
withExportReview :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => ExportReviewRequest -> IO ResponseReceived -> IO ResponseReceived
withExportReview request continue = do
    rows <- fetchUnapprovedTimesheets currentVenueId request.exportReviewStart request.exportReviewEnd
    if null rows then continue
    else if not isHtmxRequest then redirectToPath (adminExportsPath request.exportReviewStart)
    else do
        setHeader ("HX-Retarget", cs ("#" <> dialogOverlayMountId))
        setHeader ("HX-Reswap", "innerHTML")
        respondHtml (renderExportReview request [] rows)

-- | The caller supplies the same continuation its review protects (the
-- Continue button's operation); it runs once no listed row remains.
approveExportReviewTimesheet :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => (ExportReviewRequest -> IO ResponseReceived) -> Id TimesheetEntry -> IO ResponseReceived
approveExportReviewTimesheet continueReview entryId =
    case parseAppShellActionParams @Shell.ApproveExportReviewTimesheet of
        Left errors -> respondWithExportMessage (surfaceRequestFieldErrorsMessage errors)
        Right fields -> approveAndRedraw continueReview
            ExportReviewRequest
                { exportReviewFiltered = surfaceFieldValue @Shell.ExportReviewFilteredField fields
                , exportReviewStart = surfaceFieldValue @Shell.SelectionRangeStartField fields
                , exportReviewEnd = surfaceFieldValue @Shell.SelectionRangeEndField fields
                , exportReviewType = surfaceFieldValue @Shell.SelectionExportTypeField fields
                , exportReviewConfigurationId = surfaceFieldValue @Shell.PayrollWorkbookConfigurationIdField fields
                }
            [entryId]

approveAllExportReviewTimesheets :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => (ExportReviewRequest -> IO ResponseReceived) -> IO ResponseReceived
approveAllExportReviewTimesheets continueReview =
    case parseAppShellActionParams @Shell.ApproveAllExportReviewTimesheets of
        Left errors -> respondWithExportMessage (surfaceRequestFieldErrorsMessage errors)
        Right fields -> approveAndRedraw continueReview
            ExportReviewRequest
                { exportReviewFiltered = surfaceFieldValue @Shell.ExportReviewFilteredField fields
                , exportReviewStart = surfaceFieldValue @Shell.SelectionRangeStartField fields
                , exportReviewEnd = surfaceFieldValue @Shell.SelectionRangeEndField fields
                , exportReviewType = surfaceFieldValue @Shell.SelectionExportTypeField fields
                , exportReviewConfigurationId = surfaceFieldValue @Shell.PayrollWorkbookConfigurationIdField fields
                }
            (map Id (surfaceFieldValue @Shell.ReviewTimesheetEntryIdsField fields))

-- Requested ids only select among the venue/period-scoped unapproved rows;
-- anything else (approved, deleted, foreign or outside the period) is ignored.
-- Rows that remain (unapproved or refused) redraw the dialog in place. With
-- none left the review continues as if Continue had been pressed, re-entering
-- 'withExportReview' so the continuation rechecks the period first.
approveAndRedraw :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => (ExportReviewRequest -> IO ResponseReceived) -> ExportReviewRequest -> [Id TimesheetEntry] -> IO ResponseReceived
approveAndRedraw continueReview request requestedIds = do
    rows <- fetchUnapprovedTimesheets currentVenueId request.exportReviewStart request.exportReviewEnd
    refusals <- approveTimesheetsForPayrollReview
        (filter ((`elem` requestedIds) . (.id)) (map (.unapprovedTimesheetEntry) rows))
    remaining <- fetchUnapprovedTimesheets currentVenueId request.exportReviewStart request.exportReviewEnd
    if null remaining then withExportReview request (continueReview request)
    else if isHtmxRequest then respondHtml (renderExportReview request refusals remaining)
    else redirectToPath (adminExportsPath request.exportReviewStart)

renderExportReview :: ExportReviewRequest -> [(Id TimesheetEntry, Text)] -> [UnapprovedTimesheetView] -> Html
renderExportReview request refusals rows =
    renderUnapprovedTimesheetsConfirmation UnapprovedTimesheetsReview
        { unapprovedReviewTitle = "Unapproved timesheets in this export period"
        , unapprovedReviewMessage = "These timesheets are unapproved and will not be included in the export."
        , unapprovedReviewRows = map reviewRow rows
        , unapprovedReviewApproveAll = reviewForm approveAllFields (pathTo ApproveAllExportReviewTimesheetsAction)
        , unapprovedReviewContinuationId = continuationFormId
        , unapprovedReviewContinuationForm = renderExportReviewForm request
        }
  where
    reviewRow row = UnapprovedTimesheetReviewRow
        { reviewRowTimesheet = row
        , reviewRowApprove = reviewForm approveFields (pathTo (ApproveExportReviewTimesheetAction row.unapprovedTimesheetEntry.id))
        , reviewRowRefusal = lookup row.unapprovedTimesheetEntry.id refusals
        }
    reviewForm :: (Typeable action, RegisteredAppShellAction action, SurfaceFieldBundle (AppShellActionFields action)) => AppShellActionFields action -> Text -> UnapprovedTimesheetReviewForm
    reviewForm fields url = UnapprovedTimesheetReviewForm
        { reviewFormAction = appShellActionFor fields
        , reviewFormRoute = (defaultAppShellActionRoute url)
            { appShellActionRouteFields = map AppShellFieldValue (surfaceFieldsText fields) }
        }
    approveFields = appShellActionFields @Shell.ApproveExportReviewTimesheet
        (surfaceField @Shell.SelectionRangeStartField request.exportReviewStart) continuationFields
    approveAllFields = appShellActionFields @Shell.ApproveAllExportReviewTimesheets
        (surfaceField @Shell.SelectionRangeStartField request.exportReviewStart)
        (surfaceField @Shell.SelectionRangeEndField request.exportReviewEnd
            &: surfaceField @Shell.SelectionExportTypeField request.exportReviewType
            &: surfaceOptionalField @Shell.PayrollWorkbookConfigurationIdField request.exportReviewConfigurationId
            &: surfaceField @Shell.ExportReviewFilteredField request.exportReviewFiltered
            &: surfaceField @Shell.ReviewTimesheetEntryIdsField (map (unpackId . (.unapprovedTimesheetEntry.id)) rows)
            &: noSurfaceFields)
    continuationFields = surfaceField @Shell.SelectionRangeEndField request.exportReviewEnd
        &: surfaceField @Shell.SelectionExportTypeField request.exportReviewType
        &: surfaceOptionalField @Shell.PayrollWorkbookConfigurationIdField request.exportReviewConfigurationId
        &: surfaceField @Shell.ExportReviewFilteredField request.exportReviewFiltered
        &: noSurfaceFields

continuationFormId :: Text
continuationFormId = "confirm-export-unapproved-timesheets-form"

-- Keep continuation fields nominal to their own operation, even though both
-- adapters submit the same period/type/configuration values.
renderExportReviewForm :: ExportReviewRequest -> Html
renderExportReviewForm ExportReviewRequest { exportReviewFiltered = filtered, exportReviewStart = start, exportReviewEnd = end, exportReviewType = exportType, exportReviewConfigurationId = configurationId }
    | filtered = renderAppShellActionForm (appShellActionFor selectionFields)
        (route (pathTo ConfirmTimesheetExportSelectionAction)) [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeStartField selectionFields} value={tshow start} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeEndField selectionFields} value={tshow end} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionExportTypeField selectionFields} value={exportJobTypeToText exportType} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.PayrollWorkbookConfigurationIdField selectionFields} value={maybe "" tshow configurationId} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectedTimesheetEntriesField selectionFields} value="[]" />
        |]
    | otherwise = renderAppShellActionForm (appShellActionFor downloadFields)
        (route (pathTo ConfirmTimesheetExportDownloadAction)) [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeStartField downloadFields} value={tshow start} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeEndField downloadFields} value={tshow end} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionExportTypeField downloadFields} value={exportJobTypeToText exportType} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.PayrollWorkbookConfigurationIdField downloadFields} value={maybe "" tshow configurationId} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectedTimesheetEntriesField downloadFields} value="[]" />
        |]
  where
    selectionFields = appShellActionFields @Shell.ConfirmTimesheetExportSelection
        (surfaceField @Shell.SelectionRangeStartField start) remainingFields
    downloadFields = appShellActionFields @Shell.ConfirmTimesheetExportDownload
        (surfaceField @Shell.SelectionRangeStartField start) remainingFields
    remainingFields = surfaceField @Shell.SelectionRangeEndField end
        &: surfaceField @Shell.SelectionExportTypeField exportType
        &: surfaceOptionalField @Shell.PayrollWorkbookConfigurationIdField configurationId
        &: surfaceField @Shell.SelectedTimesheetEntriesField ([] :: [Text])
        &: noSurfaceFields
    route url = (defaultAppShellActionRoute url)
        { appShellActionRouteExtraAttrs = [("id", continuationFormId)] }
