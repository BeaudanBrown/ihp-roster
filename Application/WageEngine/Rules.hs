module Application.WageEngine.Rules
    ( calculateTimesheetPay
    , calculateSalariedTime
    )
where

import Application.VenueTime (AwardSegment, LocalDayKind (..), ResolvedInstant,
                              ResolvedInterval, awardSegmentElapsedSeconds,
                              awardSegmentEnd, awardSegmentLocalDate,
                              awardSegmentLocalDayKind, awardSegmentStart,
                              awardSegments, resolvedInstantFromUTC,
                              resolvedInstantUTC,
                              resolvedIntervalElapsedSeconds,
                              resolvedIntervalEnd, resolvedIntervalFromInstants,
                              resolvedIntervalStart)
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine.Components (awardHourlyComponent,
                                          commencedHourAdditionComponents,
                                          importedHourlyComponent,
                                          missedMealBreakAdditionComponent,
                                          paidSegment, paidSegmentWithKind)
import Application.WageEngine.RateBook (AwardClassification,
                                        AwardRateContext (awardOwnClassification, awardRateBook, awardRateLevel),
                                        BaseRateKind (..), EmploymentBasis (..),
                                        ResolvedAwardLevel (resolvedAwardClassification),
                                        ValidatedRateKey (ClassificationRate),
                                        ValidatedRateLookupError (ValidatedRateMissing),
                                        lookupValidatedRateWithSource,
                                        validatedRateBookVersion)
import Application.WageEngine.Types
import qualified Data.Bifunctor as Bifunctor
import qualified Data.List as List
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Traversable (traverse)
import IHP.Prelude

-- | Worked time for salaried staff: no rates, minimums, penalties or earnings.
calculateSalariedTime :: CalculationEntryId -> [AwardSegment] -> Maybe ResolvedInterval -> Either WageCalculationError WageCalculation
calculateSalariedTime entryId rawSegments mealBreak = do
    (segments, bounds) <- validateShiftSegments rawSegments
    intervals <- subtractUnpaidMealBreak bounds mealBreak segments
    pure
        WageCalculation
            { calculatedEntryId = entryId
            , calculationVersion = salariedCalculationVersion
            , calculationRateBookVersion = Nothing
            , publishedOperationalDate = Nothing
            , paidTimeSegments = map (paidSegment OrdinaryCondition) intervals
            , earningsComponents = []
            }

