module Application.Helper.Xero
    ( XeroClient (..)
    , XeroConnectionClient (..)
    , XeroPayrollClient (..)
    , XeroClientError (..)
    , XeroRetryAfter (..)
    , XeroConfig (..)
    , XeroAccountRef (..)
    , XeroEarningsRateCreate (..)
    , XeroEarningsRateRef (..)
    , XeroHttpRequest (..)
    , XeroEmployeeRef (..)
    , XeroPayRunQuery (..)
    , XeroPayRunRef (..)
    , XeroPayrollSettingsAccountsResponse (..)
    , XeroPayRunsResponse (..)
    , XeroPayrollCalendarRef (..)
    , XeroRequestBody (..)
    , XeroRequestBaseUrls (..)
    , XeroTimesheetCreateProtocol (..)
    , XeroTimesheetDetailRef (..)
    , XeroTimesheetDraft (..)
    , XeroTimesheetDraftLine (..)
    , XeroTimesheetLineRef (..)
    , XeroTimesheetObjectResponse (..)
    , XeroTimesheetRef (..)
    , XeroTimesheetsResponse (..)
    , XeroTenant (..)
    , XeroTokenResponse (..)
    , buildXeroAuthorizationUrl
    , buildCreateEarningsRateRequest
    , buildCreateTimesheetDraftV1Request
    , buildCreateTimesheetDraftRequest
    , buildDeleteXeroConnectionRequest
    , buildExchangeCodeForTokenRequest
    , buildFetchConnectedTenantsRequest
    , buildFetchAccountsRequest
    , buildFetchEarningsRatesRequest
    , fetchEarningsRatesPageRequest
    , buildFetchPayRunsRequest
    , buildFetchPayrollCalendarsRequest
    , buildFetchPayrollSettingsAccountsRequest
    , buildFetchPayrollEmployeesRequest
    , buildFetchTimesheetDetailRequest
    , buildFetchTimesheetsForPeriodRequest
    , buildFetchEmployeePayTemplateRequestWith
    , buildWriteEmployeePayTemplateRequestWith
    , XeroEmployeePayTemplate (..)
    , XeroLeaveTypeRef (..)
    , XeroSalaryEmployee (..)
    , XeroSalaryTemplateWrite (..)
    , buildWriteSalaryTemplateRequestWith
    , XeroEmployeePayTemplateWrite (..)
    , buildRefreshXeroTokenRequest
    , buildReplaceTimesheetDraftRequest
    , buildTimesheetStatusActionRequestWith
    , XeroTimesheetStatusAction (..)
    , currentXeroClient
    , currentXeroConnectionClient
    , currentXeroPayrollClient
    , decryptXeroToken
    , encryptXeroToken
    , generateXeroStateToken
    , readXeroConfig
    , requiredXeroScopes
    , requiredXeroScopesText
    , readXeroEarningsRatesMaxPages
    , readXeroTimesheetCreateProtocol
    , xeroEarningsRatesDefaultMaxPages
    , xeroEarningsRatesMaxPagesFromEnvironment
    , xeroEarningsRatesPageSize
    , withXeroClientForTest
    , withXeroConfigForTest
    , withXeroRequestBaseUrlsForTest
    , decodePersistedXeroTimesheetDraft
    , xeroPayRunsUrl
    , xeroTimesheetCreateProtocolFromEnvironment
    , xeroTimesheetPageWithinLimit
    )
where

import Application.Error.Runtime (ExternalRuntimeCategory (..),
                                  throwExternalRuntimeMessage)
import Application.Helper.Telemetry (addTelemetryAttributes,
                                     withProviderTelemetrySpan)
import Application.Helper.Telemetry.Semantic (httpStatusClass,
                                              telemetryHttpMethod)
import Application.Error.Parser (parserFailure)
import Application.Helper.Xero.Types
import qualified Control.Exception as Exception
import qualified Control.Exception.Safe as SafeException
import Control.Monad (guard)
import "crypton" Crypto.Cipher.AES (AES256)
import "crypton" Crypto.Cipher.Types (IV, cipherInit, ctrCombine, makeIV)
import "crypton" Crypto.Error (CryptoError, CryptoFailable (..))
import qualified "crypton" Crypto.Hash as Hash
import "crypton" Crypto.Random (getRandomBytes)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as AesonTypes
import qualified Data.Bifunctor as Bifunctor
import qualified Data.ByteArray as ByteArray
import qualified Data.ByteString.Base64 as Base64
import qualified Data.ByteString.Lazy as LByteString
import Data.Either (isRight)
import qualified Data.IORef as IORef
import qualified Data.Set as Set
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import Data.Text.Encoding.Error (lenientDecode)
import qualified Data.Time.Format as TimeFormat
import qualified Data.Vector as Vector
import IHP.Prelude
import Network.HTTP.Simple
import Network.HTTP.Types.Header (HeaderName, hRetryAfter)
import qualified Network.HTTP.Types.URI as URI
import OpenTelemetry.Attributes (toAttribute)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)
import Text.Read (readMaybe)

requiredXeroScopes :: [Text]
requiredXeroScopes =
    [ "offline_access"
    , "payroll.employees"
    , "payroll.payruns.read"
    , "payroll.settings"
    , "payroll.timesheets"
    , "accounting.settings.read"
    ]

requiredXeroScopesText :: Text
requiredXeroScopesText = Text.intercalate " " requiredXeroScopes

readXeroConfig :: IO (Either Text XeroConfig)
readXeroConfig = do
    configOverride <- IORef.readIORef xeroConfigOverrideRef
    case configOverride of
        Just result -> pure result
        Nothing -> do
            maybeClientId <- lookupEnvText "XERO_CLIENT_ID"
            maybeClientSecret <- lookupEnvText "XERO_CLIENT_SECRET"
            maybeRedirectUri <- lookupEnvText "XERO_REDIRECT_URI"
            maybeEncryptionKey <- lookupEnvText "XERO_TOKEN_ENCRYPTION_KEY"
            pure case (maybeClientId, maybeClientSecret, maybeRedirectUri, maybeEncryptionKey) of
                (Just clientId, Just clientSecret, Just redirectUri, Just tokenEncryptionKey) ->
                    Right XeroConfig { .. }
                _ ->
                    Left "Xero is not configured. Set XERO_CLIENT_ID, XERO_CLIENT_SECRET, XERO_REDIRECT_URI, and XERO_TOKEN_ENCRYPTION_KEY before using this integration."

lookupEnvText :: String -> IO (Maybe Text)
lookupEnvText name = fmap cs <$> lookupEnv name

buildXeroAuthorizationUrl :: XeroConfig -> Text -> Text
buildXeroAuthorizationUrl config stateToken =
    "https://login.xero.com/identity/connect/authorize"
        <> TextEncoding.decodeUtf8
            ( URI.renderQuery
                True
                [ ("response_type", Just "code")
                , ("client_id", Just (TextEncoding.encodeUtf8 config.clientId))
                , ("redirect_uri", Just (TextEncoding.encodeUtf8 config.redirectUri))
                , ("scope", Just (TextEncoding.encodeUtf8 requiredXeroScopesText))
                , ("state", Just (TextEncoding.encodeUtf8 stateToken))
                ]
            )

generateXeroStateToken :: IO Text
generateXeroStateToken = do
    randomBytes <- getRandomBytes 32 :: IO ByteString
    pure (TextEncoding.decodeUtf8 (Base64.encode randomBytes))

