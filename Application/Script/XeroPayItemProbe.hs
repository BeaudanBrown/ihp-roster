module Application.Script.XeroPayItemProbe where

import Application.Helper.Xero
import Application.Operator.Error
import Application.Script.Prelude
import Application.Xero.Connection
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.ByteString.Lazy.Char8 as LByteString
import qualified Data.List as List
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.Text.IO as TextIO
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import qualified Data.Vector as Vector
import Network.HTTP.Simple
import Network.HTTP.Types.Header (HeaderName)
import System.Environment (lookupEnv)
import System.Exit (exitSuccess)
import qualified Text.Read as TextRead

data ProbeOptions = ProbeOptions
    { optionConnectionId         :: !(Maybe Text)
    , optionProbeEarningsRatesV2 :: !Bool
    , optionPayTemplatePhase     :: !(Maybe PayTemplatePhase)
    , optionEmployeeId           :: !(Maybe Text)
    , optionEarningsRateId       :: !(Maybe Text)
    , optionRatePerUnit          :: !(Maybe Scientific)
    }
    deriving (Eq, Show)

-- | One deliberately small Xero employee write per run, so each outcome is
-- attributable to exactly one request shape.
data PayTemplatePhase
    = PartialEarningsLinePhase
    | OrdinaryRateNoopPhase
    | FullTemplateRoundTripPhase
    deriving (Eq, Show)

data PayTemplateTarget = PayTemplateTarget
    { targetEarningsRateId :: !Text
    , targetRatePerUnit    :: !Scientific
    }
    deriving (Eq, Show)

data EmployeeSnapshot = EmployeeSnapshot
    { snapshotOrdinaryEarningsRateId :: !(Maybe Text)
    , snapshotPayTemplate            :: !Aeson.Object
    , snapshotLeaveBalanceTypeIds    :: ![Text]
    }
    deriving (Eq, Show)

data CategoryComparison = CategoryComparison
    { comparisonCategory  :: !Text
    , comparisonBefore    :: !Int
    , comparisonAfter     :: !Int
    , comparisonUnchanged :: !Int
    }
    deriving (Eq, Show)

data TargetLineOutcome = TargetLineOutcome
    { targetPresentAfter  :: !Bool
    , targetRateApplied   :: !Bool
    , targetEnteredRate   :: !Bool
    }
    deriving (Eq, Show)

data PayTemplateVerdict
    = WritePreservedOtherLines
    | WriteRemovedOrChangedOtherLines
    | WriteTargetNotApplied
    | NoopPreserved
    | NoopChanged
    deriving (Eq, Show)

data PayTemplateComparison = PayTemplateComparison
    { comparisonCategories            :: ![CategoryComparison]
    , comparisonOrdinaryRateUnchanged :: !Bool
    , comparisonLeaveBalancesUnchanged :: !Bool
    , comparisonTarget                :: !(Maybe TargetLineOutcome)
    , comparisonVerdict               :: !PayTemplateVerdict
    }
    deriving (Eq, Show)

defaultProbeOptions :: ProbeOptions
defaultProbeOptions =
    ProbeOptions
        { optionConnectionId = Nothing
        , optionProbeEarningsRatesV2 = False
        , optionPayTemplatePhase = Nothing
        , optionEmployeeId = Nothing
        , optionEarningsRateId = Nothing
        , optionRatePerUnit = Nothing
        }

run :: Script
run = do
    args <- liftIO getArgs
    when ("--help" `elem` args) (liftIO usageAndExitSuccess)
    options <- liftIO (requireScriptResult (parseOptions defaultProbeOptions args))
    liftIO (requireScriptResult (either (Left . InvalidScriptArgument) Right (validateProbeOptions options)))
    connection <- resolveConnection options.optionConnectionId
    liftIO (authorizeLiveProbe connection)
    case options.optionPayTemplatePhase of
        Nothing -> do
            accessToken <- readStoredAccessTokenForProbe connection
            liftIO (probeEarningsRatesV2 connection accessToken)
        Just phase -> do
            liftIO (authorizePayTemplateWrite connection)
            accessToken <- readStoredAccessTokenForProbe connection
            liftIO (runPayTemplateProbe connection accessToken phase options)

