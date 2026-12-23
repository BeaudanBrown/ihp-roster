-- | Loads what a person's calendar should contain and what Bepis has written.
module Application.CalendarSync.Source
    ( loadCalendarPlan
    ) where

import Application.CalendarSync.Plan
import Application.CalendarSync.Provider (CalendarEvent (..))
import Application.Error.Runtime (ExternalRuntimeCategory (..),
                                  externalRuntimeInvariantFailure)
import Application.VenueTime (melbourneTimeZoneName)
import Application.VenueTime.Model (resolveBoundaryInstant,
                                    storedInstantLocalTime)
import Control.Monad (guard)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Generated.Types
import IHP.ControllerPrelude
import Web.RosterWeeks.Paths (rosterWindowUrl)

loadCalendarPlan :: (?modelContext :: ModelContext) => Text -> UTCTime -> CalendarConnection -> IO CalendarPlan
loadCalendarPlan appBaseUrl now connection = do
    staffMembers <- fetchWorkingStaff (Id connection.userId)
    wantedShifts <- loadWantedShifts appBaseUrl now staffMembers
    existingEvents <- loadExistingEvents (Set.fromList (map (.venueId) staffMembers)) connection
    pure (planCalendarChanges now wantedShifts existingEvents)

-- | Staff records through which this person currently works somewhere. Both the
-- staff record and the venue membership must be active.
fetchWorkingStaff :: (?modelContext :: ModelContext) => Id User -> IO [Staff]
fetchWorkingStaff userId = do
    user <- fetch userId
    if isJust user.deactivatedAt
        then pure []
        else do
            memberships <- query @VenueMembership
                |> filterWhere (#userId, unpackId userId)
                |> filterWhere (#isActive, True)
                |> filterWhere (#archivedAt, Nothing)
                |> fetch
            query @Staff
                |> filterWhere (#userId, Just (unpackId userId))
                |> filterWhere (#isActive, True)
                |> filterWhere (#archivedAt, Nothing)
                |> filterWhereIn (#venueId, map (.venueId) memberships)
                |> fetch

loadWantedShifts :: (?modelContext :: ModelContext) => Text -> UTCTime -> [Staff] -> IO [WantedShift]
loadWantedShifts appBaseUrl now staffMembers = do
    slots <- query @RosterSlot
        |> filterWhereIn (#staffId, map (Just . unpackId . (.id)) staffMembers)
        |> filterWhere (#deletedAt, Nothing)
        |> filterWhereGreaterThan (#endsAt, Just startOfToday)
        |> fetch
    days <- query @RosterDay
        |> filterWhereIn (#id, map (Id . (.rosterDayId)) slots)
        |> filterWhere (#publicationState, Published)
        |> filterWhere (#isClosed, False)
        |> fetch
    venues <- query @Venue |> filterWhereIn (#id, map (Id . (.venueId)) days) |> fetch
    rosterGroups <- query @RosterGroup |> filterWhereIn (#id, map (Id . (.rosterGroupId)) days) |> fetch
    shiftTypes <- query @ShiftType |> filterWhereIn (#id, mapMaybe (fmap Id . (.shiftTypeId)) slots) |> fetch
    let dayById = Map.fromList [(unpackId day.id, day) | day <- days]
    let venueById = Map.fromList [(unpackId venue.id, venue) | venue <- venues]
    let rosterGroupById = Map.fromList [(unpackId rosterGroup.id, rosterGroup) | rosterGroup <- rosterGroups]
    let shiftTypeById = Map.fromList [(unpackId shiftType.id, shiftType) | shiftType <- shiftTypes]
    let wantedShift slot = do
            day <- Map.lookup slot.rosterDayId dayById
            venue <- Map.lookup day.venueId venueById
            rosterGroup <- Map.lookup day.rosterGroupId rosterGroupById
            shiftType <- slot.shiftTypeId >>= (`Map.lookup` shiftTypeById)
            startsAt <- slot.startsAt
            endsAt <- slot.endsAt
            -- Today's shifts are shown even once finished; earlier ones only
            -- while still running.
            guard (startsAt >= startOfToday || endsAt > now)
            pure WantedShift
                { wantedRosterDayId = unpackId day.id
                , wantedEvent = CalendarEvent
                    { eventRosterSlotId = unpackId slot.id
                    , eventTitle = shiftType.name <> " · " <> venue.name
                    , eventDescription =
                        rosterGroup.name
                            <> "\n\nView roster: "
                            <> appBaseUrl
                            <> rosterWindowUrl day.operationalDate rosterGroup.id
                    , eventStartsAt = startsAt
                    , eventEndsAt = endsAt
                    , eventTimezone = slot.timezone
                    }
                }
    pure (mapMaybe wantedShift slots)
  where
    startOfToday =
        either (const (externalRuntimeInvariantFailure PersistedRuntimeInvariant "Calendar sync could not resolve the start of today")) (\instant -> instant) do
            localNow <- storedInstantLocalTime melbourneTimeZoneName now
            resolveBoundaryInstant melbourneTimeZoneName localNow.localDay midnight Nothing

loadExistingEvents :: (?modelContext :: ModelContext) => Set.Set UUID -> CalendarConnection -> IO [ExistingEvent]
loadExistingEvents workingVenueIds connection = do
    links <- query @CalendarEventLink
        |> filterWhere (#calendarConnectionId, unpackId connection.id)
        |> fetch
    days <- query @RosterDay |> filterWhereIn (#id, map (Id . (.rosterDayId)) links) |> fetch
    let dayById = Map.fromList [(unpackId day.id, day) | day <- days]
    -- Leaving a venue ends its holds: those shifts are no longer theirs.
    let heldUntil link = do
            day <- Map.lookup link.rosterDayId dayById
            guard (day.publicationState == Draft && day.venueId `Set.member` workingVenueIds)
            day.calendarHoldUntil
    pure
        [ ExistingEvent
            { existingRosterSlotId = link.rosterSlotId
            , existingProviderEventId = link.providerEventId
            , existingFingerprint = link.contentFingerprint
            , existingEndsAt = link.eventEndsAt
            , existingHeldUntil = heldUntil link
            }
        | link <- links
        ]
