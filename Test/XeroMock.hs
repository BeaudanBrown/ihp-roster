module Test.XeroMock where

import Application.Helper.Xero
import qualified Control.Exception as Exception
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Char8 as ByteStringChar8
import qualified Data.ByteString.Lazy as LByteString
import qualified Data.IORef as IORef
import qualified Data.List as List
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.Text.IO as TextIO
import qualified Data.Time.Format as TimeFormat
import qualified Data.UUID as UUID
import qualified Data.Vector as Vector
import qualified Data.Yaml as Yaml
import IHP.Prelude
import Network.HTTP.Simple (Request, parseRequest, setRequestBodyJSON,
                            setRequestHeader, setRequestMethod)
import Network.HTTP.Types.Header (HeaderName)
import Network.HTTP.Types.Method (methodDelete, methodGet, methodPost)
import Network.HTTP.Types.Status (Status, status200, status204, status400,
                                  status404, status500)
import qualified Network.HTTP.Types.URI as URI
import qualified Network.Wai as Wai
import qualified Network.Wai.Handler.Warp as Warp
import Test.Hspec
import Text.Read (readMaybe)

data OpenApiSpec = OpenApiSpec
    { specPath     :: !FilePath
    , specText     :: !Text
    , specDocument :: !Aeson.Value
    }

data PathMatch
    = CaseSensitivePath
    | CaseInsensitivePath
    deriving (Eq, Show)

data BodyContract
    = NoRequestBody
    | FormRequestFields [ByteString]
    | JsonObjectWithArrayField Text
    | JsonObjectWithFields [Text]
    | JsonArrayBody
    deriving (Eq, Show)

data StrictMockResponses = StrictMockResponses
    { strictMockTimesheetListResponses   :: !(Maybe [Wai.Response])
    , strictMockTimesheetCreateResponses :: !(Maybe [Wai.Response])
    , strictMockTimesheetUpdateResponses :: !(Maybe [Wai.Response])
    , strictMockEarningsRateResponses    :: ![Wai.Response]
    }

defaultStrictMockResponses :: StrictMockResponses
defaultStrictMockResponses =
    StrictMockResponses
        { strictMockTimesheetListResponses = Nothing
        , strictMockTimesheetCreateResponses = Nothing
        , strictMockTimesheetUpdateResponses = Nothing
        , strictMockEarningsRateResponses = []
        }

data XeroEndpointContract = XeroEndpointContract
    { contractName             :: !Text
    , contractSpecServer       :: !(Maybe Text)
    , contractRequestServer    :: !Text
    , contractSpecPath         :: !Text
    , contractMethod           :: !ByteString
    , contractRequestPath      :: !Text
    , contractPathMatch        :: !PathMatch
    , contractRequiredHeaders  :: ![HeaderName]
    , contractDocumentedParams :: ![Text]
    , contractAllowedQueries   :: ![ByteString]
    , contractBody             :: !BodyContract
    }
    deriving (Eq, Show)

testConfig :: XeroConfig
testConfig =
    XeroConfig
        { clientId = "client-id"
        , clientSecret = "client-secret"
        , redirectUri = "http://localhost:8000/XeroOAuthCallback"
        , tokenEncryptionKey = "unused"
        }

xeroPayrollServer :: Text
xeroPayrollServer = "https://api.xero.com/payroll.xro/1.0"

xeroPayrollV2Server :: Text
xeroPayrollV2Server = "https://api.xero.com/payroll.xro/2.0"

testConnectionId, testTenantId, testTimesheetId, testCalendarId, testEmployeeId, testLineId, testEarningsRateId, testAccountId, testPayRunId :: Text
testConnectionId = "00000000-0000-4000-8000-000000000000"
testTenantId = "99999999-9999-4999-8999-999999999999"
testTimesheetId = "11111111-1111-4111-8111-111111111111"
testCalendarId = "22222222-2222-4222-8222-222222222222"
testEmployeeId = "33333333-3333-4333-8333-333333333333"
testLineId = "44444444-4444-4444-8444-444444444444"
testEarningsRateId = "55555555-5555-4555-8555-555555555555"
testAccountId = "66666666-6666-4666-8666-666666666666"
testPayRunId = "77777777-7777-4777-8777-777777777777"

loadOpenApiSpec :: FilePath -> IO OpenApiSpec
loadOpenApiSpec specPath = do
    specText <- TextIO.readFile specPath
    specDocument <- Yaml.decodeFileEither specPath >>= either (error . show) pure
    pure OpenApiSpec { .. }

loadXeroOpenApiSpecs :: IO (OpenApiSpec, OpenApiSpec)
loadXeroOpenApiSpecs = do
    identitySpec <- loadOpenApiSpec "vendor/xero-openapi/xero-identity.yaml"
    payrollSpec <- loadOpenApiSpec "vendor/xero-openapi/xero-payroll-au.yaml"
    pure (identitySpec, payrollSpec)

xeroRequestContractCases :: OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> [(OpenApiSpec, XeroEndpointContract, XeroHttpRequest)]
xeroRequestContractCases identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec =
    [ (identitySpec, tokenContract "token exchange" (FormRequestFields ["grant_type", "code", "redirect_uri"]), buildExchangeCodeForTokenRequest testConfig "auth-code")
    , (identitySpec, tokenContract "token refresh" (FormRequestFields ["grant_type", "refresh_token"]), buildRefreshXeroTokenRequest testConfig "refresh-token")
    , (identitySpec, identityContract "connections list" "GET" "/Connections" "/connections" NoRequestBody, buildFetchConnectedTenantsRequest "access-token")
    , (identitySpec, identityContract "connection delete" "DELETE" "/Connections/{id}" "/connections/connection-id" NoRequestBody, buildDeleteXeroConnectionRequest "access-token" "connection-id")
    , (payrollSpec, payrollReadContract "employees list" "/Employees" "/Employees" [], buildFetchPayrollEmployeesRequest "access-token" "tenant-id")
    , (earningsRatesSpec, payrollEarningsRateReadContract "earnings rates list" "/earningsRates", buildFetchEarningsRatesRequest "access-token" "tenant-id")
    , (payrollSpec, payrollReadContract "payroll calendars list" "/PayrollCalendars" "/PayrollCalendars" [], buildFetchPayrollCalendarsRequest "access-token" "tenant-id")
    , (accountingSpec, accountingReadContract "accounts list" "/Accounts" "/Accounts", buildFetchAccountsRequest "access-token" "tenant-id")
    , (payrollSpec, payrollReadContract "payroll settings accounts" "/Settings" "/Settings" [], buildFetchPayrollSettingsAccountsRequest "access-token" "tenant-id")
    , ( payrollSpec
      , (payrollReadContract "pay runs list" "/PayRuns" "/PayRuns" ["where", "order", "page", "If-Modified-Since"]) { contractAllowedQueries = ["where", "order", "page"] }
      , buildFetchPayRunsRequest "access-token" "tenant-id" samplePayRunQuery
      )
    , ( payrollV2Spec
      , (payrollReadContract "period timesheets list" "/Timesheets" "/Timesheets" ["filter", "startDate", "endDate", "page"])
            { contractSpecServer = Just xeroPayrollV2Server
            , contractRequestServer = xeroPayrollV2Server
            , contractAllowedQueries = ["filter", "startDate", "endDate", "page"]
            }
      , buildFetchTimesheetsForPeriodRequest "access-token" "tenant-id" (Just "calendar-id") (fromGregorian 2026 5 4) (fromGregorian 2026 5 10) 2
      )
    , (payrollV2Spec, payrollV2ReadContract "timesheet detail" "/Timesheets/{TimesheetID}" "/Timesheets/timesheet-id" [], buildFetchTimesheetDetailRequest "access-token" "tenant-id" "timesheet-id")
    , (earningsRatesSpec, payrollEarningsRateCreateContract "earnings rate create" "/earningsRates", buildCreateEarningsRateRequest "access-token" "tenant-id" "idem-pay-items" sampleEarningsRateCreate)
    , (payrollSpec, payrollWriteContract "timesheet create v1" "/Timesheets" "/Timesheets" JsonArrayBody, buildCreateTimesheetDraftV1Request "access-token" "tenant-id" "idem-create-v1" sampleTimesheetDraft)
    , (payrollV2Spec, payrollV2WriteContract "timesheet create v2" "/Timesheets" "/Timesheets" (JsonObjectWithFields ["payrollCalendarID", "employeeID", "startDate", "endDate", "timesheetLines"]), either (error . cs) id (buildCreateTimesheetDraftRequest "access-token" "tenant-id" "idem-create-v2" sampleTimesheetDraft))
    , (payrollSpec, payrollWriteContract "timesheet replace v1" "/Timesheets/{TimesheetID}" "/Timesheets/timesheet-id" JsonArrayBody, buildReplaceTimesheetDraftRequest "access-token" "tenant-id" "idem-update" "timesheet-id" sampleTimesheetDraft)
    ]

