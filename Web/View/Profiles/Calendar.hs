{-# LANGUAGE TypeApplications #-}

module Web.View.Profiles.Calendar
    ( profileCalendarAccordionSection
    , renderCalendarDisconnectConfirmation
    ) where

import Application.CalendarSync.Connection (CalendarConnectionState (..))
import Application.Helper.FrontendContract.AppShell (OpenCalendarDisconnectConfirmationDialog)
import Application.Helper.FrontendContract.AppShell.Runtime (appShellActionByMarker,
                                                             defaultAppShellActionRoute,
                                                             renderAppShellActionForm)
import Application.Helper.View.Overlay
import Web.View.Prelude
import Web.View.StaffProfileSections (StaffProfileAccordionSection (..))

profileCalendarAccordionSection :: CalendarConnectionState -> StaffProfileAccordionSection
profileCalendarAccordionSection state =
    StaffProfileAccordionSection
        { staffProfileSectionKey = "calendar"
        , staffProfileSectionId = "profile-calendar"
        , staffProfileSectionTitle = "Google Calendar"
        , staffProfileSectionWarning = Just ("profile-calendar-warning", if state == CalendarNeedsReconnection then Just "Google Calendar needs reconnecting" else Nothing)
        , staffProfileSectionBody = renderCalendarState state
        }

renderCalendarState :: CalendarConnectionState -> Html
renderCalendarState state = [hsx|
    <p>Automatically adds your Bepis shifts to Google Calendar.</p>
    <p>Status: {status}</p>
    {button}
|]
  where
    (status, button) = case state of
        CalendarNotConnected ->
            (renderAppStatusBadge AppStatusNeutral "Not connected", renderConnectForm "Connect")
        CalendarIsConnected ->
            (renderAppStatusBadge AppStatusSuccess "Connected", renderDisconnectLauncher)
        CalendarNeedsReconnection ->
            (renderAppStatusBadge AppStatusWarning "Needs reconnecting", renderConnectForm "Reconnect")

renderConnectForm :: Text -> Html
renderConnectForm label = [hsx|
    <form method="POST" action={StartCalendarConnectionAction}>
        <button class="btn btn-primary" type="submit">{label}</button>
    </form>
|]

renderDisconnectLauncher :: Html
renderDisconnectLauncher =
    renderAppShellActionForm
        (appShellActionByMarker @OpenCalendarDisconnectConfirmationDialog)
        (defaultAppShellActionRoute (pathTo ShowCalendarDisconnectConfirmationAction))
        [hsx|<button class="btn btn-outline-danger" type="submit">Disconnect</button>|]

renderCalendarDisconnectConfirmation :: Html
renderCalendarDisconnectConfirmation =
    renderConfirmationDialog
        (defaultConfirmationDialogConfig
            "Disconnect Google Calendar?"
            [hsx|<p class="mb-0">This deletes your "Bepis shifts" calendar from Google, including past shifts.</p>|]
            formId
            [hsx|<form id={formId} method="POST" action={DisconnectCalendarAction}></form>|])
            { confirmationDialogApproveLabel = "Disconnect"
            , confirmationDialogApproveTone = ConfirmationDanger
            , confirmationDialogLoadingLabel = "Disconnecting…"
            }
  where
    formId :: Text
    formId = "disconnect-calendar-form"