encryptXeroToken :: Text -> Text -> IO Text
encryptXeroToken secret plaintext = do
    ivBytes <- getRandomBytes 16 :: IO ByteString
    cipher <- aesCipherFromSecret secret
    iv <- ivFromBytes ivBytes
    let ciphertext = ctrCombine cipher iv (TextEncoding.encodeUtf8 plaintext)
    pure $
        Text.intercalate
            ":"
            [ "v1"
            , TextEncoding.decodeUtf8 (Base64.encode ivBytes)
            , TextEncoding.decodeUtf8 (Base64.encode ciphertext)
            ]

decryptXeroToken :: Text -> Text -> Either Text Text
decryptXeroToken secret encrypted =
    case Text.splitOn ":" encrypted of
        ["v1", encodedIv, encodedCiphertext] -> do
            ivBytes <- decodeBase64Text encodedIv
            ciphertext <- decodeBase64Text encodedCiphertext
            cipher <-
                case cipherFromSecret secret of
                    Left err    -> Left (showCryptoError err)
                    Right value -> Right value
            iv <- maybe (Left "Invalid Xero token IV") Right (makeIV ivBytes :: Maybe (IV AES256))
            case TextEncoding.decodeUtf8' (ctrCombine cipher iv ciphertext) of
                Left _      -> Left "Invalid UTF-8 in decrypted Xero token"
                Right value -> Right value
        _ -> Left "Unsupported encrypted Xero token format"

decodeBase64Text :: Text -> Either Text ByteString
decodeBase64Text value =
    case Base64.decode (TextEncoding.encodeUtf8 value) of
        Left err    -> Left (cs err)
        Right bytes -> Right bytes

aesCipherFromSecret :: Text -> IO AES256
aesCipherFromSecret secret =
    case cipherFromSecret secret of
        Left err     -> throwExternalRuntimeMessage ProviderRuntimeInvariant (showCryptoError err)
        Right cipher -> pure cipher

cipherFromSecret :: Text -> Either CryptoError AES256
cipherFromSecret secret =
    case cipherInit (xeroEncryptionKeyBytes secret) of
        CryptoFailed err    -> Left err
        CryptoPassed cipher -> Right cipher

ivFromBytes :: ByteString -> IO (IV AES256)
ivFromBytes bytes =
    case makeIV bytes of
        Just iv -> pure iv
        Nothing -> throwExternalRuntimeMessage ProviderRuntimeInvariant "Failed to build Xero token IV"

xeroEncryptionKeyBytes :: Text -> ByteString
xeroEncryptionKeyBytes secret =
    ByteArray.convert (Hash.hash (TextEncoding.encodeUtf8 secret) :: Hash.Digest Hash.SHA256)

showCryptoError :: CryptoError -> Text
showCryptoError = cs . show

defaultXeroClient :: XeroClient
defaultXeroClient =
    XeroClient
        { exchangeCodeForToken = exchangeCodeForTokenRequest
        , fetchConnectedTenants = fetchConnectedTenantsRequest
        , deleteXeroConnection = deleteXeroConnectionRequest
        , refreshXeroToken = refreshXeroTokenRequest
        , fetchPayrollEmployees = fetchPayrollEmployeesRequest
        , fetchEarningsRates = fetchEarningsRatesRequest
        , fetchEarningsRatesPage = fetchEarningsRatesPageRequest
        , fetchPayrollCalendars = fetchPayrollCalendarsRequest
        , fetchAccounts = fetchAccountsRequest
        , fetchPayrollSettingsAccounts = fetchPayrollSettingsAccountsRequest
        , fetchPayRuns = fetchPayRunsRequest
        , createEarningsRate = createEarningsRateRequest
        , fetchTimesheetsForPeriod = fetchTimesheetsForPeriodRequest
        , fetchTimesheetDetail = fetchTimesheetDetailRequest
        , createTimesheetDraftV1 = createTimesheetDraftV1Request
        , createTimesheetDraftV2 = createTimesheetDraftRequest
        , replaceTimesheetDraft = replaceTimesheetDraftRequest
        , approveTimesheet = timesheetStatusActionRequest ApproveXeroTimesheet
        , revertTimesheetToDraft = timesheetStatusActionRequest RevertXeroTimesheetToDraft
        , fetchEmployeePayTemplate = fetchEmployeePayTemplateRequest
        , writeEmployeePayTemplate = writeEmployeePayTemplateRequest
        , fetchLeaveTypes = fetchLeaveTypesRequest
        , fetchSalaryEmployee = fetchSalaryEmployeeRequest
        , writeSalaryTemplate = writeSalaryTemplateRequest
        }

