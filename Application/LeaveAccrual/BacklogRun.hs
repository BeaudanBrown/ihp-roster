-- | Connects the leave backlog to the venue's current Xero connection.
--
-- This is the only place that obtains tokens or builds provider requests for the
-- backlog. It issues GET requests only, one at a time and spaced apart, and it
-- never writes to Xero or to Bepis.
module Application.LeaveAccrual.BacklogRun
    ( BacklogRunError (..)
    , runLeaveBacklogForVenue
    , backlogRunErrorMessage
    ) where

import Application.Helper.Xero
import Application.LeaveAccrual.Backlog
import Application.LeaveAccrual.BacklogSource (BacklogScope (..))
import Application.Xero.Connection (refreshXeroConnectionAccess)
import Control.Concurrent (threadDelay)
import qualified Data.List as List
import qualified Data.Set as Set
import Generated.Types
import IHP.ControllerPrelude

data BacklogRunError
    = BacklogRunNoConnection
    | BacklogRunConfigurationUnavailable
    | BacklogRunConnectionUnavailable
    | BacklogRunXeroFailed
    | BacklogRunNothingSubmitted
    deriving (Eq, Show)

backlogRunErrorMessage :: BacklogRunError -> Text
backlogRunErrorMessage = \case
    BacklogRunNoConnection -> "This venue has no active Xero connection."
    BacklogRunConfigurationUnavailable -> "Xero is not configured for this environment."
    BacklogRunConnectionUnavailable -> "The Xero connection could not be used. It may need to be reconnected by the venue owner."
    BacklogRunXeroFailed -> "Xero could not be read right now. Wait a minute and try again; nothing was changed."
    BacklogRunNothingSubmitted -> "No timesheets have been submitted to Xero for this venue in that range."

runLeaveBacklogForVenue ::
    (?modelContext :: ModelContext) =>
    BacklogScope ->
    IO (Either BacklogRunError BacklogReport)
runLeaveBacklogForVenue scope = do
    connections <-
        query @XeroConnection
            |> filterWhere (#venueId, unpackId scope.scopeVenueId)
            |> filterWhere (#connectionStatus, "active" :: Text)
            |> fetch
    case listToMaybe (List.sortOn (Down . (.connectedAt)) connections) of
        Nothing -> pure (Left BacklogRunNoConnection)
        Just connection ->
            readXeroConfig >>= \case
                Left _ -> pure (Left BacklogRunConfigurationUnavailable)
                Right xeroConfig ->
                    refreshXeroConnectionAccess xeroConfig connection >>= \case
                        Left _ -> pure (Left BacklogRunConnectionUnavailable)
                        Right (refreshedConnection, accessToken) -> do
                            client <- currentXeroPayrollClient
                            bepisIds <- fetchBepisEarningsRateIds scope.scopeVenueId
                            let tenantId = refreshedConnection.tenantId
                                deps =
                                    BacklogDependencies
                                        { fetchTimesheets = \from to -> client.payrollFetchTimesheetsForPeriod accessToken tenantId Nothing from to
                                        , fetchEmployees = client.payrollFetchEmployees accessToken tenantId
                                        , fetchLines = client.payrollFetchTimesheetDetail accessToken tenantId
                                        , pauseBetweenRequests = threadDelay backlogProviderPause
                                        , bepisRateIds = bepisIds
                                        }
                            runLeaveBacklog deps scope >>= \case
                                Left BacklogNoSubmissions -> pure (Left BacklogRunNothingSubmitted)
                                Left (BacklogXeroUnavailable _) -> pure (Left BacklogRunXeroFailed)
                                Right report -> pure (Right report)

-- | Earnings rates Bepis owns for the venue: those mapped to a Bepis pay-item
-- bucket. Anything else on a processed timesheet was added outside Bepis.
fetchBepisEarningsRateIds :: (?modelContext :: ModelContext) => Id Venue -> IO (Set.Set Text)
fetchBepisEarningsRateIds venueId = do
    mappings <- query @XeroEarningsRateMapping |> filterWhere (#venueId, unpackId venueId) |> fetch
    imported <- query @XeroImportedPayItem |> filterWhere (#venueId, unpackId venueId) |> fetch
    pure $
        Set.fromList (mapMaybe (.xeroEarningsRateId) mappings)
            <> Set.fromList (map (.xeroEarningsRateId) imported)
