module Application.Helper.Export.HourlyBreakdown
    ( buildHourlyReportWindow
    , buildHourlyShiftTypeColumns
    , buildHourlyWageCents
    , entryHoursForHourlyWindow
    , formatHourlyWindowRange
    , hourlyReportHours
    , roundRationalAt
    , storedIntervalLocalHourOccurrenceSegments
    , wageCentsForEntryBySlot
    ) where

import Application.Helper.Export.Types
import Application.Helper.TimeRules (normalizeWindowEndMinute)
import Application.Helper.TimesheetPayLedger (roundWageLedgerRational)
import Application.VenueTime (RepeatedTimeOccurrence (..))
import Application.VenueTime.Model (TimesheetIntegrityError,
                                    authoritativeEndLocalTime,
                                    authoritativeStartLocalTime,
                                    civilBoundaryIsRepeated,
                                    decodeTimesheetTiming,
                                    resolveBoundaryInstant,
                                    storedInstantLocalTime,
                                    timesheetTimingBoundaries)
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine
import Control.Monad (foldM)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Data.Traversable (traverse)
import Generated.Types
import IHP.ControllerPrelude
import Text.Printf (printf)

buildHourlyReportWindow :: VenueConfig -> [TimesheetEntry] -> Either TimesheetIntegrityError HourlyReportWindow
buildHourlyReportWindow venueConfig entries = do
    entriesWithTiming <- traverse (\entry -> (entry,) <$> decodeTimesheetTiming entry) entries
    pure HourlyReportWindow
        { hourlyWindowStartHour = foldl' min configuredStartHour (map entryStartHour entriesWithTiming)
        , hourlyWindowEndHour = foldl' max configuredEndHour (map entryEndHour entriesWithTiming)
        }
  where
    configuredStartMinute = venueConfig.timePickerStartMinuteOfDay
    configuredEndMinute = normalizeWindowEndMinute configuredStartMinute venueConfig.timePickerFinalSelectableMinuteOfDay
    configuredStartHour = configuredStartMinute `div` 60
    configuredEndHour = ceilingHourForMinute configuredEndMinute

    entryStartHour (entry, timing) =
        localHourFloor entry.operationalDate (authoritativeStartLocalTime (timesheetTimingBoundaries timing))

    entryEndHour (entry, timing) =
        localHourCeiling entry.operationalDate (authoritativeEndLocalTime (timesheetTimingBoundaries timing))

hourlyReportHours :: HourlyReportWindow -> [Int]
hourlyReportHours window = [window.hourlyWindowStartHour .. window.hourlyWindowEndHour - 1]

formatHourlyWindowRange :: Int -> Text
formatHourlyWindowRange hourOfWindow =
    formatHour hourOfWindow <> "-" <> formatHour (hourOfWindow + 1) <> endDaySuffix
  where
    formatHour hour = Text.pack (printf "%02d:00" (hour `mod` 24) :: String)
    endDayOffset = (hourOfWindow + 1) `div` 24
    endDaySuffix = if endDayOffset <= 0 then "" else "+" <> tshow endDayOffset

buildHourlyShiftTypeColumns ::
    [ShiftType] ->
    [ShiftType] ->
    [TimesheetEntry] ->
    Map.Map UUID Text ->
    [HourlyShiftTypeColumn]
