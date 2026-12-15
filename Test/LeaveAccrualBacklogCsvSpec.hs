module Test.LeaveAccrualBacklogCsvSpec where

import Application.LeaveAccrual.Backlog
import Application.LeaveAccrual.Calculate
import Application.LeaveAccrual.Types
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Time.Calendar (fromGregorian)
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests =
    describe "Leave accrual backlog CSV" do
        it "emits a quoted header and neutralises spreadsheet formulas" do
            let row =
                    BacklogRow
                        { rowStaffName = "=HYPERLINK(\"x\")"
                        , rowXeroEmployeeId = "employee-a"
                        , rowPeriod = LeavePayPeriod (fromGregorian 2026 3 2) (fromGregorian 2026 3 8)
                        , rowXeroStatus = Just "Completed"
                        , rowCounted = CountedSeconds 3600 0 0 0
                        , rowExcluded = mempty
                        , rowAnnualLeaveHours = 0.0769
                        , rowPersonalLeaveHours = 0.0385
                        , rowFlags = Set.fromList [WeeklyCapApplied, Terminated]
                        }
                csv = renderBacklogCsv [row]
                csvLines = Text.lines csv
            length csvLines `shouldBe` 2
            Text.isPrefixOf "\"staff\",\"xero_employee_id\"" (fromMaybe "" (listToMaybe csvLines)) `shouldBe` True
            csvLines !! 1 `shouldSatisfy` Text.isInfixOf "\"'=HYPERLINK(\"\"x\"\")\""
            csvLines !! 1 `shouldSatisfy` Text.isInfixOf "\"1.0000\""
            csvLines !! 1 `shouldSatisfy` Text.isInfixOf "\"weekly_cap;terminated\""
            csvLines !! 1 `shouldSatisfy` Text.isInfixOf "\"0.0769\",\"0.0385\""

        it "renders hours to four decimals" do
            Text.isInfixOf "\"0.5000\"" (renderBacklogCsv [csvRow 1800]) `shouldBe` True


csvRow :: Integer -> BacklogRow
csvRow seconds =
    BacklogRow
        { rowStaffName = "Ada"
        , rowXeroEmployeeId = "e"
        , rowPeriod = LeavePayPeriod (fromGregorian 2026 3 2) (fromGregorian 2026 3 8)
        , rowXeroStatus = Nothing
        , rowCounted = CountedSeconds seconds 0 0 0
        , rowExcluded = mempty
        , rowAnnualLeaveHours = 0
        , rowPersonalLeaveHours = 0
        , rowFlags = Set.empty
        }
