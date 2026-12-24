-- | Which calendar providers this deployment can use.
module Application.CalendarSync.Configuration
    ( ConfiguredCalendarProvider (..)
    , configuredCalendarProvider
    , openConnectionClient
    , withCalendarProviderForTest
    ) where

import Application.CalendarSync.Google
import Application.CalendarSync.Provider
import Application.CalendarSync.TokenCipher (decryptCalendarSecret)
import qualified Control.Exception as Exception
import qualified Data.IORef as IORef
import qualified Data.Text as Text
import Generated.Types
import IHP.ModelSupport.Types (Id' (Id))
import IHP.Prelude
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

data ConfiguredCalendarProvider = ConfiguredCalendarProvider
    { calendarProvider      :: !CalendarProvider
    , calendarEncryptionKey :: !Text
    }

-- | 'Nothing' hides the feature.
configuredCalendarProvider :: CalendarProviderEnum -> IO (Maybe ConfiguredCalendarProvider)
configuredCalendarProvider GoogleCalendar =
    IORef.readIORef providerOverrideRef >>= \case
        Just override -> pure (Just override)
        Nothing -> do
            clientId <- setting "GOOGLE_CALENDAR_CLIENT_ID"
            clientSecret <- setting "GOOGLE_CALENDAR_CLIENT_SECRET"
            redirectUri <- setting "GOOGLE_CALENDAR_REDIRECT_URI"
            encryptionKey <- setting "GOOGLE_CALENDAR_TOKEN_ENCRYPTION_KEY"
            pure do
                config <- GoogleCalendarConfig <$> clientId <*> clientSecret <*> redirectUri
                ConfiguredCalendarProvider (googleCalendarProvider sendGoogleRequest config) <$> encryptionKey
  where
    setting name = do
        value <- lookupEnv name
        pure case Text.strip . cs <$> value of
            Just present | not (Text.null present) -> Just present
            _                                      -> Nothing

openConnectionClient :: CalendarConnection -> IO (Either CalendarProviderFailure CalendarClient)
openConnectionClient connection =
    configuredCalendarProvider connection.provider >>= \case
        Nothing -> pure (Left (CalendarApplicationMisconfigured CalendarCredentialsInvalid))
        Just configured ->
            case connection.encryptedRefreshToken >>= decryptCalendarSecret configured.calendarEncryptionKey (Id connection.userId) of
                Nothing           -> pure (Left (CalendarApplicationMisconfigured CalendarStoredAccessUnreadable))
                Just refreshToken -> configured.calendarProvider.openClient refreshToken

providerOverrideRef :: IORef.IORef (Maybe ConfiguredCalendarProvider)
providerOverrideRef = unsafePerformIO (IORef.newIORef Nothing)
{-# NOINLINE providerOverrideRef #-}

withCalendarProviderForTest :: ConfiguredCalendarProvider -> IO value -> IO value
withCalendarProviderForTest configured action =
    Exception.bracket
        (IORef.atomicModifyIORef' providerOverrideRef (\old -> (Just configured, old)))
        (IORef.writeIORef providerOverrideRef)
        (const action)
