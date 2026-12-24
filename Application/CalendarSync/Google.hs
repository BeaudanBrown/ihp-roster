-- | Google Calendar adapter. Provider text never leaves this module: every
-- response becomes a value or a 'CalendarProviderFailure'.
module Application.CalendarSync.Google
    ( GoogleBody (..)
    , GoogleCalendarConfig (..)
    , GoogleRequest (..)
    , GoogleResponse (..)
    , googleCalendarProvider
    , sendGoogleRequest
    ) where

import Application.CalendarSync.Provider
import Application.Helper.Telemetry (addTelemetryAttributes,
                                     withProviderTelemetrySpan)
import Application.Helper.Telemetry.Semantic (httpStatusClass,
                                              telemetryHttpMethod)
import qualified Control.Exception as Exception
import qualified Control.Exception.Safe as SafeException
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as AesonTypes
import qualified Data.ByteString.Lazy as LazyByteString
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.UUID as UUID
import IHP.Prelude
import qualified Network.HTTP.Client as HttpClient
import Network.HTTP.Simple
import Network.HTTP.Types.Header (hRetryAfter)
import qualified Network.HTTP.Types.URI as URI
import OpenTelemetry.Attributes (toAttribute)
import Text.Read (readMaybe)

data GoogleCalendarConfig = GoogleCalendarConfig
    { googleClientId     :: !Text
    , googleClientSecret :: !Text
    , googleRedirectUri  :: !Text
    }

data GoogleRequest = GoogleRequest
    { googleOperation   :: !Text
    -- ^ A fixed name for telemetry, never an identifier.
    , googleMethod      :: !ByteString
    , googleUrl         :: !Text
    , googleAccessToken :: !(Maybe Text)
    , googleBody        :: !GoogleBody
    }

data GoogleBody
    = GoogleNoBody
    | GoogleJson !Aeson.Value
    | GoogleForm ![(ByteString, ByteString)]

data GoogleResponse = GoogleResponse
    { googleStatus     :: !Int
    , googleRetryAfter :: !(Maybe NominalDiffTime)
    , googleContent    :: !LazyByteString.ByteString
    }

-- | Lets Bepis manage only calendars it creates itself.
calendarScope :: Text
calendarScope = "https://www.googleapis.com/auth/calendar.app.created"

calendarsUrl :: Text
calendarsUrl = "https://www.googleapis.com/calendar/v3/calendars"

-- | The transport returns 'Nothing' when no response arrived.
googleCalendarProvider :: (GoogleRequest -> IO (Maybe GoogleResponse)) -> GoogleCalendarConfig -> CalendarProvider
googleCalendarProvider send config = CalendarProvider
    { authorizationUrl = googleAuthorizationUrl config
    , exchangeCode = \code codeVerifier -> do
        response <- requestToken
            [ ("grant_type", "authorization_code")
            , ("code", TextEncoding.encodeUtf8 code)
            , ("code_verifier", TextEncoding.encodeUtf8 codeVerifier)
            , ("redirect_uri", TextEncoding.encodeUtf8 config.googleRedirectUri)
            ]
        pure do
            token <- response
            refreshToken <- maybe (Left CalendarRequestRejected) Right token.tokenRefresh
            unless (calendarScope `elem` Text.words token.tokenScope) (Left CalendarAccessRevoked)
            Right (CalendarGrant refreshToken (googleClient send token.tokenAccess))
    , openClient = \refreshToken ->
        fmap (googleClient send . (.tokenAccess)) <$> requestToken
            [ ("grant_type", "refresh_token")
            , ("refresh_token", TextEncoding.encodeUtf8 refreshToken)
            ]
    , revokeAccess = \refreshToken -> do
        response <- send (GoogleRequest "revoke" "POST" "https://oauth2.googleapis.com/revoke" Nothing (GoogleForm [("token", TextEncoding.encodeUtf8 refreshToken)]))
        pure case response of
            Just accepted | succeeded accepted                       -> Right ()
            Just refused | oauthError refused == Just "invalid_token" -> Right ()
            Just refused                                             -> Left (tokenFailure refused)
            Nothing                                                  -> Left (CalendarRetryLater Nothing)
    }
  where
    requestToken :: [(ByteString, ByteString)] -> IO (Either CalendarProviderFailure GoogleToken)
    requestToken grant = do
        response <- send (GoogleRequest "token" "POST" "https://oauth2.googleapis.com/token" Nothing (GoogleForm (credentials <> grant)))
        pure case response of
            Nothing -> Left (CalendarRetryLater Nothing)
            Just accepted | succeeded accepted -> maybe (Left (CalendarRetryLater Nothing)) Right (Aeson.decode accepted.googleContent)
            Just refused -> Left (tokenFailure refused)
    credentials =
        [ ("client_id", TextEncoding.encodeUtf8 config.googleClientId)
        , ("client_secret", TextEncoding.encodeUtf8 config.googleClientSecret)
        ]

