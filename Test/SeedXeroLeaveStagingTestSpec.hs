module Test.SeedXeroLeaveStagingTestSpec where

import Application.Fixture.WageSourceFixtures (ensureFreshWageSourceFacts)
import Application.Helper.Staff (isLinkedActiveStaff)
import Application.Script.SeedXeroLeaveStagingTest
import Control.Monad (void)
import qualified Data.List as List
import Data.Time.Calendar (addDays, fromGregorian)
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking
import Test.Hspec
import Test.Support

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "Xero leave accrual staging seed" do
        it "creates an owner, three linked staff and eight approved v2 timesheets covering every line" $ withContext do
            withCleanDb do
                prepareSources
                result <- seedXeroLeaveTest holidayOptions >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "seed failed") pure

                memberships <- query @VenueMembership |> filterWhere (#venueId, unpackId result.seededVenue.id) |> fetch
                map (.venueRole) memberships `shouldSatisfy` elem VenueOwner
                map snd result.seededStaff `shouldSatisfy` all isLinkedActiveStaff
                map ((.employmentBasis) . snd) result.seededStaff `shouldBe` [Permanent, Permanent, Casual]
                length result.seededEntries `shouldBe` 8
                map ((.isApproved) . snd) result.seededEntries `shouldSatisfy` and

                calculations <- forM result.seededEntries \(_, entry) ->
                    maybe (fail "missing calculation") fetch entry.activePayCalculationId
                map (.calculationVersion) calculations `shouldSatisfy` all (== "hospitality-award-v2")
                components <- query @TimesheetPayEarningsComponent
                    |> filterWhereIn (#timesheetPayCalculationId, map (unpackId . (.id)) calculations)
                    |> fetch
                let conditions = List.nub (map (.sourceCondition) components)
                forM_
                    [ "ordinary"
                    , "loading:public_holiday"
                    , "loading:saturday"
                    , "loading:sunday"
                    , "public_holiday_minimum_top_up"
                    , "higher_duties:268:ordinary"
                    , "evening_after_7pm_addition"
                    , "missed_meal_break_addition:246"
                    ]
                    \condition -> conditions `shouldSatisfy` elem condition
                -- cl 22.3: B's Level 1 shift is paid at own Level 3 with no difference.
                conditions `shouldSatisfy` all (not . ("higher_duties:243" `isPrefixOf`))
                -- The Tuesday-to-Monday period puts the holiday shift on Friday 25 December.
                map (.operationalDate) (map snd result.seededEntries) `shouldSatisfy` elem (fromGregorian 2026 12 25)
                map (.operationalDate) (map snd result.seededEntries) `shouldSatisfy` all (\day -> day >= fromGregorian 2026 12 22 && day <= fromGregorian 2026 12 28)

        it "seeds seven shifts and no holiday line for a period without a holiday" $ withContext do
            withCleanDb do
                prepareSources
                result <- seedXeroLeaveTest options >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "seed failed") pure
                length result.seededEntries `shouldBe` 7
                result.seededHolidays `shouldBe` []
                calculations <- forM result.seededEntries \(_, entry) ->
                    maybe (fail "missing calculation") fetch entry.activePayCalculationId
                components <- query @TimesheetPayEarningsComponent
                    |> filterWhereIn (#timesheetPayCalculationId, map (unpackId . (.id)) calculations)
                    |> fetch
                map (.sourceCondition) components `shouldNotSatisfy` elem "loading:public_holiday"
                -- Saturday and Sunday land on the real weekend of a Tuesday-start period.
                map ((.operationalDate) . snd) result.seededEntries
                    `shouldSatisfy` all (\day -> day >= fromGregorian 2026 12 15 && day <= fromGregorian 2026 12 21)

        it "places each weekday inside a period that starts on any weekday" $ withContext do
            let start = fromGregorian 2026 12 15
            map (dayOfWeek . snd) (placeShifts start []) `shouldBe` map (.shiftWeekday) seedShifts
            map snd (placeShifts start []) `shouldSatisfy` all (\day -> day >= start && day <= addDays 6 start)
            -- 25 December is a free Friday; 26 December (Saturday) is not eligible.
            map snd (placeShifts (fromGregorian 2026 12 22) [fromGregorian 2026 12 26, fromGregorian 2026 12 25])
                `shouldSatisfy` elem (fromGregorian 2026 12 25)
            length (placeShifts (fromGregorian 2026 12 22) [fromGregorian 2026 12 26]) `shouldBe` 7

        it "defaults the period start to the most recent Tuesday" $ withContext do
            mostRecentWeekday Tuesday (fromGregorian 2026 12 21) `shouldBe` fromGregorian 2026 12 15
            mostRecentWeekday Tuesday (fromGregorian 2026 12 22) `shouldBe` fromGregorian 2026 12 22

        it "refuses to reuse an existing owner email" $ withContext do
            withCleanDb do
                prepareSources
                _ <- seedXeroLeaveTest options >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "seed failed") pure
                second <- seedXeroLeaveTest options { optionVenueName = "Second Leave Test" }
                either (const True) (const False) second `shouldBe` True

-- Tuesday to Monday, like the Xero Demo Company's weekly calendar.
holidayOptions :: SeedOptions
holidayOptions = options { optionPeriodStart = fromGregorian 2026 12 22 }

options :: SeedOptions
options =
    SeedOptions
        { optionPeriodStart = fromGregorian 2026 12 15
        , optionOwnerEmail = "leave-test@example.com"
        , optionPassword = "correct horse battery"
        , optionVenueName = "Xero Leave Test"
        }

-- Fresh FWC and DataVic facts plus the MA000009 levels the seed uses, and the
-- 25 December 2026 VIC holiday (a Friday).
prepareSources :: (?modelContext :: ModelContext) => IO ()
prepareSources = do
    venue <- createVenueWithConfig "Rate source venue"
    _ <- createPayLevelRecordWithRates venue "Level 2" 25 2 3 1 1.25 1.5
    ensureFreshWageSourceFacts (fromGregorian 2026 12 28)
    void $ newRecord @PublicHoliday
        |> set #jurisdiction ("VIC" :: Text)
        |> set #holidayDate (fromGregorian 2026 12 25)
        |> set #name ("Christmas Day" :: Text)
        |> set #isRegional False
        |> createRecord
