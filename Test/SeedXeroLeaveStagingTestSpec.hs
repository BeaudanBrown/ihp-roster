module Test.SeedXeroLeaveStagingTestSpec where

import Application.Fixture.WageSourceFixtures (ensureFreshWageSourceFacts)
import Application.Helper.Staff (isLinkedActiveStaff)
import Application.Operator.Error (ScriptError (..))
import Application.Script.SeedXeroLeaveStagingTest
import Control.Monad (void)
import qualified Data.List as List
import Data.Time.Calendar (fromGregorian)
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
                result <- seedXeroLeaveTest options >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "seed failed") pure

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

        it "refuses a week start that is not a public-holiday Monday and leaves nothing behind" $ withContext do
            withCleanDb do
                prepareSources
                venuesBefore <- query @Venue |> fetchCount
                result <- seedXeroLeaveTest options { optionWeekStart = fromGregorian 2026 12 29 }
                either isArgumentError (const False) result `shouldBe` True
                query @Venue |> fetchCount >>= (`shouldBe` venuesBefore)

        it "refuses to reuse an existing owner email" $ withContext do
            withCleanDb do
                prepareSources
                _ <- seedXeroLeaveTest options >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "seed failed") pure
                second <- seedXeroLeaveTest options { optionVenueName = "Second Leave Test" }
                either (const True) (const False) second `shouldBe` True

options :: SeedOptions
options =
    SeedOptions
        { optionWeekStart = fromGregorian 2026 12 28
        , optionOwnerEmail = "leave-test@example.com"
        , optionPassword = "correct horse battery"
        , optionVenueName = "Xero Leave Test"
        }

-- Fresh FWC and DataVic facts plus the MA000009 levels the seed uses, and the
-- 28 December 2026 VIC substitute holiday.
prepareSources :: (?modelContext :: ModelContext) => IO ()
prepareSources = do
    venue <- createVenueWithConfig "Rate source venue"
    _ <- createPayLevelRecordWithRates venue "Level 2" 25 2 3 1 1.25 1.5
    ensureFreshWageSourceFacts (fromGregorian 2026 12 28)
    -- The week runs into 2027, so both DataVic years must be fresh.
    ensureFreshWageSourceFacts (fromGregorian 2027 1 3)
    void $ newRecord @PublicHoliday
        |> set #jurisdiction ("VIC" :: Text)
        |> set #holidayDate (fromGregorian 2026 12 28)
        |> set #name ("Christmas Day (additional)" :: Text)
        |> set #isRegional False
        |> createRecord

isArgumentError :: ScriptError -> Bool
isArgumentError = \case
    InvalidScriptArgument _ -> True
    _ -> False
