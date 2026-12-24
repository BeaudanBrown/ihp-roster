module Application.WageEngine.Types
    ( CalculationEntryId (..)
    , WageCalculationVersion (..)
    , currentWageCalculationVersion
    , salariedCalculationVersion
    , AwardBreakdown (..)
    , awardBreakdownVersion
    , awardBreakdownForVersion
    , VenueTimeZone (..)
    , StatewideHolidayJurisdiction (..)
    , VenueAwardContext (..)
    , resolveVenueAwardContext
    , ImportedPayItem (..)
    , ImportedOverrideContext (..)
    , selectedImportedPayItem
    , UnsupportedEmploymentKind (..)
    , EmploymentArrangement (..)
    , UnsupportedFeature (..)
    , WageCalculationInput (..)
    , PaidTimeKind (..)
    , paidTimeKindValue
    , SourceCondition (..)
    , sourceConditionValue
    , parseSourceConditionValue
    , isDifferenceCondition
    , PaidTimeSegment (..)
    , paidTimeDurationSeconds
    , EarningsUnit (..)
    , CalculationSource (..)
    , calculationSourceValue
    , EarningsComponent (..)
    , FinalEarningsBucketKey (..)
    , FinalEarningsLine (..)
    , FinalEarningsSummary (..)
    , WageCalculation (..)
    , ShiftSegmentError (..)
    , UnsupportedInput (..)
    , WageCalculationError (..)
    )
where

import Application.VenueTime (AwardSegment, ResolvedInterval, VenueTimeError)
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine.RateBook (AwardClassification,
                                        AwardRateContext, BaseRateKind (..),
                                        EmploymentBasis, RateBookVersion,
                                        RateSourceIdentity, ValidatedRateKey,
                                        awardClassificationFixedId,
                                        awardClassificationFromFixedId)
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Text.Read (readMaybe)
import IHP.Prelude

newtype CalculationEntryId = CalculationEntryId Text
    deriving (Eq, Ord, Show)

newtype WageCalculationVersion = WageCalculationVersion Text
    deriving (Eq, Ord, Show)

-- | Salaried calculations carry worked time and no earnings components.
salariedCalculationVersion :: WageCalculationVersion
salariedCalculationVersion = WageCalculationVersion "salaried-v1"

currentWageCalculationVersion :: WageCalculationVersion
currentWageCalculationVersion = awardBreakdownVersion OrdinaryDifferenceBreakdown

-- | How Award pay is split into earnings components.
--
-- 'SingleRateBreakdown' (@hospitality-award-v1@) pays each paid interval as
-- one full-rate component at the selected level. 'OrdinaryDifferenceBreakdown'
-- (@hospitality-award-v2@) pays every Award hour at the employee's own-level
-- ordinary rate plus non-negative loading and higher-duties differences, so
-- payroll accrues leave from one ordinary pay item (ADR 0012).
data AwardBreakdown
    = SingleRateBreakdown
    | OrdinaryDifferenceBreakdown
    deriving (Eq, Show, Enum, Bounded)

awardBreakdownVersion :: AwardBreakdown -> WageCalculationVersion
awardBreakdownVersion = \case
    SingleRateBreakdown         -> WageCalculationVersion "hospitality-award-v1"
    OrdinaryDifferenceBreakdown -> WageCalculationVersion "hospitality-award-v2"

awardBreakdownForVersion :: WageCalculationVersion -> Maybe AwardBreakdown
awardBreakdownForVersion version =
    find ((== version) . awardBreakdownVersion) [minBound .. maxBound]

data VenueTimeZone = AustraliaMelbourne
    deriving (Eq, Show)

data StatewideHolidayJurisdiction = VictoriaStatewide
    deriving (Eq, Show)

data VenueAwardContext = VenueAwardContext
    { venueTimeZone             :: !VenueTimeZone
    , publicHolidayJurisdiction :: !StatewideHolidayJurisdiction
    }
    deriving (Eq, Show)

