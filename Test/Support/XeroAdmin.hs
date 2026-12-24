module Test.Support.XeroAdmin where

import Application.Helper.Xero
import Application.Helper.XeroTimesheetReadiness (XeroTimesheetReadinessRequest (..))
import Application.Helper.TimesheetSelection (timesheetSelectionIdentity)
import qualified Application.Xero.Timesheets.Preview as AppPreview
import Application.Xero.Timesheets.Prepare.Helpers (payRunsSnapshotJson)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Types as AesonTypes
import qualified Data.IORef as IORef
import qualified Data.List as List
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude
import Test.Hspec (shouldBe)
import qualified Test.Support.XeroTimesheet as Preview
import qualified Test.XeroMock as XeroMock

testXeroConfig :: XeroConfig
testXeroConfig =
    XeroConfig
        { clientId = "test-client-id"
        , clientSecret = "test-client-secret"
        , redirectUri = "http://localhost:8000/XeroOAuthCallback"
        , tokenEncryptionKey = "test-token-encryption-key"
        }

withAdminStrictXeroMock :: (XeroRequestBaseUrls -> IO a) -> IO a
withAdminStrictXeroMock action = do
    (identitySpec, payrollSpec) <- XeroMock.loadXeroOpenApiSpecs
    XeroMock.withStrictXeroMock identitySpec payrollSpec action

successfulXeroClient :: XeroTokenResponse -> [XeroTenant] -> XeroClient
successfulXeroClient tokenResponse tenants =
    XeroClient
        { exchangeCodeForToken = \_ _ -> pure (Right tokenResponse)
        , fetchConnectedTenants = \_ -> pure (Right tenants)
        , deleteXeroConnection = \_ _ -> pure (Right ())
        , refreshXeroToken = \_ _ -> pure (Right tokenResponse)
        , fetchPayrollEmployees = \_ _ -> pure (Right [])
        , fetchEarningsRates = \_ _ -> pure (Right [])
        , fetchEarningsRatesPage = \_ _ _ -> pure (Right [])
        , fetchPayrollCalendars = \_ _ -> pure (Right [])
        , fetchAccounts = \_ _ -> pure (Right [])
        , fetchPayrollSettingsAccounts = \_ _ -> pure (Right [])
        , fetchPayRuns = \_ _ _ -> pure (Right [])
        , createEarningsRate = \_ _ _ _ -> pure (Right [])
        , fetchTimesheetsForPeriod = \_ _ _ _ _ -> pure (Right [])
        , fetchTimesheetDetail = \_ _ _ -> pure (Left (XeroHttpError "unused"))
        , createTimesheetDraftV1 = \_ _ _ _ -> pure (Right [])
        , createTimesheetDraftV2 = \_ _ _ _ -> pure (Right [])
        , replaceTimesheetDraft = \_ _ _ _ _ -> pure (Right [])
        , approveTimesheet = \_ _ _ _ -> pure (Left (XeroHttpError "approve not stubbed"))
        , revertTimesheetToDraft = \_ _ _ _ -> pure (Left (XeroHttpError "revert not stubbed"))
        , fetchEmployeePayTemplate = \_ _ employeeId -> pure (Right (XeroEmployeePayTemplate employeeId Nothing []))
        , fetchLeaveTypes = \_ _ -> pure (Left (XeroHttpError "unexpected leave type read"))
        , fetchSalaryEmployee = \_ _ _ -> pure (Left (XeroHttpError "unexpected salary read"))
        , writeSalaryTemplate = \_ _ _ _ _ -> pure (Left (XeroHttpError "unexpected salary write"))
        , writeEmployeePayTemplate = \_ _ _ _ _ -> pure (Right ())
        }

referenceSyncXeroClientForFixture :: (?modelContext :: ModelContext) => XeroTokenResponse -> XeroConnection -> IO XeroClient
referenceSyncXeroClientForFixture tokenResponse connection = do
    employees <-
        query @XeroEmployee
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> fetch
    earningsRates <-
        query @XeroEarningsRate
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> fetch
    payrollCalendars <-
        query @XeroPayrollCalendar
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> fetch
    payRuns <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId connection.id) |> fetch
    pure $
        (referenceSyncXeroClient
            tokenResponse
            (map xeroEmployeeRefFromRecord employees)
            (map xeroEarningsRateRefFromRecord earningsRates)
            (map xeroPayrollCalendarRefFromRecord payrollCalendars))
                { fetchPayRuns = \_ _ query -> pure (Right (if fromMaybe 1 query.xeroPayRunPage == 1 then map xeroPayRunRefFromRecord payRuns else [])) }

