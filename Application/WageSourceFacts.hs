module Application.WageSourceFacts
    ( WageSourceFacts (..)
    , loadWageSourceFactsFor
    , sourceDiagnosticsForFacts
    ) where

import Application.Helper.WeekBoundaries (startOfWeekFor)
import Application.PublicHolidays.Override
import Application.WageSourcePolicy
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Generated.Types
import IHP.ControllerPrelude

data WageSourceFacts = WageSourceFacts
    { factFwcSnapshots                         :: ![FwcSnapshot]
    , factDataVicSnapshots                     :: ![DataVicSnapshot]
    , factPublicHolidays                       :: ![PublicHoliday]
    , factPublicHolidayOverrides               :: ![PublicHolidayOverride]
    , factVenueConfigs                         :: !(Map.Map UUID VenueConfig)
    , factValidImportedPayItemIdsByVenue       :: !(Map.Map UUID (Set.Set UUID))
    , factUnavailableImportedPayItemIdsByVenue :: !(Map.Map UUID (Set.Set UUID))
    }

loadWageSourceFactsFor :: (?modelContext :: ModelContext) => [UUID] -> Set.Set Integer -> IO WageSourceFacts
loadWageSourceFactsFor venueIds targetYears = do
    syncRuns <- query @FwcMapdSyncRun |> orderByAsc #startedAt |> fetch
    venueConfigs <- if null venueIds
        then pure []
        else query @VenueConfig |> filterWhereIn (#venueId, List.nub venueIds) |> fetch
    importedPayItems <- if null venueIds
        then pure []
        else query @XeroImportedPayItem
            |> filterWhereIn (#venueId, List.nub venueIds)
            |> filterWhere (#archivedAt, Nothing)
            |> fetch
    holidays <- if Set.null targetYears
        then pure []
        else query @PublicHoliday
            |> filterWhere (#jurisdiction, "VIC" :: Text)
            |> filterWhere (#isRegional, False)
            |> fetch
    imports <- if Set.null targetYears then pure [] else query @PublicHolidayImportBatch
        |> filterWhere (#jurisdiction, "VIC" :: Text)
        |> fetch
    overrides <- if Set.null targetYears then pure [] else fetchActivePublicHolidayOverrides
    pure WageSourceFacts
        { factFwcSnapshots = map fwcSnapshotFromRun syncRuns
        , factDataVicSnapshots = dataVicSnapshotsFromImports targetYears imports
        , factPublicHolidays = holidays
        , factPublicHolidayOverrides = overrides
        , factVenueConfigs = Map.fromList [(config.venueId, config) | config <- venueConfigs]
        , factValidImportedPayItemIdsByVenue = importedPayItemIdsByVenue (filter (.providerAvailable) importedPayItems)
        , factUnavailableImportedPayItemIdsByVenue = importedPayItemIdsByVenue (filter (not . (.providerAvailable)) importedPayItems)
        }

importedPayItemIdsByVenue :: [XeroImportedPayItem] -> Map.Map UUID (Set.Set UUID)
importedPayItemIdsByVenue items =
    Map.fromListWith Set.union
        [ (item.venueId, Set.singleton (unpackId item.id))
        | item <- items
        ]

sourceDiagnosticsForFacts :: PolicyClock -> WageSourceFacts -> UUID -> Day -> Set.Set Integer -> SourceRequirement -> [SourceDiagnostic]
sourceDiagnosticsForFacts clock facts venueId workedOn targetYears requirement =
    case decision.draftDecision of
        DraftSourcesReady -> overrideDiagnostics
        DraftSourceWarning allDiagnostics -> allDiagnostics <> overrideDiagnostics
  where
    protectedYears = Set.intersection targetYears (overriddenYears facts.factPublicHolidayOverrides)
    readyYears = usableOverrideYears clock.now facts.factPublicHolidays facts.factPublicHolidayOverrides
    -- Never fall back to old imported_at values for an expired/broken override.
    -- Provider health alerts continue to use the unmodified DataVic snapshots.
    overrideDiagnostics
        | requirement /= HospitalityAwardSources = []
        | otherwise = map DataVicSnapshotMissing (Set.toAscList (protectedYears `Set.difference` readyYears))
    weekStartsOnIndex = maybe 1 (.rosterWeekStartsOn) (Map.lookup venueId facts.factVenueConfigs)
    decision = evaluateWageSourcePolicy clock WageSourcePolicyInput
        { sourceRequirement = requirement
        , payWeekStart = startOfWeekFor weekStartsOnIndex workedOn
        , venueWeekStartsOn = weekdayIndexToDayOfWeek weekStartsOnIndex
        , applicableDataVicTargetYears = targetYears `Set.difference` protectedYears
        , fwcSnapshots = facts.factFwcSnapshots
        , dataVicSnapshots = facts.factDataVicSnapshots
        }

fwcSnapshotFromRun :: FwcMapdSyncRun -> FwcSnapshot
fwcSnapshotFromRun run = FwcSnapshot
    { fwcSnapshotMetadata = SourceSnapshot
        { completedAt = fromMaybe run.startedAt run.finishedAt
        , status = if completeHospitalitySuccess then CompleteSuccess else statusFromRun run.status
        }
    , provenance = if completeHospitalitySuccess then ValidatedMapdSnapshot else UnvalidatedFwcCandidate
    }
  where
    completeHospitalitySuccess = run.status == "succeeded" && 9 `elem` run.syncedAwardFixedIds

statusFromRun :: Text -> SnapshotStatus
statusFromRun "failed"    = FailedCandidate
statusFromRun "succeeded" = IncompleteCandidate
statusFromRun _           = IncompleteCandidate

dataVicSnapshotsFromImports :: Set.Set Integer -> [PublicHolidayImportBatch] -> [DataVicSnapshot]
dataVicSnapshotsFromImports targetYears imports =
    [ DataVicSnapshot
        { targetYear = year
        , snapshot = SourceSnapshot importedAt CompleteSuccess
        , coverage = StatewideVictoria
        }
    | (year, importedAt) <- Set.toAscList successfulImports
    ]
  where
    successfulImports = Set.fromList
        [ (year, receipt.acceptedAt)
        | receipt <- imports
        , year <- map fromIntegral receipt.targetYears
        , Set.member year targetYears
        ]

weekdayIndexToDayOfWeek :: Int -> DayOfWeek
weekdayIndexToDayOfWeek = \case
    0 -> Sunday
    1 -> Monday
    2 -> Tuesday
    3 -> Wednesday
    4 -> Thursday
    5 -> Friday
    6 -> Saturday
    _ -> Monday