tokenContract :: Text -> BodyContract -> XeroEndpointContract
tokenContract name body =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Nothing
        , contractRequestServer = "https://identity.xero.com"
        , contractSpecPath = "/connect/token"
        , contractMethod = "POST"
        , contractRequestPath = "/connect/token"
        , contractPathMatch = CaseSensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept", "Content-Type"]
        , contractDocumentedParams = []
        , contractAllowedQueries = []
        , contractBody = body
        }

identityContract :: Text -> ByteString -> Text -> Text -> BodyContract -> XeroEndpointContract
identityContract name method specPath requestPath body =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Just "https://api.xero.com"
        , contractRequestServer = "https://api.xero.com"
        , contractSpecPath = specPath
        , contractMethod = method
        , contractRequestPath = requestPath
        , contractPathMatch = CaseInsensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept"]
        , contractDocumentedParams = []
        , contractAllowedQueries = []
        , contractBody = body
        }

payrollReadContract :: Text -> Text -> Text -> [Text] -> XeroEndpointContract
payrollReadContract name specPath requestPath documentedParams =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Just xeroPayrollServer
        , contractRequestServer = xeroPayrollServer
        , contractSpecPath = specPath
        , contractMethod = "GET"
        , contractRequestPath = requestPath
        , contractPathMatch = CaseSensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept", "Xero-Tenant-Id"]
        , contractDocumentedParams = documentedParams
        , contractAllowedQueries = []
        , contractBody = NoRequestBody
        }

payrollV2ReadContract :: Text -> Text -> Text -> [Text] -> XeroEndpointContract
payrollV2ReadContract name specPath requestPath documentedParams =
    (payrollReadContract name specPath requestPath documentedParams)
        { contractSpecServer = Just xeroPayrollV2Server
        , contractRequestServer = xeroPayrollV2Server
        }

accountingReadContract :: Text -> Text -> Text -> XeroEndpointContract
accountingReadContract name specPath requestPath =
    (payrollReadContract name specPath requestPath [])
        { contractSpecServer = Just "https://api.xero.com/api.xro/2.0"
        , contractRequestServer = "https://api.xero.com/api.xro/2.0"
        }

payrollWriteContract :: Text -> Text -> Text -> BodyContract -> XeroEndpointContract
payrollWriteContract name specPath requestPath body =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Just xeroPayrollServer
        , contractRequestServer = xeroPayrollServer
        , contractSpecPath = specPath
        , contractMethod = "POST"
        , contractRequestPath = requestPath
        , contractPathMatch = CaseSensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept", "Xero-Tenant-Id", "Idempotency-Key", "Content-Type"]
        , contractDocumentedParams = ["Idempotency-Key"]
        , contractAllowedQueries = []
        , contractBody = body
        }

payrollV2WriteContract :: Text -> Text -> Text -> BodyContract -> XeroEndpointContract
payrollV2WriteContract name specPath requestPath body =
    (payrollWriteContract name specPath requestPath body)
        { contractSpecServer = Just xeroPayrollV2Server
        , contractRequestServer = xeroPayrollV2Server
        }

payrollEarningsRateReadContract :: Text -> Text -> XeroEndpointContract
payrollEarningsRateReadContract name specPath =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Nothing
        , contractRequestServer = xeroPayrollV2Server
        , contractSpecPath = specPath
        , contractMethod = "GET"
        , contractRequestPath = "/earningsRates"
        , contractPathMatch = CaseSensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept", "Xero-Tenant-Id"]
        , contractDocumentedParams = ["page", "Xero-Tenant-Id"]
        , contractAllowedQueries = ["page"]
        , contractBody = NoRequestBody
        }

payrollEarningsRateCreateContract :: Text -> Text -> XeroEndpointContract
payrollEarningsRateCreateContract name specPath =
    XeroEndpointContract
        { contractName = name
        , contractSpecServer = Nothing
        , contractRequestServer = xeroPayrollV2Server
        , contractSpecPath = specPath
        , contractMethod = "POST"
        , contractRequestPath = "/earningsRates"
        , contractPathMatch = CaseSensitivePath
        , contractRequiredHeaders = ["Authorization", "Accept", "Xero-Tenant-Id", "Idempotency-Key", "Content-Type"]
        , contractDocumentedParams = ["Idempotency-Key", "Xero-Tenant-Id"]
        , contractAllowedQueries = []
        , contractBody = JsonObjectWithFields ["Name", "EarningsType", "RateType"]
        }

samplePayItemsBody :: Aeson.Value
samplePayItemsBody =
    Aeson.object
        [ "EarningsRates" Aeson..= [sampleEarningsRateBody]
        ]

sampleEarningsRateBody :: Aeson.Value
sampleEarningsRateBody =
    Aeson.object
        [ "Name" Aeson..= ("Bepis - Ordinary" :: Text)
        , "EarningsType" Aeson..= ("ORDINARYTIMEEARNINGS" :: Text)
        , "RateType" Aeson..= ("RATEPERUNIT" :: Text)
        , "TypeOfUnits" Aeson..= ("Hours" :: Text)
        ]

sampleEarningsRateCreate :: XeroEarningsRateCreate
sampleEarningsRateCreate =
    XeroEarningsRateCreate "Bepis - Ordinary" "Hours" "ORDINARYTIMEEARNINGS" "RATEPERUNIT" Nothing True True True True Nothing Nothing

sampleTimesheetArrayBody :: Aeson.Value
sampleTimesheetArrayBody =
    Aeson.Array (Vector.fromList [sampleTimesheetObject])

sampleTimesheetObject :: Aeson.Value
sampleTimesheetObject =
    Aeson.object
        [ "EmployeeID" Aeson..= testEmployeeId
        , "StartDate" Aeson..= ("2026-05-04" :: Text)
        , "EndDate" Aeson..= ("2026-05-10" :: Text)
        , "Status" Aeson..= ("DRAFT" :: Text)
        , "TimesheetLines" Aeson..= [Aeson.object ["EarningsRateID" Aeson..= ("earnings-id" :: Text), "NumberOfUnits" Aeson..= ([2 :: Int, 0, 0, 0, 0, 0, 0] :: [Int])]]
        ]

sampleTimesheetDraft :: XeroTimesheetDraft
sampleTimesheetDraft =
    XeroTimesheetDraft
        { xeroTimesheetDraftPayrollCalendarId = Just testCalendarId
        , xeroTimesheetDraftEmployeeId = testEmployeeId
        , xeroTimesheetDraftStartDate = fromGregorian 2026 5 4
        , xeroTimesheetDraftEndDate = fromGregorian 2026 5 10
        , xeroTimesheetDraftLines = [XeroTimesheetDraftLine testEarningsRateId Nothing [2, 0, 0, 0, 0, 0, 0]]
        }

