-- | Read-only loader of the Bepis side of the leave backlog: which timesheet
-- entries went to Xero in a current submission, and the sealed pay calculation
-- that was actually sent for each.
--
-- Nothing here writes, and nothing calls Xero. Each entry appears at most once
-- however many submissions ever included it, and only the current (not
-- superseded) submission for an employee and period contributes, so a replaced
-- submission can never be counted twice.
module Application.LeaveAccrual.BacklogSource
    ( BacklogScope (..)
    , BacklogSubmission (..)
    , BacklogEntry (..)
    , BacklogSource (..)
    , loadBacklogSource
    ) where

import Application.Helper.TimesheetPayLedger (ApprovedPayLedgerError,
                                              paidSegmentFromRow)
import Application.LeaveAccrual.Calculate (LeaveEmploymentBasis (..))
import Application.LeaveAccrual.Types
import Application.WageEngine.Types (PaidTimeSegment)
import Application.Xero.WorkflowState (xeroSubmissionIsSuperseded)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Data.Traversable (traverse)
import Generated.Types
import IHP.ControllerPrelude

-- | Which submissions to read. Dates select submission pay periods that overlap
-- the inclusive range; no dates means everything ever submitted.
data BacklogScope = BacklogScope
    { scopeVenueId  :: !(Id Venue)
    , scopeStaffId  :: !(Maybe (Id Staff))
    , scopeFromDate :: !(Maybe Day)
    , scopeToDate   :: !(Maybe Day)
    }
    deriving (Eq, Show)

-- | One current Xero timesheet submission for an employee and pay period.
data BacklogSubmission = BacklogSubmission
    { submissionRecord  :: !XeroTimesheetSubmission
    , submissionStaff   :: !(Maybe Staff)
    , submissionEntries :: ![BacklogEntry]
    , submissionFlags   :: !(Set.Set LeaveAccrualFlag)
    }

data BacklogEntry = BacklogEntry
    { backlogEntryId         :: !(Id TimesheetEntry)
    , backlogOperationalDate :: !Day
    , backlogStartsAt        :: !UTCTime
    , backlogEmploymentBasis :: !(Maybe LeaveEmploymentBasis)
    , backlogSegments        :: ![PaidTimeSegment]
    , backlogFlags           :: !(Set.Set LeaveAccrualFlag)
    }

data BacklogSource = BacklogSource
    { backlogSubmissions         :: ![BacklogSubmission]
    , backlogWeekStartsOn        :: !Int
    , backlogFirstSubmittedAt    :: !(Maybe UTCTime)
    , backlogExcludedOtherTenant :: !Int
      -- ^ Submissions made through a connection to a different Xero organisation.
    }

data SentCalculation = SentCalculation
    { sentSegments        :: !(Either ApprovedPayLedgerError [PaidTimeSegment])
    , sentBasis           :: !(Maybe StaffEmploymentBasisEnum)
    , sentOperationalDate :: !Day
    }

