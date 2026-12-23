module Web.Controller.CalendarConnections where

import Application.CalendarSync.Configuration
import Application.CalendarSync.Connection
import Application.Helper.Url (appendQueryParams)
import Network.HTTP.Types.Status (status405)
import qualified Network.Wai as Wai
import Web.Controller.Prelude
import Web.View.Profiles.Calendar (renderCalendarDisconnectConfirmation)

-- | A calendar belongs to the person signed in, so support impersonation never
-- reaches these actions.
instance Controller CalendarConnectionsController where
    beforeAction = bepisBeforeAction BepisAuthenticatedVenueController do
        annotateTelemetryAction
        ensureIsUser
        ensureCurrentVenue
        redirectPermissionDeniedUnless (not currentUserIsImpersonating) "Exit support impersonation before managing a calendar connection."
        ensureStaffSelfServiceAccess

    action currentAction@StartCalendarConnectionAction = runBepis currentAction BepisMutationAction do
        ensureCalendarPost
        withConfiguredProvider \configured ->
            startCalendarConnection GoogleCalendar configured authenticatedCurrentUser.id >>= redirectToUrl

    action currentAction@GoogleCalendarCallbackAction = runBepis currentAction BepisIntegrationAction do
        withConfiguredProvider \configured -> do
            result <-
                completeCalendarConnection
                    GoogleCalendar
                    configured
                    authenticatedCurrentUser.id
                    (paramOrDefault @Text "" "state")
                    (paramOrNothing @Text "code")
            case result of
                Right () -> setSuccessMessage "Google Calendar connected. Your published shifts will appear shortly."
                Left ConnectAttemptExpired -> setErrorMessage "That connection attempt has expired. Connect Google Calendar again."
                Left ConnectDeclined -> setErrorMessage "Google Calendar was not connected because access was not granted."
                Left ConnectAccountHasNoCalendar -> setErrorMessage "That Google account doesn't have Google Calendar. Connect again and choose another account."
                Left ConnectProviderUnavailable -> setErrorMessage "Google Calendar could not be connected right now. Try again shortly."
            redirectToPath profileCalendarPath

    action currentAction@ShowCalendarDisconnectConfirmationAction = runBepis currentAction BepisDialogAction do
        respondHtml renderCalendarDisconnectConfirmation

    action currentAction@DisconnectCalendarAction = runBepis currentAction BepisMutationAction do
        ensureCalendarPost
        withConfiguredProvider \configured -> do
            disconnectCalendar GoogleCalendar configured authenticatedCurrentUser.id >>= \case
                CalendarRemoved -> setSuccessMessage "Google Calendar disconnected and your Bepis shifts calendar removed."
                CalendarLeftBehind -> setSuccessMessage "Google Calendar disconnected. Bepis could not remove the Bepis shifts calendar, so delete it in Google Calendar if it is still there."
                DisconnectProviderUnavailable -> setErrorMessage "Google Calendar could not be reached, so nothing was disconnected. Try again shortly."
            redirectToPath profileCalendarPath

withConfiguredProvider :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => (ConfiguredCalendarProvider -> IO ResponseReceived) -> IO ResponseReceived
withConfiguredProvider continue =
    configuredCalendarProvider GoogleCalendar >>= \case
        Just configured -> continue configured
        Nothing -> do
            setErrorMessage "Google Calendar is not available."
            redirectTo EditProfileAction

profileCalendarPath :: Text
profileCalendarPath = appendQueryParams (pathTo EditProfileAction) [("section", "calendar")]

-- IHP's own method rejection renders a 500 rather than a controlled 405.
ensureCalendarPost :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => IO ()
ensureCalendarPost = unless (Wai.requestMethod ?request == "POST") $
    respondAndExit (Wai.responseLBS status405 [("Allow", "POST"), ("Content-Type", "text/plain")] "Use POST to change a calendar connection.")
