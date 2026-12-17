-- | Pure Xero pay-template planning for the @hospitality-award-v2@ general
-- pay items (ADR 0012).
--
-- Xero replaces each @PayTemplate@ section that is sent and keeps omitted
-- sections, so a write sends the employee's complete earnings section as read
-- back from Xero. Only Bepis general-item lines are changed or appended;
-- every other line is returned untouched and no line is ever removed.
module Application.Xero.PayTemplate
    ( PayTemplateRateObservation (..)
    , EmployeeTemplateRates (..)
    , PayTemplateRateConflict (..)
    , employeeTemplateRates
    , PayTemplatePlan (..)
    , planEmployeePayTemplate
    , PayTemplateConfirmation (..)
    , confirmEmployeePayTemplate
    , earningsLineRateId
    ) where

import Application.Helper.Xero.Types (XeroEmployeePayTemplate (..),
                                      XeroEmployeePayTemplateWrite (..))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import Text.Read (readMaybe)
import IHP.Prelude

-- | One sealed v2 component's contribution to an employee's template:
-- the Xero earnings rate it is published on, its exact per-unit rate and
-- the quantity it covers.
data PayTemplateRateObservation = PayTemplateRateObservation
    { observationEarningsRateId :: !Text
    , observationRatePerUnit    :: !Scientific
    , observationQuantity       :: !Rational
    }
    deriving (Eq, Show)

-- | An item needed two or more rates in one pay run. Xero holds one template
-- rate per item, so the rate covering the most units is written and the
-- difference needs manual adjustment.
data PayTemplateRateConflict = PayTemplateRateConflict
    { conflictEarningsRateId   :: !Text
    , conflictWrittenRate      :: !Scientific
    , conflictAdjustmentAmount :: !Rational
    }
    deriving (Eq, Show)

data EmployeeTemplateRates = EmployeeTemplateRates
    { templateRatesByEarningsRateId :: !(Map.Map Text Scientific)
    , templateRateConflicts         :: ![PayTemplateRateConflict]
    }
    deriving (Eq, Show)

-- | Choose one rate per item. Ties prefer the higher rate so a conflict never
-- silently underpays. The adjustment is the exact amount the sealed lines
-- would pay minus what Xero will pay at the written rate.
employeeTemplateRates :: [PayTemplateRateObservation] -> EmployeeTemplateRates
employeeTemplateRates observations =
    EmployeeTemplateRates
        { templateRatesByEarningsRateId = Map.map fst chosen
        , templateRateConflicts =
            [ PayTemplateRateConflict rateId written adjustment
            | (rateId, (written, quantitiesByRate)) <- Map.toAscList chosen
            , Map.size quantitiesByRate > 1
            , let adjustment =
                    sum
                        [ quantity * (toRational rate - toRational written)
                        | (rate, quantity) <- Map.toList quantitiesByRate
                        ]
            ]
        }
  where
    quantitiesByItem =
        Map.fromListWith (Map.unionWith (+))
            [ ( Text.toLower observation.observationEarningsRateId
              , Map.singleton observation.observationRatePerUnit observation.observationQuantity
              )
            | observation <- observations
            ]
    chosen = Map.map (\quantities -> (pickRate quantities, quantities)) quantitiesByItem
    pickRate quantities =
        Map.toList quantities
            |> List.sortOn (\(rate, quantity) -> (Down quantity, Down rate))
            |> map fst
            |> headOr 0
    headOr fallback = \case
        value : _ -> value
        [] -> fallback

data PayTemplatePlan = PayTemplatePlan
    { planWrite        :: !XeroEmployeePayTemplateWrite
    , planChangedLines :: !Int
    , planAddedLines   :: !Int
    , planNeedsWrite   :: !Bool
    }
    deriving (Eq, Show)