buildHourlyShiftTypeColumns activeShiftTypes referencedShiftTypes entries labelsByEntryId =
    disambiguateLabels orderedColumns
  where
    activeIds = Map.fromList [(unpackId shiftType.id, ()) | shiftType <- activeShiftTypes]
    referencedById = Map.fromList [(unpackId shiftType.id, shiftType) | shiftType <- referencedShiftTypes]
    labelsByShiftTypeId =
        foldl'
            (\labels entry ->
                case Map.lookup (unpackId entry.id) labelsByEntryId of
                    Nothing -> labels
                    Just label -> Map.insertWith (flip (<>)) entry.shiftTypeId [label] labels
            )
            Map.empty
            entries

    labelFor shiftType =
        fromMaybe shiftType.name (lastMay (Map.findWithDefault [] (unpackId shiftType.id) labelsByShiftTypeId))

    activeColumns =
        [ HourlyShiftTypeColumn
            { hourlyShiftTypeId = unpackId shiftType.id
            , hourlyShiftTypeLabel = labelFor shiftType
            }
        | shiftType <- activeShiftTypes
        ]

    historicalColumns =
        referencedById
            |> Map.elems
            |> filter (\shiftType -> Map.notMember (unpackId shiftType.id) activeIds)
            |> List.sortOn (\shiftType -> (labelFor shiftType, tshow shiftType.id))
            |> map
                (\shiftType ->
                    HourlyShiftTypeColumn
                        { hourlyShiftTypeId = unpackId shiftType.id
                        , hourlyShiftTypeLabel = labelFor shiftType
                        }
                )

    orderedColumns = activeColumns <> historicalColumns

    disambiguateLabels columns = snd (List.mapAccumL disambiguate Map.empty columns)
      where
        labelCounts = Map.fromListWith (+) [(column.hourlyShiftTypeLabel, 1 :: Int) | column <- columns]
        disambiguate seen column =
            let label = column.hourlyShiftTypeLabel
                occurrence = Map.findWithDefault 0 label seen + 1
                requiresSuffix = Map.findWithDefault 0 label labelCounts > 1 || label == "Time" || label == "Total"
                renderedLabel = if requiresSuffix then label <> " (" <> tshow occurrence <> ")" else label
             in (Map.insert label occurrence seen, column { hourlyShiftTypeLabel = renderedLabel })

data TimedEarningsShare = TimedEarningsShare
    { timedShareHour       :: !Int
    , timedShareOccurrence :: !HourlyOccurrence
    , timedShareBucketKey  :: !FinalEarningsBucketKey
    , timedShareAmount     :: !Rational
    , timedShareOrdinal    :: !Int
    }
    deriving (Eq, Show)

data IntervalEarningsShare = IntervalEarningsShare
    { intervalShareStart     :: !UTCTime
    , intervalShareEnd       :: !UTCTime
    , intervalShareBucketKey :: !FinalEarningsBucketKey
    , intervalShareAmount    :: !Rational
    }
    deriving (Eq, Show)

buildHourlyWageCents ::
    [TimesheetEntry] ->
    Map.Map UUID WageCalculation ->
    Either Text (Map.Map (Day, Int, UUID) Integer)
buildHourlyWageCents entries calculationsByEntryId =
    foldM accumulateEntry Map.empty entries
  where
    accumulateEntry totals entry = do
        calculation <- maybe
            (Left ("Approved timesheet entry has no sealed wage calculation: " <> tshow entry.id))
            Right
            (Map.lookup (unpackId entry.id) calculationsByEntryId)
        entryCents <- wageCentsForEntryBySlot entry calculation
        pure $
            foldl'
                (\result ((hour, _occurrence), cents) -> Map.insertWith (+) (entry.operationalDate, hour, entry.shiftTypeId) cents result)
                totals
                (Map.toList entryCents)

wageCentsForEntryBySlot :: TimesheetEntry -> WageCalculation -> Either Text (Map.Map (Int, HourlyOccurrence) Integer)
wageCentsForEntryBySlot entry calculation
    -- Salaried hours have no earnings to spread. Hourly calculations missing
    -- their earnings must still fail below.
    | calculation.calculationVersion == salariedCalculationVersion && null calculation.earningsComponents = Right Map.empty
    | otherwise = do
        intervalShares <- intervalSharesForCalculation entry.timezone entry.startsAt entry.endsAt calculation
        let timedShares = concatMap (splitIntervalShareIntoHours entry) intervalShares
        allocateFinalEarningsCents calculation timedShares

