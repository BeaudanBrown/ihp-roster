-- | Pure part-time leave-accrual calculation.
--
-- Input is the exact paid-time segments of sealed pay calculations; output is
-- the ordinary hours that build leave and the leave they produce, per pay period.
-- No database, provider or clock access, so the same code serves the backlog
-- diagnostic and, later, leave written for newly submitted timesheets.
--
-- Rules (Fair Work Act ss 87 and 96; Hospitality Award cl 10.13, 15.2, 30.1):
--
-- * Only part-time (Award "permanent") entries accrue; casual hours never do.
-- * Only /worked/ time at ordinary, Saturday, Sunday and public-holiday
--   conditions counts. Minimum-payment top-ups, imported flat-rate items and
--   addition conditions are excluded and reported separately.
-- * Counted hours are capped at 11.5 per Operational date and 38 per roster
--   week; excess is treated as overtime and reported, never counted.
-- * Annual leave is 1/13 hour and personal/carer's leave 1/26 hour per counted
--   hour, rounded to four decimal places per pay period.
module Application.LeaveAccrual.Calculate
    ( LeaveEmploymentBasis (..)
    , LeavePayPeriod (..)
    , LeaveEntryInput (..)
    , CountedSeconds (..)
    , ExcludedSeconds (..)
    , LeavePeriodResult (..)
    , calculateLeaveAccrual
    , countedSecondsTotal
    , secondsToHours
    , annualLeaveHoursFor
    , personalLeaveHoursFor
    , dailyOrdinaryHoursCapSeconds
    , weeklyOrdinaryHoursCapSeconds
    ) where

import Application.Helper.WeekBoundaries (WeekdayIndex, startOfWeekFor)
import Application.LeaveAccrual.Types
import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine.Types (PaidTimeKind (..), PaidTimeSegment (..),
                                     SourceCondition (..),
                                     paidTimeDurationSeconds)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import IHP.Prelude
import Prelude (Monoid (..), Semigroup (..))

data LeaveEmploymentBasis
    = LeavePartTime
    | LeaveCasual
    deriving (Eq, Show)

-- | Inclusive pay period as submitted to Xero.
data LeavePayPeriod = LeavePayPeriod
    { leavePeriodStart :: !Day
    , leavePeriodEnd   :: !Day
    }
    deriving (Eq, Ord, Show)

data LeaveEntryInput = LeaveEntryInput
    { leaveEntryPeriod          :: !LeavePayPeriod
    , leaveEntryOperationalDate :: !Day
    , leaveEntryStartsAt        :: !UTCTime
    , leaveEntryEmploymentBasis :: !LeaveEmploymentBasis
    , leaveEntrySegments        :: ![PaidTimeSegment]
    }
    deriving (Eq, Show)

data CountedSeconds = CountedSeconds
    { countedOrdinary      :: !Integer
    , countedSaturday      :: !Integer
    , countedSunday        :: !Integer
    , countedPublicHoliday :: !Integer
    }
    deriving (Eq, Show)

instance Semigroup CountedSeconds where
    left <> right =
        CountedSeconds
            (countedOrdinary left + countedOrdinary right)
            (countedSaturday left + countedSaturday right)
            (countedSunday left + countedSunday right)
            (countedPublicHoliday left + countedPublicHoliday right)

instance Monoid CountedSeconds where
    mempty = CountedSeconds 0 0 0 0

data ExcludedSeconds = ExcludedSeconds
    { excludedTopUp          :: !Integer
    , excludedImported       :: !Integer
    , excludedOtherCondition :: !Integer
    , excludedOverDailyCap   :: !Integer
    , excludedOverWeeklyCap  :: !Integer
    , excludedCasual         :: !Integer
    }
    deriving (Eq, Show)

instance Semigroup ExcludedSeconds where
    left <> right =
        ExcludedSeconds
            (excludedTopUp left + excludedTopUp right)
            (excludedImported left + excludedImported right)
            (excludedOtherCondition left + excludedOtherCondition right)
            (excludedOverDailyCap left + excludedOverDailyCap right)
            (excludedOverWeeklyCap left + excludedOverWeeklyCap right)
            (excludedCasual left + excludedCasual right)

instance Monoid ExcludedSeconds where
    mempty = ExcludedSeconds 0 0 0 0 0 0

data LeavePeriodResult = LeavePeriodResult
    { resultPeriod             :: !LeavePayPeriod
    , resultCounted            :: !CountedSeconds
    , resultExcluded           :: !ExcludedSeconds
    , resultAnnualLeaveHours   :: !Rational
    , resultPersonalLeaveHours :: !Rational
    , resultFlags              :: !(Set.Set LeaveAccrualFlag)
    }
    deriving (Eq, Show)

dailyOrdinaryHoursCapSeconds :: Integer
dailyOrdinaryHoursCapSeconds = 11 * 3600 + 1800

weeklyOrdinaryHoursCapSeconds :: Integer
weeklyOrdinaryHoursCapSeconds = 38 * 3600

countedSecondsTotal :: CountedSeconds -> Integer
countedSecondsTotal counted =
    countedOrdinary counted + countedSaturday counted + countedSunday counted + countedPublicHoliday counted

secondsToHours :: Integer -> Rational
secondsToHours seconds = fromInteger seconds / 3600

-- | One hour of annual leave per 13 counted hours (four weeks in 52).
annualLeaveHoursFor :: Integer -> Rational
annualLeaveHoursFor seconds = roundToFourPlaces (secondsToHours seconds / 13)