samplePayRunQuery :: XeroPayRunQuery
samplePayRunQuery =
    XeroPayRunQuery
        { xeroPayRunIfModifiedSince = Just (UTCTime (fromGregorian 2026 4 30) (secondsToDiffTime 3723))
        , xeroPayRunWhere = Just "PayrollCalendarID==Guid(\"calendar-id\")"
        , xeroPayRunOrder = Just "PayRunPeriodStartDate DESC"
        , xeroPayRunPage = Just 2
        }

validateXeroRequest :: OpenApiSpec -> XeroEndpointContract -> XeroHttpRequest -> Expectation
validateXeroRequest spec contract request = do
    validateXeroRequestStructure spec contract request
    assertRequestBodyMatchesOpenApiSchema spec contract request

validateXeroRequestStructure :: OpenApiSpec -> XeroEndpointContract -> XeroHttpRequest -> Expectation
validateXeroRequestStructure spec contract request = do
    assertContractSpecOperation spec contract
    request.xeroRequestMethod `shouldBe` contract.contractMethod
    assertRequestPath contract request
    assertRequiredHeaders contract request
    assertAllowedQueryParams contract request
    assertBodyContract contract request

assertContractSpecOperation :: OpenApiSpec -> XeroEndpointContract -> Expectation
assertContractSpecOperation spec contract
    | contract.contractSpecPath == "/connect/token" =
        assertSpecContains spec "tokenUrl: https://identity.xero.com/connect/token"
    | "/current-docs/" `Text.isPrefixOf` contract.contractSpecPath =
        pure ()
    | otherwise = do
        forM_ contract.contractSpecServer (assertSpecServer spec)
        assertSpecOperation spec contract.contractSpecPath (Text.toLower (TextEncoding.decodeUtf8 contract.contractMethod))
        when ("Authorization" `elem` contract.contractRequiredHeaders) do
            assertOperationOrSpecContains spec contract "OAuth2:"
        forM_ contract.contractDocumentedParams \paramName ->
            assertOperationOrSpecContains spec contract ("name: " <> paramName)

assertRequestPath :: XeroEndpointContract -> XeroHttpRequest -> Expectation
assertRequestPath contract request = do
    let expectedUrl = contract.contractRequestServer <> contract.contractRequestPath
    case contract.contractPathMatch of
        CaseSensitivePath ->
            requestUrlWithoutQuery request `shouldBe` expectedUrl
        CaseInsensitivePath ->
            Text.toLower (requestUrlWithoutQuery request) `shouldBe` Text.toLower expectedUrl

assertRequiredHeaders :: XeroEndpointContract -> XeroHttpRequest -> Expectation
assertRequiredHeaders contract request =
    forM_ contract.contractRequiredHeaders \name ->
        shouldSatisfyWithMessage
            (headerValue name request)
            isJust
            (contract.contractName <> " missing required header " <> cs (show name))

assertAllowedQueryParams :: XeroEndpointContract -> XeroHttpRequest -> Expectation
assertAllowedQueryParams contract request = do
    let actualQueryKeys = List.sort (List.nub (map fst (requestQueryParams request)))
    let expectedQueryKeys = List.sort contract.contractAllowedQueries
    actualQueryKeys `shouldBe` expectedQueryKeys

assertBodyContract :: XeroEndpointContract -> XeroHttpRequest -> Expectation
assertBodyContract contract request =
    case contract.contractBody of
        NoRequestBody ->
            request.xeroRequestBody `shouldBe` Nothing
        FormRequestFields expectedFields ->
            case request.xeroRequestBody of
                Just (XeroFormBody fields) ->
                    List.sort (map fst fields) `shouldBe` List.sort expectedFields
                _ ->
                    expectationFailure (cs (contract.contractName <> " should use a form body"))
        JsonObjectWithArrayField field ->
            case request.xeroRequestBody of
                Just (XeroJsonBody value) ->
                    shouldSatisfyWithMessage
                        value
                        (hasArrayField field)
                        (contract.contractName <> " should use JSON object envelope with " <> field <> " array")
                _ ->
                    expectationFailure (cs (contract.contractName <> " should use a JSON body"))
        JsonObjectWithFields fields ->
            case request.xeroRequestBody of
                Just (XeroJsonBody (Aeson.Object object)) ->
                    forM_ fields \field ->
                        shouldSatisfyWithMessage
                            (KeyMap.lookup (Key.fromText field) object)
                            isJust
                            (contract.contractName <> " should include JSON field " <> field)
                Just (XeroJsonBody _) ->
                    expectationFailure (cs (contract.contractName <> " should use a JSON object body"))
                _ ->
                    expectationFailure (cs (contract.contractName <> " should use a JSON body"))
        JsonArrayBody ->
            case request.xeroRequestBody of
                Just (XeroJsonBody value) ->
                    shouldSatisfyWithMessage
                        value
                        isJsonArray
                        (contract.contractName <> " should use OpenAPI array body envelope")
                _ ->
                    expectationFailure (cs (contract.contractName <> " should use a JSON body"))

assertRequestBodyMatchesOpenApiSchema :: OpenApiSpec -> XeroEndpointContract -> XeroHttpRequest -> Expectation
assertRequestBodyMatchesOpenApiSchema spec contract request =
    case request.xeroRequestBody of
        Just (XeroJsonBody body) ->
            case operationJsonSchema spec contract.contractSpecPath (Text.toLower (TextEncoding.decodeUtf8 contract.contractMethod)) ["requestBody", "content", "application/json", "schema"] of
                Nothing -> expectationFailure (cs (contract.contractName <> " has a JSON body but no OpenAPI request schema"))
                Just schema -> assertJsonMatchesSchema spec schema body
        _ -> pure ()

assertResponseMatchesOpenApiSchema :: OpenApiSpec -> Text -> Text -> Aeson.Value -> Expectation
assertResponseMatchesOpenApiSchema spec path method body =
    case operationJsonSchema spec path method ["responses", "200", "content", "application/json", "schema"] of
        Nothing -> expectationFailure (cs ("Missing OpenAPI 200 JSON response schema for " <> method <> " " <> path))
        Just schema -> assertJsonMatchesSchema spec schema body

operationJsonSchema :: OpenApiSpec -> Text -> Text -> [Text] -> Maybe Aeson.Value
operationJsonSchema spec path method suffix =
    lookupJsonPath (["paths", path, method] <> suffix) spec.specDocument

lookupJsonPath :: [Text] -> Aeson.Value -> Maybe Aeson.Value
lookupJsonPath [] value = Just value
lookupJsonPath (key : rest) (Aeson.Object object) =
    KeyMap.lookup (Key.fromText key) object >>= lookupJsonPath rest
lookupJsonPath _ _ = Nothing

assertJsonMatchesSchema :: OpenApiSpec -> Aeson.Value -> Aeson.Value -> Expectation
assertJsonMatchesSchema spec schema value =
    case validateJsonSchema spec [] schema value of
        Left message -> expectationFailure (cs message)
        Right () -> pure ()

