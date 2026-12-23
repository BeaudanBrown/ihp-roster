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
        , staffProfileSectionBody = [hsx|<div class="app-form-width">{renderCalendarState state}</div>|]
        }

renderCalendarState :: CalendarConnectionState -> Html
renderCalendarState CalendarNotConnected = [hsx|
    <p>See your published shifts in Google Calendar. Bepis adds a separate "Bepis shifts" calendar and keeps it up to date.</p>
    <p class="app-muted">Bepis cannot see your other calendars or events, and your managers cannot see whether you have connected.</p>
    {renderConnectForm "btn btn-primary" "Connect Google Calendar"}
|]
renderCalendarState CalendarIsConnected = [hsx|
    <p>{renderAppStatusBadge AppStatusSuccess "Connected"}</p>
    <p>Your published shifts are kept up to date in your "Bepis shifts" calendar. Changes you make there do not change your roster, and Bepis may overwrite them.</p>
    {renderDisconnect}
|]
renderCalendarState CalendarNeedsReconnection = [hsx|
    <p>{renderAppStatusBadge AppStatusWarning "Needs reconnecting"}</p>
    <p>Bepis can no longer update your calendar, so the shifts in it may be out of date. This happens if you remove Bepis's access or delete the "Bepis shifts" calendar.</p>
    {renderConnectForm "btn btn-warning" "Reconnect Google Calendar"}
    {renderDisconnect}
|]

renderConnectForm :: Text -> Text -> Html
renderConnectForm buttonClass label = [hsx|
    <form method="POST" action={StartCalendarConnectionAction}>
        <button class={buttonClass} type="submit">{label}</button>
    </form>
|]

renderDisconnect :: Html
renderDisconnect = [hsx|
    <details class="mt-3">
        <summary>Disconnect Google Calendar</summary>
        <p class="mt-2">This deletes your "Bepis shifts" calendar from Google, including past shifts. Your roster in Bepis is not affected.</p>
        <form method="POST" action={DisconnectCalendarAction}>
            <button class="btn btn-outline-danger" type="submit">Disconnect and delete calendar</button>
        </form>
    </details>
|]
