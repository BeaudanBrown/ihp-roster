module Web.View.Profiles.Calendar
    ( profileCalendarAccordionSection
    ) where

import Application.CalendarSync.Connection (CalendarConnectionState (..))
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
            (renderAppStatusBadge AppStatusSuccess "Connected", renderDisconnectForm)
        CalendarNeedsReconnection ->
            (renderAppStatusBadge AppStatusWarning "Needs reconnecting", renderConnectForm "Reconnect")

renderConnectForm :: Text -> Html
renderConnectForm label = [hsx|
    <form method="POST" action={StartCalendarConnectionAction}>
        <button class="btn btn-primary" type="submit">{label}</button>
    </form>
|]

renderDisconnectForm :: Html
renderDisconnectForm = [hsx|
    <form method="POST" action={DisconnectCalendarAction}>
        <button class="btn btn-outline-danger" type="submit">Disconnect</button>
    </form>
|]
