-- | Manager-only plain-text notes attached to one roster day.
--
-- Notes are never copied, templated, exported, or emailed. They are editable on
-- Published and closed days, so mutations here deliberately do not require the
-- Draft publication state that shift edits require.
module Web.RosterWeeks.DayNotes
    ( DayNoteSaveOutcome (..)
    , DayNoteDeleteOutcome (..)
    , DayNoteView (..)
    , dayNoteMaxLength
    , dayNoteViewFor
    , fetchDayNoteForDate
    , fetchDayNotesForDays
    , normalizeDayNoteBody
    , rosterDayNotesTouchedResources
    , saveRosterDayNote
    , deleteRosterDayNote
    ) where

import Application.Helper.FrontendContract.Surface.Roster.Resource (rosterDayNotesResource)
import Application.Helper.SurfaceResource
import Application.RosterPublication.Mutations (withRosterWindowDateLockInCurrentTransaction)
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Web.Controller.Prelude
import Web.RosterWeeks.DateRange (RosterWindowScope (..),
                                  materializeRosterWindow,
                                  rosterWindowDates)

dayNoteMaxLength :: Int
dayNoteMaxLength = 1000

-- | A note as shown to managers, with the editor's email for attribution.
data DayNoteView = DayNoteView
    { dayNoteBody          :: !Text
    , dayNoteRevision      :: !Int
    , dayNoteUpdatedAt     :: !UTCTime
    , dayNoteUpdatedByText :: !Text
    }
    deriving (Eq, Show)

data DayNoteSaveOutcome
    = DayNoteSaved
    | DayNoteDeletedByEmptySave
    | DayNoteConflict
    | DayNoteTooLong
    | DayNoteWindowMissing
    deriving (Eq, Show)

data DayNoteDeleteOutcome
    = DayNoteRemoved
    | DayNoteDeleteConflict
    deriving (Eq, Show)

-- | Trim surrounding whitespace and normalise line endings so the stored text
-- always satisfies the table's trimmed, 1..1000 character check.
normalizeDayNoteBody :: Text -> Text
normalizeDayNoteBody =
    Text.strip . Text.replace "\r" "\n" . Text.replace "\r\n" "\n"

rosterDayNotesTouchedResources :: RosterWindowScope -> [SurfaceResourceValue]
rosterDayNotesTouchedResources scope =
    [rosterDayNotesResource (unpackId scope.rosterWindowRosterGroupId) scope.rosterWindowStart scope.rosterWindowEnd]

dayNoteViewFor :: (?modelContext :: ModelContext) => RosterDayNote -> IO DayNoteView
dayNoteViewFor note = do
    editor <- fetch (Id note.updatedByUserId :: Id User)
    pure DayNoteView
        { dayNoteBody = note.body
        , dayNoteRevision = note.revision
        , dayNoteUpdatedAt = note.updatedAt
        , dayNoteUpdatedByText = editor.email
        }