validateJsonSchema :: OpenApiSpec -> [Text] -> Aeson.Value -> Aeson.Value -> Either Text ()
validateJsonSchema spec path (Aeson.Object schema) value
    | Just (Aeson.String ref) <- KeyMap.lookup "$ref" schema =
        maybe (Left (atPath path ("unresolved schema reference " <> ref))) (\resolved -> validateJsonSchema spec path resolved value) (resolveLocalSchemaRef spec ref)
    | value == Aeson.Null
    , KeyMap.lookup "nullable" schema == Just (Aeson.Bool True) = Right ()
    | Just (Aeson.Array alternatives) <- KeyMap.lookup "oneOf" schema = validateAlternativeSchemas alternatives
    | Just (Aeson.Array alternatives) <- KeyMap.lookup "anyOf" schema = validateAlternativeSchemas alternatives
    | Just (Aeson.Array schemas) <- KeyMap.lookup "allOf" schema = mapM_ (\child -> validateJsonSchema spec path child value) (Vector.toList schemas)
    | otherwise = do
        validateSchemaType
        validateEnum
        validateFormat
        validateBounds
        validateObject
        validateArray
  where
    validateAlternativeSchemas alternatives =
        case mapMaybe (either (const Nothing) Just . (\candidate -> validateJsonSchema spec path candidate value)) (Vector.toList alternatives) of
            _ : _ -> Right ()
            [] -> Left (atPath path "value does not match any permitted schema")
    validateSchemaType =
        case KeyMap.lookup "type" schema of
            Just (Aeson.String "object") | not (isObject value) -> mismatch "object"
            Just (Aeson.String "array") | not (isArray value) -> mismatch "array"
            Just (Aeson.String "string") | not (isString value) -> mismatch "string"
            Just (Aeson.String "number") | not (isNumber value) -> mismatch "number"
            Just (Aeson.String "integer") | not (isIntegerNumber value) -> mismatch "integer"
            Just (Aeson.String "boolean") | not (isBoolean value) -> mismatch "boolean"
            _ -> Right ()
    validateEnum =
        case KeyMap.lookup "enum" schema of
            Just (Aeson.Array allowed) | value `notElem` Vector.toList allowed -> Left (atPath path "value is outside the OpenAPI enum")
            _ -> Right ()
    validateFormat =
        case (KeyMap.lookup "format" schema, value) of
            (Just (Aeson.String "uuid"), Aeson.String text)
                | isNothing (UUID.fromText text) -> Left (atPath path "string is not a UUID")
            (Just (Aeson.String "date"), Aeson.String text)
                | isNothing (TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale "%F" (cs text) :: Maybe Day) -> Left (atPath path "string is not an ISO date")
            (Just (Aeson.String "date-time"), Aeson.String text)
                | isNothing (TimeFormat.parseTimeM True TimeFormat.defaultTimeLocale "%Y-%m-%dT%H:%M:%S%QZ" (cs text) :: Maybe UTCTime) -> Left (atPath path "string is not an ISO UTC date-time")
            _ -> Right ()
    validateBounds = do
        case (KeyMap.lookup "minLength" schema, value) of
            (Just (Aeson.Number minimumLength), Aeson.String text)
                | fromIntegral (Text.length text) < minimumLength -> Left (atPath path "string is shorter than minLength")
            _ -> Right ()
        case (KeyMap.lookup "maxLength" schema, value) of
            (Just (Aeson.Number maximumLength), Aeson.String text)
                | fromIntegral (Text.length text) > maximumLength -> Left (atPath path "string is longer than maxLength")
            _ -> Right ()
        case (KeyMap.lookup "minItems" schema, value) of
            (Just (Aeson.Number minimumItems), Aeson.Array values)
                | fromIntegral (Vector.length values) < minimumItems -> Left (atPath path "array has fewer than minItems")
            _ -> Right ()
        case (KeyMap.lookup "maxItems" schema, value) of
            (Just (Aeson.Number maximumItems), Aeson.Array values)
                | fromIntegral (Vector.length values) > maximumItems -> Left (atPath path "array has more than maxItems")
            _ -> Right ()
        case (KeyMap.lookup "minimum" schema, value) of
            (Just (Aeson.Number minimumValue), Aeson.Number number)
                | number < minimumValue -> Left (atPath path "number is below minimum")
            _ -> Right ()
        case (KeyMap.lookup "maximum" schema, value) of
            (Just (Aeson.Number maximumValue), Aeson.Number number)
                | number > maximumValue -> Left (atPath path "number is above maximum")
            _ -> Right ()
    validateObject =
        case value of
            Aeson.Object object -> do
                case KeyMap.lookup "required" schema of
                    Just (Aeson.Array required) -> forM_ (Vector.toList required) \case
                        Aeson.String field
                            | not (KeyMap.member (Key.fromText field) object) -> Left (atPath (path <> [field]) "required field is missing")
                        _ -> Right ()
                    _ -> Right ()
                case KeyMap.lookup "properties" schema of
                    Just (Aeson.Object properties) ->
                        forM_ (KeyMap.toList properties) \(field, fieldSchema) ->
                            forM_ (KeyMap.lookup field object) (validateJsonSchema spec (path <> [Key.toText field]) fieldSchema)
                    _ -> Right ()
            _ -> Right ()
    validateArray =
        case (value, KeyMap.lookup "items" schema) of
            (Aeson.Array values, Just itemSchema) ->
                forM_ (zip [0 :: Int ..] (Vector.toList values)) \(index, item) ->
                    validateJsonSchema spec (path <> [tshow index]) itemSchema item
            _ -> Right ()
    mismatch expected = Left (atPath path ("expected " <> expected <> ", got " <> jsonValueType value))
    isObject Aeson.Object {} = True
    isObject _ = False
    isArray Aeson.Array {} = True
    isArray _ = False
    isString Aeson.String {} = True
    isString _ = False
    isNumber Aeson.Number {} = True
    isNumber _ = False
    isIntegerNumber (Aeson.Number number) = fromInteger (round number) == number
    isIntegerNumber _ = False
    isBoolean Aeson.Bool {} = True
    isBoolean _ = False
validateJsonSchema _ path _ _ = Left (atPath path "OpenAPI schema node is not an object")

resolveLocalSchemaRef :: OpenApiSpec -> Text -> Maybe Aeson.Value
resolveLocalSchemaRef spec ref = do
    pointer <- Text.stripPrefix "#/" ref
    lookupJsonPath (map unescapePointer (Text.splitOn "/" pointer)) spec.specDocument
  where
    unescapePointer = Text.replace "~1" "/" . Text.replace "~0" "~"

atPath :: [Text] -> Text -> Text
atPath [] message = message
atPath path message = Text.intercalate "." path <> ": " <> message

jsonValueType :: Aeson.Value -> Text
jsonValueType Aeson.Object {} = "object"
jsonValueType Aeson.Array {} = "array"
jsonValueType Aeson.String {} = "string"
jsonValueType Aeson.Number {} = "number"
jsonValueType Aeson.Bool {} = "boolean"
jsonValueType Aeson.Null = "null"

assertOperationOrSpecContains :: OpenApiSpec -> XeroEndpointContract -> Text -> Expectation
assertOperationOrSpecContains spec contract expected =
    case operationBlock spec contract.contractSpecPath (Text.toLower (TextEncoding.decodeUtf8 contract.contractMethod)) of
        Just block | expected `Text.isInfixOf` block -> pure ()
        _ | expected `Text.isInfixOf` spec.specText -> pure ()
        _ -> expectationFailure ("Missing documented contract fragment for " <> cs contract.contractName <> ": " <> cs expected)

requestQueryParams :: XeroHttpRequest -> [(ByteString, Maybe ByteString)]
requestQueryParams request =
    case Text.breakOn "?" request.xeroRequestUrl of
        (_url, query)
            | Text.null query -> []
            | otherwise -> URI.parseQuery (TextEncoding.encodeUtf8 query)

shouldSatisfyWithMessage :: Show value => value -> (value -> Bool) -> Text -> Expectation
shouldSatisfyWithMessage value predicate message =
    unless (predicate value) (expectationFailure (cs (message <> ": " <> tshow value)))

withStrictXeroMock :: OpenApiSpec -> OpenApiSpec -> (XeroRequestBaseUrls -> IO a) -> IO a
withStrictXeroMock identitySpec payrollSpec action =
    withStrictXeroMockBaseUrl identitySpec payrollSpec (action . xeroRequestBaseUrlsFor)

withStrictXeroMockEarningsRateResponse :: OpenApiSpec -> OpenApiSpec -> Aeson.Value -> (XeroRequestBaseUrls -> IO a) -> IO a
withStrictXeroMockEarningsRateResponse identitySpec payrollSpec earningsRateResponse action =
    withStrictXeroMockBaseUrlWithResponses
        identitySpec
        payrollSpec
        defaultStrictMockResponses { strictMockEarningsRateResponses = [jsonResponse status200 earningsRateResponse] }
        (action . xeroRequestBaseUrlsFor)