calculateTimesheetPay :: WageCalculationInput -> Either WageCalculationError WageCalculation
calculateTimesheetPay calculationInput = do
    validateCalculationContext calculationInput
    (shiftSegments, shiftBounds) <- validateShiftSegments calculationInput.calculationShiftSegments
    paidIntervals <- subtractUnpaidMealBreak shiftBounds calculationInput.calculationUnpaidMealBreak shiftSegments
    case selectedImportedPayItem calculationInput.calculationImportedOverrides of
        Just importedPayItem -> calculateImportedPay importedPayItem paidIntervals
        Nothing              -> calculateAwardPay shiftBounds paidIntervals
  where
    calculateAwardPay shiftBounds intervals = do
        basis <- case calculationInput.calculationArrangement of
            AwardHourlyEmployment employmentBasis -> Right employmentBasis
            UnsupportedEmployment unsupportedEmployment ->
                Left (UnsupportedCalculationInput (UnsupportedEmploymentArrangement unsupportedEmployment))
        awardRateContext <- maybe (Left (UnsupportedCalculationInput MissingAwardRateContext)) Right calculationInput.calculationAwardRateContext
        missedInterval <- missedMealBreakInterval shiftBounds calculationInput.calculationUnpaidMealBreak
        let selectedMinimum =
                selectMinimumPayment
                    basis
                    calculationInput.calculationStatewidePublicHolidayDates
                    intervals
        minimumIntervals <-
            maybe
                (Right [])
                (\minimumPayment ->
                    hypotheticalContinuationSegments
                        shiftBounds
                        (Seconds.subtract (minimumPaymentRequiredSeconds basis minimumPayment) (paidIntervalElapsedSeconds intervals))
                )
                selectedMinimum
        let breakdown = calculationInput.calculationAwardBreakdown
            paidClassification = awardPaidClassification breakdown awardRateContext
        intervalResults <- traverse (calculateAwardInterval Worked awardRateContext basis) intervals
        minimumResults <-
            case selectedMinimum of
                Nothing -> Right []
                Just CasualMinimumPayment ->
                    traverse (calculateAwardInterval CasualMinimumEngagementTopUp awardRateContext basis) minimumIntervals
                Just PublicHolidayMinimumPayment ->
                    traverse (calculatePublicHolidayMinimumInterval awardRateContext basis) minimumIntervals
        additionComponents <-
            commencedHourAdditionComponents
                awardRateContext.awardRateBook
                calculationInput.calculationStatewidePublicHolidayDates
                intervals
        missedMealBreakComponents <-
            traverse
                (missedMealBreakAdditionComponent breakdown awardRateContext.awardRateBook paidClassification)
                missedInterval
        pure
            WageCalculation
                { calculatedEntryId = calculationInput.calculationEntryId
                , calculationVersion = awardBreakdownVersion breakdown
                , calculationRateBookVersion = Just (validatedRateBookVersion awardRateContext.awardRateBook)
                , publishedOperationalDate = Nothing
                , paidTimeSegments = map fst intervalResults <> map fst minimumResults
                , earningsComponents = concatMap snd intervalResults <> concatMap snd minimumResults <> additionComponents <> maybeToList missedMealBreakComponents
                }

    calculateImportedPay importedPayItem intervals = do
        unless
            ( not (Text.null (Text.strip importedPayItem.importedPayItemId))
                && not (Text.null (Text.strip importedPayItem.importedPayItemName))
                && importedPayItem.importedHourlyRate > 0
            )
            (Left (UnsupportedCalculationInput (InvalidImportedPayItem importedPayItem.importedPayItemId)))
        let condition = ImportedFlatRateCondition importedPayItem.importedPayItemId
        pure
            WageCalculation
                { calculatedEntryId = calculationInput.calculationEntryId
                , calculationVersion = awardBreakdownVersion calculationInput.calculationAwardBreakdown
                , calculationRateBookVersion = Nothing
                , publishedOperationalDate = Nothing
                , paidTimeSegments = map (paidSegment condition) intervals
                , earningsComponents = map (importedHourlyComponent importedPayItem condition) intervals
                }

    calculateAwardInterval paidKind awardRateContext basis interval =
        calculateAwardIntervalForCondition
            paidKind
            awardRateContext
            basis
            (awardCondition calculationInput.calculationStatewidePublicHolidayDates interval)
            interval

    calculatePublicHolidayMinimumInterval awardRateContext basis =
        calculateAwardIntervalForCondition
            PublicHolidayMinimumTopUp
            awardRateContext
            basis
            (PublicHolidayRate, PublicHolidayCondition)

    calculateAwardIntervalForCondition paidKind awardRateContext basis (rateKind, condition) interval =
        case calculationInput.calculationAwardBreakdown of
            SingleRateBreakdown -> do
                validatedRate <- lookupRate awardRateContext (ClassificationRate awardRateContext.awardRateLevel.resolvedAwardClassification basis rateKind)
                pure
                    ( paidSegmentWithKind paidKind condition interval
                    , [awardHourlyComponent validatedRate condition interval]
                    )
            OrdinaryDifferenceBreakdown -> do
                let ownLevel = awardRateContext.awardOwnClassification
                    paidLevel = awardPaidClassification OrdinaryDifferenceBreakdown awardRateContext
                    rateKey level kind = ClassificationRate level basis kind
                    -- Part-time public-holiday minimum top-ups stay off ordinary
                    -- hours so payroll does not accrue leave on them.
                    baseKind = if paidKind == PublicHolidayMinimumTopUp then PublicHolidayRate else OrdinaryRate
                    baseCondition = if paidKind == PublicHolidayMinimumTopUp then PublicHolidayMinimumTopUpCondition else OrdinaryCondition
                baseRate <- lookupRate awardRateContext (rateKey ownLevel baseKind)
                loading <-
                    if rateKind == baseKind
                        then Right []
                        else
                            pure <$> differenceComponent awardRateContext (rateKey ownLevel rateKind) (rateKey ownLevel baseKind) (LoadingCondition rateKind) interval
                higherDuties <-
                    if paidLevel == ownLevel
                        then Right []
                        else
                            pure <$> differenceComponent awardRateContext (rateKey paidLevel rateKind) (rateKey ownLevel rateKind) (HigherDutiesCondition paidLevel rateKind) interval
                pure
                    ( paidSegmentWithKind paidKind condition interval
                    , awardHourlyComponent baseRate baseCondition interval : loading <> higherDuties
                    )

    lookupRate awardRateContext key =
        lookupValidatedRateWithSource key awardRateContext.awardRateBook
            |> Bifunctor.first (\(ValidatedRateMissing missingKey) -> MissingValidatedRate missingKey)

    -- A difference is the higher published dollar rate minus the lower one,
    -- never a multiplier. It carries the higher rate's source identity.
    differenceComponent awardRateContext higherKey lowerKey condition interval = do
        (higherRate, higherIdentity) <- lookupRate awardRateContext higherKey
        (lowerRate, _) <- lookupRate awardRateContext lowerKey
        let difference = higherRate - lowerRate
        when (difference < 0) (Left (NegativeAwardDifference higherKey lowerKey))
        pure (awardHourlyComponent (difference, higherIdentity) condition interval)

