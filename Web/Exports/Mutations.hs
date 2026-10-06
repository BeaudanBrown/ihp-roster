module Web.Exports.Mutations
    ( createPayrollWorkbookConfigurationMutation
    , updatePayrollWorkbookConfigurationMutation
    , deletePayrollWorkbookConfigurationMutation
    , exportJobTouchedResources
    , recordExportDownloadMutation
    , requestDaysheetExportMutation
    , requestFixedExportMutation
    , requestSelectedExportMutation
    , requestFixedExportWithPayrollWorkbookDefinitionMutation
    ) where

import Application.Error.Runtime (throwExternalRuntime)
import Application.Helper.Export
import Application.Helper.Export.Failure
import Application.Helper.Export.Daysheet (requestDaysheetWorkbook)
import Application.Helper.FrontendContract.Surface.Admin.Resource (adminExportsResource)
import Application.Helper.SurfaceResource
import Application.Helper.TimesheetSelection (TimesheetSelection)
import Application.PayrollReports.Settings (withPayrollReportVenueLock)
import qualified Control.Exception as Exception
import qualified Data.Bifunctor as Bifunctor
import qualified Data.Set as Set
import Web.Controller.Prelude
import Web.SurfaceInvalidation (withDurableLiveMutation,
                                withDurableLiveMutationOutcome)

requestFixedExportMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => ExportJobType -> Day -> Day -> IO (Either ExportFailure (LiveMutationResult ExportJob))
requestDaysheetExportMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => Id Daysheet -> UUID -> IO (Either Text (LiveMutationResult ExportJob))
requestDaysheetExportMutation key report =
    fmap (Bifunctor.first exportFailureText) (requestExportMutation (fmap (Bifunctor.first ExportMessage) (requestDaysheetWorkbook key report)))
    where
        exportFailureText = \case
            ExportMessage message -> message
            ExportEntryFailures _ -> "The Daysheet workbook could not be prepared."

requestFixedExportMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => ExportJobType -> Day -> Day -> IO (Either ExportFailure (LiveMutationResult ExportJob))
requestFixedExportMutation exportType rangeStart rangeEnd =
    requestExportMutation (requestFixedExport exportType rangeStart rangeEnd)

requestFixedExportWithPayrollWorkbookDefinitionMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => Text -> PayrollWorkbookDefinition -> Day -> Day -> IO (Either ExportFailure (LiveMutationResult ExportJob))
requestFixedExportWithPayrollWorkbookDefinitionMutation exportName definition rangeStart rangeEnd =
    requestExportMutation (requestPayrollWorkbookXlsxExportWithDefinition exportName definition rangeStart rangeEnd)

requestSelectedExportMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => TimesheetSelection -> ExportJobType -> Maybe (Id PayrollWorkbookConfiguration) -> Day -> Day -> IO (Either ExportFailure (LiveMutationResult ExportJob))
requestSelectedExportMutation selection exportType configurationId rangeStart rangeEnd =
    case (exportType, configurationId) of
        (PayrollWorkbookXlsx, Just configurationId) ->
            fetchSavedPayrollWorkbookConfiguration configurationId >>= \case
                Left _ -> pure (Left (ExportMessage "That Payroll Workbook configuration is unavailable. Close the dialog and choose an existing export."))
                Right configuration -> requestExportMutation (requestPayrollWorkbookXlsxExportWithSelection selection configuration.savedPayrollWorkbookConfigurationRecord.name configuration.savedPayrollWorkbookConfigurationDefinition rangeStart rangeEnd)
        (_, Just _) -> pure (Left (ExportMessage "This configuration can only generate Payroll Workbooks."))
        (_, Nothing) -> requestExportMutation (requestFixedExportWithSelection selection exportType rangeStart rangeEnd)

-- Keep the database context abstract until the durable transaction supplies it;
-- a pre-built IO action would perform export writes on the outer connection.
requestExportMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => ((?modelContext :: ModelContext) => IO (Either ExportFailure ExportJob)) -> IO (Either ExportFailure (LiveMutationResult ExportJob))
requestExportMutation requestExport = do
    outcome <-
        withDurableLiveMutationOutcome publicationFor requestExport
    pure (fmap (\exportJob -> liveMutationResult exportJob (exportJobTouchedResources exportJob)) outcome)
    where
        publicationFor = \case
            Left _ -> Nothing
            Right exportJob -> Just ("export.create", Set.fromList (exportJobTouchedResources exportJob))

createPayrollWorkbookConfigurationMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => NewPayrollWorkbookConfiguration -> IO (Either PayrollWorkbookConfigurationError (LiveMutationResult SavedPayrollWorkbookConfiguration))
createPayrollWorkbookConfigurationMutation input = do
    transactionResult :: Either HasqlSessionError (Either PayrollWorkbookConfigurationError SavedPayrollWorkbookConfiguration) <-
        Exception.try $
            withDurableLiveMutationOutcome publicationFor $
                createSavedPayrollWorkbookConfigurationInCurrentTransaction input
    case transactionResult of
        Right outcome -> pure (fmap (\configuration -> liveMutationResult configuration [adminExportsResource (unpackId currentVenueId)]) outcome)
        Left sessionError ->
            case payrollWorkbookConfigurationPersistenceError normalizedName sessionError of
                Just configurationError -> pure (Left configurationError)
                Nothing                 -> throwExternalRuntime sessionError
  where
    normalizedName = normalizePayrollWorkbookConfigurationName input.newPayrollWorkbookConfigurationName
    publicationFor = \case
        Left _ -> Nothing
        Right _ -> Just ("payroll_workbook_configuration.create", Set.singleton (adminExportsResource (unpackId currentVenueId)))

updatePayrollWorkbookConfigurationMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => Id PayrollWorkbookConfiguration -> UpdatePayrollWorkbookConfiguration -> IO (Either PayrollWorkbookConfigurationError (LiveMutationResult SavedPayrollWorkbookConfiguration))
updatePayrollWorkbookConfigurationMutation configurationId input = do
    transactionResult :: Either HasqlSessionError (Either PayrollWorkbookConfigurationError SavedPayrollWorkbookConfiguration) <-
        Exception.try $
            withDurableLiveMutationOutcome publicationFor do
                lockedRows :: [Only UUID] <- unsafeSqlQuery
                    "SELECT id FROM payroll_workbook_configurations WHERE id = ? AND venue_id = ? FOR UPDATE"
                    (unpackId configurationId, unpackId currentVenueId)
                if null lockedRows
                    then pure (Left PayrollWorkbookConfigurationNotFound)
                    else updateSavedPayrollWorkbookConfigurationInCurrentTransaction configurationId input
    case transactionResult of
        Right outcome -> pure (fmap (\configuration -> liveMutationResult configuration [adminExportsResource (unpackId currentVenueId)]) outcome)
        Left sessionError ->
            case payrollWorkbookConfigurationPersistenceError normalizedName sessionError of
                Just configurationError -> pure (Left configurationError)
                Nothing                 -> throwExternalRuntime sessionError
  where
    normalizedName = normalizePayrollWorkbookConfigurationName input.updatePayrollWorkbookConfigurationName
    publicationFor = \case
        Left _ -> Nothing
        Right _ -> Just ("payroll_workbook_configuration.update", Set.singleton (adminExportsResource (unpackId currentVenueId)))

deletePayrollWorkbookConfigurationMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => Bool -> Id PayrollWorkbookConfiguration -> IO (Either PayrollWorkbookConfigurationError (LiveMutationResult ()))
deletePayrollWorkbookConfigurationMutation confirmDisableReports configurationId = do
    outcome <-
        withDurableLiveMutationOutcome publicationFor do
            withPayrollReportVenueLock (unpackId currentVenueId)
            -- QueryBuilder has no row-lock combinator. Serialize concurrent
            -- delete confirmations so a request that becomes stale resolves to
            -- NotFound instead of attempting a second delete.
            lockedRows :: [Only UUID] <- unsafeSqlQuery
                "SELECT id FROM payroll_workbook_configurations WHERE id = ? AND venue_id = ? FOR UPDATE"
                (unpackId configurationId, unpackId currentVenueId)
            if null lockedRows
                then pure (Left PayrollWorkbookConfigurationNotFound)
                else deleteSavedPayrollWorkbookConfigurationInCurrentTransaction confirmDisableReports configurationId
    pure (fmap (\() -> liveMutationResult () [adminExportsResource (unpackId currentVenueId)]) outcome)
  where
    publicationFor = \case
        Left _ -> Nothing
        Right () -> Just ("payroll_workbook_configuration.delete", Set.singleton (adminExportsResource (unpackId currentVenueId)))

recordExportDownloadMutation :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => ExportJob -> IO (LiveMutationResult ExportJob)
recordExportDownloadMutation exportJob =
    withDurableLiveMutation "export.download" do
        updatedExportJob <- recordExportDownload exportJob
        pure (liveMutationResult updatedExportJob (exportJobTouchedResources updatedExportJob))

exportJobTouchedResources :: ExportJob -> [SurfaceResourceValue]
exportJobTouchedResources exportJob =
    [adminExportsResource exportJob.venueId]