intervalSharesForCalculation :: Text -> UTCTime -> UTCTime -> WageCalculation -> Either Text [IntervalEarningsShare]
intervalSharesForCalculation timezone entryStartsAt entryEndsAt calculation = do
    let paidSegments = calculation.paidTimeSegments
        workedSegments = filter ((== Worked) . (.paidTimeKind)) paidSegments
        workedSeconds = Seconds.sum (map paidTimeDurationSeconds workedSegments)
    (paidGroups, extraComponents) <- groupPaidComponents paidSegments calculation.earningsComponents
    paidShares <-
        concat <$> sequence
            [ concat <$> mapM (sharesForPaidComponent workedSegments workedSeconds segment) components
            | (segment, components) <- paidGroups
            ]
    extraShares <- sharesForExtraComponents timezone entryStartsAt entryEndsAt workedSegments extraComponents
    pure (paidShares <> extraShares)

sharesForPaidComponent :: [PaidTimeSegment] -> Seconds.Seconds -> PaidTimeSegment -> EarningsComponent -> Either Text [IntervalEarningsShare]
sharesForPaidComponent workedSegments workedSeconds segment component = do
    validatePaidComponent segment component
    case segment.paidTimeKind of
        Worked -> pure [shareForInterval component segment.paidTimeStart segment.paidTimeEnd component.amount]
        _
            | workedSeconds <= Seconds.fromSeconds 0 -> Left "Approved wage calculation has a minimum-payment top-up but no actual worked time."
            | otherwise ->
                pure
                    [ shareForInterval
                        component
                        worked.paidTimeStart
                        worked.paidTimeEnd
                        (component.amount * Seconds.toHours (paidTimeDurationSeconds worked) / Seconds.toHours workedSeconds)
                    | worked <- workedSegments
                    ]

-- | Pair each paid-time segment with its base component and, for
-- @hospitality-award-v2@, the difference components that follow it.
groupPaidComponents :: [PaidTimeSegment] -> [EarningsComponent] -> Either Text ([(PaidTimeSegment, [EarningsComponent])], [EarningsComponent])
groupPaidComponents [] components = Right ([], components)
groupPaidComponents (segment : segments) (base : components)
    | isDifferenceCondition base.sourceCondition =
        Left "Approved wage calculation difference component has no base component."
    | otherwise = do
        let (differences, rest) = List.span (isDifferenceCondition . (.sourceCondition)) components
        (groups, extras) <- groupPaidComponents segments rest
        pure ((segment, base : differences) : groups, extras)
groupPaidComponents _ [] =
    Left "Approved wage calculation does not contain one base earnings component per paid-time segment."

validatePaidComponent :: PaidTimeSegment -> EarningsComponent -> Either Text ()
validatePaidComponent segment component
    | component.unitType /= Hours = Left "Approved wage calculation base component is not hourly."
    | component.quantity /= roundWageLedgerRational (Seconds.toHours (paidTimeDurationSeconds segment)) = Left "Approved wage calculation base component quantity does not match its paid-time segment."
    | not (conditionMatchesSegment component.sourceCondition segment) = Left "Approved wage calculation base component condition does not match its paid-time segment."
    | otherwise = Right ()
  where
    -- v2 bases are ordinary or the public-holiday top-up; differences carry
    -- the loading or higher-duties condition.
    conditionMatchesSegment condition paidSegment
        | condition == paidSegment.paidTimeSourceCondition = True
        | otherwise = case condition of
            OrdinaryCondition -> True
            LoadingCondition _ -> True
            HigherDutiesCondition _ _ -> True
            PublicHolidayMinimumTopUpCondition -> paidSegment.paidTimeKind == PublicHolidayMinimumTopUp
            _ -> False

