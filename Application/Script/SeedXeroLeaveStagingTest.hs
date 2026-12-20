-- | Staging-only seed for the ADR 0012 Xero leave accrual test.
--
-- Creates one isolated venue with an owner, three staff and approved
-- timesheets covering every hospitality-award-v2 line: ordinary, Saturday,
-- Sunday and public-holiday loadings, the part-time public-holiday minimum
-- top-up, higher duties, a lower shift level (cl 22.3), an evening addition,
-- a missed meal break and a casual minimum engagement. Approval runs through
-- the production approval engine, so the sealed ledgers are exactly what a
-- venue owner would produce.
--
-- The operator then signs in as the owner, connects the Xero Demo Company and
-- maps the staff to demo employees. The script never calls Xero.
--
-- Guards: it refuses to run unless SEED_XERO_LEAVE_STAGING_TEST=confirm is set,
-- refuses CI, refuses to reuse an existing venue name or owner email, and
-- never modifies existing venues, users or timesheets.
module Application.Script.SeedXeroLeaveStagingTest where

import Application.Helper.Audit.Vocabulary (AuditSourceChannel (SystemAuditSource))
import Application.Helper.Pay (ensureShiftTypePayVersionForShiftType,
                               ensureStaffPayVersionForStaff)
import Application.Helper.VenueBootstrap (createVenueWithBootstrapConfigInCurrentTransaction,
                                          defaultVenueBootstrapConfig,
                                          provisionVenueUser)
import Application.Operator.Error
import Application.Script.Prelude
import Application.TimesheetApproval (ApprovalEngineMode (InitialApproval),
                                      ApprovalEngineResult (..),
                                      runApprovalEngineInCurrentTransaction)
import Application.VenueTime (melbourneTimeZoneName)
import Application.VenueTime.Model
import Application.Error.Domain (DomainError (..), actionRequiredErrorProjection,
                                 projectDomainError)
import Application.Error.Transaction (withAppResultTransaction)
import Application.Error.Types (appErrorSafeMessage)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT, throwE)
import Data.Functor ((<&>))
import qualified Data.IORef as IORef
import GHC.Generics (Generic)
import Control.Monad (foldM)
import qualified Data.Text as Text
import qualified Data.Text.IO as TextIO
import System.Environment (lookupEnv)
import System.Exit (exitSuccess)
import Text.Read (readMaybe)

data SeedOptions = SeedOptions
    { optionWeekStart  :: !Day
    , optionOwnerEmail :: !Text
    , optionPassword   :: !Text
    , optionVenueName  :: !Text
    }

-- | One test person. Bepis staff are linked to placeholder accounts so they
-- appear in Xero staff mapping (linked, active, not trial).
data SeedStaff = SeedStaff
    { seedKey       :: !Text
    , seedFirstName :: !Text
    , seedLastName  :: !Text
    , seedBasis     :: !StaffEmploymentBasisEnum
    , seedOwnLevel  :: !Int
    }

data SeedShift = SeedShift
    { shiftStaffKey  :: !Text
    , shiftDayOffset :: !Integer
    , shiftStart     :: !TimeOfDay
    , shiftEnd       :: !TimeOfDay
    , shiftBreak     :: !(Maybe (TimeOfDay, TimeOfDay))
    , shiftTypeKey   :: !ShiftTypeKey
    , shiftPurpose   :: !Text
    }

data ShiftTypeKey = StaffDefaultShift | HigherLevelShift | LowerLevelShift
    deriving (Eq, Show)

-- MA000009 classification fixed ids: Level 1 243, Level 2 246, Level 3 257,
-- Level 4 268.
seedStaff :: [SeedStaff]
seedStaff =
    [ SeedStaff "A" "Avery" "Leavetest" Permanent 246
    , SeedStaff "B" "Blake" "Leavetest" Permanent 257
    , SeedStaff "C" "Casey" "Leavetest" Casual 246
    ]

