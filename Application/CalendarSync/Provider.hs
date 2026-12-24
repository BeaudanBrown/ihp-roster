-- | The provider boundary for calendar sync. Nothing here, or in the modules
-- that use it, may mention one provider's identifiers, payloads or errors.
module Application.CalendarSync.Provider
    ( CalendarClient (..)
    , CalendarEvent (..)
    , CalendarGrant (..)
    , CalendarProvider (..)
    , CalendarMisconfiguration (..)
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

-- | How a person grants, uses and withdraws access.
data CalendarProvider = CalendarProvider
    { authorizationUrl :: !(Text -> Text -> Text)
    -- ^ Takes the state token and the PKCE S256 code challenge.
    , exchangeCode     :: !(Text -> Text -> IO (Either CalendarProviderFailure CalendarGrant))
    -- ^ Takes the authorisation code and PKCE code verifier. Fails unless every
    -- permission Bepis needs was granted.
    , openClient       :: !(Text -> IO (Either CalendarProviderFailure CalendarClient))
    -- ^ Takes a refresh token.
    , revokeAccess     :: !(Text -> IO (Either CalendarProviderFailure ()))
    -- ^ Takes a refresh token. Succeeds when access was already withdrawn.
    }

data CalendarGrant = CalendarGrant
    { grantRefreshToken :: !Text
    , grantClient       :: !CalendarClient
    }

-- | Operations already authorised for one connection.
data CalendarClient = CalendarClient
    { createCalendar :: !(IO (Either CalendarProviderFailure Text))
    -- ^ Returns the provider's calendar ID.
    , calendarExists :: !(Text -> IO (Either CalendarProviderFailure Bool))
    , deleteCalendar :: !(Text -> IO (Either CalendarProviderFailure ()))
    -- ^ Succeeds when the calendar is already gone.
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
    | CalendarNotOffered
    -- ^ The account itself has no calendar service.
    | CalendarApplicationMisconfigured !CalendarMisconfiguration
    | CalendarRequestRejected
    deriving (Eq, Show)

-- | Problems that an operator must fix and that affect everyone.
data CalendarMisconfiguration
    = CalendarCredentialsInvalid
    -- ^ The deployment's client credentials are missing or were rejected.
    | CalendarApiNotEnabled
    | CalendarStoredAccessUnreadable
    -- ^ The encryption key no longer matches what was stored.
    deriving (Eq, Show)
