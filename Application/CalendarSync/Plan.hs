{-# LANGUAGE PackageImports #-}

-- | Decides how a calendar must change. Pure, so every hold, history and
-- repeat-sync rule can be tested without a database or provider.
module Application.CalendarSync.Plan
    ( CalendarChange (..)
    , CalendarPlan (..)
    , ExistingEvent (..)
    , WantedShift (..)
    , calendarEventFingerprint
    , planCalendarChanges
    ) where

import Application.CalendarSync.Provider (CalendarEvent (..))
import qualified "crypton" Crypto.Hash as Hash
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LazyByteString
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import IHP.Prelude

-- | A published shift that belongs in the calendar.
data WantedShift = WantedShift
    { wantedRosterDayId :: !UUID
    , wantedEvent       :: !CalendarEvent
    }
    deriving (Eq, Show)

-- | An event Bepis has already written.
data ExistingEvent = ExistingEvent
    { existingRosterSlotId    :: !UUID
    , existingProviderEventId :: !Text
    , existingFingerprint     :: !Text
    , existingEndsAt          :: !UTCTime
    , existingHeldUntil       :: !(Maybe UTCTime)
    -- ^ Set only while the event's day is Draft and the person still works there.
    }
    deriving (Eq, Show)

data CalendarChange
    = WriteEvent !(Maybe Text) !WantedShift
    | RemoveEvent !ExistingEvent
    deriving (Eq, Show)

data CalendarPlan = CalendarPlan
    { planChanges        :: ![CalendarChange]
    , planNextHoldExpiry :: !(Maybe UTCTime)
    -- ^ When this calendar must be looked at again even if nothing changes.
    }
    deriving (Eq, Show)

planCalendarChanges :: UTCTime -> [WantedShift] -> [ExistingEvent] -> CalendarPlan
planCalendarChanges now wantedShifts existingEvents =
    CalendarPlan
        { planChanges = removals <> writes
        , planNextHoldExpiry = listToMaybe (List.sort (mapMaybe activeHold upcomingEvents))
        }
  where
    wantedSlotIds = Map.fromList [(wanted.wantedEvent.eventRosterSlotId, ()) | wanted <- wantedShifts]
    existingBySlotId = Map.fromList [(existing.existingRosterSlotId, existing) | existing <- existingEvents]
    upcomingEvents = filter (\existing -> existing.existingEndsAt > now) existingEvents

    removals =
        [ RemoveEvent existing
        | existing <- upcomingEvents
        , isNothing (activeHold existing)
        , not (Map.member existing.existingRosterSlotId wantedSlotIds)
        ]
    writes = mapMaybe writeFor (List.sortOn (\wanted -> wanted.wantedEvent.eventStartsAt) wantedShifts)

    writeFor wanted =
        case Map.lookup wanted.wantedEvent.eventRosterSlotId existingBySlotId of
            Nothing -> Just (WriteEvent Nothing wanted)
            Just existing
                | existing.existingFingerprint == calendarEventFingerprint wanted.wantedEvent -> Nothing
                -- A finished shift is history, unless it was moved into the future.
                | existing.existingEndsAt <= now && wanted.wantedEvent.eventEndsAt <= now -> Nothing
                | otherwise -> Just (WriteEvent (Just existing.existingProviderEventId) wanted)

    activeHold existing =
        case existing.existingHeldUntil of
            Just heldUntil | heldUntil > now -> Just heldUntil
            _                                -> Nothing

calendarEventFingerprint :: CalendarEvent -> Text
calendarEventFingerprint event =
    tshow (Hash.hash (LazyByteString.toStrict (Aeson.encode content)) :: Hash.Digest Hash.SHA256)
  where
    content =
        ( event.eventTitle
        , event.eventDescription
        , event.eventStartsAt
        , event.eventEndsAt
        , event.eventTimezone
        )
