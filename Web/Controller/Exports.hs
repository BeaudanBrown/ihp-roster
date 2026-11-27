module Web.Controller.Exports where

import Application.Helper.Export
import qualified Application.Helper.FrontendContract.AppShell as AppShell
import Application.Helper.FrontendContract.AppShell.Request (parseAppShellActionParams)
import qualified Application.Helper.FrontendContract.Surface.Admin as Surface
import qualified Application.Helper.FrontendContract.Surface.Admin.Action as AdminAction
import Application.Helper.FrontendContract.Surface.Request (surfaceRequestFieldErrorsMessage)
import Application.Helper.FrontendContract.Surface.Values (surfaceFieldValue)
import Application.Helper.SurfaceResource (LiveMutationResult (..))
import Application.Helper.Url (appendQueryParams)
import qualified Data.ByteString.Base64 as Base64
import qualified Data.List as List
import qualified Data.Text as Text
import Data.Text.Encoding (encodeUtf8)
import Network.HTTP.Types.Header (hContentDisposition, hContentType)
import Network.HTTP.Types.Status (status200, status405)
import Network.Wai (requestMethod, responseLBS)
import Web.Controller.Prelude
import Web.Exports.Mutations (deletePayrollWorkbookConfigurationMutation,
                              recordExportDownloadMutation,
                              requestFixedExportMutation,
                              requestFixedExportWithPayrollWorkbookDefinitionMutation)
import Web.Exports.PayrollReports
import Web.Exports.Responses
import Web.Exports.Review (ExportReviewRequest (..),
                           approveAllExportReviewTimesheets,
                           approveExportReviewTimesheet, withExportReview)
import Web.Exports.Support (sendBlockedExportToSupport)
import Web.Exports.Selection (changeExportSelectionGroup,
                              confirmExportSelection, generateSelectedExport,
                              openExportSelection, openReviewedExportSelection,
                              refreshExportSelection)
import Web.Exports.WorkbookConfigurations (createSavedWorkbookFromRequest,
                                           editSavedWorkbookFromRequest)
import Web.View.Admin.ExportFailure (BlockedExportRequest (..))
import Web.View.Admin.PayrollWorkbookConfigurationDialog

exportDownloadUrl :: ExportJob -> Text
exportDownloadUrl exportJob =
    appendQueryParams
        (pathTo (DownloadExportJobAction exportJob.id))
        [("token", tshow exportJob.downloadToken)]

respondWithExportGenerationError ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request) =>
    Text ->
    IO ResponseReceived
respondWithExportGenerationError = respondWithExportMessage

respondWithGeneratedExportDownload ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request) =>
    ExportJob ->
    IO ResponseReceived
respondWithGeneratedExportDownload exportJob =
    if isHtmxRequest
        then do
            setHeader ("HX-Redirect", cs (exportDownloadUrl exportJob))
            setHeader ("HX-Reswap", "none")
            respondHtml mempty
        else redirectToPath (exportDownloadUrl exportJob)

generateFixedExportDownload ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request, ?modelContext :: ModelContext) =>
    ExportJobType -> Day -> Day -> Maybe (Id PayrollWorkbookConfiguration) -> IO ResponseReceived
generateFixedExportDownload exportType rangeStart rangeEnd maybeConfigurationId =
    case (exportType, maybeConfigurationId) of
        (PayrollWorkbookXlsx, Just configurationId) ->
            fetchSavedPayrollWorkbookConfiguration configurationId >>= \case
                Left configurationError -> respondWithExportGenerationError (payrollWorkbookConfigurationErrorMessage configurationError)
                Right configuration ->
                    requestFixedExportWithPayrollWorkbookDefinitionMutation configuration.savedPayrollWorkbookConfigurationRecord.name configuration.savedPayrollWorkbookConfigurationDefinition rangeStart rangeEnd >>= complete
        (_, Just _) -> respondWithExportGenerationError "Payroll Workbook export configurations can only generate Payroll Workbooks."
        (_, Nothing) -> requestFixedExportMutation exportType rangeStart rangeEnd >>= complete
  where
    complete = \case
        Left failure -> respondWithExportFailure blockedRequest failure
        Right result -> respondWithGeneratedExportDownload result.liveMutationValue
    blockedRequest = BlockedExportRequest
        { blockedExportRangeStart = rangeStart
        , blockedExportRangeEnd = rangeEnd
        , blockedExportType = exportType
        , blockedExportConfigurationId = unpackId <$> maybeConfigurationId
        , blockedExportSelection = []
        }