googleAuthorizationUrl :: GoogleCalendarConfig -> Text -> Text -> Text
googleAuthorizationUrl config stateToken codeChallenge =
    "https://accounts.google.com/o/oauth2/v2/auth"
        <> TextEncoding.decodeUtf8
            ( URI.renderSimpleQuery
                True
                [ ("response_type", "code")
                , ("client_id", TextEncoding.encodeUtf8 config.googleClientId)
                , ("redirect_uri", TextEncoding.encodeUtf8 config.googleRedirectUri)
                , ("scope", TextEncoding.encodeUtf8 calendarScope)
                , ("state", TextEncoding.encodeUtf8 stateToken)
                , ("code_challenge", TextEncoding.encodeUtf8 codeChallenge)
                , ("code_challenge_method", "S256")
                , ("access_type", "offline")
                -- Google returns a refresh token on reconnection only if it asks
                -- for consent again. Choosing the account avoids silently using
                -- whichever one the browser is signed in to.
                , ("prompt", "consent select_account")
                ]
            )

data GoogleToken = GoogleToken
    { tokenAccess  :: !Text
    , tokenRefresh :: !(Maybe Text)
    , tokenScope   :: !Text
    }

instance Aeson.FromJSON GoogleToken where
    parseJSON = Aeson.withObject "GoogleToken" \object ->
        GoogleToken
            <$> object Aeson..: "access_token"
            <*> object Aeson..:? "refresh_token"
            <*> object Aeson..:? "scope" Aeson..!= ""

-- | Calendar API outcomes that mean different things to different operations.
data ApiFailure
    = ApiNotFound
    | ApiAlreadyExists
    | ApiFailed !CalendarProviderFailure

googleClient :: (GoogleRequest -> IO (Maybe GoogleResponse)) -> Text -> CalendarClient
googleClient send accessToken = CalendarClient
    { createCalendar =
        either (Left . plainFailure) identifierFrom
            <$> call "calendar_create" "POST" calendarsUrl (GoogleJson (Aeson.object ["summary" Aeson..= ("Bepis shifts" :: Text), "timeZone" Aeson..= ("Australia/Melbourne" :: Text)]))
    , calendarExists = \calendarId ->
        call "calendar_get" "GET" (calendarUrl calendarId) GoogleNoBody >>= pure . \case
            Right _          -> Right True
            Left ApiNotFound -> Right False
            Left failure     -> Left (plainFailure failure)
    , deleteCalendar = \calendarId -> goneIsFine <$> call "calendar_delete" "DELETE" (calendarUrl calendarId) GoogleNoBody
    , upsertEvent = \calendarId knownEventId event -> do
        let ownEventId = Text.replace "-" "" (UUID.toText event.eventRosterSlotId)
        let update eventId = call "event_update" "PUT" (eventUrl calendarId eventId) (GoogleJson (eventBody event []))
        let insert eventIdField = call "event_insert" "POST" (calendarUrl calendarId <> "/events") (GoogleJson (eventBody event eventIdField))
        let insertOwn = insert ["id" Aeson..= ownEventId]
        -- Google may keep a deleted event's ID reserved without letting it be
        -- restored. A new ID is then the only way to show the shift.
        let insertAnew = insert []
        written <- case knownEventId of
            Just eventId -> update eventId >>= \case
                Left ApiNotFound -> insertOwn >>= \case
                    Left ApiAlreadyExists -> insertAnew
                    outcome               -> pure outcome
                outcome -> pure outcome
            Nothing -> insertOwn >>= \case
                Left ApiAlreadyExists -> update ownEventId >>= \case
                    Left ApiNotFound -> insertAnew
                    outcome          -> pure outcome
                outcome -> pure outcome
        pure case written of
            Right response   -> identifierFrom response
            -- An insert can only miss the calendar itself.
            Left ApiNotFound -> Left CalendarMissing
            Left failure     -> Left (plainFailure failure)
    , deleteEvent = \calendarId eventId -> goneIsFine <$> call "event_delete" "DELETE" (eventUrl calendarId eventId) GoogleNoBody
    }
  where
    call operation method url body = do
        response <- send (GoogleRequest operation method url (Just accessToken) body)
        pure (maybe (Left (ApiFailed (CalendarRetryLater Nothing))) classifyApiResponse response)
    calendarUrl calendarId = calendarsUrl <> "/" <> pathSegment calendarId
    eventUrl calendarId eventId = calendarUrl calendarId <> "/events/" <> pathSegment eventId
    pathSegment = TextEncoding.decodeUtf8 . URI.urlEncode True . TextEncoding.encodeUtf8

    goneIsFine = \case
        Right _          -> Right ()
        Left ApiNotFound -> Right ()
        Left failure     -> Left (plainFailure failure)
    plainFailure = \case
        ApiFailed failure -> failure
        ApiNotFound       -> CalendarRequestRejected
        ApiAlreadyExists  -> CalendarRequestRejected
    identifierFrom response =
        maybe (Left (CalendarRetryLater Nothing)) Right (Aeson.decode response.googleContent >>= AesonTypes.parseMaybe (Aeson.withObject "Resource" (Aeson..: "id")))

