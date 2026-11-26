-- | One-click support reports for exports blocked by timesheet data. The
-- browser resubmits only the export request; this owner re-authorises it under
-- the export controller, recomputes the blockers from the venue-scoped
-- snapshot, and files a Private Bug through the shared feedback submission.
module Web.Exports.Support (sendBlockedExportToSupport) where

import qualified Application.Feedback.Mutations as Mutations
import Application.Feedback.Notification (feedbackSubmittedMailKind)
import Application.Feedback.Submission (feedbackContentMaxLength,
                                        validateNewFeedbackItem)
import Application.Helper.Export
import Application.Helper.Export.Failure
import qualified Application.Helper.FrontendContract.AppShell as Shell
import Application.Helper.FrontendContract.AppShell.Request
import Application.Helper.FrontendContract.Surface.Request (surfaceRequestFieldErrorsMessage)
import Application.Helper.FrontendContract.Surface.Values
import Application.Helper.SurfaceResource (LiveMutationResult (..))
import Application.Helper.TimesheetSelection
import Application.Helper.View.Overlay (renderDialogOverlay)
import qualified Data.Text as Text
import OpenTelemetry.Attributes (toAttribute)
import Web.Controller.Prelude
import Web.Exports.Responses (respondWithExportMessage)
import Web.View.Admin.ExportFailure

sendBlockedExportToSupport :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => IO ResponseReceived
sendBlockedExportToSupport =
    case parseAppShellActionParams @Shell.SendBlockedExportToSupport of
        Left errors -> respondWithExportMessage (surfaceRequestFieldErrorsMessage errors)
        Right fields -> do
            let rangeStart = surfaceFieldValue @Shell.SelectionRangeStartField fields
                rangeEnd = surfaceFieldValue @Shell.SelectionRangeEndField fields
                exportType = surfaceFieldValue @Shell.SelectionExportTypeField fields
                configurationId = surfaceFieldValue @Shell.PayrollWorkbookConfigurationIdField fields
                tokens = filter (not . Text.null) (surfaceFieldValue @Shell.SelectedTimesheetEntriesField fields)
            -- An empty selection is the unfiltered export; filtered exports
            -- revalidate their tokens against the eligible snapshot.
            let selectionResult = if null tokens then Right AllEligible else parseExplicitTimesheetSelection tokens
            case selectionResult of
                Left failure -> respondWithExportMessage (renderTimesheetSelectionFailure failure)
                Right selection -> describeConfiguration exportType configurationId >>= \case
                    Left message -> respondWithExportMessage message
                    Right configuration -> diagnoseExportEntryFailures selection exportType rangeStart rangeEnd >>= \case
                        Left message -> respondWithExportMessage message
                        Right [] -> respondWithExportMessage "This export is no longer blocked. Close this dialog and download it again."
                        Right failures -> do
                            let report = ExportSupportReport
                                    { supportReportVenueId = currentVenueId
                                    , supportReportVenueName = currentVenue.name
                                    , supportReportExportType = exportJobTypeToText exportType
                                    , supportReportConfiguration = configuration
                                    , supportReportRangeStart = rangeStart
                                    , supportReportRangeEnd = rangeEnd
                                    , supportReportSelection = describeSelection selection
                                    , supportReportFailures = failures
                                    }
                            validateNewFeedbackItem Bug exportSupportReportTitle (renderExportSupportReport feedbackContentMaxLength report)
                                |> ifValid \case
                                    Left _ -> respondWithExportMessage "Bepis couldn't send these details. Please try again."
                                    Right item -> do
                                        result <- Mutations.submitSupportReport item
                                        forM_ result.liveMutationValue \jobs ->
                                            addTelemetryEvent
                                                "bepis.email.enqueue"
                                                [ ("mail.kind", toAttribute feedbackSubmittedMailKind)
                                                , ("recipient.count", toAttribute (length jobs))
                                                ]
                                        respondSent

respondSent :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => IO ResponseReceived
respondSent =
    if isHtmxRequest
        then respondHtml (renderDialogOverlay exportSupportSentDialog)
        else render ExportSupportSentView

-- Saved definitions resolve only through their venue-scoped owner, exactly as
-- the export itself does.
describeConfiguration :: (?context :: ControllerContext, ?modelContext :: ModelContext) => ExportJobType -> Maybe UUID -> IO (Either Text Text)
describeConfiguration exportType configurationId =
    case (exportType, configurationId) of
        (PayrollWorkbookXlsx, Just savedId) ->
            fetchSavedPayrollWorkbookConfiguration (Id savedId) >>= \case
                Left _ -> pure (Left "That Payroll Workbook configuration is unavailable. Close the dialog and choose an existing export.")
                Right saved -> pure (Right (saved.savedPayrollWorkbookConfigurationRecord.name
                    <> " (" <> tshow saved.savedPayrollWorkbookConfigurationRecord.id
                    <> ", revision " <> tshow saved.savedPayrollWorkbookConfigurationRecord.revision <> "); "
                    <> describeDefinition saved.savedPayrollWorkbookConfigurationDefinition))
        (PayrollWorkbookXlsx, Nothing) -> pure (Right ("Default Payroll Workbook; " <> describeDefinition defaultPayrollWorkbookDefinition))
        (_, Just _) -> pure (Left "This configuration can only generate Payroll Workbooks.")
        (_, Nothing) -> pure (Right "None")
  where
    describeDefinition definition =
        "definition " <> definition.payrollWorkbookDefinitionKey
            <> " v" <> tshow definition.payrollWorkbookDefinitionVersion
            <> "; sheets: " <> Text.intercalate ", " (map payrollWorkbookSheetFamilyKey definition.payrollWorkbookDefinitionSheetFamilies)

describeSelection :: TimesheetSelection -> Text
describeSelection = \case
    AllEligible -> "All approved timesheets in the period"
    ExplicitSelection identities -> "Filtered: " <> tshow (length identities) <> " selected timesheets"
