-- | Leave backlog diagnostic: for one venue, work out the leave that part-time
-- staff should have accrued on timesheets Bepis submitted to Xero, and report it
-- per employee and pay period.
--
-- Read-only against Bepis and Xero. Provider requests are one timesheet list per
-- 100 timesheets for the whole range, one employee list, and a timesheet's lines
-- only where totals disagree with what Bepis sent, each spaced a second apart so
-- the run stays well inside Xero's per-organisation limits.
module Application.LeaveAccrual.Backlog
    ( BacklogRow (..)
    , BacklogReport (..)
    , BacklogFailure (..)
    , BacklogDependencies (..)
    , runLeaveBacklog
    , assembleBacklogRows
    , backlogCsvHeader
    , renderBacklogCsv
    , backlogProviderPause
    ) where

import Application.Helper.Xero.Types (XeroClientError (..),
                                      XeroEmployeeRef (..),
                                      XeroTimesheetDetailRef (..),
                                      XeroTimesheetLineRef (..),
                                      XeroTimesheetRef (..))
import Application.LeaveAccrual.BacklogSource
import Application.LeaveAccrual.Calculate
import Application.LeaveAccrual.Types
import Application.LeaveAccrual.XeroEvidence
import Control.Monad (foldM)
import Data.Either (fromRight, isLeft)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude

-- | Everything that touches Xero, passed in so tests substitute stubs and the
-- request-facing code decides how tokens are obtained and requests are paced.
data BacklogDependencies = BacklogDependencies
    { fetchTimesheets :: Day -> Day -> IO (Either XeroClientError [XeroTimesheetRef])
    , fetchEmployees  :: IO (Either XeroClientError [XeroEmployeeRef])
    , fetchLines      :: Text -> IO (Either XeroClientError XeroTimesheetDetailRef)
    , pauseBetweenRequests :: IO ()
    , bepisRateIds    :: Set.Set Text
    }

data BacklogFailure
    = BacklogXeroUnavailable !XeroClientError
    | BacklogNoSubmissions
    deriving (Eq, Show)

data BacklogRow = BacklogRow
    { rowStaffName          :: !Text
    , rowXeroEmployeeId     :: !Text
    , rowPeriod             :: !LeavePayPeriod
    , rowXeroStatus         :: !(Maybe Text)
    , rowCounted            :: !CountedSeconds
    , rowExcluded           :: !ExcludedSeconds
    , rowAnnualLeaveHours   :: !Rational
    , rowPersonalLeaveHours :: !Rational
    , rowFlags              :: !(Set.Set LeaveAccrualFlag)
    }
    deriving (Eq, Show)

data BacklogReport = BacklogReport
    { reportRows                :: ![BacklogRow]
    , reportExcludedOtherTenant :: !Int
    , reportEmployeeListPartial :: !Bool
    }

-- | Xero's own advice is to stay under 60 requests a minute; one a second keeps
-- this run to roughly half that even before sharing the budget with an
-- owner's concurrent work.
backlogProviderPause :: Int
backlogProviderPause = 1200000

runLeaveBacklog ::
    (?modelContext :: ModelContext) =>
    BacklogDependencies ->
    BacklogScope ->
    IO (Either BacklogFailure BacklogReport)
runLeaveBacklog deps scope = do
    source <- loadBacklogSource scope
    let relevant = filter relevantSubmission (backlogSubmissions source)
    case relevant of
        [] -> pure (Left BacklogNoSubmissions)
        firstSubmission : otherSubmissions -> do
            let periodOf submission = (submission.submissionRecord.payPeriodStart, submission.submissionRecord.payPeriodEnd)
                (firstStart, firstEnd) = periodOf firstSubmission
                rangeStart = List.foldl' (\earliest submission -> min earliest (fst (periodOf submission))) firstStart otherSubmissions
                rangeEnd = List.foldl' (\latest submission -> max latest (snd (periodOf submission))) firstEnd otherSubmissions
            timesheetResult <- fetchTimesheets deps rangeStart rangeEnd
            case timesheetResult of
                Left err -> pure (Left (BacklogXeroUnavailable err))
                Right remoteTimesheets -> do
                    deps.pauseBetweenRequests
                    employeeResult <- fetchEmployees deps
                    -- A failed or short employee list only costs the optional
                    -- terminated flag; it never blocks the calculation.
                    let employees = fromRight [] employeeResult
                    lineMap <- fetchLinesWhereNeeded deps relevant remoteTimesheets
                    pure $
                        Right
                            BacklogReport
                                { reportRows = assembleBacklogRows source deps.bepisRateIds remoteTimesheets lineMap employees
                                , reportExcludedOtherTenant = backlogExcludedOtherTenant source
                                , reportEmployeeListPartial = isLeft employeeResult || length employees >= 100
                                }
  where
    relevantSubmission submission = not (null submission.submissionEntries) || not (Set.null submission.submissionFlags)