sharesForExtraComponents :: Text -> UTCTime -> UTCTime -> [PaidTimeSegment] -> [EarningsComponent] -> Either Text [IntervalEarningsShare]
sharesForExtraComponents timezone entryStartsAt entryEndsAt workedSegments components = snd <$> foldM allocate (Map.empty, []) components
  where
    allocate (conditionCounts, shares) component =
        case (component.unitType, component.sourceCondition) of
            (CommencedHours, condition@EveningAdditionCondition) -> allocateCommenced conditionCounts shares condition component
            (CommencedHours, condition@EarlyMorningAdditionCondition) -> allocateCommenced conditionCounts shares condition component
            (Hours, condition)
                | isMissedMealBreak condition -> do
                    missedShare <- shareForMissedBreak entryStartsAt entryEndsAt component
                    pure (conditionCounts, shares <> [missedShare])
            _ -> Left "Approved wage calculation contains an unsupported extra earnings component for hourly attribution."

    isMissedMealBreak = \case
        MissedMealBreakAdditionCondition -> True
        MissedMealBreakLevelCondition _ -> True
        _ -> False

    allocateCommenced conditionCounts shares condition component = do
        let eligible = filter (qualifiesForCommenced timezone condition) workedSegments
            dates = List.sort (List.nub (map (.paidTimeLocalDate) eligible))
            occurrence = Map.findWithDefault 0 condition conditionCounts
        date <- maybe
            (Left "Approved commenced-hour addition has no matching qualifying worked interval.")
            Right
            (safeListIndex dates occurrence)
        let datedEligible = filter ((== date) . (.paidTimeLocalDate)) eligible
            totalSeconds = Seconds.sum (map paidTimeDurationSeconds datedEligible)
        when (totalSeconds <= Seconds.fromSeconds 0) $
            Left "Approved commenced-hour addition has no positive qualifying worked duration."
        let componentShares =
                [ shareForInterval
                    component
                    segment.paidTimeStart
                    segment.paidTimeEnd
                    (component.amount * Seconds.toHours (paidTimeDurationSeconds segment) / Seconds.toHours totalSeconds)
                | segment <- datedEligible
                ]
        pure (Map.insert condition (occurrence + 1) conditionCounts, shares <> componentShares)

shareForMissedBreak :: UTCTime -> UTCTime -> EarningsComponent -> Either Text IntervalEarningsShare
shareForMissedBreak entryStartsAt entryEndsAt component = do
    let missedStart = Seconds.addTo (Seconds.fromMinutes 360) entryStartsAt
        missedEnd = Seconds.addTo (Seconds.fromStoredHours component.quantity) missedStart
    when (component.quantity <= 0 || missedEnd > entryEndsAt) $
        Left ("Approved missed-meal-break quantity falls outside its timesheet interval. The saved payment covers "
            <> tshow (Seconds.toSeconds (Seconds.fromStoredHours component.quantity))
            <> " seconds; " <> tshow (Seconds.toSeconds (Seconds.between missedStart entryEndsAt))
            <> " seconds fit after the six-hour mark.")
    pure (shareForInterval component missedStart missedEnd component.amount)

qualifiesForCommenced :: Text -> SourceCondition -> PaidTimeSegment -> Bool
qualifiesForCommenced timezone condition segment
    | segment.paidTimeSourceCondition == PublicHolidayCondition = False
    | dayOfWeek segment.paidTimeLocalDate `elem` [Saturday, Sunday] = False
    | otherwise =
        case storedInstantLocalTime timezone segment.paidTimeStart of
            Left _ -> False
            Right localTime -> case condition of
                EveningAdditionCondition      -> localTime.localTimeOfDay.todHour >= 19
                EarlyMorningAdditionCondition -> localTime.localTimeOfDay.todHour < 7
                _                             -> False

shareForInterval :: EarningsComponent -> UTCTime -> UTCTime -> Rational -> IntervalEarningsShare
shareForInterval component start end amount =
    IntervalEarningsShare
        { intervalShareStart = start
        , intervalShareEnd = end
        , intervalShareBucketKey = finalEarningsBucketKey component
        , intervalShareAmount = amount
        }

splitIntervalShareIntoHours :: TimesheetEntry -> IntervalEarningsShare -> [TimedEarningsShare]
splitIntervalShareIntoHours entry share =
    [ TimedEarningsShare
        { timedShareHour = fromInteger (diffDays localDate ownershipDate) * 24 + localHour
        , timedShareOccurrence = occurrence
        , timedShareBucketKey = share.intervalShareBucketKey
        , timedShareAmount = share.intervalShareAmount * Seconds.toHours elapsed / Seconds.toHours totalSeconds
        , timedShareOrdinal = ordinal
        }
    | (ordinal, (localDate, localHour, occurrence, elapsed)) <- zip [0 ..] localSegments
    , elapsed > Seconds.fromSeconds 0
    ]
  where
    ownershipDate = entry.operationalDate
    localSegments = storedIntervalLocalHourOccurrenceSegments entry.timezone share.intervalShareStart share.intervalShareEnd
    totalSeconds = Seconds.between share.intervalShareStart share.intervalShareEnd

