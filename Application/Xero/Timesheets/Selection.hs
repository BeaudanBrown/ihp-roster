module Application.Xero.Timesheets.Selection
    ( fetchPreparationSelectionCandidates
    , withApprovedCandidateSelection
    , preparationSelectionIsApprovedDefault
    , reselectApprovedCandidates
    , savePreparationSelection
    ) where

import Application.Helper.TimesheetSelection
import Application.Helper.XeroTimesheetReadiness (XeroTimesheetReadinessRequest (..))
import Application.Xero.Timesheets.Prepare.Helpers (preparationReadinessRequest)
import Application.Xero.Timesheets.Preview (fetchPreviewInput, XeroTimesheetPreviewInput (..))
import qualified Data.Aeson as Aeson
import Generated.Types
import IHP.ControllerPrelude

fetchPreparationSelectionCandidates :: (?modelContext :: ModelContext) => XeroTimesheetPreparationRun -> IO [TimesheetEntry]
fetchPreparationSelectionCandidates run =
    case preparationReadinessRequest run [] of
        Left _ -> pure []
        Right request -> do
            connection <- query @XeroConnection
                |> filterWhere (#id, Id run.xeroConnectionId)
                |> filterWhere (#venueId, run.venueId)
                |> filterWhere (#connectionStatus, "active")
                |> fetchOneOrNothing
            case connection of
                Nothing -> pure []
                Just connection -> (.previewTimesheetEntries) <$> fetchPreviewInput request { readinessSelection = AllEligible } connection

-- | Period selection's default selection: every approved candidate in the run's
-- period, with any earlier preview discarded. The caller persists the record.
withApprovedCandidateSelection :: (?modelContext :: ModelContext) => XeroTimesheetPreparationRun -> IO XeroTimesheetPreparationRun
withApprovedCandidateSelection run = do
    candidates <- fetchPreparationSelectionCandidates run
    pure (run
        |> set #selectedEntriesJson (Just (Aeson.toJSON (map timesheetSelectionIdentity candidates)))
        |> set #previewPayloadJson (Aeson.object []))

-- | The unapproved-timesheet review sits between period selection and the
-- shift checklist. No stage marker is persisted, so a run counts as still at
-- review only while it is unfinished and its saved selection still covers
-- exactly the approved candidates (the period-selection default). A run whose
-- checklist selection was edited, or that was submitted, keeps its selection.
preparationSelectionIsApprovedDefault :: (?modelContext :: ModelContext) => XeroTimesheetPreparationRun -> IO Bool
preparationSelectionIsApprovedDefault run
    | not (preparationRunAtReviewStage run) = pure False
    | otherwise = case savedSelectionEntryIds run of
        Nothing -> pure False
        Just saved -> do
            candidates <- fetchPreparationSelectionCandidates run
            pure (sort saved == sort (map (unpackId . (.id)) candidates))

-- | Re-apply the period-selection default after review approvals, under the
-- run lock and only if the run is unchanged since the caller's
-- 'preparationSelectionIsApprovedDefault' check (no checklist save meanwhile).
reselectApprovedCandidates :: (?modelContext :: ModelContext) => Id Venue -> Id XeroTimesheetPreparationRun -> UTCTime -> IO Bool
reselectApprovedCandidates venueId runId expectedUpdatedAt = withTransaction do
    locked :: [Only UUID] <- unsafeSqlQuery
        "SELECT id FROM xero_timesheet_preparation_runs WHERE id = ? AND venue_id = ? FOR UPDATE"
        (unpackId runId, unpackId venueId)
    case locked of
        [] -> pure False
        _ -> do
            run <- fetch runId
            if run.updatedAt /= expectedUpdatedAt || not (preparationRunAtReviewStage run)
                then pure False
                else do
                    _ <- withApprovedCandidateSelection run >>= updateRecord
                    pure True

preparationRunAtReviewStage :: XeroTimesheetPreparationRun -> Bool
preparationRunAtReviewStage run =
    isNothing run.completedAt
        && isNothing run.xeroSubmissionRunId
        && isJust run.payPeriodStart
        && isJust run.payPeriodEnd
        && run.status `notElem` [XeroTimesheetPreparationRunStatusEnumSubmitted, XeroTimesheetPreparationRunStatusEnumFailed, Cancelled]

savedSelectionEntryIds :: XeroTimesheetPreparationRun -> Maybe [UUID]
savedSelectionEntryIds run = do
    value <- run.selectedEntriesJson
    case Aeson.fromJSON value of
        Aeson.Success identities -> Just (map (\identity -> identity.entryId) (identities :: [TimesheetSelectionIdentity]))
        Aeson.Error _ -> Nothing

-- The caller has owner/support authorization; venue and stale-run checks remain
-- inside this write boundary. No selected set can leak into another preparation.
savePreparationSelection :: (?modelContext :: ModelContext) => Id Venue -> Id XeroTimesheetPreparationRun -> UTCTime -> TimesheetSelection -> IO (Either Text XeroTimesheetPreparationRun)
savePreparationSelection venueId runId expectedUpdatedAt selection = withTransaction do
    locked :: [Only UUID] <- unsafeSqlQuery
        "SELECT id FROM xero_timesheet_preparation_runs WHERE id = ? AND venue_id = ? FOR UPDATE"
        (unpackId runId, unpackId venueId)
    case locked of
        [] -> pure (Left "Preparation was not found for this venue.")
        _ -> do
            run <- fetch runId
            if run.updatedAt /= expectedUpdatedAt || isJust run.completedAt || isJust run.xeroSubmissionRunId
                then pure (Left "Preparation changed. Reopen Choose shifts and review again.")
                else case (run.payPeriodStart, run.payPeriodEnd, selection) of
                    (Just start, Just end, ExplicitSelection _) -> do
                        candidates <- fetchPreparationSelectionCandidates run
                        case validateTimesheetSelection run.venueId start end selection candidates of
                            Left failure -> pure (Left (renderTimesheetSelectionFailure failure))
                            Right entries -> Right <$> (run
                                |> set #selectedEntriesJson (Just (Aeson.toJSON (map timesheetSelectionIdentity entries)))
                                |> set #previewPayloadJson (Aeson.object [])
                                |> set #readinessSnapshotJson (Aeson.object [])
                                |> set #errorSummary Nothing
                                |> updateRecord)
                    _ -> pure (Left "Choose a period and at least one shift before continuing.")
