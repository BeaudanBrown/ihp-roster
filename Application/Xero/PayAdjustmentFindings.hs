-- | Pure detection of submission situations that need manual payroll
-- correction (ADR 0012). Findings are reported only to platform super
-- admins; they never block or warn venue users.
module Application.Xero.PayAdjustmentFindings
    ( FindingEntry (..)
    , wholeDayHigherDutiesDays
    , partTimeHoursWithoutLeave
    ) where

import Application.VenueTime.Seconds (Seconds)
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import IHP.Prelude

data FindingEntry = FindingEntry
    { findingStaffId         :: !UUID
    , findingOperationalDate :: !Day
    , findingIsPartTime      :: !Bool
    , findingCalculation     :: !WageCalculation
    }

-- | Award cl 22.1: an employee who works two or more hours at a higher level
-- on a day is paid that level for the whole day. Bepis pays each entry
-- independently, so a staff-day with at least two higher-duties hours plus
-- other lower-level paid hours is reported. The Food and beverage attendant
-- grade 2-3 exception cannot be distinguished and is reported too.
wholeDayHigherDutiesDays :: [FindingEntry] -> Int
wholeDayHigherDutiesDays entries =
    Map.size (Map.filter qualifies byStaffDay)
  where
    byStaffDay =
        Map.fromListWith (<>)
            [ ((entry.findingStaffId, entry.findingOperationalDate), [entry.findingCalculation])
            | entry <- entries
            , awardBreakdownForVersion entry.findingCalculation.calculationVersion == Just OrdinaryDifferenceBreakdown
            ]
    qualifies calculations =
        let higher = sum (map higherDutiesHours calculations)
            base = sum (map baseHours calculations)
         in higher >= 2 && base > higher
    -- Higher-duties components share quantities with their base, so count
    -- hours once per base component that has any higher-duties follower.
    higherDutiesHours calculation = sum (map fst (filter snd (baseWithHigherDuties calculation.earningsComponents)))
    baseHours calculation = sum (map fst (baseWithHigherDuties calculation.earningsComponents))
    baseWithHigherDuties = \case
        [] -> []
        base : rest
            | base.unitType == Hours && isBase base.sourceCondition ->
                let (differences, remaining) = List.span (isDifferenceCondition . (.sourceCondition)) rest
                    hasHigher = any (isHigherDuties . (.sourceCondition)) differences
                 in (base.quantity, hasHigher) : baseWithHigherDuties remaining
            | otherwise -> baseWithHigherDuties rest
    isBase = \case
        OrdinaryCondition -> True
        PublicHolidayMinimumTopUpCondition -> True
        _ -> False
    isHigherDuties = \case
        HigherDutiesCondition _ _ -> True
        _ -> False

-- | Part-time paid time that Xero will not accrue leave on: public-holiday
-- minimum top-ups (kept off Ordinary Hours) and hours on imported pay items.
partTimeHoursWithoutLeave :: [FindingEntry] -> Seconds
partTimeHoursWithoutLeave entries =
    Seconds.sum
        [ paidTimeDurationSeconds segment
        | entry <- entries
        , entry.findingIsPartTime
        , segment <- entry.findingCalculation.paidTimeSegments
        , segment.paidTimeKind == PublicHolidayMinimumTopUp || isImported segment.paidTimeSourceCondition
        ]
  where
    isImported = \case
        ImportedFlatRateCondition _ -> True
        _ -> False