withStrictXeroMockTimesheetCreateResponses :: OpenApiSpec -> OpenApiSpec -> [Wai.Response] -> (XeroRequestBaseUrls -> IO a) -> IO a
withStrictXeroMockTimesheetCreateResponses identitySpec payrollSpec timesheetCreateResponses action =
    withStrictXeroMockBaseUrlWithResponses
        identitySpec
        payrollSpec
        defaultStrictMockResponses { strictMockTimesheetCreateResponses = Just timesheetCreateResponses }
        (action . xeroRequestBaseUrlsFor)

withStrictXeroMockTimesheetResponses :: OpenApiSpec -> OpenApiSpec -> [Wai.Response] -> [Wai.Response] -> [Wai.Response] -> (XeroRequestBaseUrls -> IO a) -> IO a
withStrictXeroMockTimesheetResponses identitySpec payrollSpec timesheetListResponses timesheetCreateResponses timesheetUpdateResponses action =
    withStrictXeroMockBaseUrlWithResponses
        identitySpec
        payrollSpec
        defaultStrictMockResponses
            { strictMockTimesheetListResponses = Just timesheetListResponses
            , strictMockTimesheetCreateResponses = Just timesheetCreateResponses
            , strictMockTimesheetUpdateResponses = Just timesheetUpdateResponses
            }
        (action . xeroRequestBaseUrlsFor)

withStrictXeroMockBaseUrl :: OpenApiSpec -> OpenApiSpec -> (Text -> IO a) -> IO a
withStrictXeroMockBaseUrl identitySpec payrollSpec action =
    withStrictXeroMockBaseUrlWithResponses identitySpec payrollSpec defaultStrictMockResponses action

withStrictXeroMockBaseUrlWithResponses :: OpenApiSpec -> OpenApiSpec -> StrictMockResponses -> (Text -> IO a) -> IO a
withStrictXeroMockBaseUrlWithResponses identitySpec payrollSpec responses action = do
    accountingSpec <- loadOpenApiSpec "vendor/xero-openapi/xero-accounting.yaml"
    payrollV2Spec <- loadOpenApiSpec "vendor/xero-openapi/xero-payroll-au-v2.yaml"
    earningsRatesSpec <- loadOpenApiSpec "vendor/xero-openapi/xero-payroll-au-v2-earnings-rates.local.yaml"
    timesheetListResponseRef <- IORef.newIORef responses.strictMockTimesheetListResponses
    timesheetCreateResponseRef <- IORef.newIORef responses.strictMockTimesheetCreateResponses
    timesheetUpdateResponseRef <- IORef.newIORef responses.strictMockTimesheetUpdateResponses
    earningsRateResponseRef <- IORef.newIORef responses.strictMockEarningsRateResponses
    scriptViolationsRef <- IORef.newIORef ([] :: [Text])
    result <- Warp.testWithApplication (pure (xeroStrictMockApp identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec timesheetListResponseRef timesheetCreateResponseRef timesheetUpdateResponseRef earningsRateResponseRef scriptViolationsRef)) \port ->
        action ("http://127.0.0.1:" <> tshow port)
    assertTimesheetScriptConsumed "list" timesheetListResponseRef
    assertTimesheetScriptConsumed "create" timesheetCreateResponseRef
    assertTimesheetScriptConsumed "update" timesheetUpdateResponseRef
    IORef.readIORef scriptViolationsRef >>= (`shouldBe` [])
    pure result

assertTimesheetScriptConsumed :: Text -> IORef.IORef (Maybe [Wai.Response]) -> Expectation
assertTimesheetScriptConsumed label responseRef =
    IORef.readIORef responseRef >>= \case
        Nothing -> pure ()
        Just [] -> pure ()
        Just remaining -> expectationFailure (cs ("Unconsumed scripted timesheet " <> label <> " responses: " <> tshow (length remaining)))

xeroRequestBaseUrlsFor :: Text -> XeroRequestBaseUrls
xeroRequestBaseUrlsFor baseUrl =
    XeroRequestBaseUrls
        { xeroIdentityTokenUrl = baseUrl <> "/connect/token"
        , xeroConnectionsUrl = baseUrl <> "/connections"
        , xeroPayrollBaseUrl = baseUrl <> "/payroll.xro/1.0"
        , xeroPayrollV2BaseUrl = baseUrl <> "/payroll.xro/2.0"
        , xeroAccountingBaseUrl = baseUrl <> "/api.xro/2.0"
        }

malformedMockRequests :: [(Text, Int, Text -> IO Request)]
malformedMockRequests =
    [ ( "missing Xero-Tenant-Id"
      , 400
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/1.0/Employees"))
            pure (request |> setRequestMethod "GET" |> setRequestHeader "Authorization" ["Bearer access-token"] |> setRequestHeader "Accept" ["application/json"])
      )
    , ( "missing Idempotency-Key"
      , 400
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/2.0/earningsRates"))
            pure
                ( request
                    |> setRequestMethod "POST"
                    |> setRequestHeader "Authorization" ["Bearer access-token"]
                    |> setRequestHeader "Accept" ["application/json"]
                    |> setRequestHeader "Xero-Tenant-Id" ["tenant-id"]
                    |> setRequestBodyJSON sampleEarningsRateBody
                )
      )
    , ( "wrong Timesheets body envelope"
      , 400
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/2.0/Timesheets"))
            pure
                ( request
                    |> setRequestMethod "POST"
                    |> setRequestHeader "Authorization" ["Bearer access-token"]
                    |> setRequestHeader "Accept" ["application/json"]
                    |> setRequestHeader "Xero-Tenant-Id" ["tenant-id"]
                    |> setRequestHeader "Idempotency-Key" ["idem-create"]
                    |> setRequestBodyJSON sampleTimesheetArrayBody
                )
      )
    , ( "unknown Timesheets query param"
      , 400
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/2.0/Timesheets?unexpected=1"))
            pure (request |> setRequestMethod "GET" |> setRequestHeader "Authorization" ["Bearer access-token"] |> setRequestHeader "Accept" ["application/json"] |> setRequestHeader "Xero-Tenant-Id" ["tenant-id"])
      )
    , ( "unexpected method"
      , 404
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/1.0/Employees"))
            pure (request |> setRequestMethod "DELETE" |> setRequestHeader "Authorization" ["Bearer access-token"] |> setRequestHeader "Accept" ["application/json"] |> setRequestHeader "Xero-Tenant-Id" ["tenant-id"])
      )
    , ( "unexpected path"
      , 404
      , \baseUrl -> do
            request <- parseRequest (cs (baseUrl <> "/payroll.xro/1.0/SuperFunds"))
            pure (request |> setRequestMethod "GET" |> setRequestHeader "Authorization" ["Bearer access-token"] |> setRequestHeader "Accept" ["application/json"] |> setRequestHeader "Xero-Tenant-Id" ["tenant-id"])
      )
    ]

fixedXeroResponse :: Status -> Aeson.Value -> (XeroRequestBaseUrls -> IO a) -> IO a
fixedXeroResponse status body =
    fixedXeroResponseWithHeaders status [] body

fixedXeroResponseWithHeaders :: Status -> [(HeaderName, ByteString)] -> Aeson.Value -> (XeroRequestBaseUrls -> IO a) -> IO a
fixedXeroResponseWithHeaders status headers body =
    fixedXeroRawResponseWithHeaders status headers (Aeson.encode body)

fixedXeroRawResponse :: Status -> LByteString.ByteString -> (XeroRequestBaseUrls -> IO a) -> IO a
fixedXeroRawResponse status body =
    fixedXeroRawResponseWithHeaders status [] body