xeroClientRef :: IORef.IORef XeroClient
xeroClientRef = unsafePerformIO (IORef.newIORef defaultXeroClient)
{-# NOINLINE xeroClientRef #-}

xeroConfigOverrideRef :: IORef.IORef (Maybe (Either Text XeroConfig))
xeroConfigOverrideRef = unsafePerformIO (IORef.newIORef Nothing)
{-# NOINLINE xeroConfigOverrideRef #-}

xeroRequestBaseUrlsOverrideRef :: IORef.IORef (Maybe XeroRequestBaseUrls)
xeroRequestBaseUrlsOverrideRef = unsafePerformIO (IORef.newIORef Nothing)
{-# NOINLINE xeroRequestBaseUrlsOverrideRef #-}

currentXeroClient :: IO XeroClient
currentXeroClient = IORef.readIORef xeroClientRef

currentXeroConnectionClient :: IO XeroConnectionClient
currentXeroConnectionClient = xeroConnectionClient <$> currentXeroClient

currentXeroPayrollClient :: IO XeroPayrollClient
currentXeroPayrollClient = xeroPayrollClient <$> currentXeroClient

defaultXeroRequestBaseUrls :: XeroRequestBaseUrls
defaultXeroRequestBaseUrls =
    XeroRequestBaseUrls
        { xeroIdentityTokenUrl = "https://identity.xero.com/connect/token"
        , xeroConnectionsUrl = "https://api.xero.com/connections"
        , xeroPayrollBaseUrl = "https://api.xero.com/payroll.xro/1.0"
        , xeroPayrollV2BaseUrl = "https://api.xero.com/payroll.xro/2.0"
        , xeroAccountingBaseUrl = "https://api.xero.com/api.xro/2.0"
        }

currentXeroRequestBaseUrls :: IO XeroRequestBaseUrls
currentXeroRequestBaseUrls =
    fromMaybe defaultXeroRequestBaseUrls <$> IORef.readIORef xeroRequestBaseUrlsOverrideRef

withXeroClientForTest :: XeroClient -> IO a -> IO a
withXeroClientForTest client action =
    Exception.bracket
        (IORef.atomicModifyIORef' xeroClientRef \old -> (client, old))
        (IORef.writeIORef xeroClientRef)
        (const action)

withXeroConfigForTest :: Either Text XeroConfig -> IO a -> IO a
withXeroConfigForTest configResult action =
    Exception.bracket
        (IORef.atomicModifyIORef' xeroConfigOverrideRef \old -> (Just configResult, old))
        (IORef.writeIORef xeroConfigOverrideRef)
        (const action)

withXeroRequestBaseUrlsForTest :: XeroRequestBaseUrls -> IO a -> IO a
withXeroRequestBaseUrlsForTest urls action =
    Exception.bracket
        (IORef.atomicModifyIORef' xeroRequestBaseUrlsOverrideRef \old -> (Just urls, old))
        (IORef.writeIORef xeroRequestBaseUrlsOverrideRef)
        (const action)

exchangeCodeForTokenRequest :: XeroConfig -> Text -> IO (Either XeroClientError XeroTokenResponse)
exchangeCodeForTokenRequest config code = do
    urls <- currentXeroRequestBaseUrls
    sendXeroJsonRequest "Xero token request" (buildExchangeCodeForTokenRequestWith urls config code)

refreshXeroTokenRequest :: XeroConfig -> Text -> IO (Either XeroClientError XeroTokenResponse)
refreshXeroTokenRequest config refreshToken = do
    urls <- currentXeroRequestBaseUrls
    sendXeroJsonRequest "Xero token request" (buildRefreshXeroTokenRequestWith urls config refreshToken)

fetchConnectedTenantsRequest :: Text -> IO (Either XeroClientError [XeroTenant])
fetchConnectedTenantsRequest accessToken = do
    urls <- currentXeroRequestBaseUrls
    sendXeroJsonRequest "Xero connections request" (buildFetchConnectedTenantsRequestWith urls accessToken)

deleteXeroConnectionRequest :: Text -> Text -> IO (Either XeroClientError ())
deleteXeroConnectionRequest accessToken connectionId = do
    urls <- currentXeroRequestBaseUrls
    sendXeroEmptyRequest "Xero disconnect request" (buildDeleteXeroConnectionRequestWith urls accessToken connectionId)

fetchPayrollEmployeesRequest :: Text -> Text -> IO (Either XeroClientError [XeroEmployeeRef])
fetchPayrollEmployeesRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroEmployeesResponse <$>
        sendXeroJsonRequest "Xero payroll employees request" (buildFetchPayrollEmployeesRequestWith urls accessToken tenantId)

fetchEarningsRatesRequest :: Text -> Text -> IO (Either XeroClientError [XeroEarningsRateRef])
fetchEarningsRatesRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    readXeroEarningsRatesMaxPages >>= \case
        Left err -> pure (Left err)
        Right maxPages -> fetchAllEarningsRatePages urls accessToken tenantId maxPages 1 Set.empty []

fetchEarningsRatesPageRequest :: Text -> Text -> Int -> IO (Either XeroClientError [XeroEarningsRateRef])
fetchEarningsRatesPageRequest accessToken tenantId page = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroEarningsRatesResponse <$>
        sendXeroJsonRequest "Xero payroll earnings rates request" (buildFetchEarningsRatesPageRequestWith urls accessToken tenantId page)

xeroEarningsRatesPageSize :: Int
xeroEarningsRatesPageSize = 100

xeroEarningsRatesDefaultMaxPages :: Int
xeroEarningsRatesDefaultMaxPages = 1000

readXeroEarningsRatesMaxPages :: IO (Either XeroClientError Int)
readXeroEarningsRatesMaxPages =
    xeroEarningsRatesMaxPagesFromEnvironment . fmap cs <$> lookupEnv "XERO_EARNINGS_RATES_MAX_PAGES"

xeroEarningsRatesMaxPagesFromEnvironment :: Maybe Text -> Either XeroClientError Int
xeroEarningsRatesMaxPagesFromEnvironment Nothing = Right xeroEarningsRatesDefaultMaxPages
xeroEarningsRatesMaxPagesFromEnvironment (Just rawValue) =
    case readMaybe (Text.unpack (Text.strip rawValue)) of
        Just maxPages | maxPages > 0 -> Right maxPages
        _ -> Left (XeroHttpError "XERO_EARNINGS_RATES_MAX_PAGES must be a positive integer.")

-- V2 creation remains an explicit rollout gate until disposable Demo Company
-- create/read/v1-replace interoperability evidence is approved.
readXeroTimesheetCreateProtocol :: IO (Either Text XeroTimesheetCreateProtocol)
readXeroTimesheetCreateProtocol =
    xeroTimesheetCreateProtocolFromEnvironment . fmap cs <$> lookupEnv "XERO_TIMESHEET_CREATE_PROTOCOL"

xeroTimesheetCreateProtocolFromEnvironment :: Maybe Text -> Either Text XeroTimesheetCreateProtocol
xeroTimesheetCreateProtocolFromEnvironment Nothing = Right XeroTimesheetCreateV1
xeroTimesheetCreateProtocolFromEnvironment (Just "v1") = Right XeroTimesheetCreateV1
xeroTimesheetCreateProtocolFromEnvironment (Just "v2") = Right XeroTimesheetCreateV2
xeroTimesheetCreateProtocolFromEnvironment (Just _) = Left "XERO_TIMESHEET_CREATE_PROTOCOL must be v1 or v2."

fetchAllEarningsRatePages :: XeroRequestBaseUrls -> Text -> Text -> Int -> Int -> Set.Set Text -> [XeroEarningsRateRef] -> IO (Either XeroClientError [XeroEarningsRateRef])
fetchAllEarningsRatePages urls accessToken tenantId maxPages page seenIds acc
    | page > maxPages =
        pure (Left (XeroHttpError ("Xero payroll earnings rates pagination reached the configured safety limit of " <> tshow maxPages <> " pages.")))
    | otherwise = do
        pageResult <-
            fmap unXeroEarningsRatesResponse <$>
                sendXeroJsonRequest "Xero payroll earnings rates request" (buildFetchEarningsRatesPageRequestWith urls accessToken tenantId page)
        case pageResult of
            Left err -> pure (Left err)
            Right pageRates ->
                let pageIds = Set.fromList (map (.xeroEarningsRateId) pageRates)
                    repeatedFullPage = length pageRates >= xeroEarningsRatesPageSize && pageIds `Set.isSubsetOf` seenIds
                    acc' = acc <> pageRates
                 in if repeatedFullPage
                        then pure (Left (XeroHttpError "Xero payroll earnings rates pagination repeated a full page without new items."))
                        else if length pageRates < xeroEarningsRatesPageSize
                            then pure (Right acc')
                            else fetchAllEarningsRatePages urls accessToken tenantId maxPages (page + 1) (seenIds <> pageIds) acc'

fetchPayrollCalendarsRequest :: Text -> Text -> IO (Either XeroClientError [XeroPayrollCalendarRef])
fetchPayrollCalendarsRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroPayrollCalendarsResponse <$>
        sendXeroJsonRequest "Xero payroll calendars request" (buildFetchPayrollCalendarsRequestWith urls accessToken tenantId)

fetchAccountsRequest :: Text -> Text -> IO (Either XeroClientError [XeroAccountRef])
fetchAccountsRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroAccountsResponse <$>
        sendXeroJsonRequest "Xero accounts request" (buildFetchAccountsRequestWith urls accessToken tenantId)

fetchPayrollSettingsAccountsRequest :: Text -> Text -> IO (Either XeroClientError [XeroAccountRef])
fetchPayrollSettingsAccountsRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroPayrollSettingsAccountsResponse <$>
        sendXeroJsonRequest "Xero payroll settings request" (buildFetchPayrollSettingsAccountsRequestWith urls accessToken tenantId)

fetchPayRunsRequest :: Text -> Text -> XeroPayRunQuery -> IO (Either XeroClientError [XeroPayRunRef])
fetchPayRunsRequest accessToken tenantId query = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroPayRunsResponse <$>
        sendXeroJsonRequest "Xero payroll pay runs request" (buildFetchPayRunsRequestWith urls accessToken tenantId query)

createEarningsRateRequest :: Text -> Text -> Text -> XeroEarningsRateCreate -> IO (Either XeroClientError [XeroEarningsRateRef])
createEarningsRateRequest accessToken tenantId idempotencyKey earningsRate = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroEarningsRatesResponse <$>
        sendXeroJsonRequest "Xero payroll earnings rate create request" (buildCreateEarningsRateRequestWith urls accessToken tenantId idempotencyKey earningsRate)

fetchEmployeePayTemplateRequest :: Text -> Text -> Text -> IO (Either XeroClientError XeroEmployeePayTemplate)
fetchEmployeePayTemplateRequest accessToken tenantId employeeId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroEmployeePayTemplateResponse <$>
        sendXeroJsonRequest "Xero payroll employee request" (buildFetchEmployeePayTemplateRequestWith urls accessToken tenantId employeeId)

writeEmployeePayTemplateRequest :: Text -> Text -> Text -> Text -> XeroEmployeePayTemplateWrite -> IO (Either XeroClientError ())
writeEmployeePayTemplateRequest accessToken tenantId idempotencyKey employeeId write = do
    urls <- currentXeroRequestBaseUrls
    sendXeroEmptyRequest "Xero payroll employee pay template write" (buildWriteEmployeePayTemplateRequestWith urls accessToken tenantId idempotencyKey employeeId write)

fetchLeaveTypesRequest :: Text -> Text -> IO (Either XeroClientError [XeroLeaveTypeRef])
fetchLeaveTypesRequest accessToken tenantId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroLeaveTypesResponse <$>
        sendXeroJsonRequest "Xero payroll leave types request" (buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollBaseUrl <> "/PayItems") [])

fetchSalaryEmployeeRequest :: Text -> Text -> Text -> IO (Either XeroClientError XeroSalaryEmployee)
fetchSalaryEmployeeRequest accessToken tenantId employeeId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroSalaryEmployeeResponse <$>
        sendXeroJsonRequest "Xero payroll employee request" (buildFetchEmployeePayTemplateRequestWith urls accessToken tenantId employeeId)

writeSalaryTemplateRequest :: Text -> Text -> Text -> Text -> XeroSalaryTemplateWrite -> IO (Either XeroClientError ())
writeSalaryTemplateRequest accessToken tenantId idempotencyKey employeeId write = do
    urls <- currentXeroRequestBaseUrls
    sendXeroEmptyRequest "Xero payroll salary write" (buildWriteSalaryTemplateRequestWith urls accessToken tenantId idempotencyKey employeeId write)

buildWriteSalaryTemplateRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> Text -> XeroSalaryTemplateWrite -> XeroHttpRequest
buildWriteSalaryTemplateRequestWith urls accessToken tenantId idempotencyKey employeeId write =
    buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollBaseUrl <> "/Employees/" <> employeeId) $
        Aeson.toJSON
            [ Aeson.object
                [ "EmployeeID" Aeson..= employeeId
                , "PayTemplate" Aeson..= Aeson.object
                    [ "EarningsLines" Aeson..= write.salaryTemplateWriteEarningsLines
                    , "LeaveLines" Aeson..= write.salaryTemplateWriteLeaveLines
                    ]
                ]
            ]

buildFetchEmployeePayTemplateRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> XeroHttpRequest
buildFetchEmployeePayTemplateRequestWith urls accessToken tenantId employeeId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollBaseUrl <> "/Employees/" <> employeeId) []

-- | Payroll AU v1 replaces each @PayTemplate@ section that is sent and keeps
-- omitted sections (staging probe, 2026-12-17), so only the complete
-- earnings section is sent.
buildWriteEmployeePayTemplateRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> Text -> XeroEmployeePayTemplateWrite -> XeroHttpRequest
buildWriteEmployeePayTemplateRequestWith urls accessToken tenantId idempotencyKey employeeId write =
    buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollBaseUrl <> "/Employees/" <> employeeId) (xeroEmployeePayTemplateWriteJson employeeId write)

xeroEmployeePayTemplateWriteJson :: Text -> XeroEmployeePayTemplateWrite -> Aeson.Value
xeroEmployeePayTemplateWriteJson employeeId write =
    Aeson.toJSON
        [ Aeson.object
            [ "EmployeeID" Aeson..= employeeId
            , "OrdinaryEarningsRateID" Aeson..= write.payTemplateWriteOrdinaryEarningsRateId
            , "PayTemplate" Aeson..= Aeson.object ["EarningsLines" Aeson..= write.payTemplateWriteEarningsLines]
            ]
        ]

fetchTimesheetsForPeriodRequest :: Text -> Text -> Maybe Text -> Day -> Day -> IO (Either XeroClientError [XeroTimesheetRef])
fetchTimesheetsForPeriodRequest accessToken tenantId maybeCalendarId periodStart periodEnd = do
    urls <- currentXeroRequestBaseUrls
    fetchPage urls 1 []
  where
    fetchPage urls page acc = do
        pageResult <-
            fmap unXeroTimesheetsResponse <$>
                sendXeroJsonRequest
                    "Xero payroll period timesheets request"
                    (buildFetchTimesheetsForPeriodRequestWith urls accessToken tenantId maybeCalendarId periodStart periodEnd page)
        case pageResult of
            Left err -> pure (Left err)
            Right refs ->
                let nextAcc = acc <> refs
                 in if length refs < 100
                        then pure (Right nextAcc)
                        else if xeroTimesheetPageWithinLimit (page + 1)
                            then fetchPage urls (page + 1) nextAcc
                            else pure (Left (XeroSemanticError "Xero payroll period timesheets pagination reached its safety limit"))

xeroTimesheetPageLimit :: Int
xeroTimesheetPageLimit = 100

xeroTimesheetPageWithinLimit :: Int -> Bool
xeroTimesheetPageWithinLimit page = page >= 1 && page <= xeroTimesheetPageLimit

fetchTimesheetDetailRequest :: Text -> Text -> Text -> IO (Either XeroClientError XeroTimesheetDetailRef)
fetchTimesheetDetailRequest accessToken tenantId timesheetId = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroTimesheetObjectResponse <$>
        sendXeroJsonRequest "Xero payroll timesheet detail request" (buildFetchTimesheetDetailRequestWith urls accessToken tenantId timesheetId)

createTimesheetDraftV1Request :: Text -> Text -> Text -> XeroTimesheetDraft -> IO (Either XeroClientError [XeroTimesheetRef])
createTimesheetDraftV1Request accessToken tenantId idempotencyKey draft = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroTimesheetsResponse <$>
        sendXeroJsonRequest "Xero payroll v1 timesheet create request" (buildCreateTimesheetDraftV1RequestWith urls accessToken tenantId idempotencyKey draft)

createTimesheetDraftRequest :: Text -> Text -> Text -> XeroTimesheetDraft -> IO (Either XeroClientError [XeroTimesheetRef])
createTimesheetDraftRequest accessToken tenantId idempotencyKey draft = do
    urls <- currentXeroRequestBaseUrls
    case buildCreateTimesheetDraftRequestWith urls accessToken tenantId idempotencyKey draft of
        Left err -> pure (Left (XeroSemanticError err))
        Right request -> do
            result <- sendXeroJsonRequest "Xero payroll v2 timesheet create request" request
            pure (fmap ((: []) . (.xeroTimesheetDetailSummary) . unXeroTimesheetObjectResponse) result)

data XeroTimesheetStatusAction = ApproveXeroTimesheet | RevertXeroTimesheetToDraft
    deriving (Eq, Show)

timesheetStatusActionRequest :: XeroTimesheetStatusAction -> Text -> Text -> Text -> Text -> IO (Either XeroClientError XeroTimesheetRef)
timesheetStatusActionRequest action accessToken tenantId idempotencyKey timesheetId = do
    urls <- currentXeroRequestBaseUrls
    fmap ((.xeroTimesheetDetailSummary) . unXeroTimesheetObjectResponse) <$>
        sendXeroJsonRequest (label action) (buildTimesheetStatusActionRequestWith urls action accessToken tenantId idempotencyKey timesheetId)
  where
    label ApproveXeroTimesheet = "Xero payroll v2 timesheet approve request"
    label RevertXeroTimesheetToDraft = "Xero payroll v2 timesheet revert request"

-- | Approve and RevertToDraft take no body.
buildTimesheetStatusActionRequestWith :: XeroRequestBaseUrls -> XeroTimesheetStatusAction -> Text -> Text -> Text -> Text -> XeroHttpRequest
buildTimesheetStatusActionRequestWith urls action accessToken tenantId idempotencyKey timesheetId =
    XeroHttpRequest
        { xeroRequestMethod = "POST"
        , xeroRequestUrl = urls.xeroPayrollV2BaseUrl <> "/Timesheets/" <> timesheetId <> "/" <> actionPath action
        , xeroRequestHeaders = xeroPayrollHeaders accessToken tenantId <> [("Idempotency-Key", TextEncoding.encodeUtf8 idempotencyKey)]
        , xeroRequestBody = Nothing
        }
  where
    actionPath ApproveXeroTimesheet = "Approve"
    actionPath RevertXeroTimesheetToDraft = "RevertToDraft"

replaceTimesheetDraftRequest :: Text -> Text -> Text -> Text -> XeroTimesheetDraft -> IO (Either XeroClientError [XeroTimesheetRef])
replaceTimesheetDraftRequest accessToken tenantId idempotencyKey timesheetId draft = do
    urls <- currentXeroRequestBaseUrls
    fmap unXeroTimesheetsResponse <$>
        sendXeroJsonRequest "Xero payroll v1 timesheet replacement request" (buildReplaceTimesheetDraftRequestWith urls accessToken tenantId idempotencyKey timesheetId draft)

buildExchangeCodeForTokenRequest :: XeroConfig -> Text -> XeroHttpRequest
buildExchangeCodeForTokenRequest =
    buildExchangeCodeForTokenRequestWith defaultXeroRequestBaseUrls

buildExchangeCodeForTokenRequestWith :: XeroRequestBaseUrls -> XeroConfig -> Text -> XeroHttpRequest
buildExchangeCodeForTokenRequestWith urls config code =
    buildXeroTokenRequest
        urls
        config
        [ ("grant_type", "authorization_code")
        , ("code", TextEncoding.encodeUtf8 code)
        , ("redirect_uri", TextEncoding.encodeUtf8 config.redirectUri)
        ]

buildRefreshXeroTokenRequest :: XeroConfig -> Text -> XeroHttpRequest
buildRefreshXeroTokenRequest =
    buildRefreshXeroTokenRequestWith defaultXeroRequestBaseUrls

buildRefreshXeroTokenRequestWith :: XeroRequestBaseUrls -> XeroConfig -> Text -> XeroHttpRequest
buildRefreshXeroTokenRequestWith urls config refreshToken =
    buildXeroTokenRequest
        urls
        config
        [ ("grant_type", "refresh_token")
        , ("refresh_token", TextEncoding.encodeUtf8 refreshToken)
        ]

buildXeroTokenRequest :: XeroRequestBaseUrls -> XeroConfig -> [(ByteString, ByteString)] -> XeroHttpRequest
buildXeroTokenRequest urls config body =
    XeroHttpRequest
        { xeroRequestMethod = "POST"
        , xeroRequestUrl = urls.xeroIdentityTokenUrl
        , xeroRequestHeaders =
            [ ("Authorization", basicAuthorizationHeader config)
            , ("Accept", "application/json")
            , ("Content-Type", "application/x-www-form-urlencoded")
            ]
        , xeroRequestBody = Just (XeroFormBody body)
        }

buildFetchConnectedTenantsRequest :: Text -> XeroHttpRequest
buildFetchConnectedTenantsRequest =
    buildFetchConnectedTenantsRequestWith defaultXeroRequestBaseUrls

buildFetchConnectedTenantsRequestWith :: XeroRequestBaseUrls -> Text -> XeroHttpRequest
buildFetchConnectedTenantsRequestWith urls accessToken =
    XeroHttpRequest
        { xeroRequestMethod = "GET"
        , xeroRequestUrl = urls.xeroConnectionsUrl
        , xeroRequestHeaders = xeroJsonAuthHeaders accessToken
        , xeroRequestBody = Nothing
        }

buildDeleteXeroConnectionRequest :: Text -> Text -> XeroHttpRequest
buildDeleteXeroConnectionRequest =
    buildDeleteXeroConnectionRequestWith defaultXeroRequestBaseUrls

buildDeleteXeroConnectionRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildDeleteXeroConnectionRequestWith urls accessToken connectionId =
    XeroHttpRequest
        { xeroRequestMethod = "DELETE"
        , xeroRequestUrl = urls.xeroConnectionsUrl <> "/" <> connectionId
        , xeroRequestHeaders = xeroJsonAuthHeaders accessToken
        , xeroRequestBody = Nothing
        }

buildFetchPayrollEmployeesRequest :: Text -> Text -> XeroHttpRequest
buildFetchPayrollEmployeesRequest =
    buildFetchPayrollEmployeesRequestWith defaultXeroRequestBaseUrls

buildFetchPayrollEmployeesRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildFetchPayrollEmployeesRequestWith urls accessToken tenantId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollBaseUrl <> "/Employees") []

buildFetchEarningsRatesRequest :: Text -> Text -> XeroHttpRequest
buildFetchEarningsRatesRequest =
    buildFetchEarningsRatesRequestWith defaultXeroRequestBaseUrls

buildFetchEarningsRatesRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildFetchEarningsRatesRequestWith urls accessToken tenantId =
    buildFetchEarningsRatesPageRequestWith urls accessToken tenantId 1

buildFetchEarningsRatesPageRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Int -> XeroHttpRequest
buildFetchEarningsRatesPageRequestWith urls accessToken tenantId page =
    buildXeroPayrollGetRequest accessToken tenantId earningsRatesPageUrl []
    where
        earningsRatesPageUrl =
            urls.xeroPayrollV2BaseUrl
                <> "/earningsRates"
                <> TextEncoding.decodeUtf8 (URI.renderQuery True [("page", Just (TextEncoding.encodeUtf8 (tshow page)))])

buildFetchPayrollCalendarsRequest :: Text -> Text -> XeroHttpRequest
buildFetchPayrollCalendarsRequest =
    buildFetchPayrollCalendarsRequestWith defaultXeroRequestBaseUrls

buildFetchPayrollCalendarsRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildFetchPayrollCalendarsRequestWith urls accessToken tenantId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollBaseUrl <> "/PayrollCalendars") []

buildFetchAccountsRequest :: Text -> Text -> XeroHttpRequest
buildFetchAccountsRequest =
    buildFetchAccountsRequestWith defaultXeroRequestBaseUrls

buildFetchAccountsRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildFetchAccountsRequestWith urls accessToken tenantId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroAccountingBaseUrl <> "/Accounts") []