-- Offsets from the Monday week start. The public holiday is checked at
-- runtime rather than assumed.
seedShifts :: [SeedShift]
seedShifts =
    [ SeedShift "A" 0 (TimeOfDay 10 0 0) (TimeOfDay 12 0 0) Nothing StaffDefaultShift "public holiday loading and 2 h part-time minimum top-up"
    , SeedShift "A" 1 (TimeOfDay 9 0 0) (TimeOfDay 17 0 0) (Just (TimeOfDay 12 0 0, TimeOfDay 12 30 0)) StaffDefaultShift "ordinary hours only"
    , SeedShift "A" 2 (TimeOfDay 9 0 0) (TimeOfDay 13 0 0) Nothing HigherLevelShift "higher duties Level 4"
    , SeedShift "A" 3 (TimeOfDay 18 0 0) (TimeOfDay 22 0 0) Nothing StaffDefaultShift "evening addition"
    , SeedShift "A" 5 (TimeOfDay 9 0 0) (TimeOfDay 13 0 0) Nothing StaffDefaultShift "Saturday loading"
    , SeedShift "A" 6 (TimeOfDay 9 0 0) (TimeOfDay 16 30 0) Nothing StaffDefaultShift "Sunday loading and missed meal break"
    , SeedShift "B" 1 (TimeOfDay 9 0 0) (TimeOfDay 15 0 0) Nothing LowerLevelShift "cl 22.3: paid at own Level 3, no higher-duties line"
    , SeedShift "C" 5 (TimeOfDay 9 0 0) (TimeOfDay 10 0 0) Nothing StaffDefaultShift "casual 2 h minimum engagement, no leave"
    ]

data SeedResult = SeedResult
    { seededVenue   :: !Venue
    , seededOwner   :: !User
    , seededStaff   :: ![(Text, Staff)]
    , seededEntries :: ![(SeedShift, TimesheetEntry)]
    }

run :: Script
run = do
    options <- liftIO (parseOptions >>= requireScriptResult)
    liftIO refuseUnconfirmed
    result <- seedXeroLeaveTest options >>= liftIO . requireScriptResult
    liftIO do
        TextIO.putStrLn "=== Xero leave accrual staging seed ==="
        TextIO.putStrLn ("Venue: " <> options.optionVenueName <> " (" <> tshow result.seededVenue.id <> ")")
        TextIO.putStrLn ("Owner login: " <> options.optionOwnerEmail)
        TextIO.putStrLn ("Week: " <> tshow options.optionWeekStart <> " to " <> tshow (addDays 6 options.optionWeekStart))
        TextIO.putStrLn "Staff to map in Xero (create matching Demo Company employees):"
        forM_ seedStaff \person ->
            TextIO.putStrLn ("  " <> person.seedKey <> ": " <> person.seedFirstName <> " " <> person.seedLastName <> " - " <> basisLabel person.seedBasis <> ", own level " <> levelLabel person.seedOwnLevel)
        TextIO.putStrLn ("Approved timesheets: " <> tshow (length result.seededEntries))
        forM_ result.seededEntries \(shift, _) ->
            TextIO.putStrLn ("  " <> shift.shiftStaffKey <> " " <> tshow (addDays shift.shiftDayOffset options.optionWeekStart) <> " " <> tshow shift.shiftStart <> "-" <> tshow shift.shiftEnd <> ": " <> shift.shiftPurpose)
        TextIO.putStrLn "Next: sign in as the owner, connect Xero, map the three staff, then Upload timesheets for this week."