parseOptions :: ProbeOptions -> [Text] -> Either ScriptError ProbeOptions
parseOptions options [] = Right options
parseOptions options (arg : rest)
    | arg == "--probe-earnings-rates-v2" = parseOptions options { optionProbeEarningsRatesV2 = True } rest
    | Just value <- Text.stripPrefix "--probe-pay-template=" arg =
        case payTemplatePhaseFromText value of
            Just phase -> parseOptions options { optionPayTemplatePhase = Just phase } rest
            Nothing -> Left (InvalidScriptArgument "--probe-pay-template must be partial-earnings-line, ordinary-rate-noop or full-template-round-trip")
    | Just value <- Text.stripPrefix "--connection-id=" arg
    , not (Text.null value) = parseOptions options { optionConnectionId = Just value } rest
    | Just value <- Text.stripPrefix "--employee-id=" arg
    , not (Text.null value) = parseOptions options { optionEmployeeId = Just value } rest
    | Just value <- Text.stripPrefix "--earnings-rate-id=" arg
    , not (Text.null value) = parseOptions options { optionEarningsRateId = Just value } rest
    | Just value <- Text.stripPrefix "--rate=" arg =
        case TextRead.readMaybe (cs value) :: Maybe Scientific of
            Just rate | rate > 0 -> parseOptions options { optionRatePerUnit = Just rate } rest
            _ -> Left (InvalidScriptArgument "--rate must be a positive decimal")
    | arg `elem` ["--connection-id=", "--employee-id=", "--earnings-rate-id="] =
        Left (InvalidScriptArgument (arg <> " requires a value"))
    | otherwise = Left (InvalidScriptArgument ("unknown Xero pay-item probe option: " <> arg))

payTemplatePhaseFromText :: Text -> Maybe PayTemplatePhase
payTemplatePhaseFromText = \case
    "partial-earnings-line"    -> Just PartialEarningsLinePhase
    "ordinary-rate-noop"       -> Just OrdinaryRateNoopPhase
    "full-template-round-trip" -> Just FullTemplateRoundTripPhase
    _                          -> Nothing

payTemplatePhaseLabel :: PayTemplatePhase -> Text
payTemplatePhaseLabel = \case
    PartialEarningsLinePhase   -> "partial-earnings-line"
    OrdinaryRateNoopPhase      -> "ordinary-rate-noop"
    FullTemplateRoundTripPhase -> "full-template-round-trip"

validateProbeOptions :: ProbeOptions -> Either Text ()
validateProbeOptions options =
    case (options.optionProbeEarningsRatesV2, options.optionPayTemplatePhase) of
        (False, Nothing)   -> Left "No probe action selected; use --help for usage."
        (True, Just _)     -> Left "Select exactly one probe action."
        (True, Nothing)    -> validateEarningsRatesV2ProbeOptions options
        (False, Just phase) -> validatePayTemplateProbeOptions phase options

validateEarningsRatesV2ProbeOptions :: ProbeOptions -> Either Text ()
validateEarningsRatesV2ProbeOptions options
    | not options.optionProbeEarningsRatesV2 = Right ()
    | isNothing options.optionConnectionId = Left "The live Xero Earnings Rates probe requires --connection-id=<uuid>."
    | otherwise = Right ()

validatePayTemplateProbeOptions :: PayTemplatePhase -> ProbeOptions -> Either Text ()
validatePayTemplateProbeOptions phase options
    | isNothing options.optionConnectionId = Left "The pay-template probe requires --connection-id=<uuid>."
    | not (isUuidOption options.optionEmployeeId) = Left "The pay-template probe requires --employee-id=<Xero employee UUID>."
    | needsTarget && not (isUuidOption options.optionEarningsRateId) = Left "This phase requires --earnings-rate-id=<Xero earnings rate UUID>."
    | needsTarget && isNothing options.optionRatePerUnit = Left "This phase requires --rate=<positive decimal>."
    | otherwise = Right ()
  where
    needsTarget = phase /= OrdinaryRateNoopPhase
    isUuidOption = maybe False (isJust . UUID.fromText)

