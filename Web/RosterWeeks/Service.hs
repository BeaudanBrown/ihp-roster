module Web.RosterWeeks.Service
    ( copyRosterSlotToDay
    , copyRosterWindowByDates
    , ensureRosterDayHasMinimumRows
    , fetchActiveStaffForCurrentVenue
    , rosterSlotCopyAmbiguousEndpoints
    , resolveRosterTimelineTargetBoundaries
    , rosterSlotTimesheetSourceChanged
    , rosterWindowCopyAmbiguousEndpoints
    , RosterCopyError (..)
    , RosterCopyFault (..)
    , rosterCopySafeMessage
    , recordRosterCopyError
    , copyRosterWindowByDatesWithFault
    , withRosterCopyTransaction
    , publishRequiredFieldsMessage
    , rosterSlotBlocksPublish
    , rosterSlotHasValidStartEnd
    , validateRosterDaysCanPublish
    , validateRosterSlotForPersistence
    , validateRosterSlotsForPersistence
    ) where

import Application.Error.Domain
import Application.Error.Telemetry (recordAppError)
import Application.Error.Transaction (withAppResultTransaction)
import Application.Error.Types
import qualified Application.Helper.RosterAwardDuration as RosterAwardDuration
import Application.PayAssignment
import Application.RosterShiftAssignment (RosterShiftAssignment (OpenAssignment, StaffAssignment),
                                          copyRosterShiftAssignment,
                                          rosterShiftAssignment)
import Application.Staff.Mutations (withStaffOperationalLocksInCurrentTransaction)
import Application.StaffSalary (fetchActiveStaffSalaries,
                                rosterStaffPayAssignment, staffPayAssignmentOn)
import Application.VenueTime (RepeatedTimeOccurrence)
import Application.VenueTime.Model
import qualified Application.VenueTime.Seconds as Seconds
import Control.Monad (void)
import Control.Monad.Trans.Except (ExceptT, runExceptT, throwE)
import qualified Data.Bifunctor as Bifunctor
import Data.Either (isRight)
import qualified Data.Map.Strict as Map
import qualified Data.Time.Calendar as Calendar
import Data.Traversable (traverse)
import GHC.Generics (Generic)
import Web.Controller.Prelude
import Web.RosterWeeks.Dom (minimumOpenRosterRows)

