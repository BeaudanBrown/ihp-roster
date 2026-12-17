module Test.XeroPayAdjustmentFindingsSpec where

import qualified Application.VenueTime.Seconds as Seconds
import Application.WageEngine
import Application.Xero.PayAdjustmentFindings
import Data.Time.Calendar (fromGregorian)
import Data.Time.Clock (UTCTime (..), addUTCTime)
import qualified Data.UUID as UUID
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests = do
    describe "Xero pay adjustment findings" do
        it "reports Award cl 22.1 days with two higher-duties hours and other lower-level hours" do
            let higherDay = [entry staffA day1 [base 2, higher 2], entry staffA day1 [base 3]]
                onlyHigher = [entry staffA day2 [base 4, higher 4]]
                shortHigher = [entry staffA day3 [base 1, higher 1], entry staffA day3 [base 3]]
            wholeDayHigherDutiesDays (higherDay <> onlyHigher <> shortHigher) `shouldBe` 1

        it "counts part-time public-holiday top-ups and imported hours as hours without leave" do
            let partTime = (entry staffA day1 [base 2]) { findingCalculation = calculationWith [segment PublicHolidayMinimumTopUp OrdinaryCondition 7200] [] }
                casual = partTime { findingIsPartTime = False }
                imported = (entry staffA day1 []) { findingCalculation = calculationWith [segment Worked (ImportedFlatRateCondition "item") 3600] [] }
            partTimeHoursWithoutLeave [partTime, casual, imported] `shouldBe` Seconds.fromSeconds 10800

staffA :: UUID
staffA = UUID.nil

day1, day2, day3 :: Day
day1 = fromGregorian 2026 12 7
day2 = fromGregorian 2026 12 8
day3 = fromGregorian 2026 12 9

entry :: UUID -> Day -> [EarningsComponent] -> FindingEntry
entry staffId day components =
    FindingEntry
        { findingStaffId = staffId
        , findingOperationalDate = day
        , findingIsPartTime = True
        , findingCalculation = calculationWith [] components
        }

calculationWith :: [PaidTimeSegment] -> [EarningsComponent] -> WageCalculation
calculationWith segments components =
    WageCalculation
        { calculatedEntryId = CalculationEntryId "entry"
        , calculationVersion = awardBreakdownVersion OrdinaryDifferenceBreakdown
        , calculationRateBookVersion = Nothing
        , publishedOperationalDate = Nothing
        , paidTimeSegments = segments
        , earningsComponents = components
        }

segment :: PaidTimeKind -> SourceCondition -> Integer -> PaidTimeSegment
segment kind condition seconds =
    PaidTimeSegment
        { paidTimeKind = kind
        , paidTimeStart = start
        , paidTimeEnd = addUTCTime (fromInteger seconds) start
        , paidTimeLocalDate = day1
        , paidTimeSourceCondition = condition
        }
  where
    start = UTCTime day1 0

base :: Rational -> EarningsComponent
base hours = component hours OrdinaryCondition

higher :: Rational -> EarningsComponent
higher hours = component hours (HigherDutiesCondition HospitalityLevel2 OrdinaryRate)

component :: Rational -> SourceCondition -> EarningsComponent
component hours condition =
    EarningsComponent hours Hours 1 hours Nothing Nothing Nothing Nothing False condition HospitalityAward Nothing
