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
import Application.CalendarSync.Incident (recordCalendarConnected,
                                          recordCalendarMisconfiguration)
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
    | ConnectAccountHasNoCalendar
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
                Left failure -> connectFailed failure
                Right grant -> connectWithGrant grant
  where
    connectFailed failure = do
        case failure of
            CalendarApplicationMisconfigured misconfiguration -> do
                now <- getCurrentTime
                recordCalendarMisconfiguration now provider misconfiguration
            _ -> pure ()
        pure (Left (connectProblem failure))

    -- Settle on a calendar before saving anything, so that an account that
    -- cannot hold one is never shown as connected.
    connectWithGrant grant = do
        existing <- fetchLiveConnection provider userId
        chooseCalendar grant.grantClient (existing >>= (.externalCalendarId)) >>= \case
            Left failure -> do
                -- Hand back access that Bepis will not use. Providers withdraw it
                -- for the whole app, so keep it if an existing connection may
                -- depend on it.
                when (isNothing existing || failure == CalendarNotOffered) do
                    void (configured.calendarProvider.revokeAccess grant.grantRefreshToken)
                connectFailed failure
            Right calendarId -> do
                saveConnection provider configured userId existing grant calendarId
                now <- getCurrentTime
                recordCalendarConnected now provider
                pure (Right ())

connectProblem :: CalendarProviderFailure -> ConnectCalendarProblem
connectProblem CalendarAccessRevoked = ConnectDeclined
connectProblem CalendarNotOffered    = ConnectAccountHasNoCalendar
connectProblem _                     = ConnectProviderUnavailable

-- | Keeps the existing calendar unless the person deleted it or has chosen a
-- different account.
chooseCalendar :: CalendarClient -> Maybe Text -> IO (Either CalendarProviderFailure Text)
chooseCalendar client Nothing = client.createCalendar
chooseCalendar client (Just calendarId) =
    client.calendarExists calendarId >>= \case
        Left failure -> pure (Left failure)
        Right True   -> pure (Right calendarId)
        Right False  -> client.createCalendar

saveConnection :: (?modelContext :: ModelContext) => CalendarProviderEnum -> ConfiguredCalendarProvider -> Id User -> Maybe CalendarConnection -> CalendarGrant -> Text -> IO ()
saveConnection provider configured userId existing grant calendarId = do
    encryptedRefreshToken <- encryptCalendarSecret configured.calendarEncryptionKey userId grant.grantRefreshToken
    let connect :: CalendarConnection -> CalendarConnection
        connect connection = connection
            |> set #connectionStatus CalendarConnected
            |> set #encryptedRefreshToken (Just encryptedRefreshToken)
            |> set #externalCalendarId (Just calendarId)
            |> set #syncFailingSince Nothing
    withTransaction do
        case existing of
            Nothing -> void
                ( newRecord @CalendarConnection
                    |> set #userId (unpackId userId)
                    |> set #provider provider
                    |> connect
                    |> createRecord
                )
            Just connection -> do
                when (connection.externalCalendarId /= Just calendarId) (deleteEventLinks connection)
                void (connect connection |> updateRecord)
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