-- | Validate, then create everything in one transaction so a failed
-- approval leaves no partial venue behind.
seedXeroLeaveTest :: (?modelContext :: ModelContext) => SeedOptions -> IO (Either ScriptError SeedResult)
seedXeroLeaveTest options = do
    holidayOnMonday <- isStatewideHoliday options.optionWeekStart
    existingVenue <- query @Venue |> filterWhere (#name, options.optionVenueName) |> fetchOneOrNothing
    existingOwner <- query @User |> filterWhere (#email, options.optionOwnerEmail) |> fetchOneOrNothing
    levels <- query @AwardLevel |> filterWhere (#awardFixedId, 9 :: Int) |> filterWhere (#isActive, True) |> fetch
    let levelFor fixedId =
            maybe (Left (ScriptOperationFailed ("MA000009 classification " <> tshow fixedId <> " is not synced; run the FWC MAPD sync first")))
                Right
                (find ((== fixedId) . (.classificationFixedId)) levels)
        validated = do
            unless (dayOfWeek options.optionWeekStart == Monday) $
                Left (InvalidScriptArgument "week start must be a Monday")
            unless holidayOnMonday $
                Left (InvalidScriptArgument ("week start " <> tshow options.optionWeekStart <> " is not a VIC statewide public holiday in this database; choose a Monday that is"))
            when (isJust existingVenue) $
                Left (ScriptOperationFailed ("venue " <> options.optionVenueName <> " already exists; pass --venue-name to create another"))
            when (isJust existingOwner) $
                Left (ScriptOperationFailed ("user " <> options.optionOwnerEmail <> " already exists; pass --owner-email to create another"))
            (,,) <$> levelFor 268 <*> levelFor 243 <*> mapM (\person -> (person,) <$> levelFor person.seedOwnLevel) seedStaff
    case validated of
        Left err -> pure (Left err)
        Right (level4, level1, staffLevels) -> do
            -- A failed approval rolls everything back; its message survives
            -- the rollback for the operator.
            failureRef <- IORef.newIORef Nothing
            let abort message = do
                    IORef.writeIORef failureRef (Just message)
                    pure (Left (projectDomainError SeedRolledBack))
            outcome <- withAppResultTransaction do
              seeded <- runExceptT do
                today <- liftIO (utctDay <$> getCurrentTime)
                (venue, _) <- liftIO (createVenueWithBootstrapConfigInCurrentTransaction (defaultVenueBootstrapConfig options.optionVenueName))
                owner <- liftIO (createConfirmedUser options.optionOwnerEmail options.optionPassword)
                _ <- liftIO (provisionVenueUser venue owner VenueOwner "Owner" "Leavetest")
                -- ADR 0012 ships dormant; this synthetic venue tests the
                -- activated path, so it is switched on before approvals.
                liftIO $
                    newRecord @XeroLeaveAccrualActivation
                        |> set #venueId (unpackId venue.id)
                        |> set #activatedByUserId (unpackId owner.id)
                        |> set #conversionFromDate options.optionWeekStart
                        |> createRecordDiscardResult
                defaultShift <- liftIO (createSeedShiftType owner venue "Leave test - staff level" StaffDefault Nothing today)
                higherShift <- liftIO (createSeedShiftType owner venue "Leave test - Level 4" AwardRate (Just level4.id) today)
                lowerShift <- liftIO (createSeedShiftType owner venue "Leave test - Level 1" AwardRate (Just level1.id) today)
                let shiftTypeFor = \case
                        StaffDefaultShift -> defaultShift
                        HigherLevelShift -> higherShift
                        LowerLevelShift -> lowerShift
                staffByKey <- forM staffLevels \(person, level) -> liftIO do
                    account <- createConfirmedUser (staffEmail options person) options.optionPassword
                    (_, staff) <- provisionVenueUser venue account Worker person.seedFirstName person.seedLastName
                    updated <- staff
                        |> set #employmentBasis person.seedBasis
                        |> set #payAssignmentMode AwardRate
                        |> set #defaultAwardLevelId (Just level.id)
                        |> updateRecord
                    _ <- ensureStaffPayVersionForStaff owner.id updated today
                    pure (person.seedKey, updated)
                entries <- forM seedShifts \shift -> do
                    staff <- maybe (throwE ("unknown staff " <> shift.shiftStaffKey)) pure (lookup shift.shiftStaffKey staffByKey)
                    entry <- liftIO (createEntry venue staff (shiftTypeFor shift.shiftTypeKey) (addDays shift.shiftDayOffset options.optionWeekStart) shift)
                    approvedEntry <- ExceptT (approveEntry owner entry)
                    pure (shift, approvedEntry)
                pure SeedResult
                    { seededVenue = venue
                    , seededOwner = owner
                    , seededStaff = staffByKey
                    , seededEntries = entries
                    }
              either abort (pure . Right) seeded
            failure <- IORef.readIORef failureRef
            pure case (outcome, failure) of
                (Right result, _)         -> Right result
                (Left _, Just message)    -> Left (ScriptOperationFailed message)
                (Left appError, Nothing)  -> Left (ScriptOperationFailed (appErrorSafeMessage appError))

-- | Rolls the seed transaction back; the message is reported separately.
data SeedRollback = SeedRolledBack
    deriving (Eq, Generic, Show)

instance DomainError SeedRollback where
    appErrorProjection SeedRolledBack = actionRequiredErrorProjection "Staging seed rolled back."

createConfirmedUser :: (?modelContext :: ModelContext) => Text -> Text -> IO User
createConfirmedUser email password = do
    passwordHash <- hashPassword password
    newRecord @User
        |> set #email email
        |> set #passwordHash passwordHash
        |> set #userRole "staff"
        |> set #isProfileCompleted True
        |> set #emailVerifiedAt (Just def)
        |> createRecord

createSeedShiftType :: (?modelContext :: ModelContext) => User -> Venue -> Text -> PayAssignmentModeEnum -> Maybe (Id AwardLevel) -> Day -> IO ShiftType
createSeedShiftType owner venue name mode overrideLevel today = do
    shiftType <- newRecord @ShiftType
        |> set #venueId (unpackId venue.id)
        |> set #name name
        |> set #payAssignmentMode mode
        |> set #overrideAwardLevelId overrideLevel
        |> createRecord
    _ <- ensureShiftTypePayVersionForShiftType owner.id shiftType today
    pure shiftType

createEntry :: (?modelContext :: ModelContext) => Venue -> Staff -> ShiftType -> Day -> SeedShift -> IO TimesheetEntry
createEntry venue staff shiftType workedOn shift = do
    boundaries <- either (\err -> exitWithScriptError (ScriptOperationFailed ("invalid seed shift: " <> tshow err))) pure $
        resolveShiftBoundaries melbourneTimeZoneName ShiftBoundaryInput
            { shiftBoundaryDate = workedOn
            , shiftBoundaryStartTime = shift.shiftStart
            , shiftBoundaryStartOccurrence = Nothing
            , shiftBoundaryEndTime = shift.shiftEnd
            , shiftBoundaryEndOccurrence = Nothing
            , shiftBoundaryBreak =
                (\(breakStart, breakEnd) -> BreakBoundaryInput breakStart Nothing breakEnd Nothing) <$> shift.shiftBreak
            }
    newRecord @TimesheetEntry
        |> set #venueId (unpackId venue.id)
        |> set #staffId (unpackId staff.id)
        |> set #shiftTypeId (unpackId shiftType.id)
        |> set #operationalDate workedOn
        |> applyTimesheetEntryBoundaries boundaries
        |> createRecord

-- | The production approval engine: pay versions, wage-source enforcement,
-- sealed hospitality-award-v2 ledger, entry version and audit event.
approveEntry :: (?modelContext :: ModelContext) => User -> TimesheetEntry -> IO (Either Text TimesheetEntry)
approveEntry owner entry =
    runApprovalEngineInCurrentTransaction owner.id InitialApproval (\payload -> payload) SystemAuditSource entry <&> \case
        Right approval -> Right approval.approvalEngineEntry
        Left err ->
            Left ("approval failed for " <> tshow entry.operationalDate <> ": " <> tshow err <> ". Check wage sources are fresh (FWC MAPD within 8 days, DataVic within 45 days).")

isStatewideHoliday :: (?modelContext :: ModelContext) => Day -> IO Bool
isStatewideHoliday day =
    query @PublicHoliday
        |> filterWhere (#jurisdiction, "VIC" :: Text)
        |> filterWhere (#isRegional, False)
        |> filterWhere (#holidayDate, day)
        |> fetchCount
        |> fmap (> 0)

staffEmail :: SeedOptions -> SeedStaff -> Text
staffEmail options person =
    let (localPart, domain) = Text.breakOn "@" options.optionOwnerEmail
     in localPart <> "+staff-" <> Text.toLower person.seedKey <> domain

basisLabel :: StaffEmploymentBasisEnum -> Text
basisLabel = \case
    Permanent -> "part-time"
    Casual -> "casual"

levelLabel :: Int -> Text
levelLabel = \case
    243 -> "Level 1"
    246 -> "Level 2"
    257 -> "Level 3"
    268 -> "Level 4"
    other -> tshow other

refuseUnconfirmed :: IO ()
refuseUnconfirmed = do
    ci <- lookupEnv "CI"
    when (isJust ci) $ exitWithScriptError (InvalidScriptConfiguration "refusing to seed in CI")
    confirmation <- lookupEnv "SEED_XERO_LEAVE_STAGING_TEST"
    unless (confirmation == Just "confirm") $
        exitWithScriptError (InvalidScriptConfiguration "set SEED_XERO_LEAVE_STAGING_TEST=confirm; this creates a test venue and approved timesheets and must only run on staging")

parseOptions :: IO (Either ScriptError SeedOptions)
parseOptions = do
    args <- getArgs
    when ("--help" `elem` args) do
        TextIO.putStrLn usage
        exitSuccess
    pure (foldM applyArg defaultOptions args >>= validate)
  where
    defaultOptions = PartialOptions Nothing Nothing Nothing "Xero Leave Test"
    applyArg options arg
        | Just value <- Text.stripPrefix "--week-start=" arg =
            maybe (Left (InvalidScriptArgument "--week-start must be YYYY-MM-DD")) (\day -> Right options { partialWeekStart = Just day }) (readMaybe (cs value))
        | Just value <- Text.stripPrefix "--owner-email=" arg = Right options { partialOwnerEmail = Just value }
        | Just value <- Text.stripPrefix "--password=" arg = Right options { partialPassword = Just value }
        | Just value <- Text.stripPrefix "--venue-name=" arg = Right options { partialVenueName = value }
        | otherwise = Left (InvalidScriptArgument ("unknown argument " <> arg))
    validate options = do
        weekStart <- maybe (Left (InvalidScriptArgument "--week-start is required")) Right options.partialWeekStart
        ownerEmail <- maybe (Left (InvalidScriptArgument "--owner-email is required")) Right options.partialOwnerEmail
        password <- maybe (Left (InvalidScriptArgument "--password is required")) Right options.partialPassword
        when (Text.length password < 12) (Left (InvalidScriptArgument "--password must be at least 12 characters"))
        unless ("@" `Text.isInfixOf` ownerEmail) (Left (InvalidScriptArgument "--owner-email must be an email address"))
        pure (SeedOptions weekStart ownerEmail password options.partialVenueName)

data PartialOptions = PartialOptions
    { partialWeekStart  :: !(Maybe Day)
    , partialOwnerEmail :: !(Maybe Text)
    , partialPassword   :: !(Maybe Text)
    , partialVenueName  :: !Text
    }

usage :: Text
usage =
    Text.unlines
        [ "SeedXeroLeaveStagingTest --week-start=YYYY-MM-DD --owner-email=EMAIL --password=PASSWORD [--venue-name=NAME]"
        , ""
        , "Staging only. Requires SEED_XERO_LEAVE_STAGING_TEST=confirm."
        , "The week start must be a Monday that is a VIC statewide public holiday."
        , "Creates a new venue, owner, three staff and eight approved timesheets."
        ]