-- | One Xero timesheet is matched per submission by employee and period. Lines
-- are fetched only when totals disagree, one request at a time.
fetchLinesWhereNeeded ::
    BacklogDependencies ->
    [BacklogSubmission] ->
    [XeroTimesheetRef] ->
    IO (Map.Map Text [XeroTimesheetLineRef])
fetchLinesWhereNeeded deps submissions remoteTimesheets = do
    wanted <- pure
        [ timesheetId
        | submission <- submissions
        , let remotes = matchingRemotes submission remoteTimesheets
        , let evidence = assessXeroEvidence (evidenceInput submission remotes Nothing deps.bepisRateIds)
        , evidenceNeedsLines evidence
        , Just timesheetId <- [listToMaybe remotes >>= (.xeroTimesheetId)]
        ]
    foldM
        ( \acc timesheetId -> do
            deps.pauseBetweenRequests
            fetched <- fetchLines deps timesheetId
            pure (either (const acc) (\detail -> Map.insert timesheetId detail.xeroTimesheetLines acc) fetched)
        )
        Map.empty
        (List.nub wanted)

matchingRemotes :: BacklogSubmission -> [XeroTimesheetRef] -> [XeroTimesheetRef]
matchingRemotes submission remoteTimesheets =
    [ remote
    | remote <- remoteTimesheets
    , remote.xeroTimesheetEmployeeId == submission.submissionRecord.xeroEmployeeId
    , remote.xeroTimesheetStartDate == submission.submissionRecord.payPeriodStart
    , remote.xeroTimesheetEndDate == submission.submissionRecord.payPeriodEnd
    ]

evidenceInput :: BacklogSubmission -> [XeroTimesheetRef] -> Maybe [XeroTimesheetLineRef] -> Set.Set Text -> XeroEvidenceInput
evidenceInput submission remotes remoteLines bepisIds =
    XeroEvidenceInput
        { evidenceSentRequest = submission.submissionRecord.requestPayloadJson
        , evidenceRemoteTimesheets = remotes
        , evidenceRemoteLines = remoteLines
        , evidenceBepisRateIds = bepisIds
        }

-- | Pure assembly of report rows from already-fetched data.
assembleBacklogRows ::
    BacklogSource ->
    Set.Set Text ->
    [XeroTimesheetRef] ->
    Map.Map Text [XeroTimesheetLineRef] ->
    [XeroEmployeeRef] ->
    [BacklogRow]
