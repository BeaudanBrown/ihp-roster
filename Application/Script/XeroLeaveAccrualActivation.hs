-- | Operator entry point for ADR 0012 activation, for rehearsing on a copy of
-- the production database before switching venues on from the support page.
--
-- Preview (default) runs the activation transaction for every dormant venue
-- with Award timesheets and rolls each back; it writes nothing. Apply switches
-- exactly one named venue on and needs an explicit database name and a
-- platform super admin to record as the actor. It never calls Xero.
module Application.Script.XeroLeaveAccrualActivation where

import Application.Async.Boundary (throwAppJobError)
import Application.Async.Error (AppJobError (..))
import Application.Helper.Audit.Vocabulary (AuditSourceChannel (SystemAuditSource))
import Application.Helper.Controller.Input (parseUUIDText)
import Application.Script.Prelude
import Application.Xero.LeaveAccrualActivation
import Application.Xero.LeaveAccrualActivation.Status (fetchLeaveAccrualActiveVenueIds)
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.IO as TextIO
import qualified System.Environment as Environment

run :: Script
run = do
    args <- Environment.getArgs
    case args of
        ["--preview", "--database", expectedDatabase, "--actor", rawActor] -> do
            requireDatabase (cs expectedDatabase)
            actor <- requireSuperAdmin rawActor
            venues <- query @Venue |> orderByAsc #name |> fetch
            active <- fetchLeaveAccrualActiveVenueIds (map (unpackId . (.id)) venues)
            forM_ (filter (not . (`Set.member` active) . unpackId . (.id)) venues) \venue ->
                runLeaveAccrualActivation PreviewLeaveAccrualActivation actor.id venue.id SystemAuditSource
                    >>= TextIO.putStrLn . renderOutcome venue
        ["--apply", "--database", expectedDatabase, "--actor", rawActor, "--venue", rawVenue] -> do
            requireDatabase (cs expectedDatabase)
            actor <- requireSuperAdmin rawActor
            venueId <- maybe (throwAppJobError JobValidationRejected) pure (parseUUIDText (cs rawVenue))
            venue <- fetch (Id venueId :: Id Venue)
            runLeaveAccrualActivation ApplyLeaveAccrualActivation actor.id venue.id SystemAuditSource
                >>= TextIO.putStrLn . renderOutcome venue
        _ -> do
            TextIO.putStrLn usage
            throwAppJobError JobValidationRejected
  where
    usage = Text.unlines
        [ "Usage:"
        , "  XeroLeaveAccrualActivation --preview --database DATABASE --actor SUPER_ADMIN_UUID"
        , "  XeroLeaveAccrualActivation --apply --database DATABASE --actor SUPER_ADMIN_UUID --venue VENUE_UUID"
        ]

requireDatabase :: (?modelContext :: ModelContext) => Text -> IO ()
requireDatabase expectedDatabase = do
    actualDatabase :: Text <- unsafeSqlQueryScalar "SELECT current_database()::text" ()
    unless (actualDatabase == expectedDatabase) (throwAppJobError JobValidationRejected)

requireSuperAdmin :: (?modelContext :: ModelContext) => String -> IO User
requireSuperAdmin rawActor = do
    actorId <- maybe (throwAppJobError JobValidationRejected) pure (parseUUIDText (cs rawActor))
    actor <- fetch (Id actorId :: Id User)
    unless (actor.platformRole == Just SuperAdmin && isNothing actor.deactivatedAt)
        (throwAppJobError JobValidationRejected)
    pure actor

-- | Tab-separated, one summary line per venue then one line per changed or
-- failed entry, so a rehearsal can be diffed and reviewed.
renderOutcome :: Venue -> Either LeaveAccrualActivationError LeaveAccrualActivationReport -> Text
renderOutcome venue = \case
    Left activationError -> Text.intercalate "\t" ["venue", venue.name, tshow venue.id, "error", leaveAccrualActivationErrorMessage activationError]
    Right report ->
        Text.intercalate "\n" $
            Text.intercalate "\t"
                [ "venue"
                , venue.name
                , tshow venue.id
                , if report.reportMode == PreviewLeaveAccrualActivation then "preview" else "applied"
                , "from=" <> tshow report.reportConversionFromDate
                , "converted=" <> tshow (length report.reportConversions)
                , "failed=" <> tshow (length report.reportFailures)
                , "changed=" <> tshow (length changed)
                , "cancelledPreparations=" <> tshow report.reportCancelledPreparations
                , "reconnect=" <> (if report.reportReconnectRequired then "yes" else "no")
                ]
                : [ Text.intercalate "\t" ["changed", conversion.conversionStaffName, tshow conversion.conversionWorkedOn, tshow conversion.conversionEntryId, cents conversion.conversionPriorTotal, cents conversion.conversionNewTotal]
                  | conversion <- changed
                  ]
                <> [ Text.intercalate "\t" ["failed", failure.failureStaffName, tshow failure.failureWorkedOn, tshow failure.failureEntryId, failure.failureReason]
                   | failure <- report.reportFailures
                   ]
      where
        changed = filter (\conversion -> abs (conversion.conversionNewTotal - conversion.conversionPriorTotal) > 5 / 100) report.reportConversions
  where
    cents value = tshow (round (value * 100) :: Integer)