-- Fresh reference data avoids a reference refresh, not the live draft-pay-run query.
withFreshPreparationClient :: (?modelContext :: ModelContext) => Preview.PreviewFixture -> IO value -> IO value
withFreshPreparationClient fixture action = do
    encryptedToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
    _ <- fixture.connection |> set #encryptedRefreshToken encryptedToken |> updateRecord
    baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
    queries <- IORef.newIORef (0 :: Int)
    referenceCalls <- IORef.newIORef ([] :: [Text])
    let unexpectedReference :: Text -> IO (Either XeroClientError result)
        unexpectedReference name = do
            IORef.modifyIORef' referenceCalls (<> [name])
            pure (Left (XeroHttpError "Unexpected reference request from a fresh preparation"))
        client = (failingRefreshXeroClient "Unexpected request from a fresh preparation")
            { refreshXeroToken = refreshXeroToken baseClient
            , fetchPayRuns = \token tenant query -> do
                IORef.modifyIORef' queries (+ 1)
                fetchPayRuns baseClient token tenant query
            , fetchPayrollEmployees = \_ _ -> unexpectedReference "employees"
            , fetchEarningsRates = \_ _ -> unexpectedReference "earnings rates"
            , fetchEarningsRatesPage = \_ _ _ -> unexpectedReference "earnings rates page"
            , fetchPayrollCalendars = \_ _ -> unexpectedReference "calendars"
            , fetchAccounts = \_ _ -> unexpectedReference "accounts"
            , fetchPayrollSettingsAccounts = \_ _ -> unexpectedReference "payroll accounts"
            }
    result <- withXeroConfigForTest (Right testXeroConfig) (withXeroClientForTest client action)
    IORef.readIORef referenceCalls >>= (`shouldBe` [])
    IORef.readIORef queries >>= (`shouldBe` 1)
    pure result

xeroPayRunRefFromRecord :: XeroPayRun -> XeroPayRunRef
xeroPayRunRefFromRecord payRun =
    XeroPayRunRef
        { xeroPayRunId = payRun.xeroPayRunId
        , xeroPayRunCalendarId = payRun.xeroPayrollCalendarId
        , xeroPayRunPeriodStart = payRun.payPeriodStart
        , xeroPayRunPeriodEnd = payRun.payPeriodEnd
        , xeroPayRunPaymentDate = payRun.paymentDate
        , xeroPayRunStatus = payRun.payRunStatus
        , xeroPayRunRaw = payRun.rawPayload
        }

xeroEmployeeRefFromRecord :: XeroEmployee -> XeroEmployeeRef
xeroEmployeeRefFromRecord employee =
    XeroEmployeeRef employee.xeroEmployeeId employee.displayName employee.email employee.status employee.rawPayload

xeroEarningsRateRefFromRecord :: XeroEarningsRate -> XeroEarningsRateRef
xeroEarningsRateRefFromRecord earningsRate =
    XeroEarningsRateRef earningsRate.xeroEarningsRateId earningsRate.name earningsRate.earningsType earningsRate.rateType earningsRate.accountCode Nothing Nothing earningsRate.isActive earningsRate.rawPayload

xeroPayrollCalendarRefFromRecord :: XeroPayrollCalendar -> XeroPayrollCalendarRef
xeroPayrollCalendarRefFromRecord payrollCalendar =
    XeroPayrollCalendarRef payrollCalendar.xeroPayrollCalendarId payrollCalendar.name payrollCalendar.calendarType payrollCalendar.startDate payrollCalendar.paymentDate payrollCalendar.rawPayload

