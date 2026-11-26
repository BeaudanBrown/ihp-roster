-- | Structured export failures stay independent of HTTP and HTML. IDs originate
-- from the caller's authorised entry snapshot, never from a client error string.
module Application.Helper.Export.Failure
    ( ExportFailure (..)
    , ExportEntryFailure (..)
    , ExportSupportReport (..)
    , collectPayrollTimingFailures
    , exportSupportReportTitle
    , loadCheckedExportCalculations
    , renderExportSupportReport
    ) where

import Application.Helper.Export.HourlyBreakdown (wageCentsForEntryBySlot)
import Application.Helper.Export.PayrollWorkbookModel (validateCalculationTiming)
import Application.VenueTime.Model (decodeTimesheetTiming,
                                    storedInstantLocalTime)
import Application.WageEngine (WageCalculation)
import Application.WageSourceEnforcement (WageEntryOutcome (..),
                                          evaluateDraftWageEntriesAt,
                                          finalWageEntryResult,
                                          renderWageEntryFailures)
import Application.WageSourcePolicy (PolicyClock (..))
import Control.Monad (void)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude

data ExportFailure
    = ExportMessage Text
    | ExportEntryFailures [ExportEntryFailure]
    deriving (Eq, Show)

data ExportEntryFailure = ExportEntryFailure
    { entryFailureId        :: !(Id TimesheetEntry)
    , entryFailureDate      :: !Day
    , entryFailureStaffId   :: !UUID
    , entryFailureStaffName :: !(Maybe Text)
    , entryFailureStart     :: !(Maybe LocalTime)
    , entryFailureEnd       :: !(Maybe LocalTime)
    , entryFailureMessage   :: !Text
    }
    deriving (Eq, Show)

collectPayrollTimingFailures :: [TimesheetEntry] -> Map.Map UUID Staff -> Map.Map UUID WageCalculation -> [ExportEntryFailure]
collectPayrollTimingFailures entries staffById calculations =
    [ entryFailureFor staffById entry message
    | entry <- entries
    , Left message <- [validate entry]
    ]
  where
    validate entry = do
        case decodeTimesheetTiming entry of
            Left _  -> Left "The recorded shift or break interval is invalid."
            Right _ -> Right ()
        calculation <- maybe (Left "The approved wage calculation is missing.") Right (Map.lookup (unpackId entry.id) calculations)
        validateCalculationTiming entry calculation
        void (wageCentsForEntryBySlot entry calculation)

entryFailureFor :: Map.Map UUID Staff -> TimesheetEntry -> Text -> ExportEntryFailure
entryFailureFor staffById entry message =
    ExportEntryFailure entry.id entry.operationalDate entry.staffId
        ((\staff -> staff.firstName <> " " <> staff.lastName) <$> Map.lookup entry.staffId staffById)
        (either (const Nothing) Just (storedInstantLocalTime entry.timezone entry.startsAt))
        (either (const Nothing) Just (storedInstantLocalTime entry.timezone entry.endsAt))
        message

-- Evaluate final-pay authority once for the whole snapshot. Keep failures while
-- validating the remaining entries, but never return a partial success.
loadCheckedExportCalculations :: (?modelContext :: ModelContext) =>
    [TimesheetEntry] -> Map.Map UUID Staff -> IO (Either ExportFailure [WageCalculation])
loadCheckedExportCalculations entries staffById = do
    now <- getCurrentTime
    outcomes <- evaluateDraftWageEntriesAt (PolicyClock now) entries
    let results = Map.fromList [(outcome.outcomeEntryId, finalWageEntryResult outcome) | outcome <- outcomes]
        calculations = Map.mapMaybe (either (const Nothing) Just) results
        sourceFailures =
            [ entryFailureFor staffById entry message
            | entry <- entries
            , message <- case Map.lookup (unpackId entry.id) results of
                Nothing -> ["The approved wage calculation is missing."]
                Just (Left failures) -> [renderWageEntryFailures "" failures]
                Just (Right _) -> []
            ]
        validEntries = filter (\entry -> Map.member (unpackId entry.id) calculations) entries
        failures = List.sortOn (\failure -> (failure.entryFailureDate, failure.entryFailureId))
            (sourceFailures <> collectPayrollTimingFailures validEntries staffById calculations)
    pure $ if null failures
        then Right [calculation | entry <- entries, Just calculation <- [Map.lookup (unpackId entry.id) calculations]]
        else Left (ExportEntryFailures failures)

-- | Private support context for a blocked export. Only Bepis support reads the
-- rendered report; managers never see these identifiers or internal messages.
data ExportSupportReport = ExportSupportReport
    { supportReportVenueId       :: !(Id Venue)
    , supportReportVenueName     :: !Text
    , supportReportExportType    :: !Text
    , supportReportConfiguration :: !Text
    , supportReportRangeStart    :: !Day
    , supportReportRangeEnd      :: !Day
    , supportReportSelection     :: !Text
    , supportReportFailures      :: ![ExportEntryFailure]
    }
    deriving (Eq, Show)

exportSupportReportTitle :: Text
exportSupportReportTitle = "Payroll export blocked"

-- | Render within the feedback content limit. Every header fact is retained;
-- affected timesheets are listed in order until the limit, then counted.
renderExportSupportReport :: Int -> ExportSupportReport -> Text
renderExportSupportReport limit report =
    Text.take limit (header <> listed (zip [1 :: Int ..] report.supportReportFailures) (Text.length header))
  where
    total = length report.supportReportFailures
    header = Text.unlines
        [ "A payroll export was blocked by timesheet data. The manager sent these details from the blocked export dialog."
        , ""
        , "Venue: " <> report.supportReportVenueName <> " (" <> tshow report.supportReportVenueId <> ")"
        , "Export type: " <> report.supportReportExportType
        , "Configuration: " <> report.supportReportConfiguration
        , "Period: " <> tshow report.supportReportRangeStart <> " to " <> tshow report.supportReportRangeEnd
        , "Selection: " <> report.supportReportSelection
        , "Affected timesheets: " <> tshow total
        ]
    listed [] _ = ""
    listed ((index, failure) : rest) used
        | used + Text.length block + Text.length (omitted (total - index)) <= limit = block <> listed rest (used + Text.length block)
        | otherwise = omitted (total - index + 1)
      where
        block = renderFailure index failure
    omitted count
        | count <= 0 = ""
        | otherwise = "\n" <> tshow count <> " more affected timesheets omitted (content limit). Retry the export with the same period to list them.\n"
    renderFailure index failure = Text.unlines
        [ ""
        , tshow index <> ". Timesheet " <> tshow failure.entryFailureId
        , "Staff: " <> fromMaybe "Unknown staff" failure.entryFailureStaffName <> " (" <> tshow failure.entryFailureStaffId <> ")"
        , "Date: " <> tshow failure.entryFailureDate <> renderInterval failure
        , "Error: " <> Text.take 1200 failure.entryFailureMessage
        ]
    renderInterval failure = case (failure.entryFailureStart, failure.entryFailureEnd) of
        (Just start, Just end) -> "; interval " <> tshow start <> " to " <> tshow end
        _ -> "; interval unavailable"