loadBacklogSource :: (?modelContext :: ModelContext) => BacklogScope -> IO BacklogSource
loadBacklogSource scope = do
    venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId scope.scopeVenueId) |> fetchOne
    allSubmissions <- fetchCurrentSubmissions scope
    venueConnections <- query @XeroConnection |> filterWhere (#venueId, unpackId scope.scopeVenueId) |> fetch
    let currentConnection = listToMaybe (List.sortOn (Down . (.connectedAt)) venueConnections)
        connectionById = Map.fromList [(unpackId connection.id, connection) | connection <- venueConnections]
        -- A reconnection to the same Xero organisation keeps its history; a
        -- different organisation's submissions say nothing about this one.
        sameOrganisation submission =
            case (currentConnection, Map.lookup submission.xeroConnectionId connectionById) of
                (Just current, Just used) -> used.tenantId == current.tenantId
                _                         -> False
        (submissions, otherOrganisation) = List.partition sameOrganisation allSubmissions
        currentConnectionId = fmap (unpackId . (.id)) currentConnection
        submissionIds = map (unpackId . (.id)) submissions
    links <-
        if null submissionIds
            then pure []
            else query @XeroTimesheetSubmissionEntry |> filterWhereIn (#xeroTimesheetSubmissionId, submissionIds) |> fetch
    staffRows <- fetchStaff (List.nub (map (.staffId) submissions))
    entryRows <- fetchEntries (List.nub (map (.timesheetEntryId) links))
    calculations <- fetchSentCalculations links
    let linksBySubmission = Map.fromListWith (<>) [(link.xeroTimesheetSubmissionId, [link]) | link <- links]
        staffById = Map.fromList [(unpackId staff.id, staff) | staff <- staffRows]
        entryById = Map.fromList [(unpackId entry.id, entry) | entry <- entryRows]
        build submission =
            BacklogSubmission
                { submissionRecord = submission
                , submissionStaff = Map.lookup submission.staffId staffById
                , submissionEntries =
                    entriesOnce
                        ( mapMaybe
                            (backlogEntry entryById calculations)
                            (Map.findWithDefault [] (unpackId submission.id) linksBySubmission)
                        )
                , submissionFlags = submissionFlagsFor currentConnectionId submission
                }
    pure BacklogSource
        { backlogSubmissions = dedupeEntries (map build submissions)
        , backlogWeekStartsOn = venueConfig.rosterWeekStartsOn
        , backlogFirstSubmittedAt = listToMaybe (List.sort (mapMaybe (.submittedAt) submissions))
        , backlogExcludedOtherTenant = length otherOrganisation
        }

-- | Non-superseded submissions for the venue within the optional range. Failed
-- and pending ones are kept so they can be reported; they never carry hours
-- into the calculation.
fetchCurrentSubmissions :: (?modelContext :: ModelContext) => BacklogScope -> IO [XeroTimesheetSubmission]
fetchCurrentSubmissions scope = do
    rows <- query @XeroTimesheetSubmission |> filterWhere (#venueId, unpackId scope.scopeVenueId) |> fetch
    pure
        [ row
        | row <- rows
        , not (xeroSubmissionIsSuperseded row.status)
        , maybe True (\staffId -> row.staffId == unpackId staffId) scope.scopeStaffId
        , maybe True (row.payPeriodEnd >=) scope.scopeFromDate
        , maybe True (row.payPeriodStart <=) scope.scopeToDate
        ]

fetchStaff :: (?modelContext :: ModelContext) => [UUID] -> IO [Staff]
fetchStaff []  = pure []
fetchStaff ids = query @Staff |> filterWhereIn (#id, map Id ids) |> fetch

fetchEntries :: (?modelContext :: ModelContext) => [UUID] -> IO [TimesheetEntry]
fetchEntries [] = pure []
fetchEntries ids = query @TimesheetEntry |> filterWhereIn (#id, map Id ids) |> fetch

fetchStaffVersions :: (?modelContext :: ModelContext) => [UUID] -> IO [StaffPayVersion]
fetchStaffVersions [] = pure []
fetchStaffVersions ids = query @StaffPayVersion |> filterWhereIn (#id, map Id ids) |> fetch

-- | For every linked entry, the sealed calculation whose approval timestamp
-- equals the one recorded when the submission was prepared. A later re-approval
-- leaves the sent calculation in place, so matching on approval time finds the
-- version Xero actually received.
fetchSentCalculations ::
    (?modelContext :: ModelContext) =>
    [XeroTimesheetSubmissionEntry] ->
    IO (Map.Map (UUID, UTCTime) SentCalculation)
fetchSentCalculations links = do
    let entryIds = List.nub (map (.timesheetEntryId) links)
    calculations <-
        if null entryIds
            then pure []
            else query @TimesheetPayCalculation |> filterWhereIn (#timesheetEntryId, entryIds) |> fetch
    let wantedKeys = Set.fromList [(link.timesheetEntryId, link.entryApprovedAtAtPreview) | link <- links]
        sent = [calculation | calculation <- calculations, Set.member (calculation.timesheetEntryId, calculation.approvedAt) wantedKeys]
        calculationIds = map (unpackId . (.id)) sent
    segmentRows <-
        if null calculationIds
            then pure []
            else query @TimesheetPayTimeSegment |> filterWhereIn (#timesheetPayCalculationId, calculationIds) |> fetch
    versions <- fetchStaffVersions (List.nub (map (.staffPayVersionId) sent))
    let segmentsByCalculation = Map.fromListWith (<>) [(row.timesheetPayCalculationId, [row]) | row <- segmentRows]
        basisByVersion = Map.fromList [(unpackId version.id, version.employmentBasis) | version <- versions]
    pure $
        Map.fromList
            [ ( (calculation.timesheetEntryId, calculation.approvedAt)
              , SentCalculation
                    { sentSegments =
                        traverse
                            paidSegmentFromRow
                            (List.sortOn (.ordinal) (Map.findWithDefault [] (unpackId calculation.id) segmentsByCalculation))
                    , sentBasis = Map.lookup calculation.staffPayVersionId basisByVersion
                    , sentOperationalDate = calculation.operationalDate
                    }
              )
            | calculation <- sent
            ]

backlogEntry ::
    Map.Map UUID TimesheetEntry ->
    Map.Map (UUID, UTCTime) SentCalculation ->
    XeroTimesheetSubmissionEntry ->
    Maybe BacklogEntry
backlogEntry entryById calculations link = do
    -- The foreign key from submission entries to timesheet entries makes a
    -- dangling link impossible, so a missing row simply yields no entry.
    entry <- Map.lookup link.timesheetEntryId entryById
    pure $ case Map.lookup (link.timesheetEntryId, link.entryApprovedAtAtPreview) calculations of
        Just sent | Right segments <- sentSegments sent ->
            BacklogEntry
                { backlogEntryId = entry.id
                , backlogOperationalDate = sentOperationalDate sent
                , backlogStartsAt = entry.startsAt
                , backlogEmploymentBasis = basisFrom <$> sentBasis sent
                , backlogSegments = segments
                , backlogFlags = Set.empty
                }
        _ ->
            BacklogEntry
                { backlogEntryId = entry.id
                , backlogOperationalDate = entry.operationalDate
                , backlogStartsAt = entry.startsAt
                , backlogEmploymentBasis = Nothing
                , backlogSegments = []
                , backlogFlags = Set.singleton SentCalculationMissing
                }
  where
    basisFrom = \case
        Permanent -> LeavePartTime
        Casual    -> LeaveCasual

-- | One entry listed twice in a submission contributes once.
entriesOnce :: [BacklogEntry] -> [BacklogEntry]
entriesOnce = List.nubBy (\left right -> backlogEntryId left == backlogEntryId right)

-- | An entry linked from several current submissions (for example when a
-- period was re-run through another calendar) stays on the submission created
-- last only.
dedupeEntries :: [BacklogSubmission] -> [BacklogSubmission]
dedupeEntries submissions =
    reverse (snd (List.foldl' keepUnseen (Set.empty, []) newestFirst))
  where
    newestFirst = List.sortOn (\submission -> Down (submission.submissionRecord.createdAt, submission.submissionRecord.id)) submissions
    keepUnseen (seen, kept) submission =
        let entries = [entry | entry <- submissionEntries submission, not (Set.member (unpackId (backlogEntryId entry)) seen)]
            seen' = Set.union seen (Set.fromList (map (unpackId . backlogEntryId) entries))
         in (seen', submission {submissionEntries = entries} : kept)

submissionFlagsFor :: Maybe UUID -> XeroTimesheetSubmission -> Set.Set LeaveAccrualFlag
submissionFlagsFor currentConnectionId submission =
    Set.fromList $
        [ UncertainSubmission
        | submission.status `elem` [XeroTimesheetSubmissionStatusEnumFailed, XeroTimesheetSubmissionStatusEnumPending, XeroTimesheetSubmissionStatusEnumBlocked]
        ]
            <> [ConnectionChanged | maybe False (/= submission.xeroConnectionId) currentConnectionId]
