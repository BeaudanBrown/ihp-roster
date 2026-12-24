-- | Tells super admins about calendar problems that only an operator can fix.
-- One person withdrawing access, or one connection failing, is never reported.
module Application.CalendarSync.Incident
    ( recordCalendarConnected
    , recordCalendarMisconfiguration
    , recordCalendarSyncFailure
    , recordCalendarSyncSuccess
    ) where

import Application.CalendarSync.Mutations (markCalendarSyncFailing)
import Application.CalendarSync.Provider
import Application.OperationalIncident
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import Generated.Types
import IHP.ControllerPrelude

data CalendarProblem
    = Misconfigured !CalendarMisconfiguration
    | ManySyncsFailing

-- | An operator problem met while connecting or syncing.
recordCalendarMisconfiguration :: (?modelContext :: ModelContext) => UTCTime -> CalendarProviderEnum -> CalendarMisconfiguration -> IO ()
recordCalendarMisconfiguration now provider misconfiguration =
    reconcileProblem now provider True (Misconfigured misconfiguration)

-- | A new connection proves that the credentials and API work.
recordCalendarConnected :: (?modelContext :: ModelContext) => UTCTime -> CalendarProviderEnum -> IO ()
recordCalendarConnected now provider =
    forEach [CalendarCredentialsInvalid, CalendarApiNotEnabled] \misconfiguration ->
        reconcileProblem now provider False (Misconfigured misconfiguration)

recordCalendarSyncFailure :: (?modelContext :: ModelContext) => UTCTime -> CalendarConnection -> CalendarProviderFailure -> IO ()
recordCalendarSyncFailure now connection failure = do
    markCalendarSyncFailing now connection.id
    case failure of
        CalendarApplicationMisconfigured misconfiguration ->
            recordCalendarMisconfiguration now connection.provider misconfiguration
        _ -> do
            failing <- fetchFailingConnections connection.provider
            let prolonged = filter (maybe False (<= addUTCTime (-prolongedFailure) now) . (.syncFailingSince)) failing
            when (length prolonged >= manyConnections) do
                reconcileProblem now connection.provider True ManySyncsFailing

-- | Takes whether the provider was contacted. A sync that found nothing to
-- change says nothing about the provider.
recordCalendarSyncSuccess :: (?modelContext :: ModelContext) => UTCTime -> CalendarConnection -> Bool -> IO ()
recordCalendarSyncSuccess now connection contactedProvider = do
    when contactedProvider (recordCalendarConnected now connection.provider)
    -- Others may still be failing, so one success does not settle these.
    failing <- fetchFailingConnections connection.provider
    when (null failing) do
        forEach [Misconfigured CalendarStoredAccessUnreadable, ManySyncsFailing] (reconcileProblem now connection.provider False)

fetchFailingConnections :: (?modelContext :: ModelContext) => CalendarProviderEnum -> IO [CalendarConnection]
fetchFailingConnections provider =
    query @CalendarConnection
        |> filterWhere (#provider, provider)
        |> filterWhere (#connectionStatus, CalendarConnected)
        |> filterWhereNot (#syncFailingSince, Nothing)
        |> fetch

manyConnections :: Int
manyConnections = 3

prolongedFailure :: NominalDiffTime
prolongedFailure = 30 * 60

reconcileProblem :: (?modelContext :: ModelContext) => UTCTime -> CalendarProviderEnum -> Bool -> CalendarProblem -> IO ()
reconcileProblem now provider isActive problem =
    void $ reconcileOperationalIncident IncidentObservation
        { category
        , scopeKey = "global"
        , stableIdentity = inputValue provider
        , affectedSource = inputValue provider
        , venueId = Nothing
        , observedAt = now
        , isActive
        , severity
        , impactKey = category
        , impactRank = 1
        , symptomCodes = [category | isActive]
        , safeMetadata = Aeson.object ["requiredAction" Aeson..= requiredAction]
        }
  where
    category, requiredAction :: Text
    (category, severity, requiredAction) = case problem of
        Misconfigured CalendarCredentialsInvalid ->
            ("calendar_credentials_invalid", IncidentCritical, "check_calendar_client_credentials")
        Misconfigured CalendarApiNotEnabled ->
            ("calendar_api_not_enabled", IncidentCritical, "enable_calendar_api_in_provider_project")
        Misconfigured CalendarStoredAccessUnreadable ->
            ("calendar_access_unreadable", IncidentCritical, "restore_calendar_token_encryption_key")
        ManySyncsFailing ->
            ("calendar_syncs_failing", IncidentWarning, "check_calendar_provider_status")