fetchDayNoteForDate :: (?modelContext :: ModelContext) => Id Venue -> Id RosterGroup -> Day -> IO (Maybe RosterDayNote)
fetchDayNoteForDate venueId rosterGroupId operationalDate = do
    maybeDay <- query @RosterDay
        |> filterWhere (#venueId, unpackId venueId)
        |> filterWhere (#rosterGroupId, unpackId rosterGroupId)
        |> filterWhere (#operationalDate, operationalDate)
        |> fetchOneOrNothing
    case maybeDay of
        Nothing -> pure Nothing
        Just day ->
            query @RosterDayNote
                |> filterWhere (#rosterDayId, unpackId day.id)
                |> filterWhere (#venueId, unpackId venueId)
                |> fetchOneOrNothing

-- | Notes for the given persisted days, keyed by roster day id.
fetchDayNotesForDays :: (?modelContext :: ModelContext) => Id Venue -> [RosterDay] -> IO (Map UUID RosterDayNote)
fetchDayNotesForDays _ [] = pure Map.empty
fetchDayNotesForDays venueId rosterDays = do
    notes <- query @RosterDayNote
        |> filterWhere (#venueId, unpackId venueId)
        |> filterWhereIn (#rosterDayId, map (unpackId . (.id)) rosterDays)
        |> fetch
    pure (Map.fromList [(note.rosterDayId, note) | note <- notes])

-- | Create, update, or (for an empty body) delete a day's note. The caller has
-- already authorised the manager and the roster group. A save whose
-- @expectedRevision@ differs from the stored revision (0 = no note yet) is a
-- conflict and changes nothing.
saveRosterDayNote ::
    (?modelContext :: ModelContext) =>
    Id User ->
    RosterWindowScope ->
    Day ->
    Int ->
    Text ->
    IO DayNoteSaveOutcome
saveRosterDayNote actorId scope operationalDate expectedRevision rawBody
    | Text.length body > dayNoteMaxLength = pure DayNoteTooLong
    | operationalDate `notElem` rosterWindowDates scope.rosterWindowStart = pure DayNoteWindowMissing
    | otherwise = withNoteLock scope do
        existing <- fetchDayNoteForDate scope.rosterWindowVenueId scope.rosterWindowRosterGroupId operationalDate
        let storedRevision = maybe 0 (.revision) existing
        if storedRevision /= expectedRevision
            then pure DayNoteConflict
            else case (existing, Text.null body) of
                (Nothing, True) -> pure DayNoteDeletedByEmptySave
                (Just note, True) -> deleteRecord note >> pure DayNoteDeletedByEmptySave
                (Just note, False) -> do
                    now <- getCurrentTime
                    _ <- note
                        |> set #body body
                        |> set #revision (note.revision + 1)
                        |> set #updatedByUserId (unpackId actorId)
                        |> set #updatedAt now
                        |> updateRecord
                    pure DayNoteSaved
                (Nothing, False) ->
                    ensureNoteRosterDay scope operationalDate >>= \case
                        Nothing -> pure DayNoteWindowMissing
                        Just rosterDay -> do
                            _ <- newRecord @RosterDayNote
                                |> set #venueId (unpackId scope.rosterWindowVenueId)
                                |> set #rosterDayId (unpackId rosterDay.id)
                                |> set #body body
                                |> set #revision 1
                                |> set #createdByUserId (unpackId actorId)
                                |> set #updatedByUserId (unpackId actorId)
                                |> createRecord
                            pure DayNoteSaved
  where
    body = normalizeDayNoteBody rawBody

deleteRosterDayNote ::
    (?modelContext :: ModelContext) =>
    Id User ->
    RosterWindowScope ->
    Day ->
    Int ->
    IO DayNoteDeleteOutcome
deleteRosterDayNote _actorId scope operationalDate expectedRevision = withNoteLock scope do
    existing <- fetchDayNoteForDate scope.rosterWindowVenueId scope.rosterWindowRosterGroupId operationalDate
    case existing of
        Just note
            | note.revision == expectedRevision -> deleteRecord note >> pure DayNoteRemoved
            | otherwise -> pure DayNoteDeleteConflict
        Nothing
            | expectedRevision == 0 -> pure DayNoteRemoved
            | otherwise -> pure DayNoteDeleteConflict

withNoteLock :: (?modelContext :: ModelContext) => RosterWindowScope -> IO value -> IO value
withNoteLock scope =
    withRosterWindowDateLockInCurrentTransaction
        scope.rosterWindowVenueId
        scope.rosterWindowRosterGroupId
        scope.rosterWindowStart
        scope.rosterWindowEnd

-- | The persisted day a new note attaches to. A fully missing or all-Draft
-- window is materialised exactly as any first roster edit does; a missing day
-- inside a window that already holds non-Draft days cannot be materialised and
-- is reported as unavailable instead of failing the request.
ensureNoteRosterDay :: (?modelContext :: ModelContext) => RosterWindowScope -> Day -> IO (Maybe RosterDay)
ensureNoteRosterDay scope operationalDate = do
    let findDay = query @RosterDay
            |> filterWhere (#venueId, unpackId scope.rosterWindowVenueId)
            |> filterWhere (#rosterGroupId, unpackId scope.rosterWindowRosterGroupId)
            |> filterWhere (#operationalDate, operationalDate)
            |> fetchOneOrNothing
    existing <- findDay
    case existing of
        Just day -> pure (Just day)
        Nothing -> do
            windowDays <- query @RosterDay
                |> filterWhere (#venueId, unpackId scope.rosterWindowVenueId)
                |> filterWhere (#rosterGroupId, unpackId scope.rosterWindowRosterGroupId)
                |> filterWhereGreaterThanOrEqualTo (#operationalDate, scope.rosterWindowStart)
                |> filterWhereLessThan (#operationalDate, scope.rosterWindowEnd)
                |> fetch
            if any ((/= Draft) . (.publicationState)) windowDays
                then pure Nothing
                else do
                    (days, _) <- materializeRosterWindow scope
                    pure (find ((== operationalDate) . (.operationalDate)) days)