usageAndExitSuccess :: IO a
usageAndExitSuccess = usage >> exitSuccess

usage :: IO ()
usage = do
    TextIO.putStrLn "Usage:"
    TextIO.putStrLn "  XERO_ALLOW_LIVE_PROBE=1 XERO_ALLOW_LIVE_PROBE_TENANT_ID=<tenant-id> xero-pay-item-probe [app|app_test] --connection-id=<uuid> --probe-earnings-rates-v2"
    TextIO.putStrLn "  XERO_ALLOW_LIVE_PROBE=1 XERO_ALLOW_LIVE_PROBE_TENANT_ID=<tenant-id> XERO_ALLOW_LIVE_WRITE_PROBE=pay-template \\"
    TextIO.putStrLn "    xero-pay-item-probe [app|app_test] --connection-id=<uuid> --employee-id=<uuid> \\"
    TextIO.putStrLn "    --probe-pay-template=partial-earnings-line|full-template-round-trip --earnings-rate-id=<uuid> --rate=<decimal>"
    TextIO.putStrLn "  ... --probe-pay-template=ordinary-rate-noop (no earnings rate or rate)"
    TextIO.putStrLn ""
    TextIO.putStrLn "The Earnings Rates probe is read-only. The pay-template probe writes one Xero employee per run,"
    TextIO.putStrLn "refuses any organisation that is not a Xero demo company, and prints only line counts and verdicts."
    TextIO.putStrLn "Both refuse CI and require the live-probe gates."