eventBody :: CalendarEvent -> [AesonTypes.Pair] -> Aeson.Value
eventBody event extraFields =
    Aeson.object
        ( extraFields
            <> [ "summary" Aeson..= event.eventTitle
               , "description" Aeson..= event.eventDescription
               , "start" Aeson..= boundary event.eventStartsAt
               , "end" Aeson..= boundary event.eventEndsAt
               -- Restores an event the person deleted.
               , "status" Aeson..= ("confirmed" :: Text)
               , "reminders" Aeson..= Aeson.object ["useDefault" Aeson..= True]
               ]
        )
  where
    boundary instant = Aeson.object ["dateTime" Aeson..= instant, "timeZone" Aeson..= event.eventTimezone]

classifyApiResponse :: GoogleResponse -> Either ApiFailure GoogleResponse
classifyApiResponse response
    | succeeded response = Right response
    | response.googleStatus `elem` [404, 410] = Left ApiNotFound
    | response.googleStatus == 409 = Left ApiAlreadyExists
    -- The access token is always new, so this is not mere expiry.
    | response.googleStatus == 401 = Left (ApiFailed CalendarAccessRevoked)
    | isTemporary response || any (`elem` ["rateLimitExceeded", "userRateLimitExceeded", "quotaExceeded"]) reasons = Left (ApiFailed (CalendarRetryLater response.googleRetryAfter))
    | any (`elem` ["accessNotConfigured", "SERVICE_DISABLED"]) reasons = Left (ApiFailed (CalendarApplicationMisconfigured CalendarApiNotEnabled))
    | "insufficientPermissions" `elem` reasons = Left (ApiFailed CalendarAccessRevoked)
    | "notACalendarUser" `elem` reasons = Left (ApiFailed CalendarNotOffered)
    | otherwise = Left (ApiFailed CalendarRequestRejected)
  where
    reasons :: [Text]
    reasons = fromMaybe [] (Aeson.decode response.googleContent >>= AesonTypes.parseMaybe parseReasons)
    parseReasons = Aeson.withObject "Response" \object -> do
        failure <- object Aeson..: "error"
        entries <- failure Aeson..: "errors"
        forM entries (Aeson..: "reason")

tokenFailure :: GoogleResponse -> CalendarProviderFailure
tokenFailure response
    | isTemporary response = CalendarRetryLater response.googleRetryAfter
    | otherwise = case oauthError response of
        Just "invalid_grant"         -> CalendarAccessRevoked
        Just "admin_policy_enforced" -> CalendarAccessRevoked
        Just problem | problem `elem` ["invalid_client", "unauthorized_client", "deleted_client", "disabled_client", "redirect_uri_mismatch"] -> CalendarApplicationMisconfigured CalendarCredentialsInvalid
        _                            -> CalendarRequestRejected

oauthError :: GoogleResponse -> Maybe Text
oauthError response = Aeson.decode response.googleContent >>= AesonTypes.parseMaybe (Aeson.withObject "OAuthError" (Aeson..: "error"))

succeeded :: GoogleResponse -> Bool
succeeded response = response.googleStatus >= 200 && response.googleStatus < 300

isTemporary :: GoogleResponse -> Bool
isTemporary response = response.googleStatus `elem` [408, 429] || response.googleStatus >= 500

sendGoogleRequest :: GoogleRequest -> IO (Maybe GoogleResponse)
sendGoogleRequest googleRequest =
    withProviderTelemetrySpan "google_calendar" googleRequest.googleOperation (telemetryHttpMethod googleRequest.googleMethod) isJust $
        Exception.try exchange >>= \case
            Right response -> pure (Just response)
            Left exception
                | SafeException.isAsyncException exception -> Exception.throwIO (exception :: Exception.SomeException)
                | otherwise -> pure Nothing
  where
    exchange = do
        request <- parseRequest (cs googleRequest.googleUrl)
        response <- httpLBS (prepare request)
        let status = getResponseStatusCode response
        addTelemetryAttributes
            [ ("http.response.status_code", toAttribute status)
            , ("bepis.provider.status_class", toAttribute (httpStatusClass status))
            ]
        pure GoogleResponse
            { googleStatus = status
            , googleRetryAfter = fromInteger <$> (listToMaybe (getResponseHeader hRetryAfter response) >>= readMaybe . cs)
            , googleContent = getResponseBody response
            }
    prepare request =
        request { HttpClient.responseTimeout = HttpClient.responseTimeoutMicro 15_000_000 }
            |> setRequestMethod googleRequest.googleMethod
            |> maybe (\unchanged -> unchanged) (\token -> setRequestHeader "Authorization" ["Bearer " <> TextEncoding.encodeUtf8 token]) googleRequest.googleAccessToken
            |> case googleRequest.googleBody of
                GoogleNoBody    -> \unchanged -> unchanged
                GoogleJson body -> setRequestBodyJSON body
                GoogleForm body -> setRequestBodyURLEncoded body