assembleBacklogRows source bepisIds remoteTimesheets lineMap employees =
    concatMap rowsForStaff (Map.toList submissionsByStaff)
  where
    submissionsByStaff =
        Map.fromListWith (flip (<>)) [(submission.submissionRecord.staffId, [submission]) | submission <- backlogSubmissions source]
    employeeById = Map.fromList [(employee.xeroEmployeeId, employee) | employee <- employees]

    rowsForStaff (_, submissions) =
        let assessed = map assess submissions
            countable = [(submission, entries) | (submission, evidence, entries) <- assessed, evidenceProcessed evidence, not (null entries)]
            inputs = concatMap (uncurry leaveInputs) countable
            results = Map.fromList [(resultPeriod result, result) | result <- calculateLeaveAccrual (backlogWeekStartsOn source) inputs]
         in map (rowFor results) assessed
      where
        rowFor results (submission, evidence, _) =
            let record = submission.submissionRecord
                period = LeavePayPeriod record.payPeriodStart record.payPeriodEnd
                result = Map.lookup period results
                terminated = maybe False xeroEmployeeIsTerminated (Map.lookup record.xeroEmployeeId employeeById)
                countedFlags = maybe Set.empty resultFlags result
                entryFlags = Set.unions (map backlogFlags (submissionEntries submission))
                remotes = matchingRemotes submission remoteTimesheets
             in BacklogRow
                    { rowStaffName = maybe "Unknown staff" staffDisplayName submission.submissionStaff
                    , rowXeroEmployeeId = record.xeroEmployeeId
                    , rowPeriod = period
                    , rowXeroStatus = listToMaybe remotes >>= (.xeroTimesheetStatus)
                    , rowCounted = maybe mempty resultCounted result
                    , rowExcluded = maybe mempty resultExcluded result
                    , rowAnnualLeaveHours = maybe 0 resultAnnualLeaveHours result
                    , rowPersonalLeaveHours = maybe 0 resultPersonalLeaveHours result
                    , rowFlags =
                        Set.unions
                            [ submission.submissionFlags
                            , evidenceFlags evidence
                            , countedFlags
                            , entryFlags
                            , if terminated then Set.singleton Terminated else Set.empty
                            ]
                    }

    assess submission =
        let remotes = matchingRemotes submission remoteTimesheets
            remoteLines = listToMaybe remotes >>= (.xeroTimesheetId) >>= (`Map.lookup` lineMap)
            evidence = assessXeroEvidence (evidenceInput submission remotes remoteLines bepisIds)
            countableSubmission = submission.submissionRecord.status == XeroTimesheetSubmissionStatusEnumSubmitted
         in (submission, evidence {evidenceProcessed = evidenceProcessed evidence && countableSubmission}, submissionEntries submission)

    leaveInputs submission entries =
        [ LeaveEntryInput
            { leaveEntryPeriod = LeavePayPeriod submission.submissionRecord.payPeriodStart submission.submissionRecord.payPeriodEnd
            , leaveEntryOperationalDate = backlogOperationalDate entry
            , leaveEntryStartsAt = backlogStartsAt entry
            , leaveEntryEmploymentBasis = basis
            , leaveEntrySegments = backlogSegments entry
            }
        | entry <- entries
        , Just basis <- [backlogEmploymentBasis entry]
        ]

staffDisplayName :: Staff -> Text
staffDisplayName staff = Text.strip (staff.firstName <> " " <> staff.lastName)

backlogCsvHeader :: [Text]
backlogCsvHeader =
    [ "staff"
    , "xero_employee_id"
    , "period_start"
    , "period_end"
    , "xero_timesheet_status"
    , "ordinary_h"
    , "saturday_h"
    , "sunday_h"
    , "public_holiday_h"
    , "counted_h"
    , "excluded_top_up_h"
    , "excluded_over_daily_cap_h"
    , "excluded_over_weekly_cap_h"
    , "annual_leave_h"
    , "personal_leave_h"
    , "flags"
    ]

-- | Spreadsheet-safe CSV: a leading formula character is neutralised, and every
-- field is quoted so a staff name cannot break a row.
renderBacklogCsv :: [BacklogRow] -> Text
renderBacklogCsv rows =
    Text.unlines (map csvLine (backlogCsvHeader : map rowCells rows))
  where
    csvLine = Text.intercalate "," . map quote
    quote cell = "\"" <> Text.replace "\"" "\"\"" (neutralise cell) <> "\""
    neutralise cell
        | Just (first, _) <- Text.uncons cell, first `elem` ['=', '+', '-', '@', '\t', '\r'] = "'" <> cell
        | otherwise = cell

rowCells :: BacklogRow -> [Text]
rowCells row =
    [ rowStaffName row
    , rowXeroEmployeeId row
    , tshow (leavePeriodStart (rowPeriod row))
    , tshow (leavePeriodEnd (rowPeriod row))
    , fromMaybe "" (rowXeroStatus row)
    , hoursText (countedOrdinary counted)
    , hoursText (countedSaturday counted)
    , hoursText (countedSunday counted)
    , hoursText (countedPublicHoliday counted)
    , hoursText (countedSecondsTotal counted)
    , hoursText (excludedTopUp excluded)
    , hoursText (excludedOverDailyCap excluded)
    , hoursText (excludedOverWeeklyCap excluded)
    , fourPlaces (rowAnnualLeaveHours row)
    , fourPlaces (rowPersonalLeaveHours row)
    , Text.intercalate ";" (map leaveAccrualFlagCode (Set.toAscList (rowFlags row)))
    ]
  where
    counted = rowCounted row
    excluded = rowExcluded row
    hoursText seconds = fourPlaces (secondsToHours seconds)

fourPlaces :: Rational -> Text
fourPlaces value =
    let scaled = round (value * 10000) :: Integer
        sign = if scaled < 0 then "-" else ""
        magnitude = abs scaled
        (whole, fraction) = magnitude `divMod` 10000
        padded = Text.justifyRight 4 '0' (tshow fraction)
     in sign <> tshow whole <> "." <> padded