resolveConnection :: (?modelContext :: ModelContext) => Maybe Text -> IO XeroConnection
resolveConnection (Just connectionIdText) =
    case UUID.fromText connectionIdText of
        Nothing -> liftIOError "Invalid Xero connection UUID."
        Just connectionUuid ->
            query @XeroConnection
                |> filterWhere (#id, (Id connectionUuid :: Id XeroConnection))
                |> fetchOneOrNothing
                >>= maybe (liftIOError "The selected Xero connection does not exist.") pure
resolveConnection Nothing = liftIOError "Pass --connection-id=<uuid>."

readStoredAccessTokenForProbe :: (?modelContext :: ModelContext) => XeroConnection -> IO Text
readStoredAccessTokenForProbe connection =
    readXeroConfig >>= \case
        Left message -> liftIOError message
        Right xeroConfig -> do
            now <- getCurrentTime
            case (connection.encryptedAccessToken, connection.accessTokenExpiresAt) of
                (Just encryptedAccessToken, Just expiresAt)
                    | expiresAt > addUTCTime 60 now ->
                        case decryptXeroToken xeroConfig.tokenEncryptionKey encryptedAccessToken of
                            Left _ -> liftIOError "Could not decrypt the stored Xero access token. Use the normal Xero workflow before probing."
                            Right accessToken -> pure accessToken
                _ -> liftIOError "The stored Xero access token is missing or near expiry. Use the normal Xero workflow to refresh it before probing; this probe never rotates tokens."

authorizeLiveProbe :: XeroConnection -> IO ()
authorizeLiveProbe connection = do
    ci <- lookupEnv "CI"
    allowLiveProbe <- lookupEnv "XERO_ALLOW_LIVE_PROBE"
    allowedTenantId <- lookupEnv "XERO_ALLOW_LIVE_PROBE_TENANT_ID"
    when (isJust ci) (liftIOError "Live Xero probes refuse to run in CI.")
    when (allowLiveProbe /= Just "1") (liftIOError "Set XERO_ALLOW_LIVE_PROBE=1 to acknowledge the real Xero network call.")
    when (allowedTenantId /= Just (cs connection.tenantId)) (liftIOError "XERO_ALLOW_LIVE_PROBE_TENANT_ID must exactly match the selected connection tenant id.")

authorizePayTemplateWrite :: XeroConnection -> IO ()
authorizePayTemplateWrite connection = do
    allowWrite <- lookupEnv "XERO_ALLOW_LIVE_WRITE_PROBE"
    when (allowWrite /= Just "pay-template") (liftIOError "Set XERO_ALLOW_LIVE_WRITE_PROBE=pay-template to acknowledge a real Xero employee write.")
    unless (connectionGrantsScope "payroll.employees" connection.scopes)
        (liftIOError "The selected connection has not granted payroll.employees. Reconnect Xero through the normal workflow, then retry.")

connectionGrantsScope :: Text -> Text -> Bool
connectionGrantsScope scope granted = scope `elem` Text.words granted

probeEarningsRatesV2 :: XeroConnection -> Text -> IO ()
probeEarningsRatesV2 connection accessToken = do
    request <- parseRequest "https://api.xero.com/payroll.xro/2.0/earningsRates"
    let requestWithHeaders =
            request
                |> setRequestMethod "GET"
                |> setRequestHeader "Authorization" ["Bearer " <> TextEncoding.encodeUtf8 accessToken]
                |> setRequestHeader "Xero-Tenant-Id" [TextEncoding.encodeUtf8 connection.tenantId]
                |> setRequestHeader "Accept" ["application/json"]
    response <- httpLBS requestWithHeaders
    let statusCode = getResponseStatusCode response
    TextIO.putStrLn "Operation: GET /payroll.xro/2.0/earningsRates"
    TextIO.putStrLn ("Xero status: " <> tshow statusCode)
    if statusCode >= 200 && statusCode < 300
        then TextIO.putStrLn ("Sanitized response shape: " <> earningsRatesResponseShape (getResponseBody response))
        else TextIO.putStrLn ("Response body redacted; bytes=" <> tshow (LByteString.length (getResponseBody response)))

-- Keep live diagnostics structural: names, rates, account codes, and provider
-- error bodies can contain customer data and must not be emitted by this probe.
earningsRatesResponseShape :: LByteString.ByteString -> Text
earningsRatesResponseShape body =
    case Aeson.decode body of
        Nothing -> "non-JSON body; bytes=" <> tshow (LByteString.length body)
        Just (Aeson.Array values) -> "direct array; count=" <> tshow (Vector.length values)
        Just (Aeson.Object object) ->
            case KeyMap.lookup (Key.fromText "EarningsRates") object <|> KeyMap.lookup (Key.fromText "earningsRates") object of
                Just (Aeson.Array values) -> "EarningsRates envelope; count=" <> tshow (Vector.length values)
                Just _ -> "EarningsRates envelope; collection is not an array"
                Nothing -> "object; EarningsRates collection absent"
        Just _ -> "JSON scalar"

-- | Read, write once, read again, then report structural line survival. The
-- write is refused unless Xero itself reports a demo organisation.
runPayTemplateProbe :: XeroConnection -> Text -> PayTemplatePhase -> ProbeOptions -> IO ()
runPayTemplateProbe connection accessToken phase options = do
    let tenantId = connection.tenantId
        employeeId = fromMaybe "" options.optionEmployeeId
        target = PayTemplateTarget <$> options.optionEarningsRateId <*> options.optionRatePerUnit
    requireDemoCompany accessToken tenantId
    TextIO.putStrLn ("Phase: " <> payTemplatePhaseLabel phase)
    before <- readEmployeeSnapshot accessToken tenantId employeeId
    TextIO.putStrLn (renderSnapshotCounts "Before" before)
    body <- either liftIOError pure (payTemplateWriteBody phase target before)
    idempotencyKey <- ("bepis-probe-" <>) . UUID.toText <$> UUIDv4.nextRandom
    (status, responseBody) <- sendProbeRequest (employeeWriteRequest accessToken tenantId idempotencyKey employeeId body)
    TextIO.putStrLn ("Write: POST /payroll.xro/1.0/Employees/{EmployeeID}; Xero status " <> tshow status)
    unless (status >= 200 && status < 300) do
        mapM_ (TextIO.putStrLn . ("Xero message: " <>)) (providerMessages responseBody)
        liftIOError "Xero rejected the employee write; nothing further was attempted."
    after <- readEmployeeSnapshot accessToken tenantId employeeId
    TextIO.putStrLn (renderSnapshotCounts "After" after)
    mapM_ TextIO.putStrLn (renderComparison (comparePayTemplateSnapshots phase target before after))

requireDemoCompany :: Text -> Text -> IO ()
requireDemoCompany accessToken tenantId = do
    (status, body) <- sendProbeRequest (organisationReadRequest accessToken tenantId)
    unless (status == 200)
        (liftIOError ("Could not confirm the organisation is a Xero demo company (Xero status " <> tshow status <> ")."))
    case organisationIsDemoCompany body of
        Right True -> TextIO.putStrLn "Organisation: Xero demo company confirmed"
        Right False -> liftIOError "Refusing to write: the selected organisation is not a Xero demo company."
        Left message -> liftIOError message

readEmployeeSnapshot :: Text -> Text -> Text -> IO EmployeeSnapshot
readEmployeeSnapshot accessToken tenantId employeeId = do
    (status, body) <- sendProbeRequest (employeeReadRequest accessToken tenantId employeeId)
    unless (status == 200) do
        mapM_ (TextIO.putStrLn . ("Xero message: " <>)) (providerMessages body)
        liftIOError ("Employee read failed with Xero status " <> tshow status <> ".")
    either liftIOError pure (employeeSnapshotFromResponse body)

organisationIsDemoCompany :: LByteString.ByteString -> Either Text Bool
organisationIsDemoCompany body =
    case Aeson.decode body of
        Just (Aeson.Object envelope)
            | Just (Aeson.Array organisations) <- KeyMap.lookup "Organisations" envelope
            , [Aeson.Object organisation] <- Vector.toList organisations ->
                case KeyMap.lookup "IsDemoCompany" organisation of
                    Just (Aeson.Bool isDemo) -> Right isDemo
                    _ -> Left "The organisation response did not include IsDemoCompany."
        _ -> Left "The organisation response did not contain exactly one organisation."

employeeSnapshotFromResponse :: LByteString.ByteString -> Either Text EmployeeSnapshot
employeeSnapshotFromResponse body =
    case Aeson.decode body of
        Just (Aeson.Object envelope)
            | Just (Aeson.Array employees) <- KeyMap.lookup "Employees" envelope
            , [Aeson.Object employee] <- Vector.toList employees ->
                Right EmployeeSnapshot
                    { snapshotOrdinaryEarningsRateId = textField "OrdinaryEarningsRateID" employee
                    , snapshotPayTemplate =
                        case KeyMap.lookup "PayTemplate" employee of
                            Just (Aeson.Object template) -> template
                            _ -> KeyMap.empty
                    , snapshotLeaveBalanceTypeIds = mapMaybe (objectText "LeaveTypeID") (arrayField "LeaveBalances" employee)
                    }
        _ -> Left "The employee response did not contain exactly one employee."

payTemplateCategories :: [Text]
payTemplateCategories = ["EarningsLines", "DeductionLines", "SuperLines", "ReimbursementLines", "LeaveLines"]

templateLines :: Text -> Aeson.Object -> [Aeson.Value]
templateLines category = arrayField category

payTemplateWriteBody :: PayTemplatePhase -> Maybe PayTemplateTarget -> EmployeeSnapshot -> Either Text Aeson.Value
payTemplateWriteBody OrdinaryRateNoopPhase _ snapshot =
    case snapshot.snapshotOrdinaryEarningsRateId of
        Just rateId -> Right (Aeson.object ["OrdinaryEarningsRateID" Aeson..= rateId])
        Nothing -> Left "The employee has no Ordinary Earnings Rate to rewrite."
payTemplateWriteBody PartialEarningsLinePhase (Just target) _ =
    Right (partialEarningsLineBody target)
payTemplateWriteBody FullTemplateRoundTripPhase (Just target) snapshot
    | any (isTargetLine target.targetEarningsRateId) earnings =
        Right (Aeson.object ["PayTemplate" Aeson..= Aeson.Object (KeyMap.insert "EarningsLines" (Aeson.toJSON (map (withTargetRate target) earnings)) snapshot.snapshotPayTemplate)])
    | otherwise = Left "The earnings rate is not on the employee's pay template; add it in Xero before the round-trip phase."
  where
    earnings = templateLines "EarningsLines" snapshot.snapshotPayTemplate
payTemplateWriteBody _ Nothing _ = Left "This phase requires an earnings rate and a rate."

partialEarningsLineBody :: PayTemplateTarget -> Aeson.Value
partialEarningsLineBody target =
    Aeson.object ["PayTemplate" Aeson..= Aeson.object ["EarningsLines" Aeson..= [enteredRateLine target]]]

enteredRateLine :: PayTemplateTarget -> Aeson.Value
enteredRateLine target =
    Aeson.object
        [ "EarningsRateID" Aeson..= target.targetEarningsRateId
        , "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text)
        , "RatePerUnit" Aeson..= target.targetRatePerUnit
        ]

withTargetRate :: PayTemplateTarget -> Aeson.Value -> Aeson.Value
withTargetRate target line@(Aeson.Object fields)
    | isTargetLine target.targetEarningsRateId line =
        Aeson.Object
            ( fields
                |> KeyMap.insert "CalculationType" (Aeson.String "ENTEREARNINGSRATE")
                |> KeyMap.insert "RatePerUnit" (Aeson.Number target.targetRatePerUnit)
            )
withTargetRate _ line = line

isTargetLine :: Text -> Aeson.Value -> Bool
isTargetLine rateId (Aeson.Object line) = (Text.toLower <$> textField "EarningsRateID" line) == Just (Text.toLower rateId)
isTargetLine _ _ = False

comparePayTemplateSnapshots :: PayTemplatePhase -> Maybe PayTemplateTarget -> EmployeeSnapshot -> EmployeeSnapshot -> PayTemplateComparison
comparePayTemplateSnapshots phase target before after =
    PayTemplateComparison
        { comparisonCategories = categories
        , comparisonOrdinaryRateUnchanged = ordinaryUnchanged
        , comparisonLeaveBalancesUnchanged = leaveUnchanged
        , comparisonTarget = targetOutcome
        , comparisonVerdict = verdict
        }
  where
    excludedTarget = case (phase, target) of
        (OrdinaryRateNoopPhase, _) -> Nothing
        (_, maybeTarget)           -> maybeTarget
    otherLines category snapshot =
        templateLines category snapshot.snapshotPayTemplate
            |> filter (\line -> not (category == "EarningsLines" && maybe False (\excluded -> isTargetLine excluded.targetEarningsRateId line) excludedTarget))
    categories =
        [ CategoryComparison
            { comparisonCategory = category
            , comparisonBefore = length beforeLines
            , comparisonAfter = length afterLines
            , comparisonUnchanged = length beforeLines - length (beforeLines List.\\ afterLines)
            }
        | category <- payTemplateCategories
        , let beforeLines = otherLines category before
              afterLines = otherLines category after
        ]
    otherLinesIntact = all (\comparison -> comparison.comparisonUnchanged == comparison.comparisonBefore) categories
    noAdditions = all (\comparison -> comparison.comparisonUnchanged == comparison.comparisonAfter) categories
    ordinaryUnchanged = before.snapshotOrdinaryEarningsRateId == after.snapshotOrdinaryEarningsRateId
    leaveUnchanged = List.sort before.snapshotLeaveBalanceTypeIds == List.sort after.snapshotLeaveBalanceTypeIds
    targetOutcome = do
        selected <- excludedTarget
        let targetLines = filter (isTargetLine selected.targetEarningsRateId) (templateLines "EarningsLines" after.snapshotPayTemplate)
        pure TargetLineOutcome
            { targetPresentAfter = not (null targetLines)
            , targetRateApplied = any (lineHasRate selected.targetRatePerUnit) targetLines
            , targetEnteredRate = any lineHasEnteredRate targetLines
            }
    verdict = case phase of
        OrdinaryRateNoopPhase
            | otherLinesIntact && noAdditions && ordinaryUnchanged && leaveUnchanged -> NoopPreserved
            | otherwise -> NoopChanged
        _
            | not (otherLinesIntact && ordinaryUnchanged && leaveUnchanged) -> WriteRemovedOrChangedOtherLines
            | maybe False (\outcome -> outcome.targetPresentAfter && outcome.targetRateApplied) targetOutcome -> WritePreservedOtherLines
            | otherwise -> WriteTargetNotApplied

lineHasRate :: Scientific -> Aeson.Value -> Bool
lineHasRate rate (Aeson.Object line) = KeyMap.lookup "RatePerUnit" line == Just (Aeson.Number rate)
lineHasRate _ _ = False

lineHasEnteredRate :: Aeson.Value -> Bool
lineHasEnteredRate (Aeson.Object line) = textField "CalculationType" line == Just "ENTEREARNINGSRATE"
lineHasEnteredRate _ = False

-- Counts and verdicts only: no employee, earnings-rate, or organisation
-- identifiers, names, or amounts leave the probe.
renderSnapshotCounts :: Text -> EmployeeSnapshot -> Text
renderSnapshotCounts label snapshot =
    label
        <> ": "
        <> Text.intercalate ", " [category <> "=" <> tshow (length (templateLines category snapshot.snapshotPayTemplate)) | category <- payTemplateCategories]
        <> ", OrdinaryEarningsRate="
        <> (if isJust snapshot.snapshotOrdinaryEarningsRateId then "set" else "absent")
        <> ", LeaveBalances="
        <> tshow (length snapshot.snapshotLeaveBalanceTypeIds)

renderComparison :: PayTemplateComparison -> [Text]
renderComparison comparison =
    map renderCategory comparison.comparisonCategories
        <> [ "Ordinary Earnings Rate unchanged: " <> yesNo comparison.comparisonOrdinaryRateUnchanged
           , "Leave balance types unchanged: " <> yesNo comparison.comparisonLeaveBalancesUnchanged
           ]
        <> maybe [] renderTarget comparison.comparisonTarget
        <> ["Verdict: " <> verdictLabel comparison.comparisonVerdict]
  where
    renderCategory category =
        "Other " <> category.comparisonCategory
            <> ": before=" <> tshow category.comparisonBefore
            <> " after=" <> tshow category.comparisonAfter
            <> " unchanged=" <> tshow category.comparisonUnchanged
    renderTarget outcome =
        [ "Target line present: " <> yesNo outcome.targetPresentAfter
            <> "; requested rate applied: " <> yesNo outcome.targetRateApplied
            <> "; entered-rate calculation: " <> yesNo outcome.targetEnteredRate
        ]
    yesNo True  = "yes"
    yesNo False = "no"

verdictLabel :: PayTemplateVerdict -> Text
verdictLabel = \case
    WritePreservedOtherLines -> "MERGED - every other template line survived and the target rate was applied"
    WriteRemovedOrChangedOtherLines -> "REPLACED - other template lines, the ordinary rate, or leave types were removed or changed"
    WriteTargetNotApplied -> "INCONCLUSIVE - other lines survived but the target line does not show the requested rate"
    NoopPreserved -> "PRESERVED - rewriting only the Ordinary Earnings Rate left the template unchanged"
    NoopChanged -> "CHANGED - rewriting only the Ordinary Earnings Rate altered the template or leave types"

-- Xero validation text is shown only after the demo-organisation gate passed.
providerMessages :: LByteString.ByteString -> [Text]
providerMessages body =
    case Aeson.decode body of
        Just value -> take 5 (map (Text.take 200) (collect value))
        Nothing -> ["non-JSON body; bytes=" <> tshow (LByteString.length body)]
  where
    collect = \case
        Aeson.Object object ->
            mapMaybe (\key -> textField key object) ["Message", "Detail", "Title"]
                <> concatMap collect (KeyMap.elems object)
        Aeson.Array values -> concatMap collect (Vector.toList values)
        _ -> []

employeeReadRequest :: Text -> Text -> Text -> XeroHttpRequest
employeeReadRequest accessToken tenantId employeeId =
    XeroHttpRequest
        { xeroRequestMethod = "GET"
        , xeroRequestUrl = probePayrollV1Url <> "/Employees/" <> employeeId
        , xeroRequestHeaders = probeHeaders accessToken tenantId
        , xeroRequestBody = Nothing
        }

employeeWriteRequest :: Text -> Text -> Text -> Text -> Aeson.Value -> XeroHttpRequest
employeeWriteRequest accessToken tenantId idempotencyKey employeeId body =
    XeroHttpRequest
        { xeroRequestMethod = "POST"
        , xeroRequestUrl = probePayrollV1Url <> "/Employees/" <> employeeId
        , xeroRequestHeaders =
            probeHeaders accessToken tenantId
                <> [ ("Idempotency-Key", TextEncoding.encodeUtf8 idempotencyKey)
                   , ("Content-Type", "application/json")
                   ]
        , xeroRequestBody = Just (XeroJsonBody (Aeson.toJSON [body]))
        }

organisationReadRequest :: Text -> Text -> XeroHttpRequest
organisationReadRequest accessToken tenantId =
    XeroHttpRequest
        { xeroRequestMethod = "GET"
        , xeroRequestUrl = "https://api.xero.com/api.xro/2.0/Organisation"
        , xeroRequestHeaders = probeHeaders accessToken tenantId
        , xeroRequestBody = Nothing
        }

probePayrollV1Url :: Text
probePayrollV1Url = "https://api.xero.com/payroll.xro/1.0"

probeHeaders :: Text -> Text -> [(HeaderName, ByteString)]
probeHeaders accessToken tenantId =
    [ ("Authorization", "Bearer " <> TextEncoding.encodeUtf8 accessToken)
    , ("Accept", "application/json")
    , ("Xero-Tenant-Id", TextEncoding.encodeUtf8 tenantId)
    ]

sendProbeRequest :: XeroHttpRequest -> IO (Int, LByteString.ByteString)
sendProbeRequest xeroRequest = do
    baseRequest <- parseRequest (cs xeroRequest.xeroRequestUrl)
    let withHeaders =
            foldl'
                (\request (name, value) -> setRequestHeader name [value] request)
                (setRequestMethod xeroRequest.xeroRequestMethod baseRequest)
                xeroRequest.xeroRequestHeaders
        request = case xeroRequest.xeroRequestBody of
            Just (XeroJsonBody body) -> setRequestBodyJSON body withHeaders
            _ -> withHeaders
    response <- httpLBS request
    pure (getResponseStatusCode response, getResponseBody response)

textField :: Text -> Aeson.Object -> Maybe Text
textField name object =
    case KeyMap.lookup (Key.fromText name) object of
        Just (Aeson.String value) -> Just value
        _ -> Nothing

objectText :: Text -> Aeson.Value -> Maybe Text
objectText name (Aeson.Object object) = textField name object
objectText _ _ = Nothing

arrayField :: Text -> Aeson.Object -> [Aeson.Value]
arrayField name object =
    case KeyMap.lookup (Key.fromText name) object of
        Just (Aeson.Array values) -> Vector.toList values
        _ -> []

liftIOError :: Text -> IO a
liftIOError = exitWithScriptError . ScriptOperationFailed