referenceSyncXeroClient :: XeroTokenResponse -> [XeroEmployeeRef] -> [XeroEarningsRateRef] -> [XeroPayrollCalendarRef] -> XeroClient
referenceSyncXeroClient tokenResponse employees earningsRates payrollCalendars =
    XeroClient
        { exchangeCodeForToken = \_ _ -> pure (Right tokenResponse)
        , fetchConnectedTenants = \_ -> pure (Right [])
        , deleteXeroConnection = \_ _ -> pure (Right ())
        , refreshXeroToken = \_ _ -> pure (Right tokenResponse)
        , fetchPayrollEmployees = \_ _ -> pure (Right employees)
        , fetchEarningsRates = \_ _ -> pure (Right earningsRates)
        , fetchEarningsRatesPage = \_ _ page -> pure (Right (if page == 1 then earningsRates else []))
        , fetchPayrollCalendars = \_ _ -> pure (Right payrollCalendars)
        , fetchAccounts = \_ _ -> pure (Right (accountRefsFromEarningsRates earningsRates))
        , fetchPayrollSettingsAccounts = \_ _ -> pure (Right (wagesExpenseAccountRefsFromEarningsRates earningsRates))
        , fetchPayRuns = \_ _ _ -> pure (Right [])
        , createEarningsRate = \_ _ _ _ -> pure (Right [])
        , fetchTimesheetsForPeriod = \_ _ _ _ _ -> pure (Right [])
        , fetchTimesheetDetail = \_ _ _ -> pure (Left (XeroHttpError "unused"))
        , createTimesheetDraftV1 = \_ _ _ _ -> pure (Right [])
        , createTimesheetDraftV2 = \_ _ _ _ -> pure (Right [])
        , replaceTimesheetDraft = \_ _ _ _ _ -> pure (Right [])
        , approveTimesheet = \_ _ _ _ -> pure (Left (XeroHttpError "approve not stubbed"))
        , revertTimesheetToDraft = \_ _ _ _ -> pure (Left (XeroHttpError "revert not stubbed"))
        , fetchEmployeePayTemplate = \_ _ employeeId -> pure (Right (XeroEmployeePayTemplate employeeId Nothing []))
        , fetchLeaveTypes = \_ _ -> pure (Left (XeroHttpError "unexpected leave type read"))
        , fetchSalaryEmployee = \_ _ _ -> pure (Left (XeroHttpError "unexpected salary read"))
        , writeSalaryTemplate = \_ _ _ _ _ -> pure (Left (XeroHttpError "unexpected salary write"))
        , writeEmployeePayTemplate = \_ _ _ _ _ -> pure (Right ())
        }

accountRefsFromEarningsRates :: [XeroEarningsRateRef] -> [XeroAccountRef]
accountRefsFromEarningsRates earningsRates =
    earningsRates
        |> map (.xeroEarningsRateAccountCode)
        |> catMaybes
        |> map Text.strip
        |> filter (not . Text.null)
        |> List.nub
        |> map (\accountCode -> XeroAccountRef ("account-" <> accountCode) (Just accountCode) "Wages and Salaries" (Just "EXPENSE") (Just "ACTIVE") (Aeson.object ["Code" Aeson..= accountCode]))

wagesExpenseAccountRefsFromEarningsRates :: [XeroEarningsRateRef] -> [XeroAccountRef]
wagesExpenseAccountRefsFromEarningsRates earningsRates =
    case accountRefsFromEarningsRates earningsRates of
        account : _ -> [account { xeroAccountType = Just "WAGESEXPENSE" }]
        []          -> []

payItemCreateXeroClient :: XeroTokenResponse -> IORef.IORef [(Text, Aeson.Value)] -> XeroClient
payItemCreateXeroClient tokenResponse requestsRef =
    payItemCreateXeroClientWithVerifiedLimit tokenResponse requestsRef Nothing

payItemCreateXeroClientWithVerifiedLimit :: XeroTokenResponse -> IORef.IORef [(Text, Aeson.Value)] -> Maybe Int -> XeroClient
payItemCreateXeroClientWithVerifiedLimit tokenResponse requestsRef maybeVerifiedLimit =
    (referenceSyncXeroClient tokenResponse [] [] [])
        { fetchEarningsRates = \_ _ -> do
            requests <- IORef.readIORef requestsRef
            let createdRates = concatMap (xeroPayItemRequestEarningsRateRefs . snd) requests
            pure (Right (maybe createdRates (`take` createdRates) maybeVerifiedLimit))
        , createEarningsRate = \_ _ idempotencyKey body -> do
            IORef.modifyIORef' requestsRef (<> [(idempotencyKey, earningsRateCreateJson body)])
            pure (Right [])
        }


earningsRateCreateJson :: XeroEarningsRateCreate -> Aeson.Value
earningsRateCreateJson body =
    Aeson.object $
        [ "Name" Aeson..= body.xeroEarningsRateCreateName
        , "EarningsType" Aeson..= body.xeroEarningsRateCreateEarningsType
        , "RateType" Aeson..= body.xeroEarningsRateCreateRateType
        , "TypeOfUnits" Aeson..= body.xeroEarningsRateCreateTypeOfUnits
        , "RatePerUnit" Aeson..= body.xeroEarningsRateCreateRatePerUnit
        ]
            <> maybe [] (\value -> ["AccountCode" Aeson..= value]) body.xeroEarningsRateCreateAccountCode
            <> maybe [] (\value -> ["ExpenseAccountID" Aeson..= value]) body.xeroEarningsRateCreateExpenseAccountId

