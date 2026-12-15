module Test.LeaveAccrualCalculateSpec where

import Application.LeaveAccrual.Calculate
import Application.LeaveAccrual.Types
import Application.WageEngine.Types (PaidTimeKind (..), PaidTimeSegment (..),
                                     SourceCondition (..))
import qualified Data.Set as Set
import Data.Time.Calendar (fromGregorian)
import Data.Time.Clock (UTCTime (..), addUTCTime, secondsToDiffTime)
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests =
    describe "Leave accrual calculation" do
        it "accrues 1/13 annual and 1/26 personal leave hours per counted part-time hour" do
            let day = fromGregorian 2026 3 2
                [result] = calculateLeaveAccrual 1 [entry week1 day [worked day 9 13 OrdinaryCondition]]
            countedSecondsTotal (resultCounted result) `shouldBe` hours 4
            resultAnnualLeaveHours result `shouldBe` 0.3077
            resultPersonalLeaveHours result `shouldBe` 0.1538
            resultFlags result `shouldBe` Set.empty

        it "counts ordinary, Saturday, Sunday and public-holiday time separately" do
            let monday = fromGregorian 2026 3 2
                saturday = fromGregorian 2026 3 7
                sunday = fromGregorian 2026 3 8
                holiday = fromGregorian 2026 3 9
                [result] =
                    calculateLeaveAccrual
                        1
                        [ entry week1 monday [worked monday 9 10 OrdinaryCondition]
                        , entry week1 saturday [worked saturday 9 11 SaturdayCondition]
                        , entry week1 sunday [worked sunday 9 12 SundayCondition]
                        , entry week1 holiday [worked holiday 9 13 PublicHolidayCondition]
                        ]
            resultCounted result `shouldBe` CountedSeconds (hours 1) (hours 2) (hours 3) (hours 4)

        it "excludes minimum top-ups, imported flat rates and addition conditions without counting them" do
            let day = fromGregorian 2026 3 2
                [result] =
                    calculateLeaveAccrual
                        1
                        [ entry
                            week1
                            day
                            [ worked day 9 10 OrdinaryCondition
                            , (worked day 10 12 OrdinaryCondition) {paidTimeKind = PublicHolidayMinimumTopUp}
                            , worked day 12 13 (ImportedFlatRateCondition "item")
                            , worked day 13 14 EveningAdditionCondition
                            ]
                        ]
            countedSecondsTotal (resultCounted result) `shouldBe` hours 1
            excludedTopUp (resultExcluded result) `shouldBe` hours 2
            excludedImported (resultExcluded result) `shouldBe` hours 1
            excludedOtherCondition (resultExcluded result) `shouldBe` hours 1
            resultFlags result `shouldBe` Set.fromList [TopUpExcluded, UnsupportedConditionExcluded]

        it "never counts casual hours" do
            let day = fromGregorian 2026 3 2
                [result] = calculateLeaveAccrual 1 [(entry week1 day [worked day 9 13 OrdinaryCondition]) {leaveEntryEmploymentBasis = LeaveCasual}]
            countedSecondsTotal (resultCounted result) `shouldBe` 0
            excludedCasual (resultExcluded result) `shouldBe` hours 4
            resultAnnualLeaveHours result `shouldBe` 0

        it "caps counted ordinary time at 11.5 hours per Operational date and flags the excess" do
            let day = fromGregorian 2026 3 2
                [result] = calculateLeaveAccrual 1 [entry week1 day [worked day 6 20 OrdinaryCondition]]
            countedSecondsTotal (resultCounted result) `shouldBe` dailyOrdinaryHoursCapSeconds
            excludedOverDailyCap (resultExcluded result) `shouldBe` hours 14 - dailyOrdinaryHoursCapSeconds
            resultFlags result `shouldBe` Set.fromList [DailyCapApplied]

        it "caps counted ordinary time at 38 hours per roster week and flags the excess" do
            let days = [fromGregorian 2026 3 d | d <- [2, 3, 4, 5, 6]]
                entries = [entry week1 d [worked d 8 18 OrdinaryCondition] | d <- days]
                [result] = calculateLeaveAccrual 1 entries
            countedSecondsTotal (resultCounted result) `shouldBe` weeklyOrdinaryHoursCapSeconds
            excludedOverWeeklyCap (resultExcluded result) `shouldBe` hours 12
            resultFlags result `shouldBe` Set.fromList [WeeklyCapApplied]

        it "applies the weekly cap across a pay-period boundary" do
            let firstDays = [fromGregorian 2026 3 d | d <- [2, 3, 4]]
                laterDays = [fromGregorian 2026 3 d | d <- [5, 6]]
                firstPeriod = LeavePayPeriod (fromGregorian 2026 3 2) (fromGregorian 2026 3 4)
                secondPeriod = LeavePayPeriod (fromGregorian 2026 3 5) (fromGregorian 2026 3 8)
                entries =
                    [entry firstPeriod d [worked d 8 18 OrdinaryCondition] | d <- firstDays]
                        <> [entry secondPeriod d [worked d 8 18 OrdinaryCondition] | d <- laterDays]
                results = calculateLeaveAccrual 1 entries
            map (countedSecondsTotal . resultCounted) results `shouldBe` [hours 30, hours 8]
            map (excludedOverWeeklyCap . resultExcluded) results `shouldBe` [0, hours 12]

        it "starts a new weekly cap on the venue roster week start day" do
            let sundayDate = fromGregorian 2026 3 8
                mondayDate = fromGregorian 2026 3 9
                results =
                    calculateLeaveAccrual
                        1
                        [ entry week1 sundayDate [worked sundayDate 8 18 SundayCondition]
                        , entry week1 mondayDate [worked mondayDate 8 18 OrdinaryCondition]
                        ]
            map (countedSecondsTotal . resultCounted) results `shouldBe` [hours 20]
            -- Sunday closes a Monday-start week, Monday opens the next: nothing capped.
            map (excludedOverWeeklyCap . resultExcluded) results `shouldBe` [0]

        it "rounds leave to four decimal places per pay period" do
            annualLeaveHoursFor (hours 1) `shouldBe` 0.0769
            personalLeaveHoursFor (hours 1) `shouldBe` 0.0385
            annualLeaveHoursFor (hours 38) `shouldBe` 2.9231
            personalLeaveHoursFor (hours 38) `shouldBe` 1.4615

        it "returns period results in period order regardless of entry order" do
            let earlier = fromGregorian 2026 3 2
                later = fromGregorian 2026 3 12
                laterPeriod = LeavePayPeriod (fromGregorian 2026 3 9) (fromGregorian 2026 3 15)
                results =
                    calculateLeaveAccrual
                        1
                        [ entry laterPeriod later [worked later 9 10 OrdinaryCondition]
                        , entry week1 earlier [worked earlier 9 10 OrdinaryCondition]
                        ]
            map (leavePeriodStart . resultPeriod) results `shouldBe` [fromGregorian 2026 3 2, fromGregorian 2026 3 9]