-- | Plan one employee write. Rate keys are lower-cased earnings-rate IDs.
planEmployeePayTemplate :: Text -> Map.Map Text Scientific -> XeroEmployeePayTemplate -> PayTemplatePlan
planEmployeePayTemplate ordinaryEarningsRateId rates template =
    PayTemplatePlan
        { planWrite =
            XeroEmployeePayTemplateWrite
                { payTemplateWriteOrdinaryEarningsRateId = ordinaryEarningsRateId
                , payTemplateWriteEarningsLines = updatedLines <> addedLines
                }
        , planChangedLines = changed
        , planAddedLines = length addedLines
        , planNeedsWrite = changed > 0 || not (null addedLines) || not ordinaryAlreadySet
        }
  where
    existing = template.employeePayTemplateEarningsLines
    updatedLines = map updateLine existing
    changed = length (filter id (zipWith (/=) existing updatedLines))
    presentIds = mapMaybe earningsLineRateId existing
    addedLines =
        [ enteredRateLine rateId rate
        | (rateId, rate) <- Map.toAscList rates
        , rateId `notElem` presentIds
        ]
    ordinaryAlreadySet =
        (Text.toLower <$> template.employeePayTemplateOrdinaryEarningsRateId) == Just (Text.toLower ordinaryEarningsRateId)
    updateLine line =
        case earningsLineRateId line >>= (`Map.lookup` rates) of
            Nothing -> line
            Just rate
                | lineHasEnteredRate rate line -> line
                | otherwise ->
                    line
                        |> KeyMap.insert "CalculationType" (Aeson.String "ENTEREARNINGSRATE")
                        |> KeyMap.insert "RatePerUnit" (Aeson.Number rate)
                        |> KeyMap.delete "Amount"
                        |> KeyMap.delete "AnnualSalary"

enteredRateLine :: Text -> Scientific -> Aeson.Object
enteredRateLine rateId rate =
    KeyMap.fromList
        [ ("EarningsRateID", Aeson.String rateId)
        , ("CalculationType", Aeson.String "ENTEREARNINGSRATE")
        , ("RatePerUnit", Aeson.Number rate)
        ]

-- | Lower-cased so provider casing never splits one item into two lines.
earningsLineRateId :: Aeson.Object -> Maybe Text
earningsLineRateId line = case KeyMap.lookup "EarningsRateID" line of
    Just (Aeson.String value) | not (Text.null (Text.strip value)) -> Just (Text.toLower value)
    _ -> Nothing

lineHasEnteredRate :: Scientific -> Aeson.Object -> Bool
lineHasEnteredRate rate line =
    textUpper (KeyMap.lookup "CalculationType" line) == Just "ENTEREARNINGSRATE"
        && lineRate line == Just rate
  where
    textUpper = \case
        Just (Aeson.String value) -> Just (Text.toUpper value)
        _ -> Nothing

lineRate :: Aeson.Object -> Maybe Scientific
lineRate line = case KeyMap.lookup "RatePerUnit" line of
    Just (Aeson.Number value) -> Just value
    Just (Aeson.String value) -> readMaybe (cs value)
    _ -> Nothing

data PayTemplateConfirmation
    = PayTemplateConfirmed
    | PayTemplateOrdinaryRateNotSet
    | PayTemplateLinesLost !Int
    | PayTemplateRatesNotApplied ![Text]
    deriving (Eq, Show)

-- | Compare the read-back employee with the plan. Field normalisation by
-- Xero is tolerated; lost lines, a missing Ordinary Earnings Rate or a rate
-- that did not apply are not.
confirmEmployeePayTemplate :: Map.Map Text Scientific -> XeroEmployeePayTemplate -> PayTemplatePlan -> XeroEmployeePayTemplate -> PayTemplateConfirmation
confirmEmployeePayTemplate rates before plan after
    | (Text.toLower <$> after.employeePayTemplateOrdinaryEarningsRateId) /= Just (Text.toLower plan.planWrite.payTemplateWriteOrdinaryEarningsRateId) =
        PayTemplateOrdinaryRateNotSet
    | lostLines > 0 = PayTemplateLinesLost lostLines
    | not (null unapplied) = PayTemplateRatesNotApplied unapplied
    | otherwise = PayTemplateConfirmed
  where
    afterIds = mapMaybe earningsLineRateId after.employeePayTemplateEarningsLines
    beforeIds = mapMaybe earningsLineRateId before.employeePayTemplateEarningsLines
    lostLines = length (filter (`notElem` afterIds) beforeIds)
    unapplied =
        [ rateId
        | (rateId, rate) <- Map.toAscList rates
        , not (any (\line -> earningsLineRateId line == Just rateId && lineRate line == Just rate) after.employeePayTemplateEarningsLines)
        ]