-- | Ten days of personal/carer's leave is 1/26 of ordinary hours.
personalLeaveHoursFor :: Integer -> Rational
personalLeaveHoursFor seconds = roundToFourPlaces (secondsToHours seconds / 26)

roundToFourPlaces :: Rational -> Rational
roundToFourPlaces value = fromInteger (round (value * 10000)) / 10000

data CapState = CapState
    { capDaily  :: !(Map.Map Day Integer)
    , capWeekly :: !(Map.Map Day Integer)
    }

data PeriodTotals = PeriodTotals !CountedSeconds !ExcludedSeconds !(Set.Set LeaveAccrualFlag)

instance Semigroup PeriodTotals where
    PeriodTotals counted1 excluded1 flags1 <> PeriodTotals counted2 excluded2 flags2 =
        PeriodTotals (counted1 <> counted2) (excluded1 <> excluded2) (flags1 <> flags2)

-- | Calculate leave for one staff member. Pass every entry that may share a
-- roster week, including entries in neighbouring pay periods, so the weekly cap
-- is applied across period boundaries. Entries are consumed in chronological
-- order; results are returned per pay period in period order.
calculateLeaveAccrual :: WeekdayIndex -> [LeaveEntryInput] -> [LeavePeriodResult]
calculateLeaveAccrual weekStartsOn entries =
    Map.toAscList (snd (List.foldl' step (CapState Map.empty Map.empty, Map.empty) ordered))
        |> map toResult
  where
    ordered = List.sortOn (\entry -> (entry.leaveEntryStartsAt, entry.leaveEntryOperationalDate)) entries

    step (caps, totals) entry =
        let (caps', entryTotals) = processEntry weekStartsOn caps entry
         in (caps', Map.insertWith (flip (<>)) entry.leaveEntryPeriod entryTotals totals)

    toResult (period, PeriodTotals counted excluded flags) =
        LeavePeriodResult
            { resultPeriod = period
            , resultCounted = counted
            , resultExcluded = excluded
            , resultAnnualLeaveHours = annualLeaveHoursFor (countedSecondsTotal counted)
            , resultPersonalLeaveHours = personalLeaveHoursFor (countedSecondsTotal counted)
            , resultFlags = flags
            }

processEntry :: WeekdayIndex -> CapState -> LeaveEntryInput -> (CapState, PeriodTotals)
processEntry weekStartsOn caps entry =
    case entry.leaveEntryEmploymentBasis of
        LeaveCasual ->
            let casualSeconds = sum (map segmentSeconds entry.leaveEntrySegments)
             in (caps, PeriodTotals mempty mempty { excludedCasual = casualSeconds } Set.empty)
        LeavePartTime ->
            List.foldl' stepSegment (caps, PeriodTotals mempty mempty Set.empty)
                (List.sortOn (.paidTimeStart) entry.leaveEntrySegments)
  where
    day = entry.leaveEntryOperationalDate
    week = startOfWeekFor weekStartsOn day

    stepSegment (currentCaps, PeriodTotals counted excluded flags) segment
        | segment.paidTimeKind /= Worked =
            (currentCaps, PeriodTotals counted excluded { excludedTopUp = excludedTopUp excluded + duration } (Set.insert TopUpExcluded flags))
        | otherwise =
            case segment.paidTimeSourceCondition of
                OrdinaryCondition -> counting (\seconds -> mempty { countedOrdinary = seconds })
                SaturdayCondition -> counting (\seconds -> mempty { countedSaturday = seconds })
                SundayCondition -> counting (\seconds -> mempty { countedSunday = seconds })
                PublicHolidayCondition -> counting (\seconds -> mempty { countedPublicHoliday = seconds })
                ImportedFlatRateCondition _ ->
                    (currentCaps, PeriodTotals counted excluded { excludedImported = excludedImported excluded + duration } flags)
                _ ->
                    (currentCaps, PeriodTotals counted excluded { excludedOtherCondition = excludedOtherCondition excluded + duration } (Set.insert UnsupportedConditionExcluded flags))
      where
        duration = segmentSeconds segment
        counting toCounted =
            let dailyUsed = Map.findWithDefault 0 day currentCaps.capDaily
                weeklyUsed = Map.findWithDefault 0 week currentCaps.capWeekly
                dailyRoom = max 0 (dailyOrdinaryHoursCapSeconds - dailyUsed)
                weeklyRoom = max 0 (weeklyOrdinaryHoursCapSeconds - weeklyUsed)
                withinDaily = min duration dailyRoom
                overDaily = duration - withinDaily
                taken = min withinDaily weeklyRoom
                overWeekly = withinDaily - taken
                flags' =
                    flags
                        |> (if overDaily > 0 then Set.insert DailyCapApplied else id)
                        |> (if overWeekly > 0 then Set.insert WeeklyCapApplied else id)
                caps' =
                    CapState
                        { capDaily = Map.insertWith (+) day taken currentCaps.capDaily
                        , capWeekly = Map.insertWith (+) week taken currentCaps.capWeekly
                        }
             in ( caps'
                , PeriodTotals
                    (counted <> toCounted taken)
                    excluded
                        { excludedOverDailyCap = excludedOverDailyCap excluded + overDaily
                        , excludedOverWeeklyCap = excludedOverWeeklyCap excluded + overWeekly
                        }
                    flags'
                )

segmentSeconds :: PaidTimeSegment -> Integer
segmentSeconds = Seconds.toSeconds . paidTimeDurationSeconds
