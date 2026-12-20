module Test.WageEngine.OrdinaryDifferenceSpec where

import Application.VenueTime
import Application.WageEngine
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import Data.Time.Calendar (fromGregorian)
import Data.Time.LocalTime (TimeOfDay (..))
import IHP.Prelude
import Test.Hspec
import Test.WageEngine.Fixture

tests :: Spec
tests = do
    describe "hospitality-award-v2 ordinary plus differences breakdown" do
        it "pays own-level weekday hours on ordinary only" do
            let calculation = calculateV2 HospitalityLevel1 HospitalityLevel1 PermanentPartTime [weekday 9 11]

            calculation.calculationVersion `shouldBe` WageCalculationVersion "hospitality-award-v2"
            componentRates calculation `shouldBe` [(OrdinaryCondition, 100, 2)]
            map (.paidTimeSourceCondition) calculation.paidTimeSegments `shouldBe` [OrdinaryCondition]

        it "adds an own-level loading difference on Saturday and keeps the segment condition" do
            let calculation = calculateV2 HospitalityLevel1 HospitalityLevel1 PermanentPartTime [saturday 9 11]

            componentRates calculation
                `shouldBe` [(OrdinaryCondition, 100, 2), (LoadingCondition SaturdayRate, 25, 2)]
            map (.paidTimeSourceCondition) calculation.paidTimeSegments `shouldBe` [SaturdayCondition]

        it "uses casual own-level rates for the ordinary line and the loading" do
            let calculation = calculateV2 HospitalityLevel1 HospitalityLevel1 CasualEmployment [sunday 9 11]

            componentRates calculation
                `shouldBe` [(OrdinaryCondition, 125, 2), (LoadingCondition SundayRate, 50, 2)]

        it "adds a weekday higher-duties difference from published dollar rates" do
            let calculation = calculateV2 HospitalityLevel2 HospitalityLevel1 PermanentPartTime [weekday 9 11]

            componentRates calculation
                `shouldBe` [(OrdinaryCondition, 100, 2), (HigherDutiesCondition HospitalityLevel2 OrdinaryRate, 10, 2)]

        it "adds the loading and the condition-specific higher-duties difference together" do
            let calculation = calculateV2 HospitalityLevel2 HospitalityLevel1 PermanentPartTime [saturday 9 11]

            componentRates calculation
                `shouldBe`
                    [ (OrdinaryCondition, 100, 2)
                    , (LoadingCondition SaturdayRate, 25, 2)
                    , (HigherDutiesCondition HospitalityLevel2 SaturdayRate, 12.5, 2)
                    ]

        it "HIGA-22.3 pays the own level when the shift level is lower" do
            let calculation = calculateV2 HospitalityIntroductory HospitalityLevel1 PermanentPartTime [weekday 9 11]

            componentRates calculation `shouldBe` [(OrdinaryCondition, 100, 2)]

        it "puts part-time public-holiday minimum top-ups on their own full-rate line" do
            let holiday = fromGregorian 2026 1 26
                calculation =
                    calculateOrFail
                        ( (v2Input HospitalityLevel2 HospitalityLevel1 PermanentPartTime [at holiday 9 11])
                            { calculationStatewidePublicHolidayDates = Set.singleton holiday
                            }
                        )

            componentRates calculation
                `shouldBe`
                    [ (OrdinaryCondition, 100, 2)
                    , (LoadingCondition PublicHolidayRate, 125, 2)
                    , (HigherDutiesCondition HospitalityLevel2 PublicHolidayRate, 22.5, 2)
                    , (PublicHolidayMinimumTopUpCondition, 225, 2)
                    , (HigherDutiesCondition HospitalityLevel2 PublicHolidayRate, 22.5, 2)
                    ]
            map (.paidTimeKind) calculation.paidTimeSegments `shouldBe` [Worked, PublicHolidayMinimumTopUp]

        it "keeps casual minimum-engagement top-ups on the normal breakdown" do
            let calculation = calculateV2 HospitalityLevel1 HospitalityLevel1 CasualEmployment [saturday 9 10]

            componentRates calculation
                `shouldBe`
                    [ (OrdinaryCondition, 125, 1)
                    , (LoadingCondition SaturdayRate, 25, 1)
                    , (OrdinaryCondition, 125, 1)
                    , (LoadingCondition SaturdayRate, 25, 1)
                    ]

        it "prices the missed-meal-break addition at the paid level" do
            let calculation = calculateV2 HospitalityLevel2 HospitalityLevel1 CasualEmployment [weekday 9 17]
                missed = filter ((== MissedMealBreakLevelCondition HospitalityLevel2) . (.sourceCondition)) calculation.earningsComponents

            map (\component -> (component.ratePerUnit, component.quantity)) missed `shouldBe` [(55, 2)]

        it "keeps evening additions as separate fixed lines" do
            let calculation = calculateV2 HospitalityLevel1 HospitalityLevel1 PermanentPartTime (segmentsBetween (fromGregorian 2026 1 6) 18 20)

            map (.sourceCondition) calculation.earningsComponents
                `shouldBe` [OrdinaryCondition, OrdinaryCondition, EveningAdditionCondition]

        it "matches the v1 exact total for every condition and level pairing" do
            forM_ [weekday 9 11, saturday 9 11, sunday 22 23, weekday 9 17] \segment ->
                forM_ [PermanentPartTime, CasualEmployment] \basis ->
                    forM_ [(HospitalityLevel1, HospitalityLevel1), (HospitalityLevel3, HospitalityLevel1), (HospitalityLevel2, HospitalityLevel2)] \(selected, own) -> do
                        let v1 = calculateOrFail ((v2Input selected own basis [segment]) { calculationAwardBreakdown = SingleRateBreakdown })
                            v2 = calculateV2 selected own basis [segment]
                        exactTotal v2 `shouldBe` exactTotal v1
                        v2.paidTimeSegments `shouldBe` v1.paidTimeSegments

        it "splits an overnight Saturday-into-Sunday higher-duties shift by condition with the v1 total" do
            let segments = segmentsAcross (fromGregorian 2026 1 10) 22 (fromGregorian 2026 1 11) 2
                v2 = calculateV2 HospitalityLevel3 HospitalityLevel1 PermanentPartTime segments
                v1 = calculateOrFail ((v2Input HospitalityLevel3 HospitalityLevel1 PermanentPartTime segments) { calculationAwardBreakdown = SingleRateBreakdown })

            exactTotal v2 `shouldBe` exactTotal v1
            map (.sourceCondition) (filter ((== Hours) . (.unitType)) v2.earningsComponents)
                `shouldBe`
                    [ OrdinaryCondition, LoadingCondition SaturdayRate, HigherDutiesCondition HospitalityLevel3 SaturdayRate
                    , OrdinaryCondition, LoadingCondition SundayRate, HigherDutiesCondition HospitalityLevel3 SundayRate
                    ]

        it "uses public-holiday differences when the holiday falls on a Saturday with higher duties" do
            let holiday = fromGregorian 2026 1 10
                input = (v2Input HospitalityLevel2 HospitalityLevel1 PermanentPartTime [at holiday 9 13]) { calculationStatewidePublicHolidayDates = Set.singleton holiday }
                v2 = calculateOrFail input
                v1 = calculateOrFail input { calculationAwardBreakdown = SingleRateBreakdown }

            componentRates v2
                `shouldBe`
                    [ (OrdinaryCondition, 100, 4)
                    , (LoadingCondition PublicHolidayRate, 125, 4)
                    , (HigherDutiesCondition HospitalityLevel2 PublicHolidayRate, 22.5, 4)
                    ]
            exactTotal v2 `shouldBe` exactTotal v1

        it "puts a casual public-holiday minimum top-up on the top-up line at the casual rate" do
            let holiday = fromGregorian 2026 1 26
                input = (v2Input HospitalityLevel1 HospitalityLevel1 CasualEmployment [at holiday 9 10]) { calculationStatewidePublicHolidayDates = Set.singleton holiday }
                v2 = calculateOrFail input
                v1 = calculateOrFail input { calculationAwardBreakdown = SingleRateBreakdown }

            componentRates v2
                `shouldBe`
                    [ (OrdinaryCondition, 125, 1)
                    , (LoadingCondition PublicHolidayRate, 125, 1)
                    , (PublicHolidayMinimumTopUpCondition, 250, 1)
                    ]
            exactTotal v2 `shouldBe` exactTotal v1

        it "pays the real elapsed hours across the daylight-saving start with the v1 total" do
            -- Melbourne clocks jump from 02:00 to 03:00 on Sunday 4 October 2026.
            let segments = segmentsAcross (fromGregorian 2026 10 4) 1 (fromGregorian 2026 10 4) 5
                v2 = calculateV2 HospitalityLevel1 HospitalityLevel1 PermanentPartTime segments
                v1 = calculateOrFail ((v2Input HospitalityLevel1 HospitalityLevel1 PermanentPartTime segments) { calculationAwardBreakdown = SingleRateBreakdown })

            sum [component.quantity | component <- v2.earningsComponents, component.sourceCondition == OrdinaryCondition] `shouldBe` 3
            exactTotal v2 `shouldBe` exactTotal v1

        it "pays more than v1 when the shift type level is below the own level (cl 22.3)" do
            let input = v2Input HospitalityIntroductory HospitalityLevel2 PermanentPartTime [saturday 9 13]
                v2 = calculateOrFail input
                v1 = calculateOrFail input { calculationAwardBreakdown = SingleRateBreakdown }

            exactTotal v2 `shouldSatisfy` (> exactTotal v1)
            componentRates v2 `shouldBe` [(OrdinaryCondition, 110, 4), (LoadingCondition SaturdayRate, 27.5, 4)]

        it "rejects a published rate book whose higher level pays less" do
            let candidate = levelledCandidate { candidateRates = map lowerLevel2Saturday levelledCandidate.candidateRates }
                lowerLevel2Saturday rate
                    | rate.candidateRateKey == CandidateClassificationRate 246 PermanentPartTime SaturdayRate = rate { candidateRatePerUnit = 120 }
                    | otherwise = rate
                rateBook = either (error . show) id (mkValidatedRateBook candidate)
                input = v2Input HospitalityLevel2 HospitalityLevel1 PermanentPartTime [saturday 9 11]

            calculateTimesheetPay (input { calculationAwardRateContext = (\context -> context { awardRateBook = rateBook }) <$> input.calculationAwardRateContext })
                `shouldBe` Left
                    ( NegativeAwardDifference
                        (ClassificationRate HospitalityLevel2 PermanentPartTime SaturdayRate)
                        (ClassificationRate HospitalityLevel1 PermanentPartTime SaturdayRate)
                    )

        it "round-trips every v2 source condition through its sealed text" do
            let conditions =
                    [OrdinaryCondition, PublicHolidayMinimumTopUpCondition]
                        <> map LoadingCondition [SaturdayRate, SundayRate, PublicHolidayRate]
                        <> [HigherDutiesCondition level kind | level <- supportedAwardClassifications, kind <- [minBound .. maxBound]]
                        <> map MissedMealBreakLevelCondition supportedAwardClassifications
            forM_ conditions \condition ->
                parseSourceConditionValue (sourceConditionValue condition) `shouldBe` Just condition
            parseSourceConditionValue "loading:ordinary" `shouldBe` Nothing
            parseSourceConditionValue "higher_duties:999:saturday" `shouldBe` Nothing