-- | What the review's Continue button does: the filtered checklist, or the
-- same writable-venue check and generation as ConfirmTimesheetExportDownload
-- (its HTMX response is the existing HX-Redirect download).
continueReviewedExport ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request, ?modelContext :: ModelContext) =>
    ExportReviewRequest -> IO ResponseReceived
continueReviewedExport request
    | request.exportReviewFiltered =
        openReviewedExportSelection request.exportReviewStart request.exportReviewEnd request.exportReviewType request.exportReviewConfigurationId
    | otherwise = do
        ensureVenueWritable
        generateFixedExportDownload request.exportReviewType request.exportReviewStart request.exportReviewEnd (Id <$> request.exportReviewConfigurationId)

data PayrollWorkbookConfigurationDraftOperation
    = AddDraftSheet
    | RemoveDraftSheet
    | MoveDraftSheetUp
    | MoveDraftSheetDown

respondWithPayrollWorkbookConfigurationDraftControl ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request, ?modelContext :: ModelContext) =>
    PayrollWorkbookConfigurationDraftOperation ->
    Day ->
    Text ->
    [Text] ->
    Int ->
    Maybe UUID ->
    Text ->
    IO ResponseReceived
respondWithPayrollWorkbookConfigurationDraftControl operation anchorDate name familyKeys revision maybeConfigurationId targetFamilyKey =
    case (mapM payrollWorkbookSheetFamilyFromText familyKeys, payrollWorkbookSheetFamilyFromText targetFamilyKey) of
        (Left message, _) -> respondWithDraftError newPayrollWorkbookConfigurationDraft message
        (_, Left message) -> respondWithDraftError newPayrollWorkbookConfigurationDraft message
        (Right families, Right targetFamily)
            | length families /= length (List.nub families) -> respondWithDraftError (draftWith families) "Sheet families cannot be duplicated."
            | otherwise -> respondWithDraft (draftWith (applyDraftOperation operation targetFamily families))
  where
    draftWith families =
        PayrollWorkbookConfigurationDraft
            { payrollWorkbookConfigurationDraftId = Id <$> maybeConfigurationId
            , payrollWorkbookConfigurationDraftName = name
            , payrollWorkbookConfigurationDraftFamilies = families
            , payrollWorkbookConfigurationDraftRevision = revision
            , payrollWorkbookConfigurationDraftError = Nothing
            }
    respondWithDraft = respondWithWorkbookEditor anchorDate
    respondWithDraftError draft message =
        respondWithDraft draft { payrollWorkbookConfigurationDraftError = Just message }

applyDraftOperation :: PayrollWorkbookConfigurationDraftOperation -> PayrollWorkbookSheetFamily -> [PayrollWorkbookSheetFamily] -> [PayrollWorkbookSheetFamily]
applyDraftOperation operation target families =
    case operation of
        AddDraftSheet
            | target `elem` families -> families
            | otherwise -> families <> [target]
        RemoveDraftSheet -> filter (/= target) families
        MoveDraftSheetUp -> moveDraftSheet (-1) target families
        MoveDraftSheetDown -> moveDraftSheet 1 target families