-- | Award cl 22.3: an override below the employee's own level pays the own
-- level. v1 keeps paying the selected level unchanged.
awardPaidClassification :: AwardBreakdown -> AwardRateContext -> AwardClassification
awardPaidClassification breakdown awardRateContext =
    case breakdown of
        SingleRateBreakdown -> selected
        OrdinaryDifferenceBreakdown -> max selected awardRateContext.awardOwnClassification
  where
    selected = awardRateContext.awardRateLevel.resolvedAwardClassification

validateCalculationContext :: WageCalculationInput -> Either WageCalculationError ()
validateCalculationContext calculationInput = do
    case calculationInput.calculationArrangement of
        UnsupportedEmployment unsupportedEmployment ->
            Left (UnsupportedCalculationInput (UnsupportedEmploymentArrangement unsupportedEmployment))
        AwardHourlyEmployment _ -> Right ()
    case Set.lookupMin calculationInput.calculationUnsupportedFeatures of
        Nothing -> Right ()
        Just unsupportedFeature -> Left (UnsupportedCalculationInput (UnsupportedFeatureRequested unsupportedFeature))

data ShiftBounds = ShiftBounds
    { shiftBoundsStart :: !ResolvedInstant
    , shiftBoundsEnd   :: !ResolvedInstant
    }

data MinimumPayment
    = CasualMinimumPayment
    | PublicHolidayMinimumPayment

selectMinimumPayment :: EmploymentBasis -> Set.Set Day -> [AwardSegment] -> Maybe MinimumPayment
selectMinimumPayment basis statewidePublicHolidayDates intervals
    | any (\interval -> Set.member (awardSegmentLocalDate interval) statewidePublicHolidayDates) intervals = Just PublicHolidayMinimumPayment
    | basis == CasualEmployment = Just CasualMinimumPayment
    | otherwise = Nothing

minimumPaymentRequiredSeconds :: EmploymentBasis -> MinimumPayment -> Seconds.Seconds
minimumPaymentRequiredSeconds basis = \case
    CasualMinimumPayment -> twoHours
    PublicHolidayMinimumPayment -> case basis of
        CasualEmployment  -> twoHours
        PermanentPartTime -> fourHours

validateShiftSegments :: [AwardSegment] -> Either WageCalculationError ([AwardSegment], ShiftBounds)
validateShiftSegments rawSegments =
    case List.sortOn (resolvedInstantUTC . awardSegmentStart) rawSegments of
        [] -> Left (InvalidShiftSegments NoShiftSegments)
        firstSegment : remainingSegments -> do
            let segments = firstSegment : remainingSegments
                lastSegment = foldl' (\_ segment -> segment) firstSegment remainingSegments
                adjacent = zip segments (drop 1 segments)
            when
                ( any
                    ( \(left, right) ->
                        resolvedInstantUTC (awardSegmentEnd left)
                            > resolvedInstantUTC (awardSegmentStart right)
                    )
                    adjacent
                )
                (Left (InvalidShiftSegments OverlappingShiftSegments))
            when
                ( any
                    ( \(left, right) ->
                        resolvedInstantUTC (awardSegmentEnd left)
                            < resolvedInstantUTC (awardSegmentStart right)
                    )
                    adjacent
                )
                (Left (InvalidShiftSegments NonContiguousShiftSegments))
            pure
                ( segments
                , ShiftBounds
                    { shiftBoundsStart = awardSegmentStart firstSegment
                    , shiftBoundsEnd = awardSegmentEnd lastSegment
                    }
                )

subtractUnpaidMealBreak :: ShiftBounds -> Maybe ResolvedInterval -> [AwardSegment] -> Either WageCalculationError [AwardSegment]
subtractUnpaidMealBreak _ Nothing segments = Right segments
subtractUnpaidMealBreak shiftBounds (Just mealBreak) segments = do
    unless (mealBreakIsWithinShift shiftBounds mealBreak)
        (Left (InvalidShiftSegments UnpaidMealBreakOutsideShift))
    concat <$> traverse (subtractFromSegment mealBreak) segments

mealBreakIsWithinShift :: ShiftBounds -> ResolvedInterval -> Bool
mealBreakIsWithinShift shiftBounds mealBreak =
    resolvedIntervalStart mealBreak >= shiftBounds.shiftBoundsStart
        && resolvedIntervalEnd mealBreak <= shiftBounds.shiftBoundsEnd

