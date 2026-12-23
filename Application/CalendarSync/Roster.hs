-- | Which people's calendars a roster change affects. Call these inside the
-- transaction that makes the change. They never contact a provider.
module Application.CalendarSync.Roster
    ( requestCalendarSyncForRosterDays
    , requestCalendarSyncForStaff
    ) where

import Application.CalendarSync.Job (requestCalendarSyncForUsers)
import Generated.Types
import IHP.ControllerPrelude

-- | For days that were published, returned to Draft or replaced. Includes people
-- whose shift on the day was deleted or given to someone else, because their
-- calendars may still show it.
requestCalendarSyncForRosterDays :: (?modelContext :: ModelContext) => [Id RosterDay] -> IO ()
requestCalendarSyncForRosterDays rosterDayIds = do
    slots <- query @RosterSlot
        |> filterWhereIn (#rosterDayId, map unpackId rosterDayIds)
        |> fetch
    links <- query @CalendarEventLink
        |> filterWhereIn (#rosterDayId, map unpackId rosterDayIds)
        |> fetch
    connections <- query @CalendarConnection
        |> filterWhereIn (#id, nub (map (Id . (.calendarConnectionId)) links))
        |> fetch
    assignedUserIds <- usersForStaff (mapMaybe (.staffId) slots)
    requestCalendarSyncForUsers (nub (assignedUserIds <> map (Id . (.userId)) connections))

requestCalendarSyncForStaff :: (?modelContext :: ModelContext) => [UUID] -> IO ()
requestCalendarSyncForStaff staffIds =
    usersForStaff staffIds >>= requestCalendarSyncForUsers

usersForStaff :: (?modelContext :: ModelContext) => [UUID] -> IO [Id User]
usersForStaff staffIds = do
    staffMembers <- query @Staff |> filterWhereIn (#id, map Id (nub staffIds)) |> fetch
    pure (nub (mapMaybe (fmap Id . (.userId)) staffMembers))