moveDraftSheet :: Int -> PayrollWorkbookSheetFamily -> [PayrollWorkbookSheetFamily] -> [PayrollWorkbookSheetFamily]
moveDraftSheet offset target families =
    case List.elemIndex target families of
        Nothing -> families
        Just sourceIndex
            | destinationIndex < 0 || destinationIndex >= length families -> families
            | otherwise -> swapAt sourceIndex destinationIndex families
          where
            destinationIndex = sourceIndex + offset

swapAt :: Int -> Int -> [value] -> [value]
swapAt leftIndex rightIndex values =
    case (safeIndex leftIndex values, safeIndex rightIndex values) of
        (Just leftValue, Just rightValue) ->
            zipWith (replace leftValue rightValue) [0 :: Int ..] values
        _ -> values
  where
    safeIndex index _ | index < 0 = Nothing
    safeIndex index list = listToMaybe (drop index list)
    replace leftValue rightValue index value
        | index == leftIndex = rightValue
        | index == rightIndex = leftValue
        | otherwise = value

-- Confirm/Generate are not POST-only prefixes in IHP AutoRoute. Reject read
-- methods here with a controlled 405, before parsing or generating anything.
ensureExportPost :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => IO ()
ensureExportPost = unless (requestMethod ?request == "POST") $
    respondAndExit (responseLBS status405 [("Allow", "POST"), ("Content-Type", "text/plain")] "Use POST to submit an export.")