subtractFromSegment :: ResolvedInterval -> AwardSegment -> Either WageCalculationError [AwardSegment]
subtractFromSegment mealBreak segment
    | mealBreakEnd <= segmentStart || mealBreakStart >= segmentEnd = Right [segment]
    | otherwise = do
        before <- segmentPieces segmentStart (min mealBreakStart segmentEnd)
        after <- segmentPieces (max mealBreakEnd segmentStart) segmentEnd
        pure (before <> after)
  where
    segmentStart = awardSegmentStart segment
    segmentEnd = awardSegmentEnd segment
    mealBreakStart = resolvedIntervalStart mealBreak
    mealBreakEnd = resolvedIntervalEnd mealBreak

segmentPieces :: ResolvedInstant -> ResolvedInstant -> Either WageCalculationError [AwardSegment]
segmentPieces start end
    | start >= end = Right []
    | otherwise =
        case resolvedIntervalFromInstants start end >>= awardSegments of
            Left failure   -> Left (AuthoritativeSegmentationFailure failure)
            Right segments -> Right segments

hypotheticalContinuationSegments :: ShiftBounds -> Seconds.Seconds -> Either WageCalculationError [AwardSegment]
hypotheticalContinuationSegments _ duration
    | duration <= Seconds.fromSeconds 0 = Right []
hypotheticalContinuationSegments shiftBounds duration =
    case
        resolvedIntervalFromInstants
            shiftBounds.shiftBoundsEnd
            (resolvedInstantFromUTC (Seconds.addTo duration (resolvedInstantUTC shiftBounds.shiftBoundsEnd)))
            >>= awardSegments
        of
            Left failure   -> Left (AuthoritativeSegmentationFailure failure)
            Right segments -> Right segments

paidIntervalElapsedSeconds :: [AwardSegment] -> Seconds.Seconds
paidIntervalElapsedSeconds = Seconds.sum . map awardSegmentElapsedSeconds

missedMealBreakInterval :: ShiftBounds -> Maybe ResolvedInterval -> Either WageCalculationError (Maybe ResolvedInterval)
missedMealBreakInterval shiftBounds maybeMealBreak
    | shiftDuration <= sixHours = Right Nothing
    | maybe False (timelyMealBreak shiftBounds) maybeMealBreak = Right Nothing
    | otherwise =
        case resolvedIntervalFromInstants sixHourThreshold delayedMealBreakEnd of
            Left failure   -> Left (AuthoritativeSegmentationFailure failure)
            Right interval -> Right (Just interval)
  where
    shiftDuration = Seconds.between (resolvedInstantUTC shiftBounds.shiftBoundsStart) (resolvedInstantUTC shiftBounds.shiftBoundsEnd)
    sixHourThreshold = offsetFromShiftStart sixHours shiftBounds
    delayedMealBreakEnd =
        case maybeMealBreak of
            Just mealBreak
                | mealBreakHasMinimumDuration mealBreak
                    && resolvedIntervalStart mealBreak > sixHourThreshold ->
                    resolvedIntervalStart mealBreak
            _ -> shiftBounds.shiftBoundsEnd

timelyMealBreak :: ShiftBounds -> ResolvedInterval -> Bool
timelyMealBreak shiftBounds mealBreak =
    mealBreakHasMinimumDuration mealBreak
        && resolvedIntervalStart mealBreak >= offsetFromShiftStart twoHours shiftBounds
        && resolvedIntervalStart mealBreak <= offsetFromShiftStart sixHours shiftBounds

mealBreakHasMinimumDuration :: ResolvedInterval -> Bool
mealBreakHasMinimumDuration mealBreak =
    resolvedIntervalElapsedSeconds mealBreak >= mealBreakMinimumDuration

offsetFromShiftStart :: Seconds.Seconds -> ShiftBounds -> ResolvedInstant
offsetFromShiftStart offset shiftBounds =
    resolvedInstantFromUTC (Seconds.addTo offset (resolvedInstantUTC shiftBounds.shiftBoundsStart))

twoHours :: Seconds.Seconds
twoHours = Seconds.fromMinutes 120

fourHours :: Seconds.Seconds
fourHours = Seconds.fromMinutes 240

sixHours :: Seconds.Seconds
sixHours = Seconds.fromMinutes 360

mealBreakMinimumDuration :: Seconds.Seconds
mealBreakMinimumDuration = Seconds.fromMinutes 30

awardCondition :: Set.Set Day -> AwardSegment -> (BaseRateKind, SourceCondition)
awardCondition statewidePublicHolidayDates interval
    | Set.member (awardSegmentLocalDate interval) statewidePublicHolidayDates = (PublicHolidayRate, PublicHolidayCondition)
    | otherwise = case awardSegmentLocalDayKind interval of
        LocalWeekday  -> (OrdinaryRate, OrdinaryCondition)
        LocalSaturday -> (SaturdayRate, SaturdayCondition)
        LocalSunday   -> (SundayRate, SundayCondition)