-- Level rates scale from Level 1 so higher duties produce a difference.
levelledCandidate :: RateBookCandidate
levelledCandidate =
    base { candidateRates = map scale base.candidateRates }
  where
    base = completeRateBookCandidate 100
    scale rate = case rate.candidateRateKey of
        CandidateClassificationRate fixedId _ _ ->
            rate { candidateRatePerUnit = rate.candidateRatePerUnit * levelFactor fixedId }
        CandidateAwardAddition _ -> rate
    levelFactor :: Int -> Scientific
    levelFactor = \case
        242 -> 0.9
        246 -> 1.1
        257 -> 1.2
        268 -> 1.3
        276 -> 1.4
        282 -> 1.5
        _ -> 1

levelledRateBook :: ValidatedRateBook
levelledRateBook = either (error . show) id (mkValidatedRateBook levelledCandidate)

v2Input :: AwardClassification -> AwardClassification -> EmploymentBasis -> [AwardSegment] -> WageCalculationInput
v2Input selected own basis segments =
    testCalculationInput
        { calculationArrangement = AwardHourlyEmployment basis
        , calculationAwardRateContext = Just (AwardRateContext (ResolvedAwardLevel selected "selected" "Selected") levelledRateBook own)
        , calculationShiftSegments = segments
        , calculationAwardBreakdown = OrdinaryDifferenceBreakdown
        }