instance Controller ExportsController where
    beforeAction = bepisBeforeAction BepisAdminVenueController do
        annotateTelemetryAction
        ensureIsUser
        ensureCurrentVenue
        ensureProfileCompleted
        ensureAdminRole

    action currentAction@EmailPayrollReportAction { payrollWorkbookConfigurationId, anchorDate } = runBepis currentAction BepisFormAction (openPayrollReportEmail payrollWorkbookConfigurationId anchorDate)
    action currentAction@PayrollReportsAction = runBepis currentAction BepisFormAction openPayrollReports
    action currentAction@SavePayrollReportsAction = runBepis currentAction BepisMutationAction savePayrollReports
    action currentAction@PreviewPayrollReportAction = runBepis currentAction BepisFormAction previewPayrollReport
    action currentAction@SendPayrollReportAction = runBepis currentAction BepisMutationAction sendPayrollReport

    action currentAction@ExportJobsAction = runBepis currentAction BepisExportAction do
        redirectToPath (pathTo AdminAction <> "#exports")

    action currentAction@OpenTimesheetExportSelectionAction = runBepis currentAction BepisFormAction openExportSelection

    action currentAction@ConfirmTimesheetExportSelectionAction = runBepis currentAction BepisFormAction do
        ensureExportPost
        confirmExportSelection

    action currentAction@ConfirmTimesheetExportDownloadAction = runBepis currentAction BepisExportAction do
        ensureExportPost
        ensureVenueWritable
        case parseAppShellActionParams @AppShell.ConfirmTimesheetExportDownload of
            Left errors -> respondWithExportGenerationError (surfaceRequestFieldErrorsMessage errors)
            Right fields -> generateFixedExportDownload
                (surfaceFieldValue @AppShell.SelectionExportTypeField fields)
                (surfaceFieldValue @AppShell.SelectionRangeStartField fields)
                (surfaceFieldValue @AppShell.SelectionRangeEndField fields)
                (Id <$> surfaceFieldValue @AppShell.PayrollWorkbookConfigurationIdField fields)

    action currentAction@RefreshTimesheetExportSelectionAction = runBepis currentAction BepisFormAction refreshExportSelection

    action currentAction@SelectTimesheetExportGroupAction { selectionDay } = runBepis currentAction BepisFormAction do
        day <- mapM parseIsoDayRouteParam selectionDay
        changeExportSelectionGroup day True

    action currentAction@ClearTimesheetExportGroupAction { selectionDay } = runBepis currentAction BepisFormAction do
        day <- mapM parseIsoDayRouteParam selectionDay
        changeExportSelectionGroup day False

    action currentAction@GenerateSelectedTimesheetExportAction = runBepis currentAction BepisExportAction do
        ensureExportPost
        ensureVenueWritable
        generateSelectedExport respondWithGeneratedExportDownload

    action currentAction@SendBlockedExportToSupportAction = runBepis currentAction BepisMutationAction do
        ensureExportPost
        ensureVenueWritable
        sendBlockedExportToSupport

    -- Review approvals use the ordinary Timesheet approval authority and report
    -- its refusals on the reviewed rows; see 'approveTimesheetsForPayrollReview'.
    action currentAction@ApproveExportReviewTimesheetAction { timesheetEntryId } = runBepis currentAction BepisMutationAction do
        ensureExportPost
        approveExportReviewTimesheet continueReviewedExport timesheetEntryId

    action currentAction@ApproveAllExportReviewTimesheetsAction = runBepis currentAction BepisMutationAction do
        ensureExportPost
        approveAllExportReviewTimesheets continueReviewedExport

    action currentAction@CreateExportJobAction = runBepis currentAction BepisExportAction do
        ensureVenueWritable
        case AdminAction.parseCreateExportJobActionParams of
            Left errors ->
                respondWithExportGenerationError ("Choose an export type and a valid roster week. " <> surfaceRequestFieldErrorsMessage errors)
            Right fields -> do
                let exportType = surfaceFieldValue @Surface.ExportType fields
                let rangeStart = surfaceFieldValue @Surface.RangeStart fields
                let rangeEnd = surfaceFieldValue @Surface.RangeEnd fields
                let maybeConfigurationId = Id <$> surfaceFieldValue @Surface.PayrollWorkbookConfigurationId fields
                withExportReview (ExportReviewRequest False rangeStart rangeEnd exportType (unpackId <$> maybeConfigurationId))
                    (generateFixedExportDownload exportType rangeStart rangeEnd maybeConfigurationId)

    action currentAction@NewPayrollWorkbookConfigurationAction { anchorDate = anchorDateParam } = runBepis currentAction BepisFormAction do
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        respondWithNewWorkbookEditor anchorDate

    action currentAction@EditPayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId, anchorDate = anchorDateParam } = runBepis currentAction BepisFormAction do
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        fetchSavedPayrollWorkbookConfiguration payrollWorkbookConfigurationId >>= respondWithSavedWorkbookEditor anchorDate

    action currentAction@CreatePayrollWorkbookConfigurationAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        createSavedWorkbookFromRequest >>= respondWithWorkbookEditorOutcome

    action currentAction@UpdatePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        editSavedWorkbookFromRequest payrollWorkbookConfigurationId >>= respondWithWorkbookEditorOutcome

    action currentAction@AddPayrollWorkbookConfigurationSheetDraftAction = runBepis currentAction BepisFormAction do
        case parseAppShellActionParams @AppShell.AddPayrollWorkbookConfigurationSheetOverlay of
            Left errors -> do
                fallbackSelection <- currentExportWeekSelection
                respondWithPayrollWorkbookConfigurationEditorError fallbackSelection.weekStart newPayrollWorkbookConfigurationDraft (surfaceRequestFieldErrorsMessage errors)
            Right fields ->
                respondWithPayrollWorkbookConfigurationDraftControl
                    AddDraftSheet
                    (surfaceFieldValue @AppShell.ExportAnchorDateField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationNameField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookSheetFamiliesField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationRevisionField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationIdField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationSheetField fields)

    action currentAction@RemovePayrollWorkbookConfigurationSheetDraftAction = runBepis currentAction BepisFormAction do
        case parseAppShellActionParams @AppShell.RemovePayrollWorkbookConfigurationSheetOverlay of
            Left errors -> do
                fallbackSelection <- currentExportWeekSelection
                respondWithPayrollWorkbookConfigurationEditorError fallbackSelection.weekStart newPayrollWorkbookConfigurationDraft (surfaceRequestFieldErrorsMessage errors)
            Right fields ->
                respondWithPayrollWorkbookConfigurationDraftControl
                    RemoveDraftSheet
                    (surfaceFieldValue @AppShell.ExportAnchorDateField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationNameField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookSheetFamiliesField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationRevisionField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationIdField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationSheetField fields)

    action currentAction@MovePayrollWorkbookConfigurationSheetUpDraftAction = runBepis currentAction BepisFormAction do
        case parseAppShellActionParams @AppShell.MovePayrollWorkbookConfigurationSheetUpOverlay of
            Left errors -> do
                fallbackSelection <- currentExportWeekSelection
                respondWithPayrollWorkbookConfigurationEditorError fallbackSelection.weekStart newPayrollWorkbookConfigurationDraft (surfaceRequestFieldErrorsMessage errors)
            Right fields ->
                respondWithPayrollWorkbookConfigurationDraftControl
                    MoveDraftSheetUp
                    (surfaceFieldValue @AppShell.ExportAnchorDateField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationNameField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookSheetFamiliesField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationRevisionField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationIdField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationSheetField fields)

    action currentAction@MovePayrollWorkbookConfigurationSheetDownDraftAction = runBepis currentAction BepisFormAction do
        case parseAppShellActionParams @AppShell.MovePayrollWorkbookConfigurationSheetDownOverlay of
            Left errors -> do
                fallbackSelection <- currentExportWeekSelection
                respondWithPayrollWorkbookConfigurationEditorError fallbackSelection.weekStart newPayrollWorkbookConfigurationDraft (surfaceRequestFieldErrorsMessage errors)
            Right fields ->
                respondWithPayrollWorkbookConfigurationDraftControl
                    MoveDraftSheetDown
                    (surfaceFieldValue @AppShell.ExportAnchorDateField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationNameField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookSheetFamiliesField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationRevisionField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationIdField fields)
                    (surfaceFieldValue @AppShell.PayrollWorkbookConfigurationSheetField fields)

    action currentAction@ConfirmDeletePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId, anchorDate = anchorDateParam } = runBepis currentAction BepisFormAction do
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        fetchSavedPayrollWorkbookConfiguration payrollWorkbookConfigurationId >>= respondWithWorkbookDeleteConfirmation anchorDate

    action currentAction@DeletePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId, anchorDate = anchorDateParam } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        case parseAppShellActionParams @AppShell.DeletePayrollWorkbookConfigurationOverlay of
            Left errors -> do
                setErrorMessage (surfaceRequestFieldErrorsMessage errors)
                redirectToPath (adminExportsPath anchorDate)
            Right fields ->
                deletePayrollWorkbookConfigurationMutation
                    (fromMaybe False (surfaceFieldValue @AppShell.ConfirmDisablePayrollReportsField fields))
                    payrollWorkbookConfigurationId >>= respondWithWorkbookDeletion anchorDate

    action currentAction@DownloadExportJobAction { exportJobId } = runBepis currentAction BepisExportAction do
        let downloadToken = param @UUID "token"
        exportJob <- liveMutationValue <$> (authorizeExportDownload exportJobId downloadToken >>= recordExportDownloadMutation)

        let fileName = Text.replace "\"" "" (fromMaybe "export.csv" exportJob.fileName)
        let contentType = fromMaybe "text/csv; charset=utf-8" exportJob.contentType
        let fileContents =
                case exportJob.fileEncoding of
                    "base64" ->
                        case Base64.decode (encodeUtf8 (fromMaybe "" exportJob.fileContents)) of
                            Left _      -> ""
                            Right bytes -> cs bytes
                    _ -> cs (fromMaybe "" exportJob.fileContents)
        let contentDisposition = "attachment; filename=\"" <> fileName <> "\""

        respondAndExit $
            responseLBS
                status200
                [ (hContentType, cs contentType)
                , (hContentDisposition, cs contentDisposition)
                ]
                fileContents
