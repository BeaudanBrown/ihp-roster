{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Dated salaries for full-time staff paid through Xero.
--
-- A salary covers a Timesheet by Operational date, so shifts before its start
-- keep the staff member's hourly pay even when they are approved later. The
-- staff row keeps its own hourly or roster-only assignment throughout.
module Application.StaffSalary
    ( StaffSalaryChange (..)
    , applyStaffSalaryChangeInCurrentTransaction
    , currentOrUpcomingSalaries
    , ensureSalariedPayVersion
    , excludeSalariedEntries
    , fetchActiveStaffSalaries
    , fetchSalariedPayVersionIds
    , filterTimesheetStaff
    , rosterStaffPayAssignment
    , salaryCoveringDay
    , staffPayAssignmentOn
    , staffRecordsTimesheetsOn
    ) where

import Application.PayAssignment (StaffPayAssignment (..),
                                  staffAssignmentAllowsTimesheets)
import Control.Monad (void)
import qualified Data.List as List
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import Generated.Types
import IHP.ControllerPrelude

fetchActiveStaffSalaries :: (?modelContext :: ModelContext) => [UUID] -> IO [StaffSalary]
fetchActiveStaffSalaries [] = pure []
fetchActiveStaffSalaries staffIds =
    query @StaffSalary
        |> filterWhereIn (#staffId, List.nub staffIds)
        |> filterWhere (#cancelledAt, Nothing)
        |> fetch

data StaffSalaryChange
    = KeepStaffSalary
    -- | A yearly amount from a first day, replacing anything later.
    | StartStaffSalary !Scientific !Day
    -- | Hourly pay again from this day.
    | EndStaffSalary !Day
    deriving (Eq, Show)

-- | Salaries still in force on or after a day, latest start first.
currentOrUpcomingSalaries :: Day -> [StaffSalary] -> [StaffSalary]
currentOrUpcomingSalaries day =
    List.sortOn (Down . (.effectiveFrom)) . filter (maybe True (> day) . (.effectiveTo))

-- | Later salaries are cancelled, not deleted, and the one covering the change
-- day ends there, so an ended raise can never uncover an older salary.
applyStaffSalaryChangeInCurrentTransaction :: (?modelContext :: ModelContext) => Id User -> Staff -> StaffSalaryChange -> IO (Maybe StaffSalary)
applyStaffSalaryChangeInCurrentTransaction actorUserId staff = \case
    KeepStaffSalary -> pure Nothing
    EndStaffSalary day -> do
        clearFrom day
        pure Nothing
    StartStaffSalary amount day -> do
        clearFrom day
        Just <$> (newRecord @StaffSalary
            |> set #venueId staff.venueId
            |> set #staffId (unpackId staff.id)
            |> set #annualSalary amount
            |> set #effectiveFrom day
            |> set #createdByUserId (unpackId actorUserId)
            |> createRecord)
  where
    clearFrom day = do
        now <- getCurrentTime
        salaries <- fetchActiveStaffSalaries [unpackId staff.id]
        forM_ salaries \salary ->
            if salary.effectiveFrom >= day
                then void $ salary
                    |> set #cancelledAt (Just now)
                    |> set #cancelledByUserId (Just (unpackId actorUserId))
                    |> set #updatedAt now
                    |> updateRecord
                else when (maybe True (> day) salary.effectiveTo) $
                    void $ salary
                        |> set #effectiveTo (Just day)
                        |> set #updatedAt now
                        |> updateRecord

-- | The latest-starting salary wins. 'effectiveTo' is exclusive.
salaryCoveringDay :: UUID -> Day -> [StaffSalary] -> Maybe StaffSalary
salaryCoveringDay staffId day salaries =
    salaries
        |> filter covers
        |> List.sortOn (Down . (.effectiveFrom))
        |> listToMaybe
  where
    covers salary =
        salary.staffId == staffId
            && salary.effectiveFrom <= day
            && maybe True (day <) salary.effectiveTo

-- | Pay versions allow one open row per staff member, which belongs to their
-- hourly assignment. A salaried version is therefore always closed; approved
-- Timesheets reference it by id, never by its date range.
ensureSalariedPayVersion :: (?modelContext :: ModelContext) => Id User -> Staff -> StaffSalary -> IO StaffPayVersion
ensureSalariedPayVersion actorUserId staff salary = do
    existing <- query @StaffPayVersion
        |> filterWhere (#staffId, unpackId staff.id)
        |> filterWhere (#payAssignmentMode, Salaried)
        |> filterWhere (#effectiveFrom, salary.effectiveFrom)
        |> orderByAsc #createdAt
        |> fetchOneOrNothing
    case existing of
        Just version -> pure version
        Nothing ->
            newRecord @StaffPayVersion
                |> set #venueId staff.venueId
                |> set #staffId (unpackId staff.id)
                |> set #payAssignmentMode Salaried
                |> set #employmentBasis staff.employmentBasis
                |> set #effectiveFrom salary.effectiveFrom
                |> set #effectiveTo (Just (fromMaybe salary.effectiveFrom salary.effectiveTo))
                |> set #createdByUserId (unpackId actorUserId)
                |> createRecord

fetchSalariedPayVersionIds :: (?modelContext :: ModelContext) => [UUID] -> IO (Set.Set UUID)
fetchSalariedPayVersionIds [] = pure Set.empty
fetchSalariedPayVersionIds versionIds = do
    versions <- query @StaffPayVersion
        |> filterWhereIn (#id, map Id (List.nub versionIds))
        |> filterWhere (#payAssignmentMode, Salaried)
        |> fetch
    pure (Set.fromList (map (unpackId . (.id)) versions))

-- | Salaried hours are never submitted to Xero: an approved Xero timesheet
-- would override the salary on the employee's pay template.
excludeSalariedEntries :: (?modelContext :: ModelContext) => [TimesheetEntry] -> IO [TimesheetEntry]
excludeSalariedEntries entries = do
    salariedVersionIds <- fetchSalariedPayVersionIds (mapMaybe (.staffPayVersionId) entries)
    pure (filter (maybe True (`Set.notMember` salariedVersionIds) . (.staffPayVersionId)) entries)

-- | Whether a staff member can record a Timesheet on one Operational date.
-- Roster-only staff can do so only while a salary covers that date.
staffRecordsTimesheetsOn :: [StaffSalary] -> Day -> Staff -> Bool
staffRecordsTimesheetsOn salaries day staff =
    hourlyAssignmentAllowsTimesheets staff
        || isJust (salaryCoveringDay (unpackId staff.id) day salaries)

-- | Staff who can record Timesheets on at least some dates, for selectors that
-- are not tied to one date.
filterTimesheetStaff :: (?modelContext :: ModelContext) => [Staff] -> IO [Staff]
filterTimesheetStaff staffMembers = do
    salaries <- fetchActiveStaffSalaries (map (unpackId . (.id)) staffMembers)
    let salariedStaffIds = Set.fromList (map (.staffId) salaries)
        eligible staff =
            hourlyAssignmentAllowsTimesheets staff
                || unpackId staff.id `Set.member` salariedStaffIds
    pure (filter eligible staffMembers)

hourlyAssignmentAllowsTimesheets :: Staff -> Bool
hourlyAssignmentAllowsTimesheets = staffAssignmentAllowsTimesheets . hourlyPayAssignment

-- | The assignment that applies to one Operational date.
staffPayAssignmentOn :: [StaffSalary] -> Day -> Staff -> StaffPayAssignment
staffPayAssignmentOn salaries day staff
    | isJust (salaryCoveringDay (unpackId staff.id) day salaries) = salariedPayAssignment
    | otherwise = hourlyPayAssignment staff

-- | The assignment for undated choices such as roster templates. Anyone with a
-- salary is accepted; each dated roster shift is validated again when saved.
rosterStaffPayAssignment :: [StaffSalary] -> Staff -> StaffPayAssignment
rosterStaffPayAssignment salaries staff
    | any ((== unpackId staff.id) . (.staffId)) salaries = salariedPayAssignment
    | otherwise = hourlyPayAssignment staff

salariedPayAssignment :: StaffPayAssignment
salariedPayAssignment = StaffPayAssignment Salaried Nothing Nothing

hourlyPayAssignment :: Staff -> StaffPayAssignment
hourlyPayAssignment staff =
    StaffPayAssignment staff.payAssignmentMode staff.defaultAwardLevelId staff.importedXeroPayItemId
