{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Pure planning for a salaried employee's Xero pay template.
--
-- Xero replaces each @PayTemplate@ section that is sent and keeps omitted
-- ones, so a write carries the complete earnings and leave sections as read,
-- with only the salary, annual leave and personal leave lines changed.
module Application.Xero.SalaryTemplate
    ( SalaryLeaveChoice (..)
    , SalaryPayPeriod (..)
    , SalaryPlan (..)
    , SalaryPlanProblem (..)
    , SalaryTiming (..)
    , leaveTypeCandidates
    , nextPayPeriodStart
    , planSalaryTemplate
    , salaryPayPeriod
    , salaryMissingSuperGuarantee
    , salaryPlanConfirmed
    , salaryPlanProblemText
    , salaryStartsPayPeriod
    , salaryTemplateFingerprint
    , salaryTiming
    ) where

import Application.Helper.Xero.Types
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.List as List
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import IHP.Prelude
import Text.Read (readMaybe)

-- | Only pay periods made of whole weeks: a yearly salary divides into them
-- evenly, and 38 hours a week gives the period's full-time hours.
data SalaryPayPeriod = WeeklySalaryPeriod | FortnightlySalaryPeriod
    deriving (Eq, Show)

salaryPayPeriod :: Maybe Text -> Maybe SalaryPayPeriod
salaryPayPeriod calendarType = case Text.toUpper <$> calendarType of
    Just "WEEKLY"      -> Just WeeklySalaryPeriod
    Just "FORTNIGHTLY" -> Just FortnightlySalaryPeriod
    _                  -> Nothing

periodDays :: SalaryPayPeriod -> Integer
periodDays WeeklySalaryPeriod      = 7
periodDays FortnightlySalaryPeriod = 14

fullTimeUnits :: SalaryPayPeriod -> Scientific
fullTimeUnits WeeklySalaryPeriod      = 38
fullTimeUnits FortnightlySalaryPeriod = 76

salaryStartsPayPeriod :: SalaryPayPeriod -> Day -> Day -> Bool
salaryStartsPayPeriod period calendarStart day =
    diffDays day calendarStart `mod` periodDays period == 0

-- | The first period start on or after a day.
nextPayPeriodStart :: SalaryPayPeriod -> Day -> Day -> Day
nextPayPeriodStart period calendarStart day =
    addDays (diffDays calendarStart day `mod` periodDays period) day

data SalaryLeaveChoice = SalaryLeaveChoice
    { annualLeaveTypeId   :: !Text
    , personalLeaveTypeId :: !Text
    }
    deriving (Eq, Show)

-- | Leave types that could be annual and personal leave. More than one of
-- either means the owner chooses.
leaveTypeCandidates :: [XeroLeaveTypeRef] -> ([XeroLeaveTypeRef], [XeroLeaveTypeRef])
leaveTypeCandidates leaveTypes = (matching ["annual"], matching ["personal", "sick", "carer"])
  where
    matching wanted =
        [ leaveType
        | leaveType <- leaveTypes
        , leaveType.xeroLeaveTypePaid
        , any (`Text.isInfixOf` Text.toLower leaveType.xeroLeaveTypeName) wanted
        ]

data SalaryPlanProblem
    = SalaryNoOrdinaryRate
    | SalaryEmployeeNotFullTime
    | SalaryLeaveTypesMatch
    deriving (Eq, Show)

salaryPlanProblemText :: SalaryPlanProblem -> Text
salaryPlanProblemText = \case
    SalaryNoOrdinaryRate -> "This employee has no Ordinary Earnings Rate in Xero. Set one on their Employment tab, then try again."
    SalaryEmployeeNotFullTime -> "This employee isn’t marked as full-time in Xero. Change their employment basis on the Taxes tab, then try again."
    SalaryLeaveTypesMatch -> "Choose different Xero leave types for annual leave and personal leave."

data SalaryPlan = SalaryPlan
    { salaryPlanEarningsLines :: ![Aeson.Object]
    , salaryPlanLeaveLines    :: ![Aeson.Object]
    , salaryPlanNeedsWrite    :: !Bool
    }
    deriving (Eq, Show)

-- | Any other salary line is replaced, because two would pay twice. All other
-- lines are returned exactly as Xero sent them.
planSalaryTemplate :: SalaryPayPeriod -> Scientific -> SalaryLeaveChoice -> XeroSalaryEmployee -> Either SalaryPlanProblem SalaryPlan
planSalaryTemplate period annualSalary choice employee = do
    ordinaryRateId <- maybe (Left SalaryNoOrdinaryRate) Right employee.salaryEmployeeOrdinaryRateId
    if (Text.toUpper <$> employee.salaryEmployeeBasis) /= Just "FULLTIME" then Left SalaryEmployeeNotFullTime else Right ()
    if sameId choice.annualLeaveTypeId choice.personalLeaveTypeId then Left SalaryLeaveTypesMatch else Right ()
    let earnings = employee.salaryEmployeeEarningsLines
        leave = employee.salaryEmployeeLeaveLines
        isPay line = isSalaryLine line || lineIs "EarningsRateID" ordinaryRateId line
        isManagedLeave line = any (\leaveTypeId -> lineIs "LeaveTypeID" leaveTypeId line) [choice.annualLeaveTypeId, choice.personalLeaveTypeId]
        salaryLine = object
            [ ("EarningsRateID", Aeson.String ordinaryRateId)
            , ("CalculationType", Aeson.String "ANNUALSALARY")
            , ("AnnualSalary", Aeson.Number annualSalary)
            , ("NumberOfUnitsPerWeek", Aeson.Number 38)
            ]
        leaveLine leaveTypeId yearlyHours payout = object
            [ ("LeaveTypeID", Aeson.String leaveTypeId)
            , ("CalculationType", Aeson.String "BASEDONORDINARYEARNINGS")
            , ("AnnualNumberOfUnits", Aeson.Number yearlyHours)
            , ("FullTimeNumberOfUnitsPerPeriod", Aeson.Number (fullTimeUnits period))
            , ("EntitlementFinalPayPayoutType", Aeson.String payout)
            ]
        leaveLines =
            [ leaveLine choice.annualLeaveTypeId 152 "PAIDOUT"
            , leaveLine choice.personalLeaveTypeId 76 "NOTPAIDOUT"
            ]
        needed = not (appliedExactlyOnce isPay salaryLine earnings)
            || any (\line -> not (appliedExactlyOnce (sameLeaveType line) line leave)) leaveLines
    Right SalaryPlan
        { salaryPlanEarningsLines = salaryLine : filter (not . isPay) earnings
        , salaryPlanLeaveLines = leaveLines <> filter (not . isManagedLeave) leave
        , salaryPlanNeedsWrite = needed
        }
  where
    object = KeyMap.fromList
    appliedExactlyOnce matches expected existing = case filter matches existing of
        [line] -> lineApplied expected line
        _      -> False

-- | Compare what Xero holds after the write. Extra provider fields are fine;
-- missing, duplicated or different lines are not.
salaryPlanConfirmed :: SalaryPlan -> XeroSalaryEmployee -> Bool
salaryPlanConfirmed plan after =
    sectionConfirmed plan.salaryPlanEarningsLines after.salaryEmployeeEarningsLines
        && sectionConfirmed plan.salaryPlanLeaveLines after.salaryEmployeeLeaveLines
  where
    sectionConfirmed expected actual =
        length expected == length actual && all (\line -> any (lineApplied line) actual) expected

-- | Xero won't post an adult's payslip without a super guarantee line. This is
-- a warning only: super is not part of what the owner approves.
salaryMissingSuperGuarantee :: XeroSalaryEmployee -> Bool
salaryMissingSuperGuarantee employee =
    not (any (\line -> (Text.toUpper <$> textField "ContributionType" line) == Just "SGC") employee.salaryEmployeeSuperLines)

-- | What an approval relied on. A different value later means Xero changed.
salaryTemplateFingerprint :: XeroSalaryEmployee -> Aeson.Value
salaryTemplateFingerprint employee = Aeson.object
    [ "ordinaryEarningsRateId" Aeson..= fmap Text.toLower employee.salaryEmployeeOrdinaryRateId
    , "payrollCalendarId" Aeson..= fmap Text.toLower employee.salaryEmployeeCalendarId
    , "employmentBasis" Aeson..= employee.salaryEmployeeBasis
    , "earningsLines" Aeson..= sorted employee.salaryEmployeeEarningsLines
    , "leaveLines" Aeson..= sorted employee.salaryEmployeeLeaveLines
    ]
  where
    sorted = List.sortOn (Aeson.encode . Aeson.Object)

data SalaryTiming
    = SalaryReady
    -- | The pay run before the start date is not posted yet.
    | SalaryWaitingForPayRun
    -- | A draft for the first salaried period already copied the old pay.
    | SalaryDraftAlreadyCreated
    -- | A posted pay run already covers the start date.
    | SalaryPeriodAlreadyPaid
    deriving (Eq, Show)

-- | Writing early would pay the salary for hourly weeks, so the previous pay
-- run must be posted. A calendar that has never run waits for the start date.
salaryTiming :: Text -> Day -> Day -> [XeroPayRunRef] -> SalaryTiming
salaryTiming calendarId today start payRuns
    | null runs = if today >= start then SalaryReady else SalaryWaitingForPayRun
    | any (\run -> posted run && run.xeroPayRunPeriodEnd >= start) runs = SalaryPeriodAlreadyPaid
    | any (\run -> not (posted run) && run.xeroPayRunPeriodStart < start) runs = SalaryWaitingForPayRun
    | not (any (\run -> posted run && run.xeroPayRunPeriodEnd == addDays (-1) start) runs) = SalaryWaitingForPayRun
    | any (\run -> run.xeroPayRunPeriodEnd >= start) runs = SalaryDraftAlreadyCreated
    | otherwise = SalaryReady
  where
    runs = filter (sameId calendarId . (.xeroPayRunCalendarId)) payRuns
    posted run = (Text.toUpper <$> run.xeroPayRunStatus) == Just "POSTED"

isSalaryLine :: Aeson.Object -> Bool
isSalaryLine line = (Text.toUpper <$> textField "CalculationType" line) == Just "ANNUALSALARY"

sameLeaveType :: Aeson.Object -> Aeson.Object -> Bool
sameLeaveType expected line = maybe False (\leaveTypeId -> lineIs "LeaveTypeID" leaveTypeId line) (textField "LeaveTypeID" expected)

lineIs :: Text -> Text -> Aeson.Object -> Bool
lineIs key expected line = maybe False (sameId expected) (textField key line)

sameId :: Text -> Text -> Bool
sameId left right = Text.toLower left == Text.toLower right

textField :: Text -> Aeson.Object -> Maybe Text
textField key line = case KeyMap.lookup (Key.fromText key) line of
    Just (Aeson.String value) -> Just value
    _                         -> Nothing

-- | Every field we sent is present with the same value. Xero may return
-- numbers as text and identifiers in another case.
lineApplied :: Aeson.Object -> Aeson.Object -> Bool
lineApplied expected actual =
    all (\(key, value) -> maybe False (sameValue value) (KeyMap.lookup key actual)) (KeyMap.toList expected)
  where
    sameValue left right = case (number left, number right) of
        (Just a, Just b) -> a == b
        _ -> case (left, right) of
            (Aeson.String a, Aeson.String b) -> sameId a b
            _                                -> left == right
    number = \case
        Aeson.Number value -> Just value
        Aeson.String value -> readMaybe (cs value) :: Maybe Scientific
        _                  -> Nothing
