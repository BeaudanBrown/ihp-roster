-- | The fixed set of undated, rate-less general Xero earnings rates that
-- carry the @hospitality-award-v2@ breakdown (ADR 0012). Per-employee rates
-- live on each employee's Xero pay template, so the catalogue never changes
-- when Award rates do.
module Application.Xero.GeneralPayItems
    ( GeneralPayItem (..)
    , generalPayItems
    , generalPayItemForCondition
    , generalPayItemBucketKey
    , generalPayItemName
    , generalPayItemLabel
    , generalPayItemFromBucketKey
    , isGeneralPayItemBucketKey
    ) where

import Application.WageEngine (AwardClassification (..), BaseRateKind (..),
                               SourceCondition (..),
                               awardClassificationFixedId)
import qualified Data.Text as Text
import IHP.Prelude

data GeneralPayItem
    = OrdinaryHoursItem
    | LoadingItem !BaseRateKind
    | HigherDutiesItem !AwardClassification !BaseRateKind
    | MissedMealBreakItem !AwardClassification
    | EveningAdditionItem
    | EarlyMorningAdditionItem
    | PublicHolidayMinimumTopUpItem
    deriving (Eq, Ord, Show)

-- | Every item Bepis maintains in each connected Xero organisation.
-- Higher duties can only be to Levels 1-6: no level is below Introductory.
generalPayItems :: [GeneralPayItem]
generalPayItems =
    [OrdinaryHoursItem]
        <> map LoadingItem loadingKinds
        <> [ HigherDutiesItem level kind
           | level <- [HospitalityLevel1 .. maxBound]
           , kind <- [minBound .. maxBound]
           ]
        <> map MissedMealBreakItem [minBound .. maxBound]
        <> [EveningAdditionItem, EarlyMorningAdditionItem, PublicHolidayMinimumTopUpItem]
  where
    loadingKinds = [SaturdayRate, SundayRate, PublicHolidayRate]

-- | The general item a v2 component is published on. v1 conditions have no
-- general item.
generalPayItemForCondition :: SourceCondition -> Maybe GeneralPayItem
generalPayItemForCondition = \case
    OrdinaryCondition -> Just OrdinaryHoursItem
    LoadingCondition kind -> Just (LoadingItem kind)
    HigherDutiesCondition level kind -> Just (HigherDutiesItem level kind)
    MissedMealBreakLevelCondition level -> Just (MissedMealBreakItem level)
    EveningAdditionCondition -> Just EveningAdditionItem
    EarlyMorningAdditionCondition -> Just EarlyMorningAdditionItem
    PublicHolidayMinimumTopUpCondition -> Just PublicHolidayMinimumTopUpItem
    SaturdayCondition -> Nothing
    SundayCondition -> Nothing
    PublicHolidayCondition -> Nothing
    MissedMealBreakAdditionCondition -> Nothing
    ImportedFlatRateCondition _ -> Nothing

generalPayItemBucketKeyPrefix :: Text
generalPayItemBucketKeyPrefix = "xero:general-pay-item:"

isGeneralPayItemBucketKey :: Text -> Bool
isGeneralPayItemBucketKey = Text.isPrefixOf generalPayItemBucketKeyPrefix

generalPayItemBucketKey :: GeneralPayItem -> Text
generalPayItemBucketKey item = generalPayItemBucketKeyPrefix <> case item of
    OrdinaryHoursItem -> "ordinary"
    LoadingItem kind -> "loading:" <> kindKey kind
    HigherDutiesItem level kind -> "higher-duties:" <> tshow (awardClassificationFixedId level) <> ":" <> kindKey kind
    MissedMealBreakItem level -> "missed-meal-break:" <> tshow (awardClassificationFixedId level)
    EveningAdditionItem -> "evening-addition"
    EarlyMorningAdditionItem -> "early-morning-addition"
    PublicHolidayMinimumTopUpItem -> "public-holiday-minimum-top-up"

generalPayItemFromBucketKey :: Text -> Maybe GeneralPayItem
generalPayItemFromBucketKey key = find ((== key) . generalPayItemBucketKey) generalPayItems

-- | Exact Xero earnings-rate names. Items are matched by these names, so
-- changing one creates a new Xero item.
generalPayItemName :: GeneralPayItem -> Text
generalPayItemName item = generalPayItemLabel item <> " - Bepis"

-- | Customer-facing label without the Bepis ownership suffix.
generalPayItemLabel :: GeneralPayItem -> Text
generalPayItemLabel = \case
    OrdinaryHoursItem -> "Ordinary Hours"
    LoadingItem kind -> kindLabel kind <> " Loading"
    HigherDutiesItem level kind -> "Higher Duties " <> levelLabel level <> " " <> kindLabel kind
    MissedMealBreakItem level -> "Missed Meal Break " <> levelLabel level
    EveningAdditionItem -> "Evening Work Addition"
    EarlyMorningAdditionItem -> "Early Morning Work Addition"
    PublicHolidayMinimumTopUpItem -> "Public Holiday Minimum Top-up"

kindKey :: BaseRateKind -> Text
kindKey = \case
    OrdinaryRate -> "ordinary"
    SaturdayRate -> "saturday"
    SundayRate -> "sunday"
    PublicHolidayRate -> "public-holiday"

kindLabel :: BaseRateKind -> Text
kindLabel = \case
    OrdinaryRate -> "Ordinary"
    SaturdayRate -> "Saturday"
    SundayRate -> "Sunday"
    PublicHolidayRate -> "Public Holiday"

levelLabel :: AwardClassification -> Text
levelLabel = \case
    HospitalityIntroductory -> "Introductory"
    HospitalityLevel1 -> "Level 1"
    HospitalityLevel2 -> "Level 2"
    HospitalityLevel3 -> "Level 3"
    HospitalityLevel4 -> "Level 4"
    HospitalityLevel5 -> "Level 5"
    HospitalityLevel6 -> "Level 6"