allocateFinalEarningsCents :: WageCalculation -> [TimedEarningsShare] -> Either Text (Map.Map (Int, HourlyOccurrence) Integer)
allocateFinalEarningsCents calculation shares = do
    allocated <- traverse allocateLine publishedLines
    let knownKeys = Map.fromList [(line.finalEarningsLineBucketKey, ()) | line <- publishedLines]
        unknownShares = filter (\share -> Map.notMember share.timedShareBucketKey knownKeys) shares
    unless (null unknownShares) $
        Left "Approved wage calculation contains timed earnings that were not published."
    pure (Map.fromListWith (+) (concat allocated))
  where
    publishedLines = (deriveFinalEarnings calculation.earningsComponents).finalEarningsLines
    sharesByKey = Map.fromListWith (<>) [(share.timedShareBucketKey, [share]) | share <- shares, share.timedShareAmount > 0]

    allocateLine line = do
        let lineShares = Map.findWithDefault [] line.finalEarningsLineBucketKey sharesByKey
            targetCents = round (line.finalEarningsLineRoundedAmount * 100)
        when (targetCents > 0 && null lineShares) $
            Left "Approved wage earnings line has no hourly attribution."
        pure (allocateCents targetCents lineShares)

allocateCents :: Integer -> [TimedEarningsShare] -> [((Int, HourlyOccurrence), Integer)]
allocateCents targetCents shares
    | targetCents <= 0 || null shares = []
    | otherwise =
        [ ((share.timedShareHour, share.timedShareOccurrence), base + if index `elem` remainderIndexes then 1 else 0)
        | (index, share, base, _) <- quotas
        ]
  where
    totalAmount = sum (map (.timedShareAmount) shares)
    quotas =
        [ let exactQuota = share.timedShareAmount * fromInteger targetCents / totalAmount
           in (index, share, floor exactQuota, exactQuota - fromInteger (floor exactQuota :: Integer))
        | (index, share) <- zip [0 ..] shares
        ]
    allocatedBase = sum [base | (_, _, base, _) <- quotas]
    remainderCount = fromInteger (targetCents - allocatedBase)
    remainderIndexes =
        quotas
            |> List.sortOn (\(index, share, _, remainder) -> (Down remainder, share.timedShareHour, share.timedShareOccurrence, share.timedShareOrdinal, index))
            |> take remainderCount
            |> map (\(index, _, _, _) -> index)

safeListIndex :: [a] -> Int -> Maybe a
safeListIndex values index
    | index < 0 = Nothing
    | otherwise = listToMaybe (drop index values)

entryHoursForHourlyWindow :: Int -> UUID -> TimesheetEntry -> Rational
entryHoursForHourlyWindow hourOfWindow shiftTypeId entry
    | entry.shiftTypeId /= shiftTypeId = 0
    | otherwise =
        let targetDate = addDays (toInteger (hourOfWindow `div` 24)) entry.operationalDate
            targetHour = hourOfWindow `mod` 24
            shiftSeconds = intervalSecondsInLocalHour entry.timezone targetDate targetHour entry.startsAt entry.endsAt
            breakSeconds = case (entry.breakStartsAt, entry.breakEndsAt) of
                (Just breakStartsAt, Just breakEndsAt) -> intervalSecondsInLocalHour entry.timezone targetDate targetHour breakStartsAt breakEndsAt
                _ -> Seconds.fromSeconds 0
         in Seconds.toHours (max (Seconds.fromSeconds 0) (Seconds.subtract shiftSeconds breakSeconds))