fixedXeroRawResponseWithHeaders :: Status -> [(HeaderName, ByteString)] -> LByteString.ByteString -> (XeroRequestBaseUrls -> IO a) -> IO a
fixedXeroRawResponseWithHeaders status headers body action =
    Warp.testWithApplication (pure app) \port ->
        action (xeroRequestBaseUrlsFor ("http://127.0.0.1:" <> tshow port))
    where
        app _ respond =
            respond (Wai.responseLBS status (("Content-Type", "application/json") : headers) body)

withPaginatedEarningsRatesMock :: (XeroRequestBaseUrls -> IO a) -> IO a
withPaginatedEarningsRatesMock action =
    Warp.testWithApplication (pure app) \port ->
        action (xeroRequestBaseUrlsFor ("http://127.0.0.1:" <> tshow port))
    where
        app request respond
            | Wai.requestMethod request == methodGet && Wai.rawPathInfo request == "/payroll.xro/2.0/earningsRates" =
                respond (jsonResponse status200 (paginatedEarningsRatesFixture (payItemsPage request)))
            | otherwise =
                respond (jsonResponse status404 (Aeson.object ["error" Aeson..= ("unexpected paginated earnings rates mock endpoint" :: Text)]))

payItemsPage :: Wai.Request -> Int
payItemsPage request =
    case lookup "page" (URI.parseQuery (Wai.rawQueryString request)) >>= id of
        Just value -> fromMaybe 1 (readMaybe (ByteStringChar8.unpack value))
        Nothing    -> 1

paginatedEarningsRatesFixture :: Int -> Aeson.Value
paginatedEarningsRatesFixture page =
    Aeson.object ["earningsRates" Aeson..= earningsRatesForPage page]

earningsRatesForPage :: Int -> [Aeson.Value]
earningsRatesForPage 1 = map payItemsPageRate [1 .. 100]
earningsRatesForPage 2 = [payItemsPageRate 101]
earningsRatesForPage _ = []

payItemsPageRate :: Int -> Aeson.Value
payItemsPageRate index =
    Aeson.object
        [ "EarningsRateID" Aeson..= ("earnings-rate-" <> tshow index :: Text)
        , "Name" Aeson..= ("Ordinary Hours " <> tshow index :: Text)
        , "EarningsType" Aeson..= ("ORDINARYTIMEEARNINGS" :: Text)
        , "RateType" Aeson..= ("RATEPERUNIT" :: Text)
        , "IsActive" Aeson..= True
        ]