calculateV2 :: AwardClassification -> AwardClassification -> EmploymentBasis -> [AwardSegment] -> WageCalculation
calculateV2 selected own basis segments = calculateOrFail (v2Input selected own basis segments)

componentRates :: WageCalculation -> [(SourceCondition, Scientific, Rational)]
componentRates calculation =
    [ (component.sourceCondition, component.ratePerUnit, component.quantity)
    | component <- calculation.earningsComponents
    ]

exactTotal :: WageCalculation -> Rational
exactTotal calculation = sum (map (.amount) calculation.earningsComponents)

at :: Day -> Int -> Int -> AwardSegment
at day startHour endHour = awardSegmentBetween day (TimeOfDay startHour 0 0) day (TimeOfDay endHour 0 0)

segmentsAcross :: Day -> Int -> Day -> Int -> [AwardSegment]
segmentsAcross startDay startHour endDay endHour =
    either (error . show) id
        ( resolveInterval
            (MelbourneCivilTime startDay (TimeOfDay startHour 0 0) Nothing)
            (MelbourneCivilTime endDay (TimeOfDay endHour 0 0) Nothing)
            >>= awardSegments
        )

segmentsBetween :: Day -> Int -> Int -> [AwardSegment]
segmentsBetween day startHour endHour =
    either (error . show) id
        ( resolveInterval
            (MelbourneCivilTime day (TimeOfDay startHour 0 0) Nothing)
            (MelbourneCivilTime day (TimeOfDay endHour 0 0) Nothing)
            >>= awardSegments
        )

weekday, saturday, sunday :: Int -> Int -> AwardSegment
weekday = at (fromGregorian 2026 1 6)
saturday = at (fromGregorian 2026 1 10)
sunday = at (fromGregorian 2026 1 11)
