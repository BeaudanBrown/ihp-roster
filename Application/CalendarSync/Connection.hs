{-# LANGUAGE PackageImports #-}

-- | Connecting and disconnecting one person's calendar.
module Application.CalendarSync.Connection
    ( CalendarConnectionState (..)
    , ConnectCalendarProblem (..)
    , DisconnectCalendarOutcome (..)
    , calendarNeedsReconnection
    , completeCalendarConnection
    , disconnectCalendar
    , fetchCalendarConnectionState
    , startCalendarConnection
    ) where

import Application.CalendarSync.Configuration
import Application.CalendarSync.Job (requestCalendarSyncForUsers)
import Application.CalendarSync.Mutations (consumeCalendarOauthState)
import Application.CalendarSync.Provider
import Application.CalendarSync.TokenCipher
import Control.Monad (void)
import qualified "crypton" Crypto.Hash as Hash
import qualified "crypton" Crypto.Random as Random
import qualified Data.ByteArray as ByteArray
import qualified Data.ByteString.Base64.URL as Base64Url
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import Generated.Types
import IHP.ControllerPrelude

data CalendarConnectionState
    = CalendarNotConnected
    | CalendarIsConnected
    | CalendarNeedsReconnection
    deriving (Eq, Show)

-- | 'Nothing' when this deployment has no credentials for the provider.
fetchCalendarConnectionState :: (?modelContext :: ModelContext) => CalendarProviderEnum -> Id User -> IO (Maybe CalendarConnectionState)
fetchCalendarConnectionState provider userId =
    configuredCalendarProvider provider >>= \case
        Nothing -> pure Nothing
        Just _ -> Just . maybe CalendarNotConnected describe <$> fetchLiveConnection provider userId
  where
    describe connection
        | connection.connectionStatus == CalendarConnected = CalendarIsConnected
        | otherwise = CalendarNeedsReconnection

calendarNeedsReconnection :: (?modelContext :: ModelContext) => Id User -> IO Bool
calendarNeedsReconnection userId =
    (== Just CalendarNeedsReconnection) <$> fetchCalendarConnectionState GoogleCalendar userId

fetchLiveConnection :: (?modelContext :: ModelContext) => CalendarProviderEnum -> Id User -> IO (Maybe CalendarConnection)
fetchLiveConnection provider userId =
    query @CalendarConnection
        |> filterWhere (#userId, unpackId userId)
        |> filterWhere (#provider, provider)
        |> filterWhere (#disconnectedAt, Nothing)
        |> fetchOneOrNothing

-- | Returns the provider page to send the person to.
startCalendarConnection :: (?modelContext :: ModelContext) => CalendarProviderEnum -> ConfiguredCalendarProvider -> Id User -> IO Text
startCalendarConnection provider configured userId = do
    now <- getCurrentTime
    stateToken <- randomToken
    codeVerifier <- randomToken
    encryptedCodeVerifier <- encryptCalendarSecret configured.calendarEncryptionKey userId codeVerifier
    withTransaction do
        earlierAttempts <- query @CalendarOauthState |> filterWhere (#userId, unpackId userId) |> fetch
        deleteRecords earlierAttempts
        void
            ( newRecord @CalendarOauthState
                |> set #userId (unpackId userId)
                |> set #provider provider
                |> set #stateDigest (stateDigestFor stateToken)
                |> set #encryptedCodeVerifier encryptedCodeVerifier
                |> set #expiresAt (addUTCTime (15 * 60) now)
                |> createRecord
            )
    pure (configured.calendarProvider.authorizationUrl stateToken (codeChallengeFor codeVerifier))

data ConnectCalendarProblem
    = ConnectAttemptExpired
    | ConnectDeclined
    | ConnectProviderUnavailable
    deriving (Eq, Show)

-- | Takes the state and authorisation code from the provider's redirect. A
-- missing code means the person declined.
completeCalendarConnection :: (?modelContext :: ModelContext) => CalendarProviderEnum -> ConfiguredCalendarProvider -> Id User -> Text -> Maybe Text -> IO (Either ConnectCalendarProblem ())
completeCalendarConnection provider configured userId stateToken maybeCode = do
    now <- getCurrentTime
    encryptedCodeVerifier <- consumeCalendarOauthState now userId provider (stateDigestFor stateToken)
    case (encryptedCodeVerifier >>= decryptCalendarSecret configured.calendarEncryptionKey userId, maybeCode) of
        (Nothing, _) -> pure (Left ConnectAttemptExpired)
        (Just _, Nothing) -> pure (Left ConnectDeclined)
        (Just codeVerifier, Just code) ->
            configured.calendarProvider.exchangeCode code codeVerifier >>= \case
                Left CalendarAccessRevoked -> pure (Left ConnectDeclined)
                Left _ -> pure (Left ConnectProviderUnavailable)
                Right grant -> Right <$> saveConnection provider configured userId grant

saveConnection :: (?modelContext :: ModelContext) => CalendarProviderEnum -> ConfiguredCalendarProvider -> Id User -> CalendarGrant -> IO ()
saveConnection provider configured userId grant = do
    encryptedRefreshToken <- encryptCalendarSecret configured.calendarEncryptionKey userId grant.grantRefreshToken
    existing <- fetchLiveConnection provider userId
    -- The person may have deleted the calendar or chosen a different account.
    calendarIsGone <- case existing >>= (.externalCalendarId) of
        Nothing         -> pure False
        Just calendarId -> (== Right False) <$> grant.grantClient.calendarExists calendarId
    withTransaction do
        case existing of
            Nothing -> void
                ( newRecord @CalendarConnection
                    |> set #userId (unpackId userId)
                    |> set #provider provider
                    |> set #encryptedRefreshToken (Just encryptedRefreshToken)
                    |> createRecord
                )
            Just connection -> do
                when calendarIsGone do
                    deleteEventLinks connection
                    void (connection |> set #externalCalendarId Nothing |> updateRecord)
                void
                    ( connection
                        |> set #connectionStatus CalendarConnected
                        |> set #encryptedRefreshToken (Just encryptedRefreshToken)
                        |> updateRecord
                    )
        requestCalendarSyncForUsers [userId]

data DisconnectCalendarOutcome
    = CalendarRemoved
    | CalendarLeftBehind
    -- ^ Disconnected, but the provider would not let Bepis remove the calendar.
    | DisconnectProviderUnavailable
    -- ^ Still connected, so that the person can try again.
    deriving (Eq, Show)

disconnectCalendar :: (?modelContext :: ModelContext) => CalendarProviderEnum -> ConfiguredCalendarProvider -> Id User -> IO DisconnectCalendarOutcome
disconnectCalendar provider configured userId =
    fetchLiveConnection provider userId >>= \case
        Nothing -> pure CalendarRemoved
        Just connection ->
            removeCalendar connection >>= \case
                Left (CalendarRetryLater _) -> pure DisconnectProviderUnavailable
                removal -> do
                    forEach (connection.encryptedRefreshToken >>= decryptCalendarSecret configured.calendarEncryptionKey userId) \refreshToken ->
                        void (configured.calendarProvider.revokeAccess refreshToken)
                    now <- getCurrentTime
                    withTransaction do
                        deleteEventLinks connection
                        void
                            ( connection
                                |> set #connectionStatus CalendarDisconnected
                                |> set #disconnectedAt (Just now)
                                |> set #encryptedRefreshToken Nothing
                                |> set #externalCalendarId Nothing
                                |> updateRecord
                            )
                    pure (either (const CalendarLeftBehind) (const CalendarRemoved) removal)
  where
    removeCalendar connection =
        case connection.externalCalendarId of
            Nothing -> pure (Right ())
            Just calendarId ->
                openConnectionClient connection >>= \case
                    Left failure -> pure (Left failure)
                    Right client -> client.deleteCalendar calendarId

deleteEventLinks :: (?modelContext :: ModelContext) => CalendarConnection -> IO ()
deleteEventLinks connection = do
    links <- query @CalendarEventLink |> filterWhere (#calendarConnectionId, unpackId connection.id) |> fetch
    deleteRecords links

-- | 43 URL-safe characters, as PKCE requires.
randomToken :: IO Text
randomToken = encodeUrlSafe <$> Random.getRandomBytes 32

codeChallengeFor :: Text -> Text
codeChallengeFor codeVerifier = encodeUrlSafe (ByteArray.convert (sha256 codeVerifier))

stateDigestFor :: Text -> Text
stateDigestFor = tshow . sha256

sha256 :: Text -> Hash.Digest Hash.SHA256
sha256 = Hash.hash . TextEncoding.encodeUtf8

encodeUrlSafe :: ByteString -> Text
encodeUrlSafe = Text.dropWhileEnd (== '=') . TextEncoding.decodeUtf8 . Base64Url.encode