buildFetchPayrollSettingsAccountsRequest :: Text -> Text -> XeroHttpRequest
buildFetchPayrollSettingsAccountsRequest =
    buildFetchPayrollSettingsAccountsRequestWith defaultXeroRequestBaseUrls

buildFetchPayrollSettingsAccountsRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroHttpRequest
buildFetchPayrollSettingsAccountsRequestWith urls accessToken tenantId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollBaseUrl <> "/Settings") []

buildFetchPayRunsRequest :: Text -> Text -> XeroPayRunQuery -> XeroHttpRequest
buildFetchPayRunsRequest =
    buildFetchPayRunsRequestWith defaultXeroRequestBaseUrls

buildFetchPayRunsRequestWith :: XeroRequestBaseUrls -> Text -> Text -> XeroPayRunQuery -> XeroHttpRequest
buildFetchPayRunsRequestWith urls accessToken tenantId query =
    buildXeroPayrollGetRequest accessToken tenantId (xeroPayRunsUrlWith urls query) (payRunQueryHeaders query)

buildCreateEarningsRateRequest :: Text -> Text -> Text -> XeroEarningsRateCreate -> XeroHttpRequest
buildCreateEarningsRateRequest =
    buildCreateEarningsRateRequestWith defaultXeroRequestBaseUrls

buildCreateEarningsRateRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> XeroEarningsRateCreate -> XeroHttpRequest
buildCreateEarningsRateRequestWith urls accessToken tenantId idempotencyKey earningsRate =
    buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollV2BaseUrl <> "/earningsRates") (xeroEarningsRateCreateJson earningsRate)

buildFetchTimesheetsForPeriodRequest :: Text -> Text -> Maybe Text -> Day -> Day -> Int -> XeroHttpRequest
buildFetchTimesheetsForPeriodRequest =
    buildFetchTimesheetsForPeriodRequestWith defaultXeroRequestBaseUrls

buildFetchTimesheetsForPeriodRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Maybe Text -> Day -> Day -> Int -> XeroHttpRequest
buildFetchTimesheetsForPeriodRequestWith urls accessToken tenantId maybeCalendarId periodStart periodEnd page =
    buildXeroPayrollGetRequest accessToken tenantId url []
  where
    params =
        maybe [] (\calendarId -> [("filter", Just (TextEncoding.encodeUtf8 ("payrollCalendarId==" <> calendarId)))]) maybeCalendarId
            <> [ ("startDate", Just (renderDay periodStart))
               , ("endDate", Just (renderDay periodEnd))
               ]
            -- Live Payroll AU v2 returns 400 for an empty filtered result when
            -- page=1 is explicit; the omitted first page has identical paging semantics.
            <> [("page", Just (TextEncoding.encodeUtf8 (tshow page))) | page > 1]
    url = urls.xeroPayrollV2BaseUrl <> "/Timesheets" <> TextEncoding.decodeUtf8 (URI.renderQuery True params)
    renderDay = cs . TimeFormat.formatTime defaultTimeLocale "%F"