xeroPayItemRequestEarningsRateRefs :: Aeson.Value -> [XeroEarningsRateRef]
xeroPayItemRequestEarningsRateRefs body =
    maybe [] (: []) (AesonTypes.parseMaybe earningsRateRefFromValue body)

earningsRateRefFromValue :: Aeson.Value -> AesonTypes.Parser XeroEarningsRateRef
earningsRateRefFromValue value@(Aeson.Object earningsRate) = do
    name <- earningsRate Aeson..: "Name"
    accountCode <- earningsRate Aeson..:? "AccountCode"
    expenseAccountId <- earningsRate Aeson..:? "ExpenseAccountID"
    let resolvedAccountCode = case accountCode of
            Just code -> Just code
            Nothing -> xeroTestAccountCodeFromExpenseAccountId expenseAccountId
    pure $
        XeroEarningsRateRef
            ("created-" <> name)
            name
            (Just "ORDINARYTIMEEARNINGS")
            (Just "RATEPERUNIT")
            resolvedAccountCode
            (Just "Hours")
            (Just 30)
            True
            value
earningsRateRefFromValue _ = fail "Expected earnings rate"





xeroTestAccountCodeFromExpenseAccountId :: Maybe Text -> Maybe Text
xeroTestAccountCodeFromExpenseAccountId (Just "account-477") = Just "477"
xeroTestAccountCodeFromExpenseAccountId _                    = Nothing


failingRefreshXeroClient :: Text -> XeroClient
failingRefreshXeroClient message =
    XeroClient
        { exchangeCodeForToken = \_ _ -> pure (Left (XeroHttpError message))
        , fetchConnectedTenants = \_ -> pure (Left (XeroHttpError message))
        , deleteXeroConnection = \_ _ -> pure (Left (XeroHttpError message))
        , refreshXeroToken = \_ _ -> pure (Left (XeroHttpError message))
        , fetchPayrollEmployees = \_ _ -> pure (Left (XeroHttpError message))
        , fetchEarningsRates = \_ _ -> pure (Left (XeroHttpError message))
        , fetchEarningsRatesPage = \_ _ _ -> pure (Left (XeroHttpError message))
        , fetchPayrollCalendars = \_ _ -> pure (Left (XeroHttpError message))
        , fetchAccounts = \_ _ -> pure (Left (XeroHttpError message))
        , fetchPayrollSettingsAccounts = \_ _ -> pure (Left (XeroHttpError message))
        , fetchPayRuns = \_ _ _ -> pure (Left (XeroHttpError message))
        , createEarningsRate = \_ _ _ _ -> pure (Left (XeroHttpError message))
        , fetchTimesheetsForPeriod = \_ _ _ _ _ -> pure (Left (XeroHttpError message))
        , fetchTimesheetDetail = \_ _ _ -> pure (Left (XeroHttpError message))
        , createTimesheetDraftV1 = \_ _ _ _ -> pure (Left (XeroHttpError message))
        , createTimesheetDraftV2 = \_ _ _ _ -> pure (Left (XeroHttpError message))
        , replaceTimesheetDraft = \_ _ _ _ _ -> pure (Left (XeroHttpError message))
        , approveTimesheet = \_ _ _ _ -> pure (Left (XeroHttpError "approve not stubbed"))
        , revertTimesheetToDraft = \_ _ _ _ -> pure (Left (XeroHttpError "revert not stubbed"))
        , fetchEmployeePayTemplate = \_ _ _ -> pure (Left (XeroHttpError message))
        , fetchLeaveTypes = \_ _ -> pure (Left (XeroHttpError "unexpected leave type read"))
        , fetchSalaryEmployee = \_ _ _ -> pure (Left (XeroHttpError "unexpected salary read"))
        , writeSalaryTemplate = \_ _ _ _ _ -> pure (Left (XeroHttpError "unexpected salary write"))
        , writeEmployeePayTemplate = \_ _ _ _ _ -> pure (Left (XeroHttpError message))
        }