fetchActiveStaffForCurrentVenue :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Id Staff -> IO (Maybe Staff)
fetchActiveStaffForCurrentVenue staffId =
    fetchOneOrNothing $ query @Staff
        |> filterWhere (#id, staffId)
        |> filterWhere (#venueId, unpackId currentVenueId)
        |> filterWhere (#isActive, True)
        |> filterWhere (#archivedAt, Nothing)

rosterSlotTimesheetSourceChanged :: RosterSlot -> RosterSlot -> Bool
rosterSlotTimesheetSourceChanged previous next =
    previous.assignmentState /= next.assignmentState
        || previous.staffId /= next.staffId
        || previous.startsAt /= next.startsAt
        || previous.endsAt /= next.endsAt
        || previous.timezone /= next.timezone
        || previous.shiftTypeId /= next.shiftTypeId

copyRosterSlotToDay :: VenueConfig -> RosterDay -> RosterDay -> ShiftCopyOccurrenceSelections -> RosterSlot -> Either BoundaryModelError RosterSlot
copyRosterSlotToDay venueConfig sourceDay targetDay selections slot = do
    let sourceRosterDate = sourceDay.operationalDate
        targetRosterDate = targetDay.operationalDate
    (copiedStartsAt, copiedEndsAt) <- copyRosterSlotBoundariesToDate venueConfig sourceRosterDate targetRosterDate selections slot
    pure $
        slot
            |> set #startsAt copiedStartsAt
            |> set #endsAt copiedEndsAt
            |> set #timezone venueConfig.timezone

copyRosterSlotBoundariesToDate :: VenueConfig -> Day -> Day -> ShiftCopyOccurrenceSelections -> RosterSlot -> Either BoundaryModelError (Maybe UTCTime, Maybe UTCTime)
copyRosterSlotBoundariesToDate _venueConfig sourceRosterDate targetRosterDate selections slot = do
    sourceTiming <- either (Left . rosterIntegrityBoundaryError) Right (decodeRosterShiftTiming slot)
    let source = rosterShiftTimingBoundaries sourceTiming
        sourceStartDate = (authoritativeStartLocalTime source).localDay
        targetStartDate = Calendar.addDays (Calendar.diffDays sourceStartDate sourceRosterDate) targetRosterDate
    copied <- copyAuthoritativeBoundariesToDate targetStartDate selections source
    pure (Just (authoritativeStartsAt copied), Just (authoritativeEndsAt copied))
  where
    rosterIntegrityBoundaryError (RosterShiftTimingInvalid failure) = failure

rosterSlotCopyAmbiguousEndpoints :: VenueConfig -> RosterDay -> RosterDay -> RosterSlot -> Either BoundaryModelError (Bool, Bool)
rosterSlotCopyAmbiguousEndpoints _venueConfig sourceDay targetDay slot = do
    timing <- either (Left . rosterIntegrityBoundaryError) Right (decodeRosterShiftTiming slot)
    let boundaries = rosterShiftTimingBoundaries timing
    pure
        ( endpointIsRepeated (authoritativeStartLocalTime boundaries)
        , endpointIsRepeated (authoritativeEndLocalTime boundaries)
        )
  where
    sourceRosterDate = sourceDay.operationalDate
    targetRosterDate = targetDay.operationalDate
    endpointIsRepeated localTime =
        let targetDate = Calendar.addDays (Calendar.diffDays localTime.localDay sourceRosterDate) targetRosterDate
         in civilBoundaryIsRepeated targetDate localTime.localTimeOfDay
    rosterIntegrityBoundaryError (RosterShiftTimingInvalid failure) = failure

resolveRosterTimelineTargetBoundaries :: Text -> Seconds.Seconds -> Day -> TimeOfDay -> Maybe RepeatedTimeOccurrence -> Either BoundaryModelError AuthoritativeBoundaries
resolveRosterTimelineTargetBoundaries timezone duration targetDate targetStartTime targetStartOccurrence = do
    startsAt <- resolveBoundaryInstant timezone targetDate targetStartTime targetStartOccurrence
    authoritativeBoundariesFromInstants timezone startsAt (Seconds.addTo duration startsAt) Nothing Nothing

data RosterSlotCopyPlan = RosterSlotCopyPlan
    { copiedSourceSlot :: !RosterSlot
    , copiedDayOffset  :: !Int
    , copiedStartsAt   :: !(Maybe UTCTime)
    , copiedEndsAt     :: !(Maybe UTCTime)
    , copiedTimezone   :: !Text
    }

data RosterCopyError
    = RosterCopyBoundaryError !BoundaryModelError
    | RosterCopySameWindow
    | RosterCopySourceWindowUnavailable
    | RosterCopyOccurrenceSelectionRequired
    | RosterCopySourceDayUnavailable
    | RosterCopyTargetDayUnavailable
    | RosterCopySourceLaneUnavailable
    | RosterCopyTargetLaneUnavailable
    | RosterCopyAssignmentInvalid
    | RosterCopyPersistenceRejected
    | RosterCopyStaffUnavailable
    | RosterCopyTargetPublished
    | RosterCopyFaultInjected
    | RosterCopyOperationFailed
    deriving (Eq, Generic, Show)

data RosterCopyFault
    = NoRosterCopyFault
    | FailRosterCopyAfterTargetReset
    | FailRosterCopySourceDayLookup
    | FailRosterCopyTargetDayLookup
    | FailRosterCopySourceLaneLookup
    | FailRosterCopyTargetLaneLookup
    | FailRosterCopyAssignment
    deriving (Eq, Show)

instance DomainError RosterCopyError where
    appErrorProjection copyError = AppErrorProjection
        { safeMessage = rosterCopySafeMessage copyError
        , severity = Blocking
        , recovery = UserFixRequired
        , retryDirective = DoNotRetry
        }

rosterCopySafeMessage :: RosterCopyError -> Text
rosterCopySafeMessage _ = "Roster could not be copied. No changes were saved."

recordRosterCopyError :: RosterCopyError -> IO ()
recordRosterCopyError = recordAppError . projectDomainError

validateRosterDaysCanPublish :: (?modelContext :: ModelContext) => Id Venue -> [RosterDay] -> IO (Maybe Text)
validateRosterDaysCanPublish venueId rosterDays = do
    rosterSlots <-
        if null rosterDays
            then pure []
            else query @RosterSlot
                |> filterWhereIn (#rosterDayId, map (unpackId . (.id)) rosterDays)
                |> filterWhere (#deletedAt, Nothing)
                |> fetch
    let blockingSlots = filter rosterSlotBlocksPublish rosterSlots
    if not (null blockingSlots)
        then pure (Just publishRequiredFieldsMessage)
        else validateRosterSlotsForPersistence venueId rosterSlots

publishRequiredFieldsMessage :: Text
publishRequiredFieldsMessage = "Roster window cannot be Published until every shift has a start time, valid end time, and shift type."

rosterSlotBlocksPublish :: RosterSlot -> Bool
rosterSlotBlocksPublish slot =
    isNothing slot.startsAt
        || isNothing slot.shiftTypeId
        || not (rosterSlotHasValidStartEnd slot)

rosterSlotHasValidStartEnd :: RosterSlot -> Bool
rosterSlotHasValidStartEnd slot =
    case (slot.startsAt, slot.endsAt) of
        (Just startsAt, Just endsAt) ->
            either
                (const False)
                authoritativeRosterIntervalIsOperationallyValid
                (authoritativeBoundariesFromInstants slot.timezone startsAt endsAt Nothing Nothing)
        _ -> False

rosterPayConfigurationMessage :: Text
rosterPayConfigurationMessage = "Resolve pay configuration for the selected staff member or shift type before saving this roster shift."

rosterSlotRequiredFieldsMessage :: Text
rosterSlotRequiredFieldsMessage = "Choose a staff member, valid start/end times, and a shift type before saving this roster shift."

validateRosterSlotForPersistence :: (?modelContext :: ModelContext) => Id Venue -> RosterSlot -> IO (Maybe Text)
validateRosterSlotForPersistence venueId slot
    | isNothing slot.shiftTypeId || not (rosterSlotHasValidStartEnd slot) =
        pure (Just rosterSlotRequiredFieldsMessage)
    | otherwise =
        case rosterShiftAssignment slot of
            Left _ -> pure (Just rosterSlotRequiredFieldsMessage)
            Right OpenAssignment -> pure Nothing
            Right StaffAssignment {} -> do
                disposition <- resolveRosterSlotPayDisposition venueId slot
                case disposition of
                    Left message -> pure (Just message)
                    Right EffectiveRosterOnly -> pure Nothing
                    -- Hourly Award shift-length limits do not apply to a salary.
                    Right EffectiveSalaried -> pure Nothing
                    Right _ -> do
                        maybeStaff <- case slot.staffId of
                            Just staffId -> query @Staff |> filterWhere (#id, Id staffId) |> fetchOneOrNothing
                            Nothing      -> pure Nothing
                        pure do
                            staff <- maybeStaff
                            violation <- rosterSlotAwardDurationViolation staff slot
                            pure (RosterAwardDuration.rosterAwardDurationViolationMessage violation)

validateRosterSlotsForPersistence :: (?modelContext :: ModelContext) => Id Venue -> [RosterSlot] -> IO (Maybe Text)
validateRosterSlotsForPersistence venueId slots =
    firstJustM (map (validateRosterSlotForPersistence venueId) slots)

resolveRosterSlotPayDisposition :: (?modelContext :: ModelContext) => Id Venue -> RosterSlot -> IO (Either Text EffectivePayAssignment)
resolveRosterSlotPayDisposition venueId slot = do
    maybeStaff <- case slot.staffId of
        Just staffId -> query @Staff |> filterWhere (#id, Id staffId) |> fetchOneOrNothing
        Nothing      -> pure Nothing
    maybeShiftType <- case slot.shiftTypeId of
        Just shiftTypeId -> query @ShiftType |> filterWhere (#id, Id shiftTypeId) |> fetchOneOrNothing
        Nothing          -> pure Nothing
    case (maybeStaff, maybeShiftType) of
        (Just staff, Just shiftType)
            | staffIsAvailable venueId staff && shiftTypeIsAvailable venueId shiftType -> do
                activeAwardIds <- fetchActiveReferencedAwardIds staff shiftType
                activeXeroIds <- fetchActiveReferencedXeroIds venueId staff shiftType
                rosterDay <- query @RosterDay |> filterWhere (#id, Id slot.rosterDayId) |> fetchOneOrNothing
                salaries <- fetchActiveStaffSalaries [unpackId staff.id]
                let staffAssignment = maybe (rosterStaffPayAssignment [] staff) (\day -> staffPayAssignmentOn salaries day.operationalDate staff) rosterDay
                    shiftAssignment = ShiftPayAssignment shiftType.payAssignmentMode shiftType.overrideAwardLevelId shiftType.importedXeroPayItemId
                    referencesAvailable = payAssignmentReferencesCurrent activeAwardIds activeXeroIds staffAssignment shiftAssignment
                pure case (referencesAvailable, resolvePayAssignment staffAssignment shiftAssignment) of
                    (True, effective@EffectiveAwardRate {}) -> Right effective
                    (True, effective@EffectiveXeroRate {}) -> Right effective
                    (True, EffectiveRosterOnly) -> Right EffectiveRosterOnly
                    (True, EffectiveSalaried) -> Right EffectiveSalaried
                    _ -> Left rosterPayConfigurationMessage
        _ -> pure (Left rosterPayConfigurationMessage)

staffIsAvailable :: Id Venue -> Staff -> Bool
staffIsAvailable venueId staff =
    staff.venueId == unpackId venueId && staff.isActive && isNothing staff.archivedAt

shiftTypeIsAvailable :: Id Venue -> ShiftType -> Bool
shiftTypeIsAvailable venueId shiftType =
    shiftType.venueId == unpackId venueId && shiftType.isActive && isNothing shiftType.archivedAt

fetchActiveReferencedAwardIds :: (?modelContext :: ModelContext) => Staff -> ShiftType -> IO [Id AwardLevel]
fetchActiveReferencedAwardIds staff shiftType = do
    let ids = nub (catMaybes [staff.defaultAwardLevelId, shiftType.overrideAwardLevelId])
    if null ids
        then pure []
        else map (.id) <$> (query @AwardLevel |> filterWhereIn (#id, ids) |> filterWhere (#isActive, True) |> fetch)

fetchActiveReferencedXeroIds :: (?modelContext :: ModelContext) => Id Venue -> Staff -> ShiftType -> IO [Id XeroImportedPayItem]
fetchActiveReferencedXeroIds venueId staff shiftType = do
    let ids = nub (catMaybes [staff.importedXeroPayItemId, shiftType.importedXeroPayItemId])
    if null ids
        then pure []
        else map (.id) <$> (query @XeroImportedPayItem |> filterWhereIn (#id, ids) |> filterWhere (#venueId, unpackId venueId) |> filterWhere (#archivedAt, Nothing) |> filterWhere (#providerAvailable, True) |> fetch)

rosterSlotAwardDurationViolation :: Staff -> RosterSlot -> Maybe RosterAwardDuration.RosterAwardDurationViolation
rosterSlotAwardDurationViolation staff slot = do
    startsAt <- slot.startsAt
    endsAt <- slot.endsAt
    boundaries <- either (const Nothing) Just (authoritativeBoundariesFromInstants slot.timezone startsAt endsAt Nothing Nothing)
    RosterAwardDuration.rosterAwardDurationViolation staff.employmentBasis boundaries

firstJustM :: Monad m => [m (Maybe value)] -> m (Maybe value)
firstJustM [] = pure Nothing
firstJustM (action : remaining) = do
    result <- action
    maybe (firstJustM remaining) (pure . Just) result

data RosterWindowSlotCopyPlan = RosterWindowSlotCopyPlan
    { windowCopiedSourceSlot :: !RosterSlot
    , windowCopiedTargetDate :: !Day
    , windowCopiedStartsAt   :: !(Maybe UTCTime)
    , windowCopiedEndsAt     :: !(Maybe UTCTime)
    }

copyRosterWindowByDates ::
    (?modelContext :: ModelContext) =>
    ShiftCopyOccurrenceSelections ->
    Id Venue ->
    Id RosterGroup ->
    Day ->
    Day ->
    IO (Either RosterCopyError ())
copyRosterWindowByDates = copyRosterWindowByDatesWithFault NoRosterCopyFault

copyRosterWindowByDatesWithFault ::
    (?modelContext :: ModelContext) =>
    RosterCopyFault ->
    ShiftCopyOccurrenceSelections ->
    Id Venue ->
    Id RosterGroup ->
    Day ->
    Day ->
    IO (Either RosterCopyError ())
copyRosterWindowByDatesWithFault fault selections venueId rosterGroupId sourceStart targetStart = do
    venueConfig <- query @VenueConfig
        |> filterWhere (#venueId, unpackId venueId)
        |> fetchOne
    sourceDays <- fetchWindowDays venueId rosterGroupId sourceStart
    targetDays <- fetchWindowDays venueId rosterGroupId targetStart
    let sourceDayById = Map.fromList [(unpackId day.id, day) | day <- sourceDays]
    sourceSlots <- fetchActiveSlotsForDays sourceDays
    let prepare sourceSlot = do
            sourceDay <- maybe (Left RosterCopySourceDayUnavailable) Right (Map.lookup sourceSlot.rosterDayId sourceDayById)
            let targetDate = Calendar.addDays (Calendar.diffDays sourceDay.operationalDate sourceStart) targetStart
            (startsAt, endsAt) <- Bifunctor.first RosterCopyBoundaryError (copyRosterSlotBoundariesToDate venueConfig sourceDay.operationalDate targetDate selections sourceSlot)
            pure RosterWindowSlotCopyPlan
                { windowCopiedSourceSlot = sourceSlot
                , windowCopiedTargetDate = targetDate
                , windowCopiedStartsAt = startsAt
                , windowCopiedEndsAt = endsAt
                }
    case traverse prepare (filter rosterSlotHasData sourceSlots) of
        Left failure -> pure (Left failure)
        Right plans -> do
            let legacyPlans =
                    [ RosterSlotCopyPlan plan.windowCopiedSourceSlot
                        (fromInteger (Calendar.diffDays plan.windowCopiedTargetDate targetStart))
                        plan.windowCopiedStartsAt
                        plan.windowCopiedEndsAt
                        venueConfig.timezone
                    | plan <- plans
                    ]
            validation <- validateRosterWeekCopyPersistence venueId legacyPlans
            case validation of
                Left failure -> pure (Left failure)
                Right () ->
                    withValidatedRosterWeekCopyStaff venueId legacyPlans do
                        runExceptT (persistRosterWindowCopy fault venueConfig venueId rosterGroupId sourceStart targetStart sourceDays targetDays sourceDayById plans)

withRosterCopyTransaction ::
    (?modelContext :: ModelContext) =>
    ((?modelContext :: ModelContext) => IO (Either RosterCopyError value)) ->
    IO (Either RosterCopyError value)
withRosterCopyTransaction operation = do
    failureRef <- newIORef Nothing
    transactionResult <- withAppResultTransaction do
        operation >>= \case
            Right value -> pure (Right value)
            Left copyError -> do
                writeIORef failureRef (Just copyError)
                recordRosterCopyError copyError
                pure (Left (projectDomainError copyError))
    case transactionResult of
        Right value -> pure (Right value)
        Left _ -> do
            retainedFailure <- readIORef failureRef
            pure (Left (fromMaybe RosterCopyOperationFailed retainedFailure))

persistRosterWindowCopy ::
    (?modelContext :: ModelContext) =>
    RosterCopyFault ->
    VenueConfig ->
    Id Venue ->
    Id RosterGroup ->
    Day ->
    Day ->
    [RosterDay] ->
    [RosterDay] ->
    Map.Map UUID RosterDay ->
    [RosterWindowSlotCopyPlan] ->
    ExceptT RosterCopyError IO ()
persistRosterWindowCopy fault venueConfig venueId rosterGroupId sourceStart targetStart sourceDays targetDays sourceDayById plans = do
    now <- lift getCurrentTime
    forM_ targetDays \day -> do
        activeSlots <- lift $ query @RosterSlot
            |> filterWhere (#rosterDayId, unpackId day.id)
            |> filterWhere (#deletedAt, Nothing)
            |> fetch
        forM_ activeSlots \slot -> lift (void (slot |> set #deletedAt (Just now) |> set #deleteReason (Just "roster_window_replaced") |> updateRecord))
        activeLanes <- lift $ query @RosterLane |> filterWhere (#rosterDayId, unpackId day.id) |> filterWhere (#deletedAt, Nothing) |> fetch
        forM_ activeLanes \lane -> lift (void (lane |> set #deletedAt (Just now) |> set #deleteReason (Just "roster_window_replaced") |> updateRecord))
    forM_ (injectedRosterCopyError fault) throwE
    targetDaysByDate <- lift (materializeCopyTargetDays venueId rosterGroupId sourceStart targetStart sourceDays targetDays)
    sourceLanes <- lift $ if null sourceDays then pure [] else query @RosterLane
        |> filterWhereIn (#rosterDayId, map (unpackId . (.id)) sourceDays)
        |> filterWhere (#deletedAt, Nothing)
        |> fetch
    let sourceLaneById = Map.fromList [(unpackId lane.id, lane) | lane <- sourceLanes]
    targetLaneBySource <- fmap Map.fromList $ forM sourceLanes \sourceLane -> do
        sourceDay <- requireCopyValue RosterCopySourceDayUnavailable (Map.lookup sourceLane.rosterDayId sourceDayById)
        let targetDate = Calendar.addDays (Calendar.diffDays sourceDay.operationalDate sourceStart) targetStart
        targetDay <- requireCopyValue RosterCopyTargetDayUnavailable (Map.lookup targetDate targetDaysByDate)
        targetLane <- lift $ newRecord @RosterLane
            |> set #rosterDayId (unpackId targetDay.id)
            |> set #name sourceLane.name
            |> set #sortOrder sourceLane.sortOrder
            |> createRecord
        pure (unpackId sourceLane.id, targetLane)
    forM_ plans \plan -> do
        sourceLane <- requireCopyValue RosterCopySourceLaneUnavailable (Map.lookup plan.windowCopiedSourceSlot.rosterLaneId sourceLaneById)
        targetLane <- requireCopyValue RosterCopyTargetLaneUnavailable (Map.lookup (unpackId sourceLane.id) targetLaneBySource)
        targetDay <- requireCopyValue RosterCopyTargetDayUnavailable (Map.lookup plan.windowCopiedTargetDate targetDaysByDate)
        conflictingSlots <- lift $ query @RosterSlot
            |> filterWhere (#rosterDayId, unpackId targetDay.id)
            |> filterWhere (#rosterLaneId, unpackId targetLane.id)
            |> filterWhere (#rowIndex, plan.windowCopiedSourceSlot.rowIndex)
            |> filterWhere (#deletedAt, Nothing)
            |> fetch
        forM_ conflictingSlots \conflictingSlot ->
            lift (void (conflictingSlot |> set #deletedAt (Just now) |> set #deleteReason (Just "roster_window_replaced") |> updateRecord))
        copied <- either (const (throwE RosterCopyAssignmentInvalid)) pure (copyRosterShiftAssignment plan.windowCopiedSourceSlot (newRecord @RosterSlot))
        lift $ void $
            copied
                |> set #rosterDayId (unpackId targetDay.id)
                |> set #rosterLaneId (unpackId targetLane.id)
                |> set #slotSortOrder targetLane.sortOrder
                |> set #rowIndex plan.windowCopiedSourceSlot.rowIndex
                |> set #startsAt plan.windowCopiedStartsAt
                |> set #endsAt plan.windowCopiedEndsAt
                |> set #timezone venueConfig.timezone
                |> set #shiftTypeId plan.windowCopiedSourceSlot.shiftTypeId
                |> createRecord

injectedRosterCopyError :: RosterCopyFault -> Maybe RosterCopyError
injectedRosterCopyError NoRosterCopyFault = Nothing
injectedRosterCopyError FailRosterCopyAfterTargetReset = Just RosterCopyFaultInjected
injectedRosterCopyError FailRosterCopySourceDayLookup = Just RosterCopySourceDayUnavailable
injectedRosterCopyError FailRosterCopyTargetDayLookup = Just RosterCopyTargetDayUnavailable
injectedRosterCopyError FailRosterCopySourceLaneLookup = Just RosterCopySourceLaneUnavailable
injectedRosterCopyError FailRosterCopyTargetLaneLookup = Just RosterCopyTargetLaneUnavailable
injectedRosterCopyError FailRosterCopyAssignment = Just RosterCopyAssignmentInvalid

requireCopyValue :: RosterCopyError -> Maybe value -> ExceptT RosterCopyError IO value
requireCopyValue copyError = maybe (throwE copyError) pure

fetchWindowDays :: (?modelContext :: ModelContext) => Id Venue -> Id RosterGroup -> Day -> IO [RosterDay]
fetchWindowDays venueId rosterGroupId windowStart =
    query @RosterDay
        |> filterWhere (#venueId, unpackId venueId)
        |> filterWhere (#rosterGroupId, unpackId rosterGroupId)
        |> filterWhereGreaterThanOrEqualTo (#operationalDate, windowStart)
        |> filterWhereLessThan (#operationalDate, Calendar.addDays 7 windowStart)
        |> orderByAsc #operationalDate
        |> fetch

fetchActiveSlotsForDays :: (?modelContext :: ModelContext) => [RosterDay] -> IO [RosterSlot]
fetchActiveSlotsForDays [] = pure []
fetchActiveSlotsForDays days = query @RosterSlot
    |> filterWhereIn (#rosterDayId, map (unpackId . (.id)) days)
    |> filterWhere (#deletedAt, Nothing)
    |> fetch

materializeCopyTargetDays ::
    (?modelContext :: ModelContext) =>
    Id Venue -> Id RosterGroup -> Day -> Day -> [RosterDay] -> [RosterDay] -> IO (Map.Map Day RosterDay)
materializeCopyTargetDays venueId rosterGroupId sourceStart targetStart sourceDays existingTargetDays = do
    let sourceByDate = Map.fromList [(day.operationalDate, day) | day <- sourceDays]
    existingOrCreated <- forM [0 .. 6] \dayIndex -> do
        let sourceDate = Calendar.addDays dayIndex sourceStart
        let targetDate = Calendar.addDays dayIndex targetStart
        let sourceDay = Map.lookup sourceDate sourceByDate
        case find ((== targetDate) . (.operationalDate)) existingTargetDays of
            Just targetDay -> targetDay
                |> set #publicationState Draft
                |> set #isClosed (maybe False (.isClosed) sourceDay)
                |> set #rowCount (maybe minimumOpenRosterRows (.rowCount) sourceDay)
                |> updateRecord
            Nothing -> newRecord @RosterDay
                |> set #venueId (unpackId venueId)
                |> set #rosterGroupId (unpackId rosterGroupId)
                |> set #operationalDate targetDate
                |> set #publicationState Draft
                |> set #isClosed (maybe False (.isClosed) sourceDay)
                |> set #rowCount (maybe minimumOpenRosterRows (.rowCount) sourceDay)
                |> createRecord
    pure (Map.fromList [(day.operationalDate, day) | day <- existingOrCreated])

rosterWindowCopyAmbiguousEndpoints :: (?modelContext :: ModelContext) => VenueConfig -> Id Venue -> Id RosterGroup -> Day -> Day -> IO (Either BoundaryModelError (Bool, Bool))
rosterWindowCopyAmbiguousEndpoints venueConfig venueId rosterGroupId sourceStart targetStart = do
    sourceDays <- fetchWindowDays venueId rosterGroupId sourceStart
    sourceSlots <- fetchActiveSlotsForDays sourceDays
    let sourceDayById = Map.fromList [(unpackId day.id, day) | day <- sourceDays]
        slotEndpoints slot = do
            sourceDay <- maybe (Left BoundaryShiftShapeInvalid) Right (Map.lookup slot.rosterDayId sourceDayById)
            let targetRosterDate = Calendar.addDays (Calendar.diffDays sourceDay.operationalDate sourceStart) targetStart
                targetDay = sourceDay |> set #operationalDate targetRosterDate
            rosterSlotCopyAmbiguousEndpoints venueConfig sourceDay targetDay slot
    pure do
        endpoints <- traverse slotEndpoints (filter rosterSlotHasData sourceSlots)
        pure (any fst endpoints, any snd endpoints)

ensureRosterDayHasMinimumRows :: (?modelContext :: ModelContext) => RosterDay -> Id RosterGroup -> Int -> IO ()
ensureRosterDayHasMinimumRows rosterDay _rosterGroupId minimumRowCount = do
    when (rosterDay.rowCount < minimumRowCount) do
        _ <- rosterDay
            |> set #rowCount minimumRowCount
            |> updateRecord
        pure ()

withValidatedRosterWeekCopyStaff :: (?modelContext :: ModelContext) => Id Venue -> [RosterSlotCopyPlan] -> IO (Either RosterCopyError value) -> IO (Either RosterCopyError value)
withValidatedRosterWeekCopyStaff venueId plans action = do
    let staffIds = nub (mapMaybe ((.staffId) . (.copiedSourceSlot)) plans)
    maybeResult <- withStaffOperationalLocksInCurrentTransaction staffIds do
        validation <- validateRosterWeekCopyPersistence venueId plans
        case validation of
            Left failure -> pure (Left failure)
            Right ()     -> action
    pure (fromMaybe (Left RosterCopyStaffUnavailable) maybeResult)

validateRosterWeekCopyPersistence :: (?modelContext :: ModelContext) => Id Venue -> [RosterSlotCopyPlan] -> IO (Either RosterCopyError ())
validateRosterWeekCopyPersistence venueId = go
  where
    go [] = pure (Right ())
    go (plan : remainingPlans) = do
        let candidate =
                plan.copiedSourceSlot
                    |> set #startsAt plan.copiedStartsAt
                    |> set #endsAt plan.copiedEndsAt
                    |> set #timezone plan.copiedTimezone
        validationError <- validateRosterSlotForPersistence venueId candidate
        case validationError of
            Just _message -> pure (Left RosterCopyPersistenceRejected)
            Nothing       -> go remainingPlans

rosterSlotHasData :: RosterSlot -> Bool
rosterSlotHasData slot =
    isRight (rosterShiftAssignment slot)
        || isJust slot.startsAt
        || isJust slot.endsAt
        || isJust slot.shiftTypeId