buildFetchTimesheetDetailRequest :: Text -> Text -> Text -> XeroHttpRequest
buildFetchTimesheetDetailRequest =
    buildFetchTimesheetDetailRequestWith defaultXeroRequestBaseUrls

buildFetchTimesheetDetailRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> XeroHttpRequest
buildFetchTimesheetDetailRequestWith urls accessToken tenantId timesheetId =
    buildXeroPayrollGetRequest accessToken tenantId (urls.xeroPayrollV2BaseUrl <> "/Timesheets/" <> timesheetId) []

buildCreateTimesheetDraftV1Request :: Text -> Text -> Text -> XeroTimesheetDraft -> XeroHttpRequest
buildCreateTimesheetDraftV1Request =
    buildCreateTimesheetDraftV1RequestWith defaultXeroRequestBaseUrls

buildCreateTimesheetDraftV1RequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> XeroTimesheetDraft -> XeroHttpRequest
buildCreateTimesheetDraftV1RequestWith urls accessToken tenantId idempotencyKey draft =
    buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollBaseUrl <> "/Timesheets") (xeroTimesheetDraftV1Json draft)

buildCreateTimesheetDraftRequest :: Text -> Text -> Text -> XeroTimesheetDraft -> Either Text XeroHttpRequest
buildCreateTimesheetDraftRequest =
    buildCreateTimesheetDraftRequestWith defaultXeroRequestBaseUrls

buildCreateTimesheetDraftRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> XeroTimesheetDraft -> Either Text XeroHttpRequest
buildCreateTimesheetDraftRequestWith urls accessToken tenantId idempotencyKey draft = do
    body <- xeroTimesheetDraftV2Json draft
    pure (buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollV2BaseUrl <> "/Timesheets") body)

buildReplaceTimesheetDraftRequest :: Text -> Text -> Text -> Text -> XeroTimesheetDraft -> XeroHttpRequest
buildReplaceTimesheetDraftRequest =
    buildReplaceTimesheetDraftRequestWith defaultXeroRequestBaseUrls

buildReplaceTimesheetDraftRequestWith :: XeroRequestBaseUrls -> Text -> Text -> Text -> Text -> XeroTimesheetDraft -> XeroHttpRequest
buildReplaceTimesheetDraftRequestWith urls accessToken tenantId idempotencyKey timesheetId draft =
    buildXeroPayrollPostRequest accessToken tenantId idempotencyKey (urls.xeroPayrollBaseUrl <> "/Timesheets/" <> timesheetId) (xeroTimesheetDraftV1Json draft)

xeroEarningsRateCreateJson :: XeroEarningsRateCreate -> Aeson.Value
xeroEarningsRateCreateJson earningsRate =
    Aeson.object $
        [ "Name" Aeson..= earningsRate.xeroEarningsRateCreateName
        , "TypeOfUnits" Aeson..= earningsRate.xeroEarningsRateCreateTypeOfUnits
        , "EarningsType" Aeson..= earningsRate.xeroEarningsRateCreateEarningsType
        , "RateType" Aeson..= earningsRate.xeroEarningsRateCreateRateType
        , "IsSubjectToTax" Aeson..= earningsRate.xeroEarningsRateCreateIsSubjectToTax
        , "IsSubjectToSuper" Aeson..= earningsRate.xeroEarningsRateCreateIsSubjectToSuper
        , "IsReportableAsW1" Aeson..= earningsRate.xeroEarningsRateCreateIsReportableAsW1
        , "IsQualifyingEarnings" Aeson..= earningsRate.xeroEarningsRateCreateIsQualifyingEarnings
        ]
            <> maybe [] (\value -> ["RatePerUnit" Aeson..= value]) earningsRate.xeroEarningsRateCreateRatePerUnit
            <> maybe [] (\value -> ["AccountCode" Aeson..= value]) earningsRate.xeroEarningsRateCreateAccountCode
            <> maybe [] (\value -> ["ExpenseAccountID" Aeson..= value]) earningsRate.xeroEarningsRateCreateExpenseAccountId