createTestXeroOauthState ::
    (?modelContext :: ModelContext) =>
    Venue ->
    User ->
    Text ->
    NominalDiffTime ->
    Maybe UTCTime ->
    IO XeroOauthState
createTestXeroOauthState venue user stateToken lifetime maybeConsumedAt = do
    now <- getCurrentTime
    newRecord @XeroOauthState
        |> set #venueId (unpackId venue.id)
        |> set #userId (unpackId user.id)
        |> set #stateToken stateToken
        |> set #requestedScopes requiredXeroScopesText
        |> set #redirectUri testXeroConfig.redirectUri
        |> set #expiresAt (addUTCTime lifetime now)
        |> set #consumedAt maybeConsumedAt
        |> createRecord

createActiveXeroConnection ::
    (?modelContext :: ModelContext) =>
    Venue ->
    User ->
    IO XeroConnection
createActiveXeroConnection venue user =
    newRecord @XeroConnection
        |> set #venueId (unpackId venue.id)
        |> set #tenantId "tenant-existing"
        |> set #tenantName (Just "Existing Demo Company")
        |> set #xeroConnectionRemoteId (Just "connection-existing")
        |> set #connectionStatus ("active" :: Text)
        |> set #scopes requiredXeroScopesText
        |> set #encryptedRefreshToken "encrypted-refresh-token"
        |> set #encryptedAccessToken (Just "encrypted-access-token")
        |> set #connectedByUserId (Just (unpackId user.id))
        |> createRecord

createSyncableXeroConnection ::
    (?modelContext :: ModelContext) =>
    Venue ->
    User ->
    IO XeroConnection
createSyncableXeroConnection venue user = do
    encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "existing-refresh-token"
    encryptedAccessToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "existing-access-token"
    newRecord @XeroConnection
        |> set #venueId (unpackId venue.id)
        |> set #tenantId "tenant-existing"
        |> set #tenantName (Just "Existing Demo Company")
        |> set #xeroConnectionRemoteId (Just "connection-existing")
        |> set #connectionStatus ("active" :: Text)
        |> set #scopes requiredXeroScopesText
        |> set #encryptedRefreshToken encryptedRefreshToken
        |> set #encryptedAccessToken (Just encryptedAccessToken)
        |> set #connectedByUserId (Just (unpackId user.id))
        |> createRecord


ensureXeroAccountRecord ::
    (?modelContext :: ModelContext) =>
    XeroConnection ->
    Text ->
    Text ->
    IO XeroAccount