intervalSecondsInLocalHour :: Text -> Day -> Int -> UTCTime -> UTCTime -> Seconds.Seconds
intervalSecondsInLocalHour timezone targetDate targetHour startsAt endsAt =
    Seconds.sum
        [ elapsed
        | (localDate, localHour, elapsed) <- storedIntervalLocalHourSegments timezone startsAt endsAt
        , localDate == targetDate
        , localHour == targetHour
        ]

storedIntervalLocalHourSegments :: Text -> UTCTime -> UTCTime -> [(Day, Int, Seconds.Seconds)]
storedIntervalLocalHourSegments timezone startsAt endsAt =
    [ (date, hour, elapsed)
    | (date, hour, _occurrence, elapsed) <- storedIntervalLocalHourOccurrenceSegments timezone startsAt endsAt
    ]

storedIntervalLocalHourOccurrenceSegments :: Text -> UTCTime -> UTCTime -> [(Day, Int, HourlyOccurrence, Seconds.Seconds)]
storedIntervalLocalHourOccurrenceSegments timezone startsAt endsAt = go startsAt
  where
    go cursor
        | cursor >= endsAt = []
        | otherwise =
            case storedInstantLocalTime timezone cursor of
                Left _ -> []
                Right local ->
                    let segmentEnd = min endsAt (nextStoredLocalHourBoundary timezone cursor local)
                        occurrence = occurrenceForCursor cursor local
                     in (local.localDay, local.localTimeOfDay.todHour, occurrence, Seconds.between cursor segmentEnd) : go segmentEnd

    occurrenceForCursor cursor local
        | not (civilBoundaryIsRepeated local.localDay hourStart) = FirstHourlyOccurrence
        | otherwise =
            case resolveBoundaryInstant timezone local.localDay hourStart (Just SecondOccurrence) of
                Right secondStart | cursor >= secondStart -> SecondHourlyOccurrence
                _ -> FirstHourlyOccurrence
      where
        hourStart = TimeOfDay local.localTimeOfDay.todHour 0 0

nextStoredLocalHourBoundary :: Text -> UTCTime -> LocalTime -> UTCTime
nextStoredLocalHourBoundary timezone cursor local =
    case repeatedCurrentHourSecondStart of
        Just secondStart | secondStart > cursor -> secondStart
        _ -> findBoundary firstCandidateLocal
  where
    localHourStart = LocalTime local.localDay (TimeOfDay local.localTimeOfDay.todHour 0 0)
    firstCandidateLocal = addLocalTime 3600 localHourStart
    repeatedCurrentHourSecondStart
        | civilBoundaryIsRepeated local.localDay localHourStart.localTimeOfDay =
            either (const Nothing) Just (resolveBoundaryInstant timezone local.localDay localHourStart.localTimeOfDay (Just SecondOccurrence))
        | otherwise = Nothing

    findBoundary candidateLocal =
        case filter (> cursor) (resolvedCandidates candidateLocal) of
            []           -> findBoundary (addLocalTime 3600 candidateLocal)
            first : rest -> foldl' min first rest

    resolvedCandidates candidateLocal =
        let occurrences =
                if civilBoundaryIsRepeated candidateLocal.localDay candidateLocal.localTimeOfDay
                    then [Just FirstOccurrence, Just SecondOccurrence]
                    else [Nothing]
         in mapMaybe
                (either (const Nothing) Just . resolveBoundaryInstant timezone candidateLocal.localDay candidateLocal.localTimeOfDay)
                occurrences

roundRationalAt :: Integer -> Rational -> Rational
roundRationalAt scale value = fromInteger (round (value * fromInteger scale)) / fromInteger scale

localHourFloor :: Day -> LocalTime -> Int
localHourFloor ownershipDate local =
    fromInteger (diffDays local.localDay ownershipDate) * 24 + local.localTimeOfDay.todHour

localHourCeiling :: Day -> LocalTime -> Int
localHourCeiling ownershipDate local =
    localHourFloor ownershipDate local
        + if local.localTimeOfDay.todMin == 0 && local.localTimeOfDay.todSec == 0 then 0 else 1

ceilingHourForMinute :: Int -> Int
ceilingHourForMinute minute = (minute + 59) `div` 60