xeroTimesheetDraftV1Json :: XeroTimesheetDraft -> Aeson.Value
xeroTimesheetDraftV1Json draft =
    Aeson.Array $ Vector.singleton $ Aeson.object
        [ "EmployeeID" Aeson..= draft.xeroTimesheetDraftEmployeeId
        , "StartDate" Aeson..= draft.xeroTimesheetDraftStartDate
        , "EndDate" Aeson..= draft.xeroTimesheetDraftEndDate
        , "Status" Aeson..= ("DRAFT" :: Text)
        , "TimesheetLines" Aeson..= map v1Line draft.xeroTimesheetDraftLines
        ]
  where
    v1Line line = Aeson.object $
        [ "EarningsRateID" Aeson..= line.xeroTimesheetDraftLineEarningsRateId
        , "NumberOfUnits" Aeson..= line.xeroTimesheetDraftLineQuantities
        ] <> maybe [] (\trackingId -> ["TrackingItemID" Aeson..= trackingId]) line.xeroTimesheetDraftLineTrackingItemId

xeroTimesheetDraftV2Json :: XeroTimesheetDraft -> Either Text Aeson.Value
xeroTimesheetDraftV2Json draft = do
    payrollCalendarId <- maybe (Left "A Payroll AU v2 timesheet create requires a payroll calendar id.") Right draft.xeroTimesheetDraftPayrollCalendarId
    validateTimesheetDraftQuantities draft
    pure $ Aeson.object
        [ "payrollCalendarID" Aeson..= payrollCalendarId
        , "employeeID" Aeson..= draft.xeroTimesheetDraftEmployeeId
        , "startDate" Aeson..= draft.xeroTimesheetDraftStartDate
        , "endDate" Aeson..= draft.xeroTimesheetDraftEndDate
        , "timesheetLines" Aeson..= concatMap datedLines draft.xeroTimesheetDraftLines
        ]
  where
    dates = [draft.xeroTimesheetDraftStartDate .. draft.xeroTimesheetDraftEndDate]
    datedLines line =
        [ Aeson.object $
            [ "date" Aeson..= date
            , "earningsRateID" Aeson..= line.xeroTimesheetDraftLineEarningsRateId
            , "numberOfUnits" Aeson..= quantity
            ] <> maybe [] (\trackingId -> ["trackingItemID" Aeson..= trackingId]) line.xeroTimesheetDraftLineTrackingItemId
        | (date, quantity) <- zip dates line.xeroTimesheetDraftLineQuantities
        , quantity /= 0
        ]

validateTimesheetDraftQuantities :: XeroTimesheetDraft -> Either Text ()
validateTimesheetDraftQuantities draft =
    unless (all ((== expectedCount) . length . (.xeroTimesheetDraftLineQuantities)) draft.xeroTimesheetDraftLines) $
        Left "Xero timesheet line quantities must contain exactly one value for every day in the pay period."
  where
    expectedCount = fromIntegral (diffDays draft.xeroTimesheetDraftEndDate draft.xeroTimesheetDraftStartDate) + 1

decodePersistedXeroTimesheetDraft :: Aeson.Value -> Either Text XeroTimesheetDraft
decodePersistedXeroTimesheetDraft value = do
    draft <- Bifunctor.first cs (AesonTypes.parseEither parseDraft value)
    validateTimesheetDraftQuantities draft
    pure draft
  where
    parseDraft (Aeson.Array values) =
        case Vector.toList values of
            [objectValue] -> parseDraft objectValue
            _ -> parserFailure "Expected one persisted Xero timesheet request object"
    parseDraft objectValue = Aeson.withObject "persisted Xero timesheet request" (\object -> do
        xeroTimesheetDraftPayrollCalendarId <- object Aeson..:? "PayrollCalendarID"
        xeroTimesheetDraftEmployeeId <- object Aeson..: "EmployeeID"
        xeroTimesheetDraftStartDate <- object Aeson..: "StartDate"
        xeroTimesheetDraftEndDate <- object Aeson..: "EndDate"
        lineValues <- object Aeson..: "TimesheetLines"
        xeroTimesheetDraftLines <- mapM parseLine lineValues
        pure XeroTimesheetDraft { .. }) objectValue
    parseLine = Aeson.withObject "persisted Xero timesheet line" \object -> do
        xeroTimesheetDraftLineEarningsRateId <- object Aeson..: "EarningsRateID"
        xeroTimesheetDraftLineTrackingItemId <- object Aeson..:? "TrackingItemID"
        xeroTimesheetDraftLineQuantities <- object Aeson..: "NumberOfUnits"
        pure XeroTimesheetDraftLine { .. }

buildXeroPayrollGetRequest :: Text -> Text -> Text -> [(HeaderName, ByteString)] -> XeroHttpRequest
buildXeroPayrollGetRequest accessToken tenantId url extraHeaders =
    XeroHttpRequest
        { xeroRequestMethod = "GET"
        , xeroRequestUrl = url
        , xeroRequestHeaders = xeroPayrollHeaders accessToken tenantId <> extraHeaders
        , xeroRequestBody = Nothing
        }

buildXeroPayrollPostRequest :: Text -> Text -> Text -> Text -> Aeson.Value -> XeroHttpRequest
buildXeroPayrollPostRequest accessToken tenantId idempotencyKey url body =
    XeroHttpRequest
        { xeroRequestMethod = "POST"
        , xeroRequestUrl = url
        , xeroRequestHeaders =
            xeroPayrollHeaders accessToken tenantId
                <> [ ("Idempotency-Key", TextEncoding.encodeUtf8 idempotencyKey)
                   , ("Content-Type", "application/json")
                   ]
        , xeroRequestBody = Just (XeroJsonBody body)
        }

xeroJsonAuthHeaders :: Text -> [(HeaderName, ByteString)]
xeroJsonAuthHeaders accessToken =
    [ ("Authorization", "Bearer " <> TextEncoding.encodeUtf8 accessToken)
    , ("Accept", "application/json")
    ]

xeroPayrollHeaders :: Text -> Text -> [(HeaderName, ByteString)]
xeroPayrollHeaders accessToken tenantId =
    xeroJsonAuthHeaders accessToken
        <> [("Xero-Tenant-Id", TextEncoding.encodeUtf8 tenantId)]

sendXeroJsonRequest :: Aeson.FromJSON value => Text -> XeroHttpRequest -> IO (Either XeroClientError value)
sendXeroJsonRequest label xeroRequest =
    withProviderTelemetrySpan "xero" (xeroTelemetryOperation label) (telemetryHttpMethod xeroRequest.xeroRequestMethod) isRight $
        handleXeroHttpExceptions do
            requestWithHeaders <- toHttpRequest xeroRequest
            response <- httpLBS requestWithHeaders
            annotateXeroResponse response
            decodeXeroResponse label response

sendXeroEmptyRequest :: Text -> XeroHttpRequest -> IO (Either XeroClientError ())
sendXeroEmptyRequest label xeroRequest =
    withProviderTelemetrySpan "xero" (xeroTelemetryOperation label) (telemetryHttpMethod xeroRequest.xeroRequestMethod) isRight $
        handleXeroHttpExceptions do
            requestWithHeaders <- toHttpRequest xeroRequest
            response <- httpLBS requestWithHeaders
            annotateXeroResponse response
            decodeXeroEmptyResponse label response

annotateXeroResponse :: Response body -> IO ()
annotateXeroResponse response = do
    let statusCode = getResponseStatusCode response
    addTelemetryAttributes
        [ ("http.response.status_code", toAttribute statusCode)
        , ("bepis.provider.status_class", toAttribute (httpStatusClass statusCode))
        ]