resolveVenueAwardContext :: Text -> Text -> Either UnsupportedInput VenueAwardContext
resolveVenueAwardContext rawTimeZone rawJurisdiction = do
    timeZone <-
        if rawTimeZone == "Australia/Melbourne"
            then Right AustraliaMelbourne
            else Left (UnsupportedVenueTimeZone rawTimeZone)
    jurisdiction <-
        if rawJurisdiction == "VIC"
            then Right VictoriaStatewide
            else Left (UnsupportedPublicHolidayJurisdiction rawJurisdiction)
    pure (VenueAwardContext timeZone jurisdiction)

data ImportedPayItem = ImportedPayItem
    { importedPayItemId   :: !Text
    , importedPayItemName :: !Text
    , importedHourlyRate  :: !Scientific
    }
    deriving (Eq, Show)

data ImportedOverrideContext = ImportedOverrideContext
    { shiftImportedPayItem :: !(Maybe ImportedPayItem)
    , staffImportedPayItem :: !(Maybe ImportedPayItem)
    }
    deriving (Eq, Show)

data UnsupportedEmploymentKind
    = FullTimeEmployment
    | ManagerialSalaryEmployment
    | JuniorEmployment
    | ApprenticeEmployment
    | TraineeEmployment
    | SupportedWageEmployment
    | AnnualisedSalaryEmployment
    deriving (Eq, Ord, Show)

data EmploymentArrangement
    = AwardHourlyEmployment !EmploymentBasis
    | UnsupportedEmployment !UnsupportedEmploymentKind
    deriving (Eq, Show)

data UnsupportedFeature
    = AirportCateringArrangement
    | LoadedRateArrangement
    | AllowancePayments
    | HigherDutiesSelection
    | LeaveCalculation
    | SuperannuationCalculation
    | TerminationCalculation
    | GuaranteedHoursTopUp
    | SubstitutedHolidayArrangement
    | PublicHolidayPaidTimeAlternative
    deriving (Eq, Ord, Show)

data WageCalculationInput = WageCalculationInput
    { calculationEntryId                     :: !CalculationEntryId
    , calculationVenueContext                :: !VenueAwardContext
    , calculationArrangement                 :: !EmploymentArrangement
    , calculationAwardRateContext            :: !(Maybe AwardRateContext)
    , calculationStatewidePublicHolidayDates :: !(Set.Set Day)
    , calculationImportedOverrides           :: !ImportedOverrideContext
    , calculationUnsupportedFeatures         :: !(Set.Set UnsupportedFeature)
    , calculationShiftSegments               :: ![AwardSegment]
    , calculationUnpaidMealBreak             :: !(Maybe ResolvedInterval)
    , calculationAwardBreakdown              :: !AwardBreakdown
    }
    deriving (Eq, Show)

data PaidTimeKind
    = Worked
    | CasualMinimumEngagementTopUp
    | PublicHolidayMinimumTopUp
    deriving (Eq, Show)

paidTimeKindValue :: PaidTimeKind -> Text
paidTimeKindValue = \case
    Worked                         -> "worked"
    CasualMinimumEngagementTopUp   -> "casual_minimum_engagement_top_up"
    PublicHolidayMinimumTopUp      -> "public_holiday_minimum_top_up"

data SourceCondition
    = OrdinaryCondition
    | SaturdayCondition
    | SundayCondition
    | PublicHolidayCondition
    | EveningAdditionCondition
    | EarlyMorningAdditionCondition
    | MissedMealBreakAdditionCondition
    | ImportedFlatRateCondition !Text
    -- | v2: own-level Saturday, Sunday or public-holiday rate minus the
    -- own-level ordinary rate. Never carries 'OrdinaryRate'.
    | LoadingCondition !BaseRateKind
    -- | v2: paid (higher) level rate minus own-level rate for one condition.
    | HigherDutiesCondition !AwardClassification !BaseRateKind
    -- | v2: part-time public-holiday minimum top-up hours at the employee's
    -- own full public-holiday rate, kept off ordinary hours.
    | PublicHolidayMinimumTopUpCondition
    -- | v2: missed-meal-break addition priced at the paid level.
    | MissedMealBreakLevelCondition !AwardClassification
    deriving (Eq, Ord, Show)

