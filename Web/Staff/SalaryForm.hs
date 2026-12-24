{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Owner-only salary fields on the staff profile. Admins can see a salary but
-- not change it, or the hourly settings of someone who is salaried.
module Web.Staff.SalaryForm
    ( SalarySubmission (..)
    , StaffSalaryForm (..)
    , fetchStaffSalaryForm
    , resolveSalarySubmission
    , salaryFormShowsFullTime
    ) where

import Application.PayRateSelection (StaffEmploymentSelection (..))
import Application.StaffSalary
import Application.Xero.SalaryUpdate (salaryPayPeriodStartError, salaryWritesEnabled)
import Control.Monad (guard)
import Data.Scientific (Scientific)
import qualified Data.Scientific as Scientific
import qualified Data.Text as Text
import Text.Read (readMaybe)
import Web.Controller.Prelude
import Web.Staff.ProfileSurfaceRequest (StaffProfileDetailsSubmission (..))

data StaffSalaryForm = StaffSalaryForm
    { salaryFormCanEdit      :: !Bool
    , salaryFormToday        :: !Day
    , salaryFormSalaries     :: ![StaffSalary]
    -- | Submitted values, kept when they could not be saved.
    , salaryFormRejectedText :: !(Maybe (Text, Text))
    -- | Xero setup per salary, for owners when Bepis may update Xero.
    , salaryFormXeroUpdates  :: !(Maybe [StaffSalaryXeroUpdate])
    }

salaryFormShowsFullTime :: StaffSalaryForm -> Bool
salaryFormShowsFullTime form =
    isJust form.salaryFormRejectedText || not (null form.salaryFormSalaries)

fetchStaffSalaryForm :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Staff -> IO StaffSalaryForm
fetchStaffSalaryForm staff = do
    today <- currentVenueOperationalDay
    salaries <- fetchActiveStaffSalaries [unpackId staff.id]
    writesEnabled <- salaryWritesEnabled
    xeroUpdates <- if writesEnabled && hasRole VenueOwner && not (null salaries)
        then Just <$> (query @StaffSalaryXeroUpdate |> filterWhereIn (#staffSalaryId, map (unpackId . (.id)) salaries) |> fetch)
        else pure Nothing
    pure StaffSalaryForm
        { salaryFormCanEdit = hasRole VenueOwner
        , salaryFormToday = today
        , salaryFormSalaries = currentOrUpcomingSalaries today salaries
        , salaryFormRejectedText = Nothing
        , salaryFormXeroUpdates = xeroUpdates
        }

data SalarySubmission
    = SalaryRejected !StaffSalaryForm !(Staff -> Staff) !Text
    -- | The change, and whether the submitted hourly fields should be saved.
    | SalaryAccepted !StaffSalaryChange !Bool

resolveSalarySubmission :: (?modelContext :: ModelContext) => StaffSalaryForm -> Staff -> StaffProfileDetailsSubmission -> IO SalarySubmission
resolveSalarySubmission form staff submitted
    | not form.salaryFormCanEdit =
        pure $ case submitted.submittedEmploymentBasis of
            Just StaffEmploymentFullTime | not salaried -> SalaryRejected form (\unchanged -> unchanged) "Only venue owners can set a salary."
            _ -> SalaryAccepted KeepStaffSalary (not salaried)
    | otherwise = case submitted.submittedEmploymentBasis of
        Just StaffEmploymentFullTime -> resolveStart
        Just (StaffEmploymentHourly _)
            | salaried -> pure (SalaryAccepted (EndStaffSalary form.salaryFormToday) True)
        _ -> pure (SalaryAccepted KeepStaffSalary (not salaried))
  where
    salaried = not (null form.salaryFormSalaries)
    amountText = fromMaybe "" submitted.submittedAnnualSalary
    startText = fromMaybe "" submitted.submittedSalaryStartDate
    rejectedForm = form { salaryFormRejectedText = Just (amountText, startText) }

    resolveStart = case (parseAnnualSalary amountText, parseStartDate startText) of
        (Nothing, _) -> pure (rejectAmount "Enter a yearly salary in dollars, such as 85000.")
        (_, Nothing) -> pure (rejectStart "Choose the date the salary starts.")
        (Just amount, Just start)
            | any (\salary -> salary.annualSalary == amount && salary.effectiveFrom == start) (listToMaybe form.salaryFormSalaries) ->
                pure (SalaryAccepted KeepStaffSalary False)
            | otherwise -> do
                approved <- query @TimesheetEntry
                    |> filterWhere (#venueId, staff.venueId)
                    |> filterWhere (#staffId, unpackId staff.id)
                    |> filterWhere (#isApproved, True)
                    |> filterWhere (#deletedAt, Nothing)
                    |> filterWhereGreaterThanOrEqualTo (#operationalDate, start)
                    |> fetch
                -- Approved hourly shifts may already be in Xero, so a salary
                -- over the same days could pay them twice.
                hourly <- excludeSalariedEntries approved
                periodError <- salaryPayPeriodStartError staff start
                pure $ case periodError of
                    Just message -> rejectStart message
                    Nothing | null hourly -> SalaryAccepted (StartStaffSalary amount start) False
                    Nothing -> rejectStart "Some hourly shifts from this date are already approved. Choose a later date, or unapprove them first."

    rejectAmount message = SalaryRejected rejectedForm (attachFailure #annualSalary message) message
    rejectStart message = SalaryRejected rejectedForm (attachFailure #salaryStartDate message) message

-- | Whole dollars or cents, with optional dollar sign and thousands commas.
parseAnnualSalary :: Text -> Maybe Scientific
parseAnnualSalary raw = do
    let cleaned = Text.filter (`notElem` ("$, " :: String)) raw
    guard (not (Text.null cleaned) && Text.all (`elem` ("0123456789." :: String)) cleaned)
    value <- readMaybe (cs cleaned)
    guard (value > 0 && value < 10000000 && Scientific.base10Exponent (Scientific.normalize value) >= -2)
    pure value

parseStartDate :: Text -> Maybe Day
parseStartDate = parseTimeM True defaultTimeLocale "%F" . cs . Text.strip
