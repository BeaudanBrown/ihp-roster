-- | The live suite's own Xero login and the setup calls Bepis itself never
-- makes. Everything here refuses to run outside an AU demo company.
module Test.XeroLive.Provider
    ( Live (..)
    , covers
    , liveAction
    , livePost
    , liveGet
    , openLive
    , viaBepis
    , xeroDate
    ) where

import Application.Helper.Xero
import qualified Application.Script.XeroPayItemProbe as Probe
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy as LBS
import qualified Data.IORef as IORef
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import qualified Data.Vector as Vector
import Data.Scientific (Scientific)
import Data.Time.Clock.POSIX (getPOSIXTime, utcTimeToPOSIXSeconds)
import IHP.ControllerPrelude
import System.Directory (renameFile)
import System.Environment (getEnv, lookupEnv)
import System.Posix.Files (setFileMode)
import Text.Read (readMaybe)

data Live = Live
    { liveToken    :: !Text
    , liveTenant   :: !Text
    , liveRequests :: !(IORef.IORef Int)
    }

-- | Refresh when needed, saving the rotated token before anything uses it.
openLive :: IO Live
openLive = do
    ci <- lookupEnv "CI"
    when (isJust ci) (fail "The live Xero suite refuses to run in CI.")
    path <- getEnv "XERO_LIVE_LOGIN_FILE"
    login <- Aeson.eitherDecodeFileStrict path >>= either (const (fail "The Xero login file is missing or unreadable. Sign in first.")) pure
    now <- getPOSIXTime
    let field key = maybe (fail (cs ("The Xero login file has no " <> key))) pure (Probe.textField key login)
        fresh = case KeyMap.lookup "expires_at" login of
            Just (Aeson.Number expiry) -> realToFrac expiry > now + 20 * 60
            _                          -> False
    tenant <- field "tenantId"
    token <- if fresh then field "access_token" else do
        config <- readXeroConfig >>= either (fail . cs) pure
        client <- currentXeroConnectionClient
        refreshToken <- field "refresh_token"
        client.connectionRefreshXeroToken config refreshToken >>= \case
            Left _ -> fail "Xero refused to renew the suite's login. Sign in again."
            Right renewed -> do
                let saved = KeyMap.union
                        (KeyMap.fromList
                            [ ("access_token", Aeson.String renewed.accessToken)
                            , ("refresh_token", Aeson.String renewed.refreshToken)
                            , ("expires_at", Aeson.toJSON (round now + renewed.expiresIn :: Int))
                            ])
                        login
                    pending = path <> ".new"
                LBS.writeFile pending ""
                setFileMode pending 0o600
                LBS.writeFile pending (Aeson.encode saved)
                renameFile pending path
                pure renewed.accessToken
    live <- Live token tenant <$> IORef.newIORef 0
    organisation <- liveGetUrl live "https://api.xero.com/api.xro/2.0/Organisation"
    case KeyMap.lookup "Organisations" organisation of
        Just (Aeson.Array rows)
            | [Aeson.Object row] <- Vector.toList rows
            , KeyMap.lookup "IsDemoCompany" row == Just (Aeson.Bool True)
            , Probe.textField "CountryCode" row == Just "AU" -> pure live
        _ -> fail "REFUSING: Xero does not report an Australian demo company."

payrollUrl :: Text
payrollUrl = "https://api.xero.com/payroll.xro/1.0"

liveGet :: Live -> Text -> IO Aeson.Object
liveGet live path = liveGetUrl live (payrollUrl <> path)

liveGetUrl :: Live -> Text -> IO Aeson.Object
liveGetUrl live url =
    send live url (Probe.organisationReadRequest live.liveToken live.liveTenant) { xeroRequestUrl = url }

livePost :: Live -> Text -> Aeson.Value -> IO Aeson.Object
livePost live path body = do
    key <- ("bepis-live-" <>) . UUID.toText <$> UUIDv4.nextRandom
    send live path (Probe.employeeWriteRequest live.liveToken live.liveTenant key "" body)
        { xeroRequestUrl = payrollUrl <> path
        , xeroRequestBody = Just (XeroJsonBody body)
        }

-- | A request without a useful reply, such as a delete.
liveAction :: Live -> Text -> (Text -> Text -> Text -> XeroHttpRequest) -> IO ()
liveAction live label request = do
    key <- ("bepis-live-" <>) . UUID.toText <$> UUIDv4.nextRandom
    count live (Probe.sendProbeRequest (request live.liveToken live.liveTenant key)) >>= \case
        Right (status, _) | status >= 200 && status < 300 -> pure ()
        Right (status, body) -> fail (cs (label <> ": HTTP " <> tshow status <> " " <> Text.intercalate "; " (Probe.providerMessages body)))
        Left message -> fail (cs (label <> ": " <> message))

send :: Live -> Text -> XeroHttpRequest -> IO Aeson.Object
send live label request =
    count live (Probe.sendProbeRequest request) >>= \case
        Left message -> fail (cs (label <> ": " <> message))
        Right (status, body)
            | status >= 200 && status < 300 -> maybe (fail (cs (label <> ": unreadable reply"))) pure (Aeson.decode body)
            | "Payroll has not been provisioned" `Text.isInfixOf` cs body ->
                fail "Payroll is off in this demo company. In Xero, open Payroll > Employees once, then try again."
            -- Demo data only, and validation messages are the point.
            | otherwise -> fail (cs (label <> ": HTTP " <> tshow status <> " " <> Text.intercalate "; " (Probe.providerMessages body)))

-- | Call Bepis's real client, paced like every other request.
viaBepis :: Live -> Text -> (Text -> Text -> IO (Either XeroClientError value)) -> IO value
viaBepis live label call =
    count live (call live.liveToken live.liveTenant) >>= \case
        Left failure -> fail (cs (label <> ": " <> tshow failure))
        Right value  -> pure value

count :: Live -> IO a -> IO a
count live action = IORef.modifyIORef' live.liveRequests (+ 1) >> Probe.paced action

-- | Every expected field is present with the same value. Lists match when each
-- expected item is covered by some actual item, so extra lines are allowed.
covers :: Aeson.Value -> Aeson.Value -> Bool
covers (Aeson.Object expected) (Aeson.Object actual) =
    all (\(key, value) -> maybe False (covers value) (KeyMap.lookup key actual)) (KeyMap.toList expected)
covers (Aeson.Array expected) (Aeson.Array actual) = all (\item -> any (covers item) actual) expected
covers expected actual = case (number expected, number actual) of
    (Just left, Just right) -> left == right
    _ -> case (expected, actual) of
        (Aeson.String left, Aeson.String right) -> Text.toLower left == Text.toLower right
        _                                       -> expected == actual
  where
    number = \case
        Aeson.Number value -> Just value
        Aeson.String value -> readMaybe (cs value) :: Maybe Scientific
        _                  -> Nothing

xeroDate :: Day -> Aeson.Value
xeroDate day = Aeson.String ("/Date(" <> tshow (round (utcTimeToPOSIXSeconds (UTCTime day 0)) * 1000 :: Integer) <> "+0000)/")