-- | v2 difference components belong to the immediately preceding base
-- component, which shares their paid-time segment.
isDifferenceCondition :: SourceCondition -> Bool
isDifferenceCondition = \case
    LoadingCondition _        -> True
    HigherDutiesCondition _ _ -> True
    _                         -> False

sourceConditionValue :: SourceCondition -> Text
sourceConditionValue = \case
    OrdinaryCondition                  -> "ordinary"
    SaturdayCondition                  -> "saturday"
    SundayCondition                    -> "sunday"
    PublicHolidayCondition             -> "public_holiday"
    EveningAdditionCondition           -> "evening_after_7pm_addition"
    EarlyMorningAdditionCondition      -> "late_night_after_midnight_addition"
    MissedMealBreakAdditionCondition   -> "missed_meal_break_addition"
    ImportedFlatRateCondition itemId   -> "external_imported_pay_item:" <> itemId
    LoadingCondition rateKind          -> "loading:" <> rateKindValue rateKind
    HigherDutiesCondition level rateKind ->
        "higher_duties:" <> tshow (awardClassificationFixedId level) <> ":" <> rateKindValue rateKind
    PublicHolidayMinimumTopUpCondition -> "public_holiday_minimum_top_up"
    MissedMealBreakLevelCondition level ->
        "missed_meal_break_addition:" <> tshow (awardClassificationFixedId level)

parseSourceConditionValue :: Text -> Maybe SourceCondition
parseSourceConditionValue = \case
    "ordinary" -> Just OrdinaryCondition
    "saturday" -> Just SaturdayCondition
    "sunday" -> Just SundayCondition
    "public_holiday" -> Just PublicHolidayCondition
    "evening_after_7pm_addition" -> Just EveningAdditionCondition
    "late_night_after_midnight_addition" -> Just EarlyMorningAdditionCondition
    "missed_meal_break_addition" -> Just MissedMealBreakAdditionCondition
    "public_holiday_minimum_top_up" -> Just PublicHolidayMinimumTopUpCondition
    value
        | Just itemId <- Text.stripPrefix "external_imported_pay_item:" value ->
            if Text.null itemId then Nothing else Just (ImportedFlatRateCondition itemId)
        | Just rawKind <- Text.stripPrefix "loading:" value -> do
            rateKind <- parseRateKind rawKind
            if rateKind == OrdinaryRate then Nothing else Just (LoadingCondition rateKind)
        | Just rest <- Text.stripPrefix "higher_duties:" value
        , [rawLevel, rawKind] <- Text.splitOn ":" rest ->
            HigherDutiesCondition <$> parseLevel rawLevel <*> parseRateKind rawKind
        | Just rawLevel <- Text.stripPrefix "missed_meal_break_addition:" value ->
            MissedMealBreakLevelCondition <$> parseLevel rawLevel
        | otherwise -> Nothing
  where
    parseLevel raw = readMaybe (cs raw) >>= awardClassificationFromFixedId
    parseRateKind raw = find ((== raw) . rateKindValue) [minBound .. maxBound]

rateKindValue :: BaseRateKind -> Text
rateKindValue = \case
    OrdinaryRate      -> "ordinary"
    SaturdayRate      -> "saturday"
    SundayRate        -> "sunday"
    PublicHolidayRate -> "public_holiday"

data PaidTimeSegment = PaidTimeSegment
    { paidTimeKind            :: !PaidTimeKind
    , paidTimeStart           :: !UTCTime
    , paidTimeEnd             :: !UTCTime
    , paidTimeLocalDate       :: !Day
    , paidTimeSourceCondition :: !SourceCondition
    }
    deriving (Eq, Show)

paidTimeDurationSeconds :: PaidTimeSegment -> Seconds.Seconds
paidTimeDurationSeconds segment = Seconds.between segment.paidTimeStart segment.paidTimeEnd

