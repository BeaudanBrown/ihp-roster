module Application.Script.XeroPayItemProbe where

import Application.Helper.Xero
import Application.Operator.Error
import Application.Script.Prelude
import Application.Xero.Connection
import Control.Concurrent (threadDelay)
import qualified Control.Exception as Exception
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Functor ((<&>))
import qualified Data.ByteString.Lazy.Char8 as LByteString
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Ord (Down (..))
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.Text.IO as TextIO
import Data.Time.Clock (utctDay)
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import qualified Data.Vector as Vector
import Network.HTTP.Simple
import Network.HTTP.Types.Header (HeaderName)
import System.Environment (lookupEnv)
import System.Exit (exitSuccess)

data ProbeOptions = ProbeOptions
    { optionConnectionId         :: !(Maybe Text)
    , optionProbeEarningsRatesV2 :: !Bool
    , optionProbePayTemplate     :: !Bool
    , optionEmployeeId           :: !(Maybe Text)
    }
    deriving (Eq, Show)

-- | The two employee writes whose effect on the rest of the template is
-- measured. Each is compared against a fresh read taken just before it.
data PayTemplatePhase
    = OrdinaryRateNoopPhase
    | PartialEarningsLinePhase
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
    { targetPresentAfter :: !Bool
    , targetRateApplied  :: !Bool
    , targetEnteredRate  :: !Bool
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
    { comparisonCategories             :: ![CategoryComparison]
    , comparisonOrdinaryRateUnchanged  :: !Bool
    , comparisonLeaveBalancesUnchanged :: !Bool
    , comparisonTarget                 :: !(Maybe TargetLineOutcome)
    , comparisonVerdict                :: !PayTemplateVerdict
    }
    deriving (Eq, Show)

data ProbeReport = ProbeReport
    { reportEmployeesExamined :: !Int
    , reportBefore            :: !EmployeeSnapshot
    , reportNoop              :: !(Either Text PayTemplateComparison)
    , reportPartial           :: !(Either Text PayTemplateComparison)
    , reportRestore           :: !(Either Text Bool)
    }
    deriving (Eq, Show)

data ProbeConclusion
    = SendManagedLinesOnly
    | ReadModifyWriteWholeTemplate
    | TemplateDesignNeedsRevisiting
    | ProbeInconclusive
    deriving (Eq, Show)

defaultProbeOptions :: ProbeOptions
defaultProbeOptions =
    ProbeOptions
        { optionConnectionId = Nothing
        , optionProbeEarningsRatesV2 = False
        , optionProbePayTemplate = False
        , optionEmployeeId = Nothing
        }

run :: Script
run = do
    args <- liftIO getArgs
    when ("--help" `elem` args) (liftIO usageAndExitSuccess)
    options <- liftIO (requireScriptResult (parseOptions defaultProbeOptions args))
    liftIO (requireScriptResult (either (Left . InvalidScriptArgument) Right (validateProbeOptions options)))
    if options.optionProbePayTemplate
        then runAutomaticPayTemplateProbe options
        else do
            connection <- resolveConnection options.optionConnectionId
            liftIO (authorizeLiveProbe connection)
            accessToken <- readStoredAccessTokenForProbe connection
            liftIO (probeEarningsRatesV2 connection accessToken)

parseOptions :: ProbeOptions -> [Text] -> Either ScriptError ProbeOptions
parseOptions options [] = Right options
parseOptions options (arg : rest)
    | arg == "--probe-earnings-rates-v2" = parseOptions options { optionProbeEarningsRatesV2 = True } rest
    | arg == "--probe-pay-template=auto" = parseOptions options { optionProbePayTemplate = True } rest
    | "--probe-pay-template" `Text.isPrefixOf` arg = Left (InvalidScriptArgument "--probe-pay-template only supports =auto")
    | Just value <- Text.stripPrefix "--connection-id=" arg
    , not (Text.null value) = parseOptions options { optionConnectionId = Just value } rest
    | Just value <- Text.stripPrefix "--employee-id=" arg
    , not (Text.null value) = parseOptions options { optionEmployeeId = Just value } rest
    | arg `elem` ["--connection-id=", "--employee-id="] =
        Left (InvalidScriptArgument (arg <> " requires a value"))
    | otherwise = Left (InvalidScriptArgument ("unknown Xero pay-item probe option: " <> arg))

validateProbeOptions :: ProbeOptions -> Either Text ()
validateProbeOptions options =
    case (options.optionProbeEarningsRatesV2, options.optionProbePayTemplate) of
        (False, False) -> Left "No probe action selected; use --help for usage."
        (True, True) -> Left "Select exactly one probe action."
        (True, False) -> validateEarningsRatesV2ProbeOptions options
        (False, True)
            | maybe False (isNothing . UUID.fromText) options.optionEmployeeId -> Left "--employee-id must be a Xero employee UUID."
            | maybe False (isNothing . UUID.fromText) options.optionConnectionId -> Left "--connection-id must be a Bepis connection UUID."
            | otherwise -> Right ()

validateEarningsRatesV2ProbeOptions :: ProbeOptions -> Either Text ()
validateEarningsRatesV2ProbeOptions options
    | not options.optionProbeEarningsRatesV2 = Right ()
    | isNothing options.optionConnectionId = Left "The live Xero Earnings Rates probe requires --connection-id=<uuid>."
    | otherwise = Right ()

usageAndExitSuccess :: IO a
usageAndExitSuccess = usage >> exitSuccess

usage :: IO ()
usage = do
    TextIO.putStrLn "Usage:"
    TextIO.putStrLn "  XERO_ALLOW_LIVE_PROBE=1 XERO_ALLOW_LIVE_PROBE_TENANT_ID=<tenant-id> xero-pay-item-probe [app|app_test] --connection-id=<uuid> --probe-earnings-rates-v2"
    TextIO.putStrLn "  XERO_ALLOW_LIVE_WRITE_PROBE=pay-template xero-pay-item-probe [app|app_test] --probe-pay-template=auto [--connection-id=<uuid>] [--employee-id=<uuid>]"
    TextIO.putStrLn ""
    TextIO.putStrLn "The Earnings Rates probe is read-only. The pay-template probe finds the Xero demo company connection,"
    TextIO.putStrLn "picks a suitable demo employee, measures two template writes, restores the original template, and"
    TextIO.putStrLn "prints a summary of line counts and verdicts only. It refuses CI and any non-demo organisation."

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

readStoredAccessTokenForProbe :: XeroConnection -> IO Text
readStoredAccessTokenForProbe connection =
    readXeroConfig >>= \case
        Left message -> liftIOError message
        Right xeroConfig -> do
            now <- getCurrentTime
            either liftIOError pure (storedAccessToken 60 now xeroConfig connection)

-- | Probes reuse the stored token and never rotate it, so they cannot race the
-- application's own refresh-token rotation.
storedAccessToken :: NominalDiffTime -> UTCTime -> XeroConfig -> XeroConnection -> Either Text Text
storedAccessToken margin now xeroConfig connection =
    case (connection.encryptedAccessToken, connection.accessTokenExpiresAt) of
        (Just encryptedAccessToken, Just expiresAt)
            | expiresAt > addUTCTime margin now ->
                either
                    (const (Left "the stored access token could not be decrypted"))
                    Right
                    (decryptXeroToken xeroConfig.tokenEncryptionKey encryptedAccessToken)
        _ -> Left "the stored access token is missing or near expiry; open the Xero page for this venue, then retry"

authorizeLiveProbe :: XeroConnection -> IO ()
authorizeLiveProbe connection = do
    refuseCi
    allowLiveProbe <- lookupEnv "XERO_ALLOW_LIVE_PROBE"
    allowedTenantId <- lookupEnv "XERO_ALLOW_LIVE_PROBE_TENANT_ID"
    when (allowLiveProbe /= Just "1") (liftIOError "Set XERO_ALLOW_LIVE_PROBE=1 to acknowledge the real Xero network call.")
    when (allowedTenantId /= Just (cs connection.tenantId)) (liftIOError "XERO_ALLOW_LIVE_PROBE_TENANT_ID must exactly match the selected connection tenant id.")

authorizePayTemplateWrite :: IO ()
authorizePayTemplateWrite = do
    refuseCi
    allowWrite <- lookupEnv "XERO_ALLOW_LIVE_WRITE_PROBE"
    when (allowWrite /= Just "pay-template") (liftIOError "Set XERO_ALLOW_LIVE_WRITE_PROBE=pay-template to acknowledge real Xero employee writes.")

refuseCi :: IO ()
refuseCi = do
    ci <- lookupEnv "CI"
    when (isJust ci) (liftIOError "Live Xero probes refuse to run in CI.")

connectionGrantsScope :: Text -> Text -> Bool
connectionGrantsScope scope granted = scope `elem` Text.words granted

-- | Only connections whose stored organisation name looks like a demo company
-- are ever sent to Xero during discovery, so a production-cloned staging
-- database never uses a customer's credentials.
isDemoCompanyName :: Text -> Bool
isDemoCompanyName name = "demo company" `Text.isInfixOf` Text.toLower name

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

-- | Discover the demo connection and employee, measure an Ordinary Earnings
-- Rate-only write and a one-line partial template write, then always write the
-- original template back and confirm it.
runAutomaticPayTemplateProbe :: (?modelContext :: ModelContext) => ProbeOptions -> IO ()
runAutomaticPayTemplateProbe options = do
    authorizePayTemplateWrite
    xeroConfig <- readXeroConfig >>= either liftIOError pure
    (connection, accessToken) <- discoverDemoConnection xeroConfig options.optionConnectionId
    let tenantId = connection.tenantId
    TextIO.putStrLn "Organisation: Xero demo company confirmed"
    rateTypes <- readEarningsRateTypes accessToken tenantId
    (employeeId, original, examined) <- selectProbeEmployee accessToken tenantId rateTypes options.optionEmployeeId
    target <- maybe (liftIOError "The selected employee has no rate-per-unit earnings line on their pay template.") pure (selectProbeTarget rateTypes original)
    TextIO.putStrLn (renderSnapshotCounts "Selected employee template" original)
    report <- runWriteSequence accessToken tenantId employeeId original target examined
    now <- getCurrentTime
    mapM_ TextIO.putStrLn (renderProbeSummary (utctDay now) report)
    unless (report.reportRestore == Right True)
        (liftIOError "The employee's original template could not be confirmed as restored; check the employee in Xero.")

discoverDemoConnection :: (?modelContext :: ModelContext) => XeroConfig -> Maybe Text -> IO (XeroConnection, Text)
discoverDemoConnection xeroConfig maybeConnectionId = do
    candidates <- case maybeConnectionId of
        Just _ -> pure <$> resolveConnection maybeConnectionId
        Nothing ->
            query @XeroConnection
                |> filterWhere (#connectionStatus, "active")
                |> fetch
                |> fmap (filter (maybe False isDemoCompanyName . (.tenantName)))
    when (null candidates)
        (liftIOError "No active Xero connection named like a demo company. Connect the Xero AU Demo Company in this environment, or pass --connection-id.")
    now <- getCurrentTime
    confirmed <- fmap catMaybes $ forM candidates \connection ->
        case storedAccessToken (5 * 60) now xeroConfig connection of
            Left reason -> do
                TextIO.putStrLn ("Skipping connection " <> tshow connection.id <> ": " <> reason)
                pure Nothing
            Right accessToken ->
                sendProbeRequest (organisationReadRequest accessToken connection.tenantId) <&> \case
                    Right (200, body) | organisationIsDemoCompany body == Right True -> Just (connection, accessToken)
                    _ -> Nothing
    case confirmed of
        [(connection, accessToken)]
            | connectionGrantsScope "payroll.employees" connection.scopes -> pure (connection, accessToken)
            | otherwise -> liftIOError "The demo connection has not granted payroll.employees. Reconnect Xero for the demo venue, then retry."
        [] -> liftIOError "No candidate connection is confirmed by Xero as a demo company with a fresh access token."
        many -> liftIOError ("More than one demo connection; pass --connection-id with one of: " <> Text.intercalate ", " (map (tshow . (.id) . fst) many))

readEarningsRateTypes :: Text -> Text -> IO (Map.Map Text Text)
readEarningsRateTypes accessToken tenantId =
    sendProbeRequest (payItemsRequest accessToken tenantId) >>= \case
        Right (200, body) -> either liftIOError pure (earningsRateTypesFromPayItems body)
        Right (status, _) -> liftIOError ("Pay items read failed with Xero status " <> tshow status <> ".")
        Left message -> liftIOError message

selectProbeEmployee :: Text -> Text -> Map.Map Text Text -> Maybe Text -> IO (Text, EmployeeSnapshot, Int)
selectProbeEmployee accessToken tenantId _ (Just employeeId) =
    readEmployeeSnapshot accessToken tenantId employeeId
        >>= either liftIOError (\snapshot -> pure (employeeId, snapshot, 1))
selectProbeEmployee accessToken tenantId rateTypes Nothing = do
    employeeIds <- sendProbeRequest (buildFetchPayrollEmployeesRequest accessToken tenantId) >>= \case
        Right (200, body) -> either liftIOError pure (activeEmployeeIds body)
        Right (status, _) -> liftIOError ("Employee list read failed with Xero status " <> tshow status <> ".")
        Left message -> liftIOError message
    when (null employeeIds) (liftIOError "The demo company has no active employees.")
    snapshots <- forM (take maxEmployeesExamined employeeIds) \employeeId -> do
        threadDelay xeroReadPacingMicroseconds
        fmap (employeeId,) <$> readEmployeeSnapshot accessToken tenantId employeeId
    let readable = rights snapshots
    case chooseProbeEmployee rateTypes readable of
        Right (employeeId, snapshot) -> pure (employeeId, snapshot, length readable)
        Left reason -> liftIOError reason

maxEmployeesExamined :: Int
maxEmployeesExamined = 20

-- Stays under Xero's 60 calls per minute per tenant.
xeroReadPacingMicroseconds :: Int
xeroReadPacingMicroseconds = 1100000

runWriteSequence :: Text -> Text -> Text -> EmployeeSnapshot -> PayTemplateTarget -> Int -> IO ProbeReport
runWriteSequence accessToken tenantId employeeId original target examined = do
    (noop, partial) <-
        Exception.onException
            ( do
                noop <- measureWrite OrdinaryRateNoopPhase Nothing (ordinaryRateBody original)
                partial <- measureWrite PartialEarningsLinePhase (Just target) (Right (partialEarningsLineBody target))
                pure (noop, partial)
            )
            restoreOriginal
    restored <- restoreOriginal
    pure ProbeReport
        { reportEmployeesExamined = examined
        , reportBefore = original
        , reportNoop = noop
        , reportPartial = partial
        , reportRestore = restored
        }
  where
    measureWrite phase maybeTarget bodyResult = do
        TextIO.putStrLn ("Step: " <> phaseLabel phase)
        baseline <- readEmployeeSnapshot accessToken tenantId employeeId
        case (baseline, bodyResult) of
            (Left message, _) -> pure (Left message)
            (_, Left message) -> pure (Left message)
            (Right before, Right body) ->
                postEmployee accessToken tenantId employeeId body >>= \case
                    Left message -> pure (Left message)
                    Right () -> fmap (comparePayTemplateSnapshots phase maybeTarget before) <$> readEmployeeSnapshot accessToken tenantId employeeId
    restoreOriginal = do
        TextIO.putStrLn "Step: restore original template"
        postEmployee accessToken tenantId employeeId (restoreBody original) >>= \case
            Left message -> pure (Left message)
            Right () -> fmap (snapshotsMatch original) <$> readEmployeeSnapshot accessToken tenantId employeeId

postEmployee :: Text -> Text -> Text -> Aeson.Value -> IO (Either Text ())
postEmployee accessToken tenantId employeeId body = do
    idempotencyKey <- ("bepis-probe-" <>) . UUID.toText <$> UUIDv4.nextRandom
    sendProbeRequest (employeeWriteRequest accessToken tenantId idempotencyKey employeeId body) <&> \case
        Left message -> Left message
        Right (status, responseBody)
            | status >= 200 && status < 300 -> Right ()
            | otherwise -> Left ("Xero status " <> tshow status <> ": " <> Text.intercalate "; " (providerMessages responseBody))

readEmployeeSnapshot :: Text -> Text -> Text -> IO (Either Text EmployeeSnapshot)
readEmployeeSnapshot accessToken tenantId employeeId =
    sendProbeRequest (employeeReadRequest accessToken tenantId employeeId) <&> \case
        Left message -> Left message
        Right (200, body) -> employeeSnapshotFromResponse body
        Right (status, body) -> Left ("employee read failed with Xero status " <> tshow status <> ": " <> Text.intercalate "; " (providerMessages body))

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

earningsRateTypesFromPayItems :: LByteString.ByteString -> Either Text (Map.Map Text Text)
earningsRateTypesFromPayItems body =
    case Aeson.decode body of
        Just (Aeson.Object envelope)
            | Just (Aeson.Object payItems) <- KeyMap.lookup "PayItems" envelope ->
                Right $ Map.fromList
                    [ (Text.toLower rateId, rateType)
                    | Aeson.Object rate <- arrayField "EarningsRates" payItems
                    , Just rateId <- [textField "EarningsRateID" rate]
                    , Just rateType <- [textField "RateType" rate]
                    ]
        _ -> Left "The pay items response did not contain a PayItems object."

activeEmployeeIds :: LByteString.ByteString -> Either Text [Text]
activeEmployeeIds body =
    case Aeson.decode body of
        Just (Aeson.Object envelope) ->
            Right
                [ employeeId
                | Aeson.Object employee <- arrayField "Employees" envelope
                , Just employeeId <- [textField "EmployeeID" employee]
                , maybe True (== "ACTIVE") (textField "Status" employee)
                ]
        _ -> Left "The employee list response was not an object."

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

-- | A useful employee has a rate-per-unit earnings line to rewrite and at least
-- one other template line whose survival can be observed.
chooseProbeEmployee :: Map.Map Text Text -> [(Text, EmployeeSnapshot)] -> Either Text (Text, EmployeeSnapshot)
chooseProbeEmployee rateTypes candidates =
    case List.sortOn (Down . employeeProbeScore . snd) eligible of
        best : _ -> Right best
        []
            | null candidates -> Left "No demo employee could be read."
            | null withTarget -> Left "No demo employee's pay template has a rate-per-unit earnings line. Add one (for example Ordinary Hours) to a demo employee's pay template in Xero."
            | otherwise -> Left "Every demo employee with a rate-per-unit earnings line has no other pay-template lines. Add a super, deduction, reimbursement, leave or second earnings line in Xero."
  where
    withTarget = filter (isJust . selectProbeTarget rateTypes . snd) candidates
    eligible = filter ((> 0) . observableOtherLines . snd) withTarget

observableOtherLines :: EmployeeSnapshot -> Int
observableOtherLines snapshot =
    length (filter (not . null . (`templateLines` snapshot.snapshotPayTemplate)) (drop 1 payTemplateCategories))
        + (if length (templateLines "EarningsLines" snapshot.snapshotPayTemplate) >= 2 then 1 else 0)

employeeProbeScore :: EmployeeSnapshot -> Int
employeeProbeScore snapshot =
    10 * observableOtherLines snapshot
        + min 3 (length (templateLines "EarningsLines" snapshot.snapshotPayTemplate))
        + (if null snapshot.snapshotLeaveBalanceTypeIds then 0 else 1)

-- | Prefer the employee's Ordinary Earnings Rate line, which is exactly the
-- line Bepis will write; the probe rate differs from the current rate so the
-- change is observable.
selectProbeTarget :: Map.Map Text Text -> EmployeeSnapshot -> Maybe PayTemplateTarget
selectProbeTarget rateTypes snapshot =
    listToMaybe (ordinaryFirst rateLines) <&> \(rateId, fields) ->
        PayTemplateTarget rateId (probeRateFor fields)
  where
    rateLines =
        [ (rateId, fields)
        | Aeson.Object fields <- templateLines "EarningsLines" snapshot.snapshotPayTemplate
        , Just rateId <- [textField "EarningsRateID" fields]
        , Map.lookup (Text.toLower rateId) rateTypes == Just "RATEPERUNIT"
        ]
    isOrdinary (rateId, _) = Just (Text.toLower rateId) == fmap Text.toLower snapshot.snapshotOrdinaryEarningsRateId
    ordinaryFirst lines = filter isOrdinary lines <> filter (not . isOrdinary) lines
    probeRateFor fields =
        case KeyMap.lookup "RatePerUnit" fields of
            Just (Aeson.Number rate) | rate > 0 -> rate + 1.11
            _ -> 28.5

ordinaryRateBody :: EmployeeSnapshot -> Either Text Aeson.Value
ordinaryRateBody snapshot =
    case snapshot.snapshotOrdinaryEarningsRateId of
        Just rateId -> Right (Aeson.object ["OrdinaryEarningsRateID" Aeson..= rateId])
        Nothing -> Left "the employee has no Ordinary Earnings Rate to rewrite"

partialEarningsLineBody :: PayTemplateTarget -> Aeson.Value
partialEarningsLineBody target =
    Aeson.object ["PayTemplate" Aeson..= Aeson.object ["EarningsLines" Aeson..= [enteredRateLine target]]]

restoreBody :: EmployeeSnapshot -> Aeson.Value
restoreBody snapshot =
    Aeson.Object
        ( KeyMap.fromList
            ( [("PayTemplate", Aeson.Object snapshot.snapshotPayTemplate)]
                <> maybe [] (\rateId -> [("OrdinaryEarningsRateID", Aeson.String rateId)]) snapshot.snapshotOrdinaryEarningsRateId
            )
        )

enteredRateLine :: PayTemplateTarget -> Aeson.Value
enteredRateLine target =
    Aeson.object
        [ "EarningsRateID" Aeson..= target.targetEarningsRateId
        , "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text)
        , "RatePerUnit" Aeson..= target.targetRatePerUnit
        ]

isTargetLine :: Text -> Aeson.Value -> Bool
isTargetLine rateId (Aeson.Object line) = (Text.toLower <$> textField "EarningsRateID" line) == Just (Text.toLower rateId)
isTargetLine _ _ = False

snapshotsMatch :: EmployeeSnapshot -> EmployeeSnapshot -> Bool
snapshotsMatch expected actual =
    expected.snapshotOrdinaryEarningsRateId == actual.snapshotOrdinaryEarningsRateId
        && List.sort expected.snapshotLeaveBalanceTypeIds == List.sort actual.snapshotLeaveBalanceTypeIds
        && all sameLines payTemplateCategories
  where
    sameLines category =
        let expectedLines = templateLines category expected.snapshotPayTemplate
            actualLines = templateLines category actual.snapshotPayTemplate
         in null (expectedLines List.\\ actualLines) && null (actualLines List.\\ expectedLines)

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
    excludedTarget = case phase of
        OrdinaryRateNoopPhase    -> Nothing
        PartialEarningsLinePhase -> target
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
        PartialEarningsLinePhase
            | not (otherLinesIntact && ordinaryUnchanged && leaveUnchanged) -> WriteRemovedOrChangedOtherLines
            | maybe False (\outcome -> outcome.targetPresentAfter && outcome.targetRateApplied) targetOutcome -> WritePreservedOtherLines
            | otherwise -> WriteTargetNotApplied

lineHasRate :: Scientific -> Aeson.Value -> Bool
lineHasRate rate (Aeson.Object line) = KeyMap.lookup "RatePerUnit" line == Just (Aeson.Number rate)
lineHasRate _ _ = False

lineHasEnteredRate :: Aeson.Value -> Bool
lineHasEnteredRate (Aeson.Object line) = textField "CalculationType" line == Just "ENTEREARNINGSRATE"
lineHasEnteredRate _ = False

probeConclusion :: ProbeReport -> ProbeConclusion
probeConclusion report =
    case ((.comparisonVerdict) <$> report.reportPartial, report.reportRestore) of
        (Right WritePreservedOtherLines, _) -> SendManagedLinesOnly
        (Right WriteRemovedOrChangedOtherLines, Right True) -> ReadModifyWriteWholeTemplate
        (Right WriteRemovedOrChangedOtherLines, _) -> TemplateDesignNeedsRevisiting
        _ -> ProbeInconclusive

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

renderProbeSummary :: Day -> ProbeReport -> [Text]
renderProbeSummary day report =
    [ "=== Xero pay-template probe summary ==="
    , "Date (UTC): " <> tshow day
    , "Organisation: Xero demo company (confirmed by Xero)"
    , "Employees examined: " <> tshow report.reportEmployeesExamined
    , renderSnapshotCounts "Template before" report.reportBefore
    , "Ordinary-rate-only write: " <> stepLabel report.reportNoop
    , "Partial earnings-line write: " <> stepLabel report.reportPartial
    ]
        <> either (const []) (map ("  " <>) . renderComparisonDetail) report.reportPartial
        <> [ "Full-template write-back of the original: " <> restoreLabel report.reportRestore
           , "Conclusion: " <> conclusionLabel (probeConclusion report)
           ]
        <> map ("Caveat: " <>) (probeCaveats report)
  where
    stepLabel = either ("FAILED - " <>) (verdictLabel . (.comparisonVerdict))
    restoreLabel = \case
        Right True -> "RESTORED - the template matches the original exactly"
        Right False -> "DIFFERS - the template does not match the original; check the employee in Xero"
        Left message -> "FAILED - " <> message <> "; check the employee in Xero"

renderComparisonDetail :: PayTemplateComparison -> [Text]
renderComparisonDetail comparison =
    map renderCategory comparison.comparisonCategories
        <> [ "Ordinary Earnings Rate unchanged: " <> yesNo comparison.comparisonOrdinaryRateUnchanged
           , "Leave balance types unchanged: " <> yesNo comparison.comparisonLeaveBalancesUnchanged
           ]
        <> maybe [] renderTarget comparison.comparisonTarget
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

probeCaveats :: ProbeReport -> [Text]
probeCaveats report =
    [ "only one earnings line, so removal of other earnings lines could not be observed"
    | length (templateLines "EarningsLines" report.reportBefore.snapshotPayTemplate) < 2
    ]
        <> [ "rewriting only the Ordinary Earnings Rate changed the template"
           | fmap (.comparisonVerdict) report.reportNoop == Right NoopChanged
           ]
        <> [ "no leave balances, so loss of leave assignments could not be observed"
           | null report.reportBefore.snapshotLeaveBalanceTypeIds
           ]

verdictLabel :: PayTemplateVerdict -> Text
verdictLabel = \case
    WritePreservedOtherLines -> "MERGED - every other template line survived and the target rate was applied"
    WriteRemovedOrChangedOtherLines -> "REPLACED - other template lines, the ordinary rate, or leave types were removed or changed"
    WriteTargetNotApplied -> "INCONCLUSIVE - other lines survived but the target line does not show the requested rate"
    NoopPreserved -> "PRESERVED - the template was unchanged"
    NoopChanged -> "CHANGED - the template or leave types changed"

conclusionLabel :: ProbeConclusion -> Text
conclusionLabel = \case
    SendManagedLinesOnly -> "template writes may send only the lines Bepis manages"
    ReadModifyWriteWholeTemplate -> "template writes must read, modify and write back the whole template"
    TemplateDesignNeedsRevisiting -> "neither a partial nor a whole-template write is safe; ADR 0012 template writes need revisiting"
    ProbeInconclusive -> "inconclusive; inspect the employee in Xero and rerun"

phaseLabel :: PayTemplatePhase -> Text
phaseLabel = \case
    OrdinaryRateNoopPhase    -> "ordinary-rate-only write"
    PartialEarningsLinePhase -> "partial earnings-line write"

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
    probeGetRequest accessToken tenantId (probePayrollV1Url <> "/Employees/" <> employeeId)

payItemsRequest :: Text -> Text -> XeroHttpRequest
payItemsRequest accessToken tenantId =
    probeGetRequest accessToken tenantId (probePayrollV1Url <> "/PayItems")

organisationReadRequest :: Text -> Text -> XeroHttpRequest
organisationReadRequest accessToken tenantId =
    probeGetRequest accessToken tenantId "https://api.xero.com/api.xro/2.0/Organisation"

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

probeGetRequest :: Text -> Text -> Text -> XeroHttpRequest
probeGetRequest accessToken tenantId url =
    XeroHttpRequest
        { xeroRequestMethod = "GET"
        , xeroRequestUrl = url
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

sendProbeRequest :: XeroHttpRequest -> IO (Either Text (Int, LByteString.ByteString))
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
    Exception.try (httpLBS request) <&> \case
        Left (_ :: HttpException) -> Left "the Xero request failed before a response was received"
        Right response -> Right (getResponseStatusCode response, getResponseBody response)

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