ensureXeroAccountRecord connection accountCode name = do
    now <- getCurrentTime
    existing <-
        query @XeroAccount
            |> filterWhere (#xeroConnectionId, unpackId connection.id)
            |> filterWhere (#xeroAccountId, "account-" <> accountCode)
            |> fetchOneOrNothing
    let fillRecord record =
            record
                |> set #venueId connection.venueId
                |> set #xeroConnectionId (unpackId connection.id)
                |> set #xeroAccountId ("account-" <> accountCode)
                |> set #code (Just accountCode)
                |> set #name name
                |> set #accountType (Just "EXPENSE")
                |> set #status (Just "ACTIVE")
                |> set #rawPayload (Aeson.object ["Code" Aeson..= accountCode, "Name" Aeson..= name])
                |> set #syncedAt now
    case existing of
        Just account -> fillRecord account |> updateRecord
        Nothing      -> fillRecord (newRecord @XeroAccount) |> createRecord

createXeroEarningsRateRecord ::
    (?modelContext :: ModelContext) =>
    XeroConnection ->
    Text ->
    Text ->
    IO XeroEarningsRate
createXeroEarningsRateRecord connection name earningsRateId = do
    now <- getCurrentTime
    _ <- ensureXeroAccountRecord connection "477" "Wages and Salaries"
    newRecord @XeroEarningsRate
        |> set #venueId connection.venueId
        |> set #xeroConnectionId (unpackId connection.id)
        |> set #xeroEarningsRateId earningsRateId
        |> set #name name
        |> set #earningsType (Just "REGULAR")
        |> set #rateType (Just "RATEPERUNIT")
        |> set #accountCode (Just "477")
        |> set #isActive True
        |> set #rawPayload (Aeson.object ["EarningsRateID" Aeson..= earningsRateId])
        |> set #syncedAt now
        |> createRecord



fixturePeriodKey fixture =
    cs ("calendar-preview:" <> tshow fixture.periodStart <> ":" <> tshow fixture.periodEnd :: Text)

markOtherFixtureStaffNotPaid ::
    (?modelContext :: ModelContext) =>
    Preview.PreviewFixture ->
    IO ()
markOtherFixtureStaffNotPaid fixture = do
    staff <- query @Staff |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetch
    let fixtureStaffIds = map (.id) ([fixture.staffA] <> maybeToList fixture.staffB)
    forM_ (filter (\candidate -> candidate.id `notElem` fixtureStaffIds) staff) \staffMember -> do
        existing <- query @XeroStaffMapping |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> filterWhere (#staffId, unpackId staffMember.id) |> fetchOneOrNothing
        case existing of
            Just mapping ->
                mapping
                    |> set #mappingStatus NotApplicable
                    |> set #xeroEmployeeId Nothing
                    |> set #xeroEmployeeName Nothing
                    |> set #xeroEmployeeEmail Nothing
                    |> set #updatedByUserId (Just (unpackId fixture.owner.id))
                    |> updateRecord
                    >>= const (pure ())
            Nothing ->
                newRecord @XeroStaffMapping
                    |> set #venueId (unpackId fixture.venue.id)
                    |> set #xeroConnectionId (unpackId fixture.connection.id)
                    |> set #staffId (unpackId staffMember.id)
                    |> set #mappingStatus NotApplicable
                    |> set #updatedByUserId (Just (unpackId fixture.owner.id))
                    |> createRecord
                    >>= const (pure ())

createPreparationRunForFixture ::
    (?modelContext :: ModelContext) =>
    Preview.PreviewFixture ->
    XeroTimesheetPreparationRunStatusEnum ->
    IO XeroTimesheetPreparationRun
createPreparationRunForFixture fixture status = do
    input <- AppPreview.fetchPreviewInput fixture.request fixture.connection
    payRuns <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
    newRecord @XeroTimesheetPreparationRun
        |> set #selectedEntriesJson (Just (Aeson.toJSON (map timesheetSelectionIdentity input.previewTimesheetEntries)))
        |> set #venueId (unpackId fixture.venue.id)
        |> set #xeroConnectionId (unpackId fixture.connection.id)
        |> set #createdByUserId (unpackId fixture.owner.id)
        |> set #selectedPayrollCalendarId (Just ("calendar-preview" :: Text))
        |> set #selectedPayrollCalendarName (Just ("Preview Calendar" :: Text))
        |> set #selectedPeriodKey (Just ("calendar-preview:" <> tshow fixture.periodStart <> ":" <> tshow fixture.periodEnd :: Text))
        |> set #payPeriodStart (Just fixture.periodStart)
        |> set #payPeriodEnd (Just fixture.periodEnd)
        |> set #xeroPayRunId fixture.request.readinessXeroPayRunId
        |> set #xeroPayRunStatus fixture.request.readinessXeroPayRunStatus
        |> set #remotePayRunsJson (payRunsSnapshotJson (map xeroPayRunRefFromRecord payRuns))
        |> set #status status
        |> createRecord

createXeroPayrollCalendarRecord ::
    (?modelContext :: ModelContext) =>
    XeroConnection ->
    Text ->
    Text ->
    IO XeroPayrollCalendar
createXeroPayrollCalendarRecord connection name payrollCalendarId = do
    now <- getCurrentTime
    newRecord @XeroPayrollCalendar
        |> set #venueId connection.venueId
        |> set #xeroConnectionId (unpackId connection.id)
        |> set #xeroPayrollCalendarId payrollCalendarId
        |> set #name name
        |> set #calendarType (Just "WEEKLY")
        |> set #startDate (Just (fromGregorian 2026 4 27))
        |> set #paymentDate (Just (fromGregorian 2026 5 1))
        |> set #rawPayload (Aeson.object ["PayrollCalendarID" Aeson..= payrollCalendarId])
        |> set #syncedAt now
        |> createRecord

resetXeroStaffMappingForPreparation ::
    (?modelContext :: ModelContext) =>
    Staff ->
    IO ()
resetXeroStaffMappingForPreparation staff = do
    mappings <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId staff.id) |> fetch
    forM_ mappings \mapping ->
        mapping
            |> set #mappingStatus XeroStaffMappingStatusEnumUnmapped
            |> set #xeroEmployeeId Nothing
            |> set #xeroEmployeeName Nothing
            |> set #xeroEmployeeEmail Nothing
            |> set #updatedByUserId Nothing
            |> updateRecord
            >>= const (pure ())