data EarningsUnit
    = Hours
    | CommencedHours
    deriving (Eq, Ord, Show)

data CalculationSource
    = HospitalityAward
    | ExternalImportedPayItem
    -- | Worked time only; the salary is paid outside the wage engine.
    | SalariedTime
    deriving (Eq, Ord, Show)

calculationSourceValue :: CalculationSource -> Text
calculationSourceValue = \case
    HospitalityAward        -> "hospitality_award"
    ExternalImportedPayItem -> "external_imported_pay_item"
    SalariedTime            -> "salaried"

data EarningsComponent = EarningsComponent
    { quantity                           :: !Rational
    , unitType                           :: !EarningsUnit
    , ratePerUnit                        :: !Scientific
    , amount                             :: !Rational
    , publishedComponentDate             :: !(Maybe Day)
    , publishedRateBoundaryDate          :: !(Maybe Day)
    , publishedXeroLocalBucketKey        :: !(Maybe Text)
    , publishedXeroEarningsRateId        :: !(Maybe Text)
    , publishedXeroMappingLegacyFallback :: !Bool
    , sourceCondition                    :: !SourceCondition
    , calculationSource                  :: !CalculationSource
    , sourceRateIdentity                 :: !(Maybe RateSourceIdentity)
    }
    deriving (Eq, Show)

data FinalEarningsBucketKey = FinalEarningsBucketKey
    { finalEarningsBucketUnitType           :: !EarningsUnit
    , finalEarningsBucketSourceCondition    :: !SourceCondition
    , finalEarningsBucketCalculationSource  :: !CalculationSource
    , finalEarningsBucketRatePerUnit        :: !Scientific
    , finalEarningsBucketSourceRateIdentity :: !(Maybe RateSourceIdentity)
    }
    deriving (Eq, Ord, Show)

data FinalEarningsLine = FinalEarningsLine
    { finalEarningsLineBucketKey     :: !FinalEarningsBucketKey
    , finalEarningsLineQuantity      :: !Rational
    , finalEarningsLineExactAmount   :: !Rational
    , finalEarningsLineRoundedAmount :: !Rational
    }
    deriving (Eq, Show)

data FinalEarningsSummary = FinalEarningsSummary
    { finalEarningsLines       :: ![FinalEarningsLine]
    , finalEarningsTotalAmount :: !Rational
    }
    deriving (Eq, Show)

data WageCalculation = WageCalculation
    { calculatedEntryId          :: !CalculationEntryId
    , calculationVersion         :: !WageCalculationVersion
    , calculationRateBookVersion :: !(Maybe RateBookVersion)
    , publishedOperationalDate   :: !(Maybe Day)
    , paidTimeSegments           :: ![PaidTimeSegment]
    , earningsComponents         :: ![EarningsComponent]
    }
    deriving (Eq, Show)

data ShiftSegmentError
    = NoShiftSegments
    | OverlappingShiftSegments
    | NonContiguousShiftSegments
    | UnpaidMealBreakOutsideShift
    deriving (Eq, Show)

data UnsupportedInput
    = UnsupportedVenueTimeZone !Text
    | UnsupportedPublicHolidayJurisdiction !Text
    | UnsupportedEmploymentArrangement !UnsupportedEmploymentKind
    | MissingAwardRateContext
    | UnsupportedFeatureRequested !UnsupportedFeature
    | InvalidImportedPayItem !Text
    deriving (Eq, Show)

data WageCalculationError
    = InvalidShiftSegments !ShiftSegmentError
    | AuthoritativeSegmentationFailure !VenueTimeError
    | UnsupportedCalculationInput !UnsupportedInput
    | MissingValidatedRate !ValidatedRateKey
    | NegativeAwardDifference !ValidatedRateKey !ValidatedRateKey
    deriving (Eq, Show)

selectedImportedPayItem :: ImportedOverrideContext -> Maybe ImportedPayItem
selectedImportedPayItem importedOverrides =
    importedOverrides.shiftImportedPayItem <|> importedOverrides.staffImportedPayItem
