-- | The provider boundary for calendar sync. Nothing here, or in the modules
-- that use it, may mention one provider's identifiers, payloads or errors.
module Application.CalendarSync.Provider
    ( CalendarClient (..)
    , CalendarEvent (..)
    , CalendarProviderFailure (..)
    ) where

import IHP.Prelude

data CalendarEvent = CalendarEvent
    { eventRosterSlotId :: !UUID
    , eventTitle        :: !Text
    , eventDescription  :: !Text
    , eventStartsAt     :: !UTCTime
    , eventEndsAt       :: !UTCTime
    , eventTimezone     :: !Text
    }
    deriving (Eq, Show)

-- | Operations already authorised for one connection.
data CalendarClient = CalendarClient
    { createCalendar :: !(IO (Either CalendarProviderFailure Text))
    -- ^ Returns the provider's calendar ID.
    , upsertEvent    :: !(Text -> Maybe Text -> CalendarEvent -> IO (Either CalendarProviderFailure Text))
    -- ^ Takes the calendar ID, any known event ID and the content; returns the
    -- event ID. Repeating a create for the same roster slot must not duplicate
    -- the event, and a known event the person deleted must be restored.
    , deleteEvent    :: !(Text -> Text -> IO (Either CalendarProviderFailure ()))
    -- ^ Succeeds when the event is already gone.
    }

-- | The only failures an adapter may report. None carries provider text.
data CalendarProviderFailure
    = CalendarRetryLater !(Maybe NominalDiffTime)
    | CalendarAccessRevoked
    | CalendarMissing
    | CalendarApplicationMisconfigured
    | CalendarRequestRejected
    deriving (Eq, Show)