week1 :: LeavePayPeriod
week1 = LeavePayPeriod (fromGregorian 2026 3 2) (fromGregorian 2026 3 8)

hours :: Integer -> Integer
hours count = count * 3600

entry :: LeavePayPeriod -> Day -> [PaidTimeSegment] -> LeaveEntryInput
entry period day segments =
    LeaveEntryInput
        { leaveEntryPeriod = period
        , leaveEntryOperationalDate = day
        , leaveEntryStartsAt = maybe (atHour day 0) (.paidTimeStart) (listToMaybe segments)
        , leaveEntryEmploymentBasis = LeavePartTime
        , leaveEntrySegments = segments
        }

worked :: Day -> Integer -> Integer -> SourceCondition -> PaidTimeSegment
worked day startHour endHour condition =
    PaidTimeSegment
        { paidTimeKind = Worked
        , paidTimeStart = atHour day startHour
        , paidTimeEnd = atHour day endHour
        , paidTimeLocalDate = day
        , paidTimeSourceCondition = condition
        }

-- Segment instants are only compared by duration here, so a fixed UTC offset is
-- sufficient; civil-time resolution is covered by the wage engine suites.
atHour :: Day -> Integer -> UTCTime
atHour day hour = addUTCTime (fromInteger (hour * 3600)) (UTCTime day (secondsToDiffTime 0))
