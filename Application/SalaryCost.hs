{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Salary cost for wage totals: one amount per window, never per shift or day.
--
-- A week costs a fifty-second of the yearly salary, split by calendar day when
-- the salary starts, changes or ends inside the window. This is an estimate;
-- Xero decides the actual pay.
module Application.SalaryCost
    ( SalaryCostLine (..)
    , SalaryCostScope (..)
    , SalaryTotal (..)
    , fetchSalaryCostLines
    , fetchSalaryTotal
    , salaryCostBetween
    , venueHasSalaries
    ) where

import Application.StaffSalary (fetchActiveStaffSalaries, salaryCoveringDay)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import qualified Data.Scientific as Scientific
import Generated.Types
import IHP.ControllerPrelude

data SalaryCostScope
    = VenueSalaryCost
    -- | A salary is shared evenly between the person's roster groups, so adding
    -- the groups together never counts it twice. Empty lists do not filter.
    | FilteredSalaryCost ![UUID] ![UUID]
    -- | One person's own pay, whole whichever roster group is open.
    | PersonalSalaryCost !UUID
    deriving (Eq, Show)

data SalaryTotal = SalaryTotal
    { salaryTotalAmount   :: !Scientific
    , salaryTotalIncluded :: !Bool
    }
    deriving (Eq, Show)

-- | Nothing when no salary applies, so venues without salaries see no change.
fetchSalaryTotal :: (?modelContext :: ModelContext) => UUID -> Bool -> Day -> Day -> SalaryCostScope -> IO (Maybe SalaryTotal)
fetchSalaryTotal venueId included windowStart windowEndExclusive scope = do
    staffIds <- case scope of
        PersonalSalaryCost staffId -> pure [staffId]
        _ -> List.nub . map (.staffId) <$> (activeVenueSalaries venueId |> fetch)
    salaries <- fetchActiveStaffSalaries staffIds
    shares <- case scope of
        FilteredSalaryCost filterStaffIds groupIds -> do
            memberships <- if null groupIds || null salaries
                then pure []
                else query @StaffRosterGroup
                    |> filterWhereIn (#staffId, staffIds)
                    |> filterWhere (#deletedAt, Nothing)
                    |> fetch
            pure (filteredShare filterStaffIds groupIds (Map.fromListWith (<>) [(row.staffId, [row.rosterGroupId]) | row <- memberships]))
        VenueSalaryCost -> pure (const 1)
        PersonalSalaryCost _ -> pure (const 1)
    let amount = sum [shares staffId * salaryCostBetween staffId windowStart windowEndExclusive salaries | staffId <- staffIds]
    pure $ if amount > 0
        then Just SalaryTotal { salaryTotalAmount = toCents amount, salaryTotalIncluded = included }
        else Nothing

-- | One line per person and yearly amount, so a mid-window raise shows both.
data SalaryCostLine = SalaryCostLine
    { salaryCostStaffId      :: !UUID
    , salaryCostAnnualSalary :: !Scientific
    , salaryCostAmount       :: !Scientific
    }
    deriving (Eq, Show)

fetchSalaryCostLines :: (?modelContext :: ModelContext) => UUID -> [(Day, Day)] -> IO [(Day, SalaryCostLine)]
fetchSalaryCostLines venueId windows = do
    salaries <- activeVenueSalaries venueId |> fetch
    pure
        [ (windowStart, SalaryCostLine { salaryCostStaffId = staffId, salaryCostAnnualSalary = annual, salaryCostAmount = toCents (fromIntegral days * toRational annual / 364) })
        | (windowStart, windowEndExclusive) <- windows
        , staffId <- List.nub (map (.staffId) salaries)
        , (annual, days) <- daysByAmount salaries staffId windowStart windowEndExclusive
        ]
  where
    daysByAmount :: [StaffSalary] -> UUID -> Day -> Day -> [(Scientific, Int)]
    daysByAmount salaries staffId windowStart windowEndExclusive =
        Map.toAscList $ Map.fromListWith (+)
            [ (salary.annualSalary, 1)
            | day <- [windowStart .. addDays (-1) windowEndExclusive]
            , Just salary <- [salaryCoveringDay staffId day salaries]
            ]

filteredShare :: [UUID] -> [UUID] -> Map.Map UUID [UUID] -> UUID -> Rational
filteredShare filterStaffIds groupIds groupsByStaff staffId
    | not (null filterStaffIds) && staffId `notElem` filterStaffIds = 0
    | null groupIds = 1
    | null groups = 0
    | otherwise = fromIntegral (length (filter (`elem` groupIds) groups)) / fromIntegral (length groups)
  where
    groups = List.nub (Map.findWithDefault [] staffId groupsByStaff)

salaryCostBetween :: UUID -> Day -> Day -> [StaffSalary] -> Rational
salaryCostBetween staffId windowStart windowEndExclusive salaries =
    sum
        [ toRational salary.annualSalary / 364
        | day <- [windowStart .. addDays (-1) windowEndExclusive]
        , Just salary <- [salaryCoveringDay staffId day salaries]
        ]

venueHasSalaries :: (?modelContext :: ModelContext) => UUID -> IO Bool
venueHasSalaries venueId = activeVenueSalaries venueId |> fetchExists

activeVenueSalaries :: UUID -> QueryBuilder "staff_salaries"
activeVenueSalaries venueId =
    query @StaffSalary
        |> filterWhere (#venueId, venueId)
        |> filterWhere (#cancelledAt, Nothing)

toCents :: Rational -> Scientific
toCents amount = Scientific.scientific (round (amount * 100)) (-2)
