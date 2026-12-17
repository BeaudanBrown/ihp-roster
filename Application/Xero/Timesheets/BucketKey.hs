module Application.Xero.Timesheets.BucketKey
    ( XeroComponentBucketContext (..)
    , componentBucketKey
    ) where

import Application.Helper.WeekBoundaries (WeekdayIndex)
import Application.WageEngine
import Application.Xero.GeneralPayItems (generalPayItemBucketKey,
                                         generalPayItemForCondition)
import Application.Xero.PayrollSourceKey (sourceRateSuffix)
import qualified Data.Map.Strict as Map
import Generated.Types
import IHP.ControllerPrelude

data XeroComponentBucketContext = XeroComponentBucketContext
    { bucketStaffPayVersions     :: !(Map.Map UUID StaffPayVersion)
    , bucketShiftTypePayVersions :: !(Map.Map UUID ShiftTypePayVersion)
    , bucketAwardLevels          :: ![AwardLevel]
    }

-- | The local bucket a sealed component is routed through. @v2@ Award
-- components route to undated general items; @v1@ components keep their
-- dated per-level, per-basis items.
componentBucketKey :: WageCalculationVersion -> WeekdayIndex -> XeroComponentBucketContext -> TimesheetEntry -> Staff -> EarningsComponent -> Day -> Either Text Text
componentBucketKey version _ context entry _ component _ =
    case component.sourceCondition of
        ImportedFlatRateCondition itemId ->
            pure ("xero:imported-pay-item:" <> itemId)
        condition
            | awardBreakdownForVersion version == Just OrdinaryDifferenceBreakdown ->
                maybe
                    (Left ("Sealed component condition " <> sourceConditionValue condition <> " has no general Xero pay item."))
                    (Right . generalPayItemBucketKey)
                    (generalPayItemForCondition condition)
            | otherwise -> do
                staffVersionId <- maybeToEither "Missing approved staff pay version." entry.staffPayVersionId
                shiftVersionId <- maybeToEither "Missing approved shift pay version." entry.shiftTypePayVersionId
                staffVersion <- maybeToEither "Approved staff pay version was not loaded." (Map.lookup staffVersionId context.bucketStaffPayVersions)
                shiftVersion <- maybeToEither "Approved shift pay version was not loaded." (Map.lookup shiftVersionId context.bucketShiftTypePayVersions)
                payLevelId <- maybeToEither "Missing approved Award classification." (shiftVersion.overrideAwardLevelId <|> staffVersion.defaultAwardLevelId)
                awardLevel <- maybeToEither "Approved Award classification was not loaded." (find (\level -> unpackId level.id == payLevelId) context.bucketAwardLevels)
                let effectiveFrom = component.publishedRateBoundaryDate
                    classificationPrefix = "xero:pay-item:classification:" <> tshow awardLevel.classificationFixedId
                    effectivePart = ":effective:" <> maybe "undated" tshow effectiveFrom
                    sourceSuffix = sourceRateSuffix component.sourceRateIdentity component.ratePerUnit
                key <- conditionKey condition
                pure $ case condition of
                    MissedMealBreakAdditionCondition -> classificationPrefix <> effectivePart <> ":penalty:missed_meal_break_addition" <> sourceSuffix
                    _ -> classificationPrefix <> ":basis:" <> inputValue staffVersion.employmentBasis <> effectivePart <> ":" <> key <> sourceSuffix

maybeToEither :: Text -> Maybe value -> Either Text value
maybeToEither message = maybe (Left message) Right

conditionKey :: SourceCondition -> Either Text Text
conditionKey = \case
    OrdinaryCondition                -> Right "ordinary"
    SaturdayCondition                -> Right "penalty:saturday_penalty"
    SundayCondition                  -> Right "penalty:sunday_penalty"
    PublicHolidayCondition           -> Right "penalty:public_holiday_penalty"
    EveningAdditionCondition         -> Right "penalty:evening_after_7pm"
    EarlyMorningAdditionCondition    -> Right "penalty:late_night_after_midnight"
    MissedMealBreakAdditionCondition -> Right "penalty:missed_meal_break_addition"
    ImportedFlatRateCondition itemId -> Right ("imported:" <> itemId)
    condition                        -> Left ("Sealed hospitality-award-v1 component has a v2 condition: " <> sourceConditionValue condition)