xeroStrictMockApp :: OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> OpenApiSpec -> IORef.IORef (Maybe [Wai.Response]) -> IORef.IORef (Maybe [Wai.Response]) -> IORef.IORef (Maybe [Wai.Response]) -> IORef.IORef [Wai.Response] -> IORef.IORef [Text] -> Wai.Application
xeroStrictMockApp identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec timesheetListResponseRef timesheetCreateResponseRef timesheetUpdateResponseRef earningsRateResponseRef scriptViolationsRef request respond = do
    body <- Wai.strictRequestBody request
    let baseUrl = requestBaseUrl request
    let mockRequest = waiToXeroHttpRequest baseUrl request body
    maybeContract <- mockContractForRequest baseUrl request body
    case maybeContract of
        Nothing ->
            respond (jsonResponse status404 (Aeson.object ["error" Aeson..= ("unexpected Xero mock endpoint" :: Text)]))
        Just (spec, contract, response) -> do
            validation <- Exception.try (validateXeroRequestStructure spec contract mockRequest)
            case validation of
                Left (err :: Exception.SomeException) ->
                    respond (jsonResponse status400 (Aeson.object ["error" Aeson..= (show err :: Text)]))
                Right () ->
                    respond response
    where
        mockContractForRequest baseUrl request body =
            case (Wai.requestMethod request, Wai.rawPathInfo request) of
                (method, "/connect/token")
                    | method == methodPost -> pure (Just (identitySpec, mockTokenContract baseUrl body, jsonResponse status200 tokenFixture))
                (method, "/connections")
                    | method == methodGet -> pure (Just (identitySpec, (identityContract "mock connections list" "GET" "/Connections" "/connections" NoRequestBody) { contractRequestServer = baseUrl }, jsonResponse status200 connectionsFixture))
                (method, "/connections/connection-id")
                    | method == methodDelete -> pure (Just (identitySpec, (identityContract "mock connection delete" "DELETE" "/Connections/{id}" "/connections/connection-id" NoRequestBody) { contractRequestServer = baseUrl }, Wai.responseLBS status204 [] ""))
                (method, "/payroll.xro/1.0/Employees")
                    | method == methodGet -> pure (Just (payrollSpec, mockPayrollReadContract baseUrl "mock employees list" "/Employees" "/Employees" [], jsonResponse status200 employeesFixture))
                (method, "/payroll.xro/2.0/earningsRates")
                    | method == methodGet -> pure (Just (earningsRatesSpec, (payrollEarningsRateReadContract "mock earnings rates list" "/earningsRates") { contractRequestServer = baseUrl <> "/payroll.xro/2.0" }, jsonResponse status200 earningsRatesFixture))
                    | method == methodPost -> do
                        response <- nextEarningsRateResponse
                        pure (Just (earningsRatesSpec, (payrollEarningsRateCreateContract "mock earnings rate create" "/earningsRates") { contractRequestServer = baseUrl <> "/payroll.xro/2.0" }, response))
                (method, "/payroll.xro/1.0/PayrollCalendars")
                    | method == methodGet -> pure (Just (payrollSpec, mockPayrollReadContract baseUrl "mock payroll calendars list" "/PayrollCalendars" "/PayrollCalendars" [], jsonResponse status200 calendarsFixture))
                (method, "/payroll.xro/1.0/Settings")
                    | method == methodGet -> pure (Just (payrollSpec, mockPayrollReadContract baseUrl "mock payroll settings" "/Settings" "/Settings" [], jsonResponse status200 payrollSettingsFixture))
                (method, "/api.xro/2.0/Accounts")
                    | method == methodGet -> pure (Just (accountingSpec, (accountingReadContract "mock accounts list" "/Accounts" "/Accounts") { contractRequestServer = baseUrl <> "/api.xro/2.0" }, jsonResponse status200 accountsFixture))
                (method, "/payroll.xro/1.0/PayRuns")
                    | method == methodGet -> pure (Just (payrollSpec, (mockPayrollReadContract baseUrl "mock pay runs list" "/PayRuns" "/PayRuns" ["where", "order", "page", "If-Modified-Since"]) { contractAllowedQueries = ["where", "order", "page"] }, jsonResponse status200 payRunsFixture))
                (method, "/payroll.xro/2.0/Timesheets")
                    | method == methodGet -> do
                        response <- nextTimesheetResponse "list" timesheetListResponseRef (jsonResponse status200 timesheetsFixture)
                        let contract =
                                (payrollReadContract "mock period timesheets list" "/Timesheets" "/Timesheets" ["filter", "startDate", "endDate"])
                                    { contractSpecServer = Just xeroPayrollV2Server
                                    , contractRequestServer = baseUrl <> "/payroll.xro/2.0"
                                    , contractAllowedQueries = ["filter", "startDate", "endDate"]
                                    }
                        pure (Just (payrollV2Spec, contract, response))
                    | method == methodPost -> do
                        response <- nextTimesheetResponse "create" timesheetCreateResponseRef (jsonResponse status200 timesheetV2Fixture)
                        let contract = (payrollV2WriteContract "mock timesheet create v2" "/Timesheets" "/Timesheets" (JsonObjectWithFields ["payrollCalendarID", "employeeID", "startDate", "endDate", "timesheetLines"])) { contractRequestServer = baseUrl <> "/payroll.xro/2.0" }
                        pure (Just (payrollV2Spec, contract, response))
                (method, "/payroll.xro/2.0/Timesheets/timesheet-id")
                    | method == methodGet -> do
                        let contract = (payrollV2ReadContract "mock timesheet detail" "/Timesheets/{TimesheetID}" "/Timesheets/timesheet-id" []) { contractRequestServer = baseUrl <> "/payroll.xro/2.0" }
                        pure (Just (payrollV2Spec, contract, jsonResponse status200 timesheetV2Fixture))
                (method, "/payroll.xro/1.0/Timesheets")
                    | method == methodPost -> do
                        response <- nextTimesheetResponse "create" timesheetCreateResponseRef (jsonResponse status200 timesheetsFixture)
                        pure (Just (payrollSpec, mockPayrollWriteContract baseUrl "mock timesheet create v1" "/Timesheets" "/Timesheets" JsonArrayBody, response))
                (method, "/payroll.xro/1.0/Timesheets/timesheet-id")
                    | method == methodPost -> do
                        response <- nextTimesheetResponse "update" timesheetUpdateResponseRef (jsonResponse status200 timesheetsFixture)
                        pure (Just (payrollSpec, mockPayrollWriteContract baseUrl "mock timesheet replace v1" "/Timesheets/{TimesheetID}" "/Timesheets/timesheet-id" JsonArrayBody, response))
                _ -> pure Nothing

        nextEarningsRateResponse = IORef.atomicModifyIORef' earningsRateResponseRef \case
            [] -> ([], jsonResponse status200 earningsRatesFixture)
            response : rest -> (rest, response)

        nextTimesheetResponse label responseRef fallback = do
            (response, unexpected) <-
                IORef.atomicModifyIORef' responseRef \case
                    Nothing -> (Nothing, (fallback, False))
                    Just (scriptedResponse : rest) -> (Just rest, (scriptedResponse, False))
                    Just [] ->
                        ( Just []
                        , (jsonResponse status500 (Aeson.object ["error" Aeson..= ("unexpected scripted timesheet " <> label <> " request")]), True)
                        )
            when unexpected (IORef.modifyIORef' scriptViolationsRef (<> ["unexpected " <> label <> " request"]))
            pure response

mockTokenContract :: Text -> LByteString.ByteString -> XeroEndpointContract
mockTokenContract baseUrl body =
    (tokenContract "mock token request" (FormRequestFields expectedFields)) { contractRequestServer = baseUrl }
    where
        formFields = map fst (URI.parseQuery (LByteString.toStrict body))
        expectedFields
            | "refresh_token" `elem` formFields = ["grant_type", "refresh_token"]
            | otherwise = ["grant_type", "code", "redirect_uri"]

mockPayrollReadContract :: Text -> Text -> Text -> Text -> [Text] -> XeroEndpointContract
mockPayrollReadContract baseUrl name specPath requestPath documentedParams =
    (payrollReadContract name specPath requestPath documentedParams) { contractRequestServer = baseUrl <> "/payroll.xro/1.0" }

mockPayrollWriteContract :: Text -> Text -> Text -> Text -> BodyContract -> XeroEndpointContract
mockPayrollWriteContract baseUrl name specPath requestPath body =
    (payrollWriteContract name specPath requestPath body) { contractRequestServer = baseUrl <> "/payroll.xro/1.0" }

waiToXeroHttpRequest :: Text -> Wai.Request -> LByteString.ByteString -> XeroHttpRequest
waiToXeroHttpRequest baseUrl request body =
    XeroHttpRequest
        { xeroRequestMethod = Wai.requestMethod request
        , xeroRequestUrl = baseUrl <> TextEncoding.decodeUtf8 (Wai.rawPathInfo request <> Wai.rawQueryString request)
        , xeroRequestHeaders = Wai.requestHeaders request
        , xeroRequestBody = parseMockRequestBody request body
        }

parseMockRequestBody :: Wai.Request -> LByteString.ByteString -> Maybe XeroRequestBody
parseMockRequestBody request body
    | LByteString.null body = Nothing
    | headerValueFromList "Content-Type" (Wai.requestHeaders request) == Just "application/x-www-form-urlencoded" =
        Just (XeroFormBody (mapMaybe sequencePair (URI.parseQuery (LByteString.toStrict body))))
    | otherwise =
        XeroJsonBody <$> Aeson.decode body
    where
        sequencePair (key, Just value) = Just (key, value)
        sequencePair (_key, Nothing)   = Nothing

requestBaseUrl :: Wai.Request -> Text
requestBaseUrl request =
    "http://127.0.0.1:" <> TextEncoding.decodeUtf8 (maybe "80" portFromHost (lookup "Host" (Wai.requestHeaders request)))
    where
        portFromHost host =
            case ByteStringChar8.dropWhile (/= ':') host of
                colonAndPort | not (ByteStringChar8.null colonAndPort) -> ByteStringChar8.drop 1 colonAndPort
                _ -> host

headerValueFromList :: HeaderName -> [(HeaderName, ByteString)] -> Maybe ByteString
headerValueFromList = lookup

jsonResponse :: Status -> Aeson.Value -> Wai.Response
jsonResponse status body =
    Wai.responseLBS status [("Content-Type", "application/json")] (Aeson.encode body)

tokenFixture :: Aeson.Value
tokenFixture =
    Aeson.object
        [ "access_token" Aeson..= ("access-token" :: Text)
        , "refresh_token" Aeson..= ("refresh-token" :: Text)
        , "expires_in" Aeson..= (1800 :: Int)
        , "scope" Aeson..= requiredXeroScopesText
        ]

connectionsFixture :: Aeson.Value
connectionsFixture =
    Aeson.toJSON
        [ Aeson.object
            [ "id" Aeson..= testConnectionId
            , "tenantId" Aeson..= testTenantId
            , "tenantName" Aeson..= ("Demo Company" :: Text)
            ]
        ]

employeesFixture :: Aeson.Value
employeesFixture =
    Aeson.object
        [ "Employees" Aeson..=
            [ Aeson.object
                [ "EmployeeID" Aeson..= testEmployeeId
                , "FirstName" Aeson..= ("Ada" :: Text)
                , "LastName" Aeson..= ("Lovelace" :: Text)
                , "DateOfBirth" Aeson..= ("/Date(322560000000+0000)/" :: Text)
                , "Email" Aeson..= ("ada@example.test" :: Text)
                , "Status" Aeson..= ("ACTIVE" :: Text)
                ]
            ]
        ]


earningsRatesFixture :: Aeson.Value
earningsRatesFixture =
    Aeson.object
        [ "EarningsRates" Aeson..= [earningsRateFixture]
        ]

-- | The live v2 create reply (AU demo company, 2026-12-25).
createdEarningsRateFixture :: Aeson.Value
createdEarningsRateFixture =
    Aeson.object ["httpStatusCode" Aeson..= ("OK" :: Text), "problem" Aeson..= Aeson.Null, "earningsRate" Aeson..= earningsRateFixture]

earningsRateFixture :: Aeson.Value
earningsRateFixture =
    Aeson.object
        [ "EarningsRateID" Aeson..= testEarningsRateId
        , "Name" Aeson..= ("Ordinary Hours" :: Text)
        , "EarningsType" Aeson..= ("ORDINARYTIMEEARNINGS" :: Text)
        , "RateType" Aeson..= ("RATEPERUNIT" :: Text)
        , "IsActive" Aeson..= True
        ]

accountsFixture :: Aeson.Value
accountsFixture =
    Aeson.object
        [ "Accounts" Aeson..=
            [ Aeson.object
                [ "AccountID" Aeson..= testAccountId
                , "Code" Aeson..= ("477" :: Text)
                , "Name" Aeson..= ("Wages and Salaries" :: Text)
                , "Type" Aeson..= ("EXPENSE" :: Text)
                , "Status" Aeson..= ("ACTIVE" :: Text)
                ]
            ]
        ]

payrollSettingsFixture :: Aeson.Value
payrollSettingsFixture =
    Aeson.object
        [ "Settings" Aeson..=
            Aeson.object
                [ "Accounts" Aeson..=
                    [ Aeson.object
                        [ "AccountID" Aeson..= testAccountId
                        , "Code" Aeson..= ("477" :: Text)
                        , "Name" Aeson..= ("Wages and Salaries" :: Text)
                        , "Type" Aeson..= ("WAGESEXPENSE" :: Text)
                        ]
                    ]
                ]
        ]

calendarsFixture :: Aeson.Value
calendarsFixture =
    Aeson.object
        [ "PayrollCalendars" Aeson..=
            [ Aeson.object
                [ "PayrollCalendarID" Aeson..= testCalendarId
                , "Name" Aeson..= ("Weekly" :: Text)
                , "CalendarType" Aeson..= ("WEEKLY" :: Text)
                , "StartDate" Aeson..= ("2026-05-04" :: Text)
                , "PaymentDate" Aeson..= ("2026-05-11" :: Text)
                ]
            ]
        ]

payRunsFixture :: Aeson.Value
payRunsFixture =
    Aeson.object
        [ "PayRuns" Aeson..=
            [ Aeson.object
                [ "PayRunID" Aeson..= testPayRunId
                , "PayrollCalendarID" Aeson..= testCalendarId
                , "PayRunPeriodStartDate" Aeson..= ("2026-05-04" :: Text)
                , "PayRunPeriodEndDate" Aeson..= ("2026-05-10" :: Text)
                , "PaymentDate" Aeson..= ("2026-05-11" :: Text)
                , "PayRunStatus" Aeson..= ("DRAFT" :: Text)
                ]
            ]
        ]

timesheetsFixture :: Aeson.Value
timesheetsFixture =
    Aeson.object ["Timesheets" Aeson..= [timesheetObjectFixture]]

timesheetsV2Fixture :: Aeson.Value
timesheetsV2Fixture =
    Aeson.object
        [ "timesheets" Aeson..=
            [ Aeson.object
                [ "timesheetID" Aeson..= ("11111111-1111-4111-8111-111111111111" :: Text)
                , "payrollCalendarID" Aeson..= ("22222222-2222-4222-8222-222222222222" :: Text)
                , "employeeID" Aeson..= ("33333333-3333-4333-8333-333333333333" :: Text)
                , "startDate" Aeson..= ("2026-05-04" :: Text)
                , "endDate" Aeson..= ("2026-05-10" :: Text)
                , "status" Aeson..= ("Draft" :: Text)
                , "totalHours" Aeson..= (2 :: Int)
                ]
            ]
        ]

timesheetV2Fixture :: Aeson.Value
timesheetV2Fixture =
    Aeson.object
        [ "timesheet" Aeson..=
            Aeson.object
                [ "timesheetID" Aeson..= ("11111111-1111-4111-8111-111111111111" :: Text)
                , "payrollCalendarID" Aeson..= ("22222222-2222-4222-8222-222222222222" :: Text)
                , "employeeID" Aeson..= ("33333333-3333-4333-8333-333333333333" :: Text)
                , "startDate" Aeson..= ("2026-05-04" :: Text)
                , "endDate" Aeson..= ("2026-05-10" :: Text)
                , "status" Aeson..= ("Draft" :: Text)
                , "totalHours" Aeson..= (2 :: Int)
                , "timesheetLines" Aeson..=
                    [ Aeson.object
                        [ "timesheetLineID" Aeson..= testLineId
                        , "date" Aeson..= ("2026-05-04" :: Text)
                        , "earningsRateID" Aeson..= testEarningsRateId
                        , "numberOfUnits" Aeson..= (2 :: Int)
                        ]
                    ]
                ]
        ]

timesheetObjectFixture :: Aeson.Value
timesheetObjectFixture = timesheetObject (fromGregorian 2026 5 4) (fromGregorian 2026 5 10)

timesheetObject periodStart periodEnd =
    Aeson.object
        [ "TimesheetID" Aeson..= testTimesheetId
        , "EmployeeID" Aeson..= testEmployeeId
        , "StartDate" Aeson..= tshow periodStart
        , "EndDate" Aeson..= tshow periodEnd
        , "Status" Aeson..= ("DRAFT" :: Text)
        , "Hours" Aeson..= (2 :: Int)
        , "TimesheetLines" Aeson..=
            [ Aeson.object
                [ "EarningsRateID" Aeson..= testEarningsRateId
                , "NumberOfUnits" Aeson..= ([2 :: Int, 0, 0, 0, 0, 0, 0] :: [Int])
                ]
            ]
        ]

headerValue :: HeaderName -> XeroHttpRequest -> Maybe ByteString
headerValue name request = lookup name request.xeroRequestHeaders

requestUrlWithoutQuery :: XeroHttpRequest -> Text
requestUrlWithoutQuery request =
    fst (Text.breakOn "?" request.xeroRequestUrl)

jsonBody :: XeroHttpRequest -> Aeson.Value
jsonBody request =
    case request.xeroRequestBody of
        Just (XeroJsonBody value) -> value
        _                         -> error "Expected JSON request body"

isJsonArray :: Aeson.Value -> Bool
isJsonArray (Aeson.Array _) = True
isJsonArray _               = False

hasArrayField :: Text -> Aeson.Value -> Bool
hasArrayField field (Aeson.Object object) =
    case KeyMap.lookup (Key.fromText field) object of
        Just (Aeson.Array _) -> True
        _                    -> False
hasArrayField _ _ = False

hasObjectField :: Text -> Aeson.Value -> Bool
hasObjectField field (Aeson.Object object) = KeyMap.member (Key.fromText field) object
hasObjectField _ _ = False

assertSpecServer :: OpenApiSpec -> Text -> Expectation
assertSpecServer spec server =
    assertSpecContains spec ("url: " <> server)

assertSpecOperation :: OpenApiSpec -> Text -> Text -> Expectation
assertSpecOperation spec path method =
    assertOperationContains spec path method (methodLine method)

assertOperationContains :: OpenApiSpec -> Text -> Text -> Text -> Expectation
assertOperationContains spec path method expected =
    case operationBlock spec path method of
        Nothing -> expectationFailure ("Missing " <> cs method <> " operation for " <> cs path <> " in " <> spec.specPath)
        Just block -> block `shouldSatisfy` Text.isInfixOf expected

assertSpecContains :: OpenApiSpec -> Text -> Expectation
assertSpecContains spec expected =
    spec.specText `shouldSatisfy` Text.isInfixOf expected

operationBlock :: OpenApiSpec -> Text -> Text -> Maybe Text
operationBlock spec path method = do
    pathBlock <- pathBlockFor spec path
    let marker = methodLine method
    let (_before, methodAndRest) = break (Text.isPrefixOf marker) (Text.lines pathBlock)
    case methodAndRest of
        [] -> Nothing
        methodLineFound : rest -> Just (Text.unlines (methodLineFound : takeWhile (not . startsPeerOperation) rest))

pathBlockFor :: OpenApiSpec -> Text -> Maybe Text
pathBlockFor spec path = do
    let marker = "  " <> path <> ":"
    (_before, blockStart) <- nonEmptyBreakOn marker spec.specText
    let blockLines = Text.lines blockStart
    pure (Text.unlines (take 1 blockLines <> takeWhile (not . startsPath) (drop 1 blockLines)))

nonEmptyBreakOn :: Text -> Text -> Maybe (Text, Text)
nonEmptyBreakOn needle haystack =
    let parts = Text.breakOn needle haystack
     in if Text.null (snd parts) then Nothing else Just parts

methodLine :: Text -> Text
methodLine method = "    " <> method <> ":"

startsPath :: Text -> Bool
startsPath line = "  /" `Text.isPrefixOf` line

startsPeerOperation :: Text -> Bool
startsPeerOperation line =
    any (`Text.isPrefixOf` line) ["    get:", "    post:", "    put:", "    delete:"]
