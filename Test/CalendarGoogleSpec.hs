module Test.CalendarGoogleSpec where

import Application.CalendarSync.Google
import Application.CalendarSync.Provider
import Application.CalendarSync.TokenCipher
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LazyByteString
import Data.Either (isRight)
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import Generated.Types
import IHP.ModelSupport (Id' (..))
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests = describe "Google Calendar adapter" do
    describe "authorisation" do
        it "asks only for calendars Bepis creates, with PKCE and offline access" do
            let url = (googleCalendarProvider (\_ -> pure Nothing) config).authorizationUrl "state-1" "challenge-1"
            forEach
                [ "https://accounts.google.com/o/oauth2/v2/auth?"
                , "scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Fcalendar.app.created&"
                , "state=state-1"
                , "code_challenge=challenge-1&code_challenge_method=S256"
                , "access_type=offline"
                , "prompt=consent%20select_account"
                ]
                \expected -> url `shouldSatisfy` Text.isInfixOf expected
            url `shouldSatisfy` (not . Text.isInfixOf "secret-1")

        it "rejects a grant that leaves out calendar access" do
            (provider, _) <- scripted [response 200 "{\"access_token\":\"a\",\"refresh_token\":\"r\",\"scope\":\"openid\"}"]
            failureOf <$> provider.exchangeCode "code" "verifier" `shouldReturn` Just CalendarAccessRevoked

        it "tells withdrawn access, bad credentials and outages apart" do
            forEach
                [ (Just (GoogleResponse 400 Nothing "{\"error\":\"invalid_grant\"}"), CalendarAccessRevoked)
                , (Just (GoogleResponse 401 Nothing "{\"error\":\"invalid_client\"}"), CalendarApplicationMisconfigured CalendarCredentialsInvalid)
                , (Just (GoogleResponse 400 Nothing "{\"error\":\"invalid_request\"}"), CalendarRequestRejected)
                , (Just (GoogleResponse 503 (Just 20) ""), CalendarRetryLater (Just 20))
                , (Nothing, CalendarRetryLater Nothing)
                ]
                \(reply, expected) -> do
                    (provider, _) <- scripted [reply]
                    failureOf <$> provider.openClient "refresh" `shouldReturn` Just expected

        it "treats access that is already gone as revoked" do
            (provider, _) <- scripted [response 400 "{\"error\":\"invalid_token\"}"]
            provider.revokeAccess "refresh" `shouldReturn` Right ()

    describe "events" do
        it "creates an event under an ID derived from the shift" do
            (client, calls) <- connected [response 200 "{\"id\":\"created\"}"]
            client.upsertEvent "calendar@group" Nothing event `shouldReturn` Right "created"
            [request] <- drop 1 <$> readIORef calls
            (request.googleMethod, request.googleUrl) `shouldBe` ("POST", "https://www.googleapis.com/calendar/v3/calendars/calendar%40group/events")
            case request.googleBody of
                GoogleJson body -> Aeson.encode body `shouldSatisfy` \encoded ->
                    all (`Text.isInfixOf` cs encoded)
                        [ "\"id\":\"00000000000000000000000000000001\""
                        , "\"dateTime\":\"2027-02-01T22:00:00Z\""
                        , "\"status\":\"confirmed\""
                        ]
                _ -> expectationFailure "Expected a JSON event"

        it "updates instead of duplicating when a retried create already happened" do
            (client, calls) <- connected [response 409 "{}", response 200 "{\"id\":\"existing\"}"]
            client.upsertEvent "calendar" Nothing event `shouldReturn` Right "existing"
            methodsAfterToken calls `shouldReturn` ["POST", "PUT"]

        it "restores a deleted event, with a new ID if Google withholds the old one" do
            (client, calls) <- connected [response 404 "{}", response 409 "{}", response 200 "{\"id\":\"fresh\"}"]
            client.upsertEvent "calendar" (Just "old") event `shouldReturn` Right "fresh"
            methodsAfterToken calls `shouldReturn` ["PUT", "POST", "POST"]

        it "reports a deleted calendar" do
            (client, _) <- connected [response 404 "{}", response 404 "{}"]
            client.upsertEvent "calendar" (Just "old") event `shouldReturn` Left CalendarMissing

        it "accepts that an event or calendar is already gone" do
            (client, _) <- connected [response 410 "{}", response 404 "{}"]
            client.deleteEvent "calendar" "old" `shouldReturn` Right ()
            client.deleteCalendar "calendar" `shouldReturn` Right ()

        it "classifies refusals by reason" do
            forEach
                [ (403, "rateLimitExceeded", CalendarRetryLater Nothing)
                , (403, "accessNotConfigured", CalendarApplicationMisconfigured CalendarApiNotEnabled)
                , (403, "insufficientPermissions", CalendarAccessRevoked)
                , (403, "notACalendarUser", CalendarNotOffered)
                , (400, "invalid", CalendarRequestRejected)
                ]
                \(status, reason, expected) -> do
                    (client, _) <- connected [response status ("{\"error\":{\"errors\":[{\"reason\":\"" <> reason <> "\"}]}}")]
                    client.createCalendar `shouldReturn` Left expected

    describe "credential encryption" do
        it "round-trips for its owner and nobody else" do
            encrypted <- encryptCalendarSecret "key" owner "refresh-token"
            encrypted `shouldSatisfy` (not . Text.isInfixOf "refresh-token")
            decryptCalendarSecret "key" owner encrypted `shouldBe` Just "refresh-token"
            decryptCalendarSecret "key" (Id (UUID.fromWords 0 0 0 3)) encrypted `shouldBe` Nothing
            decryptCalendarSecret "other-key" owner encrypted `shouldBe` Nothing

        it "rejects altered or malformed values" do
            encrypted <- encryptCalendarSecret "key" owner "refresh-token"
            let parts = Text.splitOn ":" encrypted
            decryptCalendarSecret "key" owner (Text.intercalate ":" (take 3 parts <> ["AAAA"])) `shouldBe` Nothing
            decryptCalendarSecret "key" owner "plain-token" `shouldBe` Nothing
  where
    config = GoogleCalendarConfig "client-1" "secret-1" "https://bepis.test/oauth/google-calendar/callback"
    owner = Id (UUID.fromWords 0 0 0 2) :: Id User
    event = CalendarEvent (UUID.fromWords 0 0 0 1) "Bar · Venue" "Front" (UTCTime (fromGregorian 2027 2 1) (22 * 3600)) (UTCTime (fromGregorian 2027 2 2) (6 * 3600)) "Australia/Melbourne"

    response :: Int -> LazyByteString.ByteString -> Maybe GoogleResponse
    response status = Just . GoogleResponse status Nothing

    failureOf :: Either CalendarProviderFailure value -> Maybe CalendarProviderFailure
    failureOf = either Just (const Nothing)

    scripted replies = do
        remaining <- newIORef replies
        calls <- newIORef []
        let send request = do
                modifyIORef' calls (<> [request])
                readIORef remaining >>= \case
                    reply : rest -> writeIORef remaining rest >> pure reply
                    []           -> pure Nothing
        pure (googleCalendarProvider send config, calls)

    connected replies = do
        (provider, calls) <- scripted (response 200 "{\"access_token\":\"access\"}" : replies)
        opened <- provider.openClient "refresh"
        isRight opened `shouldBe` True
        case opened of
            Right client -> pure (client, calls)
            Left _       -> error "expected an authorised client"

    methodsAfterToken calls = map (.googleMethod) . drop 1 <$> readIORef calls