xeroTelemetryOperation :: Text -> Text
xeroTelemetryOperation label =
    fromMaybe "unknown" (lookup label knownOperations)
  where
    knownOperations =
        [ ("Xero token request", "token")
        , ("Xero connections request", "connections")
        , ("Xero payroll employees request", "employees")
        , ("Xero payroll earnings rates request", "earnings_rates")
        , ("Xero payroll calendars request", "payroll_calendars")
        , ("Xero accounts request", "accounts")
        , ("Xero payroll settings request", "payroll_settings")
        , ("Xero payroll pay runs request", "pay_runs")
        , ("Xero payroll earnings rate create request", "earnings_rate_create")
        , ("Xero payroll timesheets request", "timesheets")
        , ("Xero payroll period timesheets request", "period_timesheets")
        , ("Xero payroll timesheet detail request", "timesheet_detail_v2")
        , ("Xero payroll v1 timesheet create request", "timesheet_create_v1")
        , ("Xero payroll v2 timesheet create request", "timesheet_create_v2")
        , ("Xero payroll v1 timesheet replacement request", "timesheet_replace_v1")
        , ("Xero payroll employee request", "employee_detail")
        , ("Xero payroll employee pay template write", "employee_pay_template_write")
        , ("Xero disconnect request", "connection_delete")
        ]

toHttpRequest :: XeroHttpRequest -> IO Request
toHttpRequest xeroRequest = do
    request <- parseRequest (cs xeroRequest.xeroRequestUrl)
    let requestWithHeaders =
            request
                |> setRequestMethod xeroRequest.xeroRequestMethod
                |> applyRequestHeaders xeroRequest.xeroRequestHeaders
    pure case xeroRequest.xeroRequestBody of
        Nothing -> requestWithHeaders
        Just (XeroJsonBody body) -> setRequestBodyJSON body requestWithHeaders
        Just (XeroFormBody body) -> setRequestBodyURLEncoded body requestWithHeaders

applyRequestHeaders :: [(HeaderName, ByteString)] -> Request -> Request
applyRequestHeaders headers request =
    foldl' (\current (name, value) -> setRequestHeader name [value] current) request headers

xeroPayRunsUrl :: XeroPayRunQuery -> String
xeroPayRunsUrl query =
    cs (xeroPayRunsUrlWith defaultXeroRequestBaseUrls query)

xeroPayRunsUrlWith :: XeroRequestBaseUrls -> XeroPayRunQuery -> Text
xeroPayRunsUrlWith urls query =
    urls.xeroPayrollBaseUrl <> "/PayRuns" <> renderedQuery
    where
        params =
            catMaybes
                [ ("where",) . TextEncoding.encodeUtf8 <$> query.xeroPayRunWhere
                , ("order",) . TextEncoding.encodeUtf8 <$> query.xeroPayRunOrder
                , ("page",) . TextEncoding.encodeUtf8 . tshow <$> query.xeroPayRunPage
                ]
        renderedQuery = TextEncoding.decodeUtf8 (URI.renderQuery True (map (Bifunctor.second Just) params))

payRunQueryHeaders :: XeroPayRunQuery -> [(HeaderName, ByteString)]
payRunQueryHeaders query =
    maybe [] (\time -> [("If-Modified-Since", cs (TimeFormat.formatTime defaultTimeLocale "%a, %d %b %Y %H:%M:%S GMT" time))]) query.xeroPayRunIfModifiedSince

basicAuthorizationHeader :: XeroConfig -> ByteString
basicAuthorizationHeader config =
    "Basic " <> Base64.encode (TextEncoding.encodeUtf8 (config.clientId <> ":" <> config.clientSecret))

decodeXeroResponse :: Aeson.FromJSON value => Text -> Response LByteString.ByteString -> IO (Either XeroClientError value)
decodeXeroResponse label response = do
    let statusCode = getResponseStatusCode response
    let responseBody = getResponseBody response
    if statusCode < 200 || statusCode >= 300
        then pure (Left (xeroHttpResponseError label response))
        else case xeroSemanticErrorFromBody label responseBody of
            Just err -> pure (Left err)
            Nothing  -> decodeBody responseBody
    where
        decodeBody responseBody =
            case Aeson.eitherDecode responseBody of
                Left err      -> pure (Left (XeroDecodeError (cs err)))
                Right decoded -> pure (Right decoded)

xeroHttpResponseError :: Text -> Response LByteString.ByteString -> XeroClientError
xeroHttpResponseError label response =
    XeroHttpResponseError
        { statusCode = status
        , retryAfter = listToMaybe (getResponseHeader hRetryAfter response) >>= parseXeroRetryAfter
        , customerMessage = label <> " failed with status " <> tshow status <> xeroProviderMessageSuffix (getResponseBody response)
        }
    where
        status = getResponseStatusCode response

parseXeroRetryAfter :: ByteString -> Maybe XeroRetryAfter
parseXeroRetryAfter rawValue =
    let value = Text.strip (TextEncoding.decodeUtf8With lenientDecode rawValue)
     in case readMaybe (Text.unpack value) of
            Just seconds | seconds >= (0 :: Int) -> Just (XeroRetryAfterDelay seconds)
            _ -> XeroRetryAfterAt <$> parseTimeM True defaultTimeLocale "%a, %d %b %Y %H:%M:%S GMT" (Text.unpack value)

xeroProviderMessageSuffix :: LByteString.ByteString -> Text
xeroProviderMessageSuffix responseBody =
    case Aeson.decode responseBody of
        Just (Aeson.Object object) ->
            let maybeErrorType = nonEmptyText =<< firstPresent object ["Type", "type"]
                maybeMessage = nonEmptyText =<< firstPresent object ["Message", "message", "Detail", "detail", "Title", "title"]
                details = catMaybes [maybeErrorType, maybeMessage]
             in if null details then "" else ": " <> Text.intercalate ": " details
        _ -> ""
    where
        nonEmptyText (Aeson.String value)
            | not (Text.null (Text.strip value)) = Just (Text.strip value)
        nonEmptyText _ = Nothing

xeroSemanticErrorFromBody :: Text -> LByteString.ByteString -> Maybe XeroClientError
xeroSemanticErrorFromBody label responseBody = do
    Aeson.Object object <- Aeson.decode responseBody
    Aeson.String errorType <- firstPresent object ["Type", "type"]
    guard (not (Text.null (Text.strip errorType)))
    let maybeMessage =
            case firstPresent object ["Message", "message", "Detail", "detail", "Title", "title"] of
                Just (Aeson.String message) -> Just message
                _                           -> Nothing
    pure $
        XeroSemanticError $
            label
                <> " returned Xero "
                <> errorType
                <> maybe "" (": " <>) maybeMessage

decodeXeroEmptyResponse :: Text -> Response LByteString.ByteString -> IO (Either XeroClientError ())
decodeXeroEmptyResponse label response = do
    let statusCode = getResponseStatusCode response
    if statusCode < 200 || statusCode >= 300
        then pure (Left (xeroHttpResponseError label response))
        else pure (Right ())

handleXeroHttpExceptions :: IO (Either XeroClientError value) -> IO (Either XeroClientError value)
handleXeroHttpExceptions action =
    Exception.try action >>= \case
        Left exception
            | SafeException.isAsyncException exception -> Exception.throwIO (exception :: Exception.SomeException)
            | otherwise -> pure (Left (XeroHttpError "Xero request failed before receiving a response."))
        Right value -> pure value

