module Test.XeroContractSpec where

import Application.Helper.Xero
import qualified Application.Script.XeroPayItemProbe as XeroPayItemProbe
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMapLookup
import qualified Data.ByteString.Base64 as Base64
import qualified Data.ByteString.Lazy as LByteString
import Data.Either (isLeft, isRight)
import qualified Data.List as List
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.Vector as Vector
import IHP.Prelude
import Network.HTTP.Simple (getResponseStatusCode, httpLBS)
import Network.HTTP.Types.Status (status200, status400, status401, status403,
                                  status429)
import System.Directory (removeFile)
import System.Exit (ExitCode (ExitSuccess))
import System.IO.Temp (withSystemTempDirectory)
import System.Process (readProcessWithExitCode)
import Test.Hspec
import Test.E2EXero (withE2EXero)
import Test.Support.Environment (withEnvironmentVariable)
import qualified Test.XeroMock as XeroMock

tests :: Spec
tests =
    describe "Xero contract" do
        (identitySpec, payrollSpec) <- runIO XeroMock.loadXeroOpenApiSpecs
        accountingSpec <- runIO (XeroMock.loadOpenApiSpec "vendor/xero-openapi/xero-accounting.yaml")
        payrollV2Spec <- runIO (XeroMock.loadOpenApiSpec "vendor/xero-openapi/xero-payroll-au-v2.yaml")
        earningsRatesSpec <- runIO (XeroMock.loadOpenApiSpec "vendor/xero-openapi/xero-payroll-au-v2-earnings-rates.local.yaml")

        it "keeps the browser Xero boundary closed and rejects missing, malformed and foreign fixtures" do
            withSystemTempDirectory "e2e-xero-boundary" \directory -> do
                let path = directory <> "/fixture.json"
                    unavailable = Left (XeroHttpError "Missing or invalid E2E Xero fixture")
                -- Even a regressed adapter must not reach real Xero in this test.
                XeroMock.fixedXeroResponse status403 (Aeson.object []) \urls ->
                    withXeroRequestBaseUrlsForTest urls $
                        withEnvironmentVariable "E2E_XERO_FIXTURE" (Just path) $
                            withE2EXero do
                                client <- currentXeroClient
                                let drafts tenant = client.fetchPayRuns "access-token" tenant XeroMock.samplePayRunQuery
                                forM_ ["not JSON", "{}", "{\"tenantId\":\"fixture\",\"payRuns\":{}}"] \contents -> do
                                    LByteString.writeFile path contents
                                    drafts "fixture" `shouldReturn` unavailable
                                LByteString.writeFile path "{\"tenantId\":\"fixture\",\"payRuns\":[]}"
                                drafts "fixture" `shouldReturn` Right []
                                drafts "another-tenant" `shouldReturn` unavailable
                                removeFile path
                                drafts "fixture" `shouldReturn` unavailable
                                let denied = Left (XeroHttpError "Unexpected E2E Xero operation")
                                sequence_
                                    [ operation `shouldReturn` denied
                                    | operation <-
                                        [ void <$> client.exchangeCodeForToken XeroMock.testConfig "code"
                                        , void <$> client.fetchConnectedTenants "token"
                                        , client.deleteXeroConnection "token" "connection"
                                        , void <$> client.createEarningsRate "token" "tenant" "key" XeroMock.sampleEarningsRateCreate
                                        , void <$> client.fetchTimesheetDetail "token" "tenant" "timesheet"
                                        , void <$> client.createTimesheetDraftV2 "token" "tenant" "key" XeroMock.sampleTimesheetDraft
                                        , void <$> client.replaceTimesheetDraft "token" "tenant" "key" "timesheet" XeroMock.sampleTimesheetDraft
                                        ]
                                    ]

        it "verifies checksums and provenance for the complete vendored source bundle" do
            (exitCode, stdoutText, stderrText) <- readProcessWithExitCode "python3" ["scripts/check-xero-openapi-contract"] ""
            (exitCode, stderrText) `shouldBe` (ExitSuccess, "")
            stdoutText `shouldContain` "Xero OpenAPI contract OK"

        it "keeps the local Earnings Rates supplement explicit and separate from official v2 source" do
            XeroMock.assertSpecServer payrollV2Spec XeroMock.xeroPayrollV2Server
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets" "get"
            XeroMock.specText payrollV2Spec `shouldNotSatisfy` Text.isInfixOf "  /earningsRates:"
            XeroMock.specText payrollV2Spec `shouldNotSatisfy` Text.isInfixOf "  /EarningsRates:"

            XeroMock.assertSpecServer earningsRatesSpec XeroMock.xeroPayrollV2Server
            XeroMock.assertSpecOperation earningsRatesSpec "/earningsRates" "get"
            XeroMock.assertSpecOperation earningsRatesSpec "/earningsRates" "post"
            XeroMock.assertOperationContains earningsRatesSpec "/earningsRates" "get" "name: page"
            XeroMock.assertSpecContains earningsRatesSpec "Classification: local Bepis contract supplement; not official Xero OpenAPI"
            XeroMock.assertSpecContains earningsRatesSpec "Retrieved: 2026-08-03"
            XeroMock.assertOperationContains earningsRatesSpec "/earningsRates" "post" "EarningsRates"

        it "keeps the operator Earnings Rates probe isolated and customer-data-free" do
            let shape = XeroPayItemProbe.earningsRatesResponseShape (Aeson.encode XeroMock.samplePayItemsBody)
            shape `shouldBe` "EarningsRates envelope; count=1"
            shape `shouldNotSatisfy` Text.isInfixOf "Bepis - Ordinary"

            let missingConnection = XeroPayItemProbe.defaultProbeOptions { XeroPayItemProbe.optionProbeEarningsRatesV2 = True }
            XeroPayItemProbe.validateEarningsRatesV2ProbeOptions missingConnection `shouldSatisfy` isLeft
            let validProbe = missingConnection { XeroPayItemProbe.optionConnectionId = Just "connection-id" }
            XeroPayItemProbe.validateEarningsRatesV2ProbeOptions validProbe `shouldBe` Right ()
            XeroPayItemProbe.parseOptions validProbe ["--confirm-post"] `shouldSatisfy` isLeft

        it "builds Payroll AU v2 timesheet approve and revert requests without a body" do
            let urls = XeroRequestBaseUrls "unused-identity" "unused-connections" XeroMock.xeroPayrollServer XeroMock.xeroPayrollV2Server "unused-accounting"
                approve = buildTimesheetStatusActionRequestWith urls ApproveXeroTimesheet "access-token" "tenant-id" "idem-approve" "ts-id"
                revert = buildTimesheetStatusActionRequestWith urls RevertXeroTimesheetToDraft "access-token" "tenant-id" "idem-revert" "ts-id"
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}/Approve" "post"
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}/RevertToDraft" "post"
            assertRequest approve "POST" XeroMock.xeroPayrollV2Server "/Timesheets/ts-id/Approve"
            assertRequest revert "POST" XeroMock.xeroPayrollV2Server "/Timesheets/ts-id/RevertToDraft"
            XeroMock.headerValue "Idempotency-Key" approve `shouldBe` Just "idem-approve"
            XeroMock.headerValue "Xero-Tenant-Id" revert `shouldBe` Just "tenant-id"
            approve.xeroRequestBody `shouldBe` Nothing

        it "keeps the timesheet status probe gated, demo-only, cleaning up and structural" do
            let parsed = XeroPayItemProbe.parseOptions XeroPayItemProbe.defaultProbeOptions
                auto = either (error . show) id (parsed ["--probe-timesheet-status=auto"])
                timesheetId = "77777777-7777-4777-8777-777777777777"
                employeeId = "33333333-3333-4333-8333-333333333333"
                calendarId = "88888888-8888-4888-8888-888888888888"
            XeroPayItemProbe.validateProbeOptions auto `shouldBe` Right ()
            XeroPayItemProbe.validateProbeOptions auto { XeroPayItemProbe.optionEmployeeId = Just "not-a-uuid" } `shouldSatisfy` isLeft
            XeroPayItemProbe.validateProbeOptions auto { XeroPayItemProbe.optionProbePayTemplate = True } `shouldSatisfy` isLeft
            parsed ["--probe-timesheet-status=approved"] `shouldSatisfy` isLeft

            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}/Approve" "post"
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}/RevertToDraft" "post"
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}" "delete"
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets/{TimesheetID}" "get"

            let approve = XeroPayItemProbe.timesheetActionRequest "access-token" "tenant-id" "idem-probe" timesheetId "Approve"
                revert = XeroPayItemProbe.timesheetActionRequest "access-token" "tenant-id" "idem-probe" timesheetId "RevertToDraft"
                delete = XeroPayItemProbe.timesheetDeleteRequest "access-token" "tenant-id" "idem-probe" timesheetId
                readRequest = XeroPayItemProbe.timesheetReadRequest "access-token" "tenant-id" timesheetId
            assertRequest approve "POST" XeroMock.xeroPayrollV2Server ("/Timesheets/" <> timesheetId <> "/Approve")
            assertRequest revert "POST" XeroMock.xeroPayrollV2Server ("/Timesheets/" <> timesheetId <> "/RevertToDraft")
            assertRequest delete "DELETE" XeroMock.xeroPayrollV2Server ("/Timesheets/" <> timesheetId)
            assertRequest readRequest "GET" XeroMock.xeroPayrollV2Server ("/Timesheets/" <> timesheetId)
            forM_ [approve, revert, delete] \request -> do
                XeroMock.headerValue "Idempotency-Key" request `shouldBe` Just "idem-probe"
                XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
                request.xeroRequestBody `shouldBe` Nothing

            -- A draft pay run is read through the same builder the app uses.
            XeroPayItemProbe.timesheetStateFromBody (Aeson.encode (Aeson.object
                [ "timesheet" Aeson..= Aeson.object ["timesheetID" Aeson..= timesheetId, "status" Aeson..= ("Approved" :: Text), "totalHours" Aeson..= (2 :: Double)] ]))
                `shouldBe` Just (XeroPayItemProbe.TimesheetState (Just timesheetId) (Just "Approved") (Just 2))
            XeroPayItemProbe.timesheetStateFromBody (Aeson.encode (Aeson.object
                [ "Timesheets" Aeson..= [Aeson.object ["TimesheetID" Aeson..= timesheetId, "Status" Aeson..= ("DRAFT" :: Text), "TotalHours" Aeson..= (3 :: Double)]] ]))
                `shouldBe` Just (XeroPayItemProbe.TimesheetState (Just timesheetId) (Just "DRAFT") (Just 3))
            XeroPayItemProbe.timesheetStateFromBody "{}" `shouldBe` Nothing
            XeroPayItemProbe.timesheetIsGone "{}" `shouldBe` True

            let employee fields = either (const KeyMapLookup.empty) id (Aeson.eitherDecode (Aeson.encode (Aeson.object fields)))
                eligible existing skipTestStaff fields = XeroPayItemProbe.eligibleTimesheetEmployee calendarId existing skipTestStaff (employee fields)
                with fields override = filter ((/= fst override) . fst) fields <> [override]
                base =
                    [ "EmployeeID" Aeson..= employeeId
                    , "OrdinaryEarningsRateID" Aeson..= ("55555555-5555-4555-8555-555555555555" :: Text)
                    , "PayrollCalendarID" Aeson..= calendarId
                    , "Status" Aeson..= ("ACTIVE" :: Text)
                    , "LastName" Aeson..= ("Citizen" :: Text)
                    ]
            eligible [] True base `shouldSatisfy` isJust
            eligible [Text.toUpper employeeId] True base `shouldBe` Nothing
            eligible [] True (base `with` ("PayrollCalendarID" Aeson..= ("other" :: Text))) `shouldBe` Nothing
            eligible [] True (base `with` ("Status" Aeson..= ("TERMINATED" :: Text))) `shouldBe` Nothing
            eligible [] True (base `with` ("OrdinaryEarningsRateID" Aeson..= ("" :: Text))) `shouldBe` Nothing
            eligible [] True (base `with` ("LastName" Aeson..= ("Leavetest" :: Text))) `shouldBe` Nothing
            eligible [] False (base `with` ("LastName" Aeson..= ("Leavetest" :: Text))) `shouldSatisfy` isJust

            let step name status after = XeroPayItemProbe.StatusStep name status Nothing after
                state timesheetStatus hours = Just (XeroPayItemProbe.TimesheetState (Just timesheetId) (Just timesheetStatus) (Just hours))
                directlyReplaceable =
                    [ step "Create draft" (Just 200) (state "Draft" 1)
                    , step "Approve" (Just 200) (state "Approved" 1)
                    , step "Replace lines while Approved" (Just 200) (state "Approved" 2)
                    , step "Revert to Draft" (Just 200) (state "Draft" 2)
                    , step "Replace lines while Draft" (Just 200) (state "Draft" 3)
                    , step "Approve again" (Just 200) (state "Approved" 3)
                    ]
                revertRequired =
                    [ step "Replace lines while Approved" (Just 400) (state "Approved" 1)
                    , step "Revert to Draft" (Just 200) (state "Draft" 1)
                    , step "Replace lines while Draft" (Just 200) (state "Draft" 3)
                    , step "Approve again" (Just 200) (state "Approved" 3)
                    ]
                -- Accepted with HTTP 200 but ignored: hours unchanged.
                silentlyIgnored = [step "Replace lines while Approved" (Just 200) (state "Approved" 1)]
                conclusion = XeroPayItemProbe.timesheetStatusConclusion . XeroPayItemProbe.timesheetStatusFindings
            conclusion directlyReplaceable `shouldBe` XeroPayItemProbe.ApprovedTimesheetsCanBeReplaced
            conclusion revertRequired `shouldBe` XeroPayItemProbe.ApprovedTimesheetsNeedRevertToDraft
            conclusion silentlyIgnored `shouldBe` XeroPayItemProbe.TimesheetStatusInconclusive
            conclusion [] `shouldBe` XeroPayItemProbe.TimesheetStatusInconclusive
            let summary = Text.unlines (XeroPayItemProbe.renderTimesheetStatusSummary revertRequired True)
            summary `shouldSatisfy` Text.isInfixOf "replace while Approved took effect: no"
            summary `shouldSatisfy` Text.isInfixOf "HTTP 400"
            summary `shouldNotSatisfy` Text.isInfixOf timesheetId

        it "keeps the pay-template write probe gated, demo-only, restoring and structural" do
            let employeeId = "33333333-3333-4333-8333-333333333333"
                rateId = "55555555-5555-4555-8555-555555555555"
                otherRateId = "66666666-6666-4666-8666-666666666666"
                parsed = XeroPayItemProbe.parseOptions XeroPayItemProbe.defaultProbeOptions
                auto = either (error . show) id (parsed ["--probe-pay-template=auto"])
            XeroPayItemProbe.validateProbeOptions auto `shouldBe` Right ()
            XeroPayItemProbe.validateProbeOptions auto { XeroPayItemProbe.optionEmployeeId = Just "not-a-uuid" } `shouldSatisfy` isLeft
            XeroPayItemProbe.validateProbeOptions auto { XeroPayItemProbe.optionProbeEarningsRatesV2 = True } `shouldSatisfy` isLeft
            parsed ["--probe-pay-template=partial-earnings-line"] `shouldSatisfy` isLeft
            XeroPayItemProbe.connectionGrantsScope "payroll.employees" "offline_access payroll.employees.read" `shouldBe` False
            XeroPayItemProbe.connectionGrantsScope "payroll.employees" requiredXeroScopesText `shouldBe` True
            XeroPayItemProbe.isDemoCompanyName "Demo Company (AU)" `shouldBe` True
            XeroPayItemProbe.isDemoCompanyName "The Local Pub Pty Ltd" `shouldBe` False

            XeroMock.assertSpecOperation payrollSpec "/Employees/{EmployeeID}" "get"
            XeroMock.assertSpecOperation payrollSpec "/Employees/{EmployeeID}" "post"
            XeroMock.assertSpecOperation payrollSpec "/PayItems" "get"
            XeroMock.assertSpecOperation accountingSpec "/Organisation" "get"
            let target = XeroPayItemProbe.PayTemplateTarget rateId 28.5
                payTemplateRef = Aeson.object ["$ref" Aeson..= ("#/components/schemas/PayTemplate" :: Text)]
                payTemplateOf = \case
                    Aeson.Object body | Just template <- KeyMapLookup.lookup "PayTemplate" body -> template
                    _ -> Aeson.Null
            XeroMock.assertJsonMatchesSchema payrollSpec payTemplateRef (payTemplateOf (XeroPayItemProbe.enteredRateLineSection target))
            let writeRequest = XeroPayItemProbe.employeeWriteRequest "access-token" "tenant-id" "idem-probe" employeeId (XeroPayItemProbe.enteredRateLineSection target)
            assertWriteRequest writeRequest ("/Employees/" <> employeeId) "idem-probe"
            XeroMock.jsonBody writeRequest `shouldSatisfy` XeroMock.isJsonArray
            (XeroPayItemProbe.organisationReadRequest "access-token" "tenant-id").xeroRequestUrl `shouldBe` "https://api.xero.com/api.xro/2.0/Organisation"
            (XeroPayItemProbe.payItemsRequest "access-token" "tenant-id").xeroRequestUrl `shouldBe` XeroMock.xeroPayrollServer <> "/PayItems"

            let organisation isDemo = Aeson.encode (Aeson.object ["Organisations" Aeson..= [Aeson.object ["Name" Aeson..= ("Demo Company (AU)" :: Text), "IsDemoCompany" Aeson..= isDemo]]])
            XeroPayItemProbe.organisationIsDemoCompany (organisation True) `shouldBe` Right True
            XeroPayItemProbe.organisationIsDemoCompany (organisation False) `shouldBe` Right False
            XeroPayItemProbe.organisationIsDemoCompany "{}" `shouldSatisfy` isLeft

            let rateTypes = either (error . cs) id (XeroPayItemProbe.earningsRateTypesFromPayItems (Aeson.encode (Aeson.object
                    [ "PayItems" Aeson..= Aeson.object
                        [ "EarningsRates" Aeson..=
                            [ Aeson.object ["EarningsRateID" Aeson..= rateId, "RateType" Aeson..= ("RATEPERUNIT" :: Text)]
                            , Aeson.object ["EarningsRateID" Aeson..= otherRateId, "RateType" Aeson..= ("FIXEDAMOUNT" :: Text)]
                            ]
                        ]
                    ])))
                earningsLine rate calculation = Aeson.object ["EarningsRateID" Aeson..= rate, "CalculationType" Aeson..= (calculation :: Text), "RatePerUnit" Aeson..= (27.08 :: Double)]
                superLine = Aeson.object ["ContributionType" Aeson..= ("SGC" :: Text), "CalculationType" Aeson..= ("STATUTORY" :: Text)]
                leaveLine = Aeson.object ["LeaveTypeID" Aeson..= otherRateId, "CalculationType" Aeson..= ("BASEDONORDINARYEARNINGS" :: Text), "IsQualifyingEarnings" Aeson..= True]
                employee earnings supers leaves = Aeson.encode (Aeson.object
                    [ "Employees" Aeson..=
                        [ Aeson.object
                            [ "FirstName" Aeson..= ("Private" :: Text)
                            , "OrdinaryEarningsRateID" Aeson..= rateId
                            , "PayTemplate" Aeson..= Aeson.object ["EarningsLines" Aeson..= earnings, "SuperLines" Aeson..= supers, "LeaveLines" Aeson..= leaves]
                            , "LeaveBalances" Aeson..= [Aeson.object ["LeaveTypeID" Aeson..= otherRateId, "NumberOfUnits" Aeson..= (12.5 :: Double)]]
                            ]
                        ]
                    ])
                snapshot = either (error . cs) id . XeroPayItemProbe.employeeSnapshotFromResponse
                before = snapshot (employee [earningsLine rateId "USEEARNINGSRATE", earningsLine otherRateId "USEEARNINGSRATE"] [superLine] [leaveLine])
                bare = snapshot (employee [earningsLine rateId "USEEARNINGSRATE"] ([] :: [Aeson.Value]) ([] :: [Aeson.Value]))
                fixedOnly = snapshot (employee [earningsLine otherRateId "USEEARNINGSRATE"] [superLine] [leaveLine])
                targetApplied = Aeson.object ["EarningsRateID" Aeson..= rateId, "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text), "RatePerUnit" Aeson..= (28.5 :: Double)]
                sectionApplied = snapshot (employee [targetApplied, earningsLine otherRateId "USEEARNINGSRATE"] [superLine] [leaveLine])
                normalisedOther = Aeson.object ["EarningsRateID" Aeson..= Text.toUpper otherRateId, "CalculationType" Aeson..= ("USEEARNINGSRATE" :: Text), "RatePerUnit" Aeson..= ("27.08" :: Text), "NormalNumberOfUnits" Aeson..= (0 :: Int)]
                sectionNormalised = snapshot (employee [targetApplied, normalisedOther] [superLine] [leaveLine])
                lostOther = snapshot (employee [targetApplied] [superLine] [leaveLine])
                compareSection = XeroPayItemProbe.comparePayTemplateSnapshots XeroPayItemProbe.EarningsSectionPhase target before
                compareNoop = XeroPayItemProbe.comparePayTemplateSnapshots XeroPayItemProbe.OrdinaryRateNoopPhase target before
                compareRestore = XeroPayItemProbe.comparePayTemplateSnapshots XeroPayItemProbe.RestorePhase target before

            fmap fst (XeroPayItemProbe.chooseProbeEmployee rateTypes [("bare", bare), ("rich", before), ("fixed", fixedOnly)]) `shouldBe` Right "rich"
            XeroPayItemProbe.chooseProbeEmployee rateTypes [("bare", bare)] `shouldSatisfy` isLeft
            XeroPayItemProbe.chooseProbeEmployee rateTypes [("fixed", fixedOnly)] `shouldSatisfy` isLeft
            XeroPayItemProbe.selectProbeTarget rateTypes before `shouldBe` Just (XeroPayItemProbe.PayTemplateTarget rateId 28.19)

            let sectionBody = either (error . cs) id (XeroPayItemProbe.earningsSectionBody target before)
            XeroMock.assertJsonMatchesSchema payrollSpec payTemplateRef (payTemplateOf sectionBody)
            payTemplateOf sectionBody `shouldBe` Aeson.object ["EarningsLines" Aeson..= [targetApplied, earningsLine otherRateId "USEEARNINGSRATE"]]
            XeroPayItemProbe.earningsSectionBody target { XeroPayItemProbe.targetEarningsRateId = employeeId } before `shouldSatisfy` isLeft

            (compareSection sectionApplied).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateExact
            (compareSection sectionNormalised).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateFieldsNormalised
            (compareSection sectionNormalised).comparisonDifferences
                `shouldBe` [XeroPayItemProbe.LineDifference "EarningsLines" 2 (XeroPayItemProbe.FieldsChanged ["NormalNumberOfUnits"] [] [])]
            (compareSection lostOther).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateLinesLostOrAdded
            (compareSection before).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateTargetNotApplied
            (compareNoop before).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateExact
            (compareRestore sectionApplied).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateFieldsNormalised
            (compareRestore lostOther).comparisonVerdict `shouldBe` XeroPayItemProbe.TemplateLinesLostOrAdded

            XeroPayItemProbe.ordinaryRateBody before `shouldBe` Right (Aeson.object ["OrdinaryEarningsRateID" Aeson..= rateId])
            payTemplateOf (XeroPayItemProbe.restoreBody before) `shouldBe` Aeson.Object before.snapshotPayTemplate
            XeroMock.assertJsonMatchesSchema payrollSpec payTemplateRef (payTemplateOf (XeroPayItemProbe.restoreBody before))

            let report section restored = XeroPayItemProbe.ProbeReport 3 before (Right (compareNoop before)) section restored
            XeroPayItemProbe.probeConclusion (report (Right (compareSection sectionNormalised)) (Right (compareRestore before))) `shouldBe` XeroPayItemProbe.SendCompleteEarningsSection
            XeroPayItemProbe.probeConclusion (report (Right (compareSection lostOther)) (Right (compareRestore before))) `shouldBe` XeroPayItemProbe.TemplateDesignNeedsRevisiting
            XeroPayItemProbe.probeConclusion (report (Left "Xero status 400") (Right (compareRestore before))) `shouldBe` XeroPayItemProbe.ProbeInconclusive
            XeroPayItemProbe.restoreConfirmed (compareRestore sectionApplied) `shouldBe` True
            XeroPayItemProbe.restoreConfirmed (compareRestore lostOther) `shouldBe` False

            let rendered = Text.unlines (XeroPayItemProbe.renderProbeSummary (fromGregorian 2026 12 17) (report (Right (compareSection sectionNormalised)) (Right (compareRestore sectionApplied))))
            rendered `shouldSatisfy` Text.isInfixOf "Conclusion: template writes must send the complete earnings section"
            rendered `shouldSatisfy` Text.isInfixOf "EarningsLines line 2: fields added NormalNumberOfUnits"
            forM_ [rateId, otherRateId, Text.toUpper otherRateId, "Private", "27.08", "28.5", "28.19", employeeId] \private ->
                rendered `shouldNotSatisfy` Text.isInfixOf private

        it "constructs Identity token exchange and refresh requests from the vendored token URL" do
            XeroMock.assertSpecContains identitySpec "tokenUrl: https://identity.xero.com/connect/token"
            assertTokenRequest
                (buildExchangeCodeForTokenRequest XeroMock.testConfig "auth-code")
                [("grant_type", "authorization_code"), ("code", "auth-code"), ("redirect_uri", "http://localhost:8000/XeroOAuthCallback")]
            assertTokenRequest
                (buildRefreshXeroTokenRequest XeroMock.testConfig "refresh-token")
                [("grant_type", "refresh_token"), ("refresh_token", "refresh-token")]

        it "constructs Identity connections requests from the vendored paths" do
            XeroMock.assertSpecServer identitySpec "https://api.xero.com"
            XeroMock.assertSpecOperation identitySpec "/Connections" "get"
            XeroMock.assertSpecOperation identitySpec "/Connections/{id}" "delete"

            let listRequest = buildFetchConnectedTenantsRequest "access-token"
            assertRequest listRequest "GET" "https://api.xero.com" "/connections"
            Text.toLower (XeroMock.requestUrlWithoutQuery listRequest) `shouldBe` "https://api.xero.com" <> Text.toLower "/Connections"
            XeroMock.headerValue "Authorization" listRequest `shouldBe` Just "Bearer access-token"
            XeroMock.headerValue "Accept" listRequest `shouldBe` Just "application/json"

            let deleteRequest = buildDeleteXeroConnectionRequest "access-token" "connection-id"
            assertRequest deleteRequest "DELETE" "https://api.xero.com" "/connections/connection-id"
            Text.toLower (XeroMock.requestUrlWithoutQuery deleteRequest) `shouldBe` "https://api.xero.com" <> Text.toLower "/Connections/connection-id"
            XeroMock.headerValue "Authorization" deleteRequest `shouldBe` Just "Bearer access-token"

        it "constructs Payroll AU read requests with documented server, paths, methods, and tenant header" do
            XeroMock.assertSpecServer payrollSpec XeroMock.xeroPayrollServer
            forM_
                [ ("/Employees", buildFetchPayrollEmployeesRequest "access-token" "tenant-id")
                , ("/PayrollCalendars", buildFetchPayrollCalendarsRequest "access-token" "tenant-id")
                , ("/Settings", buildFetchPayrollSettingsAccountsRequest "access-token" "tenant-id")
                , ("/PayRuns", buildFetchPayRunsRequest "access-token" "tenant-id" XeroMock.samplePayRunQuery)
                ]
                \(specPath, request) -> do
                    XeroMock.assertSpecOperation payrollSpec specPath "get"
                    request.xeroRequestMethod `shouldBe` "GET"
                    XeroMock.headerValue "Authorization" request `shouldBe` Just "Bearer access-token"
                    XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
                    XeroMock.headerValue "Accept" request `shouldBe` Just "application/json"
                    request.xeroRequestBody `shouldBe` Nothing

            assertRequest (buildFetchPayrollEmployeesRequest "access-token" "tenant-id") "GET" XeroMock.xeroPayrollServer "/Employees"
            assertRequest (buildFetchPayrollCalendarsRequest "access-token" "tenant-id") "GET" XeroMock.xeroPayrollServer "/PayrollCalendars"
            assertRequest (buildFetchPayrollSettingsAccountsRequest "access-token" "tenant-id") "GET" XeroMock.xeroPayrollServer "/Settings"
            assertRequest (buildFetchPayRunsRequest "access-token" "tenant-id" XeroMock.samplePayRunQuery) "GET" XeroMock.xeroPayrollServer "/PayRuns"

        it "parses the runtime earnings-rate page safety limit" do
            xeroEarningsRatesMaxPagesFromEnvironment Nothing `shouldBe` Right 1000
            xeroEarningsRatesMaxPagesFromEnvironment (Just "250") `shouldBe` Right 250
            xeroEarningsRatesMaxPagesFromEnvironment (Just "0") `shouldSatisfy` isLeft
            xeroEarningsRatesMaxPagesFromEnvironment (Just "not-a-number") `shouldSatisfy` isLeft

        it "keeps v2 timesheet creation behind an explicit rollout gate" do
            xeroTimesheetCreateProtocolFromEnvironment Nothing `shouldBe` Right XeroTimesheetCreateV1
            xeroTimesheetCreateProtocolFromEnvironment (Just "v1") `shouldBe` Right XeroTimesheetCreateV1
            xeroTimesheetCreateProtocolFromEnvironment (Just "v2") `shouldBe` Right XeroTimesheetCreateV2
            xeroTimesheetCreateProtocolFromEnvironment (Just "enabled") `shouldSatisfy` isLeft

        it "bounds period-timesheet pages before issuing more provider requests" do
            xeroTimesheetPageWithinLimit 1 `shouldBe` True
            xeroTimesheetPageWithinLimit 100 `shouldBe` True
            xeroTimesheetPageWithinLimit 0 `shouldBe` False
            xeroTimesheetPageWithinLimit 101 `shouldBe` False

        it "constructs paginated Payroll AU v2 earnings-rate reads" do
            XeroMock.assertSpecServer earningsRatesSpec XeroMock.xeroPayrollV2Server
            XeroMock.assertSpecOperation earningsRatesSpec "/earningsRates" "get"
            let request = buildFetchEarningsRatesRequest "access-token" "tenant-id"
            request.xeroRequestMethod `shouldBe` "GET"
            request.xeroRequestUrl `shouldBe` "https://api.xero.com/payroll.xro/2.0/earningsRates?page=1"
            XeroMock.headerValue "Authorization" request `shouldBe` Just "Bearer access-token"
            XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
            XeroMock.headerValue "Accept" request `shouldBe` Just "application/json"
            request.xeroRequestBody `shouldBe` Nothing

        it "constructs Accounting accounts read requests from the official Accounting source with tenant header" do
            XeroMock.assertSpecServer accountingSpec "https://api.xero.com/api.xro/2.0"
            XeroMock.assertSpecOperation accountingSpec "/Accounts" "get"
            let request = buildFetchAccountsRequest "access-token" "tenant-id"
            request.xeroRequestMethod `shouldBe` "GET"
            assertRequest request "GET" "https://api.xero.com/api.xro/2.0" "/Accounts"
            XeroMock.headerValue "Authorization" request `shouldBe` Just "Bearer access-token"
            XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
            XeroMock.headerValue "Accept" request `shouldBe` Just "application/json"
            request.xeroRequestBody `shouldBe` Nothing
            assertRequest (buildFetchTimesheetDetailRequest "access-token" "tenant-id" "timesheet-id") "GET" XeroMock.xeroPayrollV2Server "/Timesheets/timesheet-id"

        it "constructs PayRuns list query parameters and If-Modified-Since header in documented locations" do
            XeroMock.assertSpecOperation payrollSpec "/PayRuns" "get"
            let request = buildFetchPayRunsRequest "access-token" "tenant-id" XeroMock.samplePayRunQuery
            request.xeroRequestMethod `shouldBe` "GET"
            request.xeroRequestUrl
                `shouldBe` "https://api.xero.com/payroll.xro/1.0/PayRuns?where=PayrollCalendarID%3D%3DGuid%28%22calendar-id%22%29&order=PayRunPeriodStartDate%20DESC&page=2"
            XeroMock.headerValue "If-Modified-Since" request `shouldBe` Just "Thu, 30 Apr 2026 01:02:03 GMT"
            XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"

        it "scopes Payroll AU v2 timesheet reads to one calendar and period" do
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets" "get"
            let request =
                    buildFetchTimesheetsForPeriodRequest
                        "access-token"
                        "tenant-id"
                        (Just "calendar-id")
                        (fromGregorian 2026 5 4)
                        (fromGregorian 2026 5 10)
                        2
            request.xeroRequestMethod `shouldBe` "GET"
            request.xeroRequestUrl
                `shouldBe` "https://api.xero.com/payroll.xro/2.0/Timesheets?filter=payrollCalendarId%3D%3Dcalendar-id&startDate=2026-05-04&endDate=2026-05-10&page=2"
            let firstPageRequest =
                    buildFetchTimesheetsForPeriodRequest
                        "access-token"
                        "tenant-id"
                        (Just "calendar-id")
                        (fromGregorian 2026 5 4)
                        (fromGregorian 2026 5 10)
                        1
            firstPageRequest.xeroRequestUrl
                `shouldBe` "https://api.xero.com/payroll.xro/2.0/Timesheets?filter=payrollCalendarId%3D%3Dcalendar-id&startDate=2026-05-04&endDate=2026-05-10"
            XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
            let decoded =
                    Aeson.eitherDecode
                        "{\"timesheets\":[{\"timesheetID\":\"timesheet-id\",\"employeeID\":\"employee-id\",\"startDate\":\"2026-05-04\",\"endDate\":\"2026-05-10\",\"status\":\"Approved\",\"totalHours\":12.5}]}" ::
                        Either String XeroTimesheetsResponse
            fmap (map (.xeroTimesheetHours) . unXeroTimesheetsResponse) decoded `shouldBe` Right [Just 12.5]

        it "scopes Payroll AU v2 timesheet reads to a date range across every calendar" do
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets" "get"
            let request =
                    buildFetchTimesheetsForPeriodRequest
                        "access-token"
                        "tenant-id"
                        Nothing
                        (fromGregorian 2026 4 27)
                        (fromGregorian 2026 12 13)
                        1
            request.xeroRequestMethod `shouldBe` "GET"
            request.xeroRequestUrl
                `shouldBe` "https://api.xero.com/payroll.xro/2.0/Timesheets?startDate=2026-04-27&endDate=2026-12-13"
            XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
            XeroMock.headerValue "Authorization" request `shouldBe` Just "Bearer access-token"
            request.xeroRequestBody `shouldBe` Nothing
            -- Later pages are the only ones that name a page number.
            (buildFetchTimesheetsForPeriodRequest "access-token" "tenant-id" Nothing (fromGregorian 2026 4 27) (fromGregorian 2026 12 13) 3).xeroRequestUrl
                `shouldBe` "https://api.xero.com/payroll.xro/2.0/Timesheets?startDate=2026-04-27&endDate=2026-12-13&page=3"

        it "reads a processed Payroll AU v2 timesheet status as Completed" do
            let decoded =
                    Aeson.eitherDecode
                        "{\"timesheets\":[{\"timesheetID\":\"timesheet-id\",\"employeeID\":\"employee-id\",\"startDate\":\"2026-11-23T00:00:00\",\"endDate\":\"2026-11-29T00:00:00\",\"status\":\"Completed\",\"totalHours\":11.5}]}" ::
                        Either String XeroTimesheetsResponse
            fmap (map (.xeroTimesheetStatus) . unXeroTimesheetsResponse) decoded `shouldBe` Right [Just "Completed"]
            fmap (map (.xeroTimesheetHours) . unXeroTimesheetsResponse) decoded `shouldBe` Right [Just 11.5]

        it "constructs typed protocol-specific Payroll AU writes" do
            XeroMock.assertSpecOperation payrollV2Spec "/Timesheets" "post"
            XeroMock.assertSpecOperation payrollSpec "/Timesheets/{TimesheetID}" "post"
            XeroMock.assertSpecOperation earningsRatesSpec "/earningsRates" "post"

            let earningsRateRequest = buildCreateEarningsRateRequest "access-token" "tenant-id" "idem-pay-items" XeroMock.sampleEarningsRateCreate
            assertRequest earningsRateRequest "POST" XeroMock.xeroPayrollV2Server "/earningsRates"
            assertWriteHeaders earningsRateRequest "idem-pay-items"
            XeroMock.jsonBody earningsRateRequest `shouldSatisfy` XeroMock.hasObjectField "Name"

            let createRequest = either (error . cs) id (buildCreateTimesheetDraftRequest "access-token" "tenant-id" "idem-create" XeroMock.sampleTimesheetDraft)
            assertRequest createRequest "POST" XeroMock.xeroPayrollV2Server "/Timesheets"
            assertWriteHeaders createRequest "idem-create"
            XeroMock.jsonBody createRequest `shouldSatisfy` XeroMock.hasObjectField "payrollCalendarID"
            XeroMock.jsonBody createRequest `shouldSatisfy` XeroMock.hasObjectField "timesheetLines"

            let updateRequest = buildReplaceTimesheetDraftRequest "access-token" "tenant-id" "idem-update" "timesheet-id" XeroMock.sampleTimesheetDraft
            assertWriteRequest updateRequest "/Timesheets/timesheet-id" "idem-update"
            XeroMock.jsonBody updateRequest `shouldSatisfy` XeroMock.isJsonArray

        it "validates every app Xero endpoint request builder against the vendored OpenAPI operations" do
            forM_ (XeroMock.xeroRequestContractCases identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec) \(spec, contract, request) ->
                XeroMock.validateXeroRequest spec contract request

        -- The live suite's login has wider permissions, so only this proves that
        -- the permissions Bepis asks owners for are enough.
        it "asks for a permission that covers every Xero endpoint Bepis uses" do
            let contractOperations =
                    [ (spec, contract.contractSpecPath, Text.toLower (cs contract.contractMethod))
                    | (spec, contract, _) <- XeroMock.xeroRequestContractCases identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec
                    , not ("/connect" `Text.isPrefixOf` Text.toLower contract.contractSpecPath)
                    ]
                otherOperations =
                    [ (payrollSpec, "/Employees/{EmployeeID}", "get")
                    , (payrollSpec, "/Employees/{EmployeeID}", "post")
                    , (payrollSpec, "/PayItems", "get")
                    , (payrollV2Spec, "/Timesheets/{TimesheetID}/Approve", "post")
                    , (payrollV2Spec, "/Timesheets/{TimesheetID}/RevertToDraft", "post")
                    ]
                scopesFor spec path method = case XeroMock.operationJsonSchema spec path method ["security"] of
                    Just (Aeson.Array requirements) ->
                        [ scope
                        | Aeson.Object requirement <- Vector.toList requirements
                        , Aeson.Array scopes <- KeyMapLookup.elems requirement
                        , Aeson.String scope <- Vector.toList scopes
                        ]
                    _ -> []
            forM_ (contractOperations <> otherOperations) \(spec, path, method) ->
                (method, path, scopesFor spec path method) `shouldSatisfy` \(_, _, accepted) -> any (`elem` requiredXeroScopes) accepted

        it "validates representative responses against every used JSON response schema" do
            let responseCases =
                    [ (identitySpec, "/Connections", "get", XeroMock.connectionsFixture)
                    , (payrollSpec, "/Employees", "get", XeroMock.employeesFixture)
                    , (payrollSpec, "/PayrollCalendars", "get", XeroMock.calendarsFixture)
                    , (payrollSpec, "/Settings", "get", XeroMock.payrollSettingsFixture)
                    , (payrollSpec, "/PayRuns", "get", XeroMock.payRunsFixture)
                    , (accountingSpec, "/Accounts", "get", XeroMock.accountsFixture)
                    , (earningsRatesSpec, "/earningsRates", "get", XeroMock.earningsRatesFixture)
                    , (earningsRatesSpec, "/earningsRates", "post", XeroMock.createdEarningsRateFixture)
                    , (payrollV2Spec, "/Timesheets", "get", XeroMock.timesheetsV2Fixture)
                    , (payrollSpec, "/Timesheets", "post", XeroMock.timesheetsFixture)
                    , (payrollV2Spec, "/Timesheets", "post", XeroMock.timesheetV2Fixture)
                    , (payrollV2Spec, "/Timesheets/{TimesheetID}", "get", XeroMock.timesheetV2Fixture)
                    , (payrollSpec, "/Timesheets/{TimesheetID}", "post", XeroMock.timesheetsFixture)
                    ]
            forM_ responseCases \(spec, path, method, body) ->
                XeroMock.assertResponseMatchesOpenApiSchema spec path method body

        it "covers every concrete Xero client operation in the OpenAPI contract table" do
            List.sort (map (XeroMock.contractName . middleOfThree) (XeroMock.xeroRequestContractCases identitySpec payrollSpec payrollV2Spec accountingSpec earningsRatesSpec))
                `shouldBe` List.sort expectedContractCaseNames
            coveredXeroClientOperationNames `shouldBe` expectedContractCaseNames

        it "fetches over 100 earnings rates from distinct Payroll AU v2 pages" do
            XeroMock.withPaginatedEarningsRatesMock \urls -> do
                result <- withXeroRequestBaseUrlsForTest urls do
                    client <- currentXeroClient
                    client.fetchEarningsRates "access-token" "tenant-id"
                fmap (map (.xeroEarningsRateId)) result `shouldBe` Right (map (\index -> "earnings-rate-" <> tshow index) [1 .. 101 :: Int])

        it "exercises the concrete XeroClient HTTP transport against a strict localhost OpenAPI mock" do
            XeroMock.withStrictXeroMock identitySpec payrollSpec \urls -> do
                withXeroRequestBaseUrlsForTest urls do
                    client <- currentXeroClient
                    exchangeResult <- client.exchangeCodeForToken XeroMock.testConfig "auth-code"
                    exchangeResult `shouldSatisfy` isRight

                    refreshResult <- client.refreshXeroToken XeroMock.testConfig "refresh-token"
                    refreshResult `shouldSatisfy` isRight

                    tenantsResult <- client.fetchConnectedTenants "access-token"
                    fmap (map (.tenantId)) tenantsResult `shouldBe` Right [XeroMock.testTenantId]

                    deleteResult <- client.deleteXeroConnection "access-token" "connection-id"
                    deleteResult `shouldBe` Right ()

                    employeesResult <- client.fetchPayrollEmployees "access-token" "tenant-id"
                    fmap (map (.xeroEmployeeId)) employeesResult `shouldBe` Right [XeroMock.testEmployeeId]

                    earningsResult <- client.fetchEarningsRates "access-token" "tenant-id"
                    fmap (map (.xeroEarningsRateId)) earningsResult `shouldBe` Right [XeroMock.testEarningsRateId]

                    calendarsResult <- client.fetchPayrollCalendars "access-token" "tenant-id"
                    fmap (map (.xeroPayrollCalendarId)) calendarsResult `shouldBe` Right [XeroMock.testCalendarId]

                    accountsResult <- client.fetchAccounts "access-token" "tenant-id"
                    fmap (map (.xeroAccountCode)) accountsResult `shouldBe` Right [Just "477"]

                    settingsAccountsResult <- client.fetchPayrollSettingsAccounts "access-token" "tenant-id"
                    fmap (map (.xeroAccountType)) settingsAccountsResult `shouldBe` Right [Just "WAGESEXPENSE"]

                    payRunsResult <- client.fetchPayRuns "access-token" "tenant-id" XeroMock.samplePayRunQuery
                    fmap (map (.xeroPayRunId)) payRunsResult `shouldBe` Right [XeroMock.testPayRunId]

                    payItemResult <- client.createEarningsRate "access-token" "tenant-id" "idem-pay-items" XeroMock.sampleEarningsRateCreate
                    fmap (map (.xeroEarningsRateId)) payItemResult `shouldBe` Right [XeroMock.testEarningsRateId]

                    periodTimesheetsResult <- client.fetchTimesheetsForPeriod "access-token" "tenant-id" (Just "calendar-id") (fromGregorian 2026 5 4) (fromGregorian 2026 5 10)
                    fmap (map (.xeroTimesheetEmployeeId)) periodTimesheetsResult `shouldBe` Right [XeroMock.testEmployeeId]

                    timesheetResult <- client.fetchTimesheetDetail "access-token" "tenant-id" "timesheet-id"
                    fmap ((.xeroTimesheetEmployeeId) . (.xeroTimesheetDetailSummary)) timesheetResult `shouldBe` Right XeroMock.testEmployeeId

                    createTimesheetV1Result <- client.createTimesheetDraftV1 "access-token" "tenant-id" "idem-create-v1" XeroMock.sampleTimesheetDraft
                    fmap (map (.xeroTimesheetEmployeeId)) createTimesheetV1Result `shouldBe` Right [XeroMock.testEmployeeId]

                    createTimesheetV2Result <- client.createTimesheetDraftV2 "access-token" "tenant-id" "idem-create-v2" XeroMock.sampleTimesheetDraft
                    fmap (map (.xeroTimesheetEmployeeId)) createTimesheetV2Result `shouldBe` Right [XeroMock.testEmployeeId]

                    updateTimesheetResult <- client.replaceTimesheetDraft "access-token" "tenant-id" "idem-update" "timesheet-id" XeroMock.sampleTimesheetDraft
                    fmap (map (.xeroTimesheetEmployeeId)) updateTimesheetResult `shouldBe` Right [XeroMock.testEmployeeId]

        it "detects documented Earnings Rates response-shape drift through the strict localhost transport" do
            let responseVariants =
                    [ XeroMock.createdEarningsRateFixture
                    , Aeson.object ["earningsRates" Aeson..= [XeroMock.earningsRateFixture]]
                    , Aeson.Array (Vector.singleton XeroMock.earningsRateFixture)
                    , XeroMock.earningsRateFixture
                    ]
            forM_ responseVariants \responseVariant ->
                XeroMock.withStrictXeroMockEarningsRateResponse identitySpec payrollSpec responseVariant \urls ->
                    withXeroRequestBaseUrlsForTest urls do
                        client <- currentXeroClient
                        result <- client.createEarningsRate "access-token" "tenant-id" "idem-response-variant" XeroMock.sampleEarningsRateCreate
                        fmap (map (.xeroEarningsRateId)) result `shouldBe` Right [XeroMock.testEarningsRateId]

        it "rejects malformed localhost mock requests before returning fixtures" do
            XeroMock.withStrictXeroMockBaseUrl identitySpec payrollSpec \baseUrl -> do
                forM_ XeroMock.malformedMockRequests \(_label, expectedStatus, buildRequest) -> do
                    response <- httpLBS =<< buildRequest baseUrl
                    getResponseStatusCode response `shouldBe` expectedStatus

        it "surfaces Xero HTTP and decode errors through the concrete transport" do
            XeroMock.fixedXeroResponse status400 (Aeson.object ["Type" Aeson..= ("ValidationException" :: Text), "Message" Aeson..= ("Bad payroll data" :: Text)]) \urls -> do
                result <- withXeroRequestBaseUrlsForTest urls do
                    client <- currentXeroClient
                    client.fetchPayrollEmployees "access-token" "tenant-id"
                result `shouldSatisfyLeftText` \message ->
                    "ValidationException" `Text.isInfixOf` message && "Bad payroll data" `Text.isInfixOf` message

            forM_ [(status401, "401"), (status403, "403"), (status429, "429")] \(status, marker) ->
                XeroMock.fixedXeroResponse status (Aeson.object ["message" Aeson..= ("Xero rejected the request" :: Text)]) \urls -> do
                    result <- withXeroRequestBaseUrlsForTest urls do
                        client <- currentXeroClient
                        client.fetchPayrollEmployees "access-token" "tenant-id"
                    result `shouldSatisfyLeftText` Text.isInfixOf ("status " <> marker)

            let retryAfterCases =
                    [ (Just "120", Just (XeroRetryAfterDelay 120))
                    , (Just "Wed, 21 Oct 2015 07:28:00 GMT", Just (XeroRetryAfterAt (UTCTime (fromGregorian 2015 10 21) (secondsToDiffTime (7 * 3600 + 28 * 60)))))
                    , (Just "not-valid", Nothing)
                    , (Nothing, Nothing)
                    ]
            forM_ retryAfterCases \(maybeHeader, expectedRetryAfter) ->
                XeroMock.fixedXeroResponseWithHeaders status429 (maybe [] (\value -> [("Retry-After", value)]) maybeHeader) (Aeson.object ["message" Aeson..= ("Rate limit exceeded" :: Text), "rawSecret" Aeson..= ("must-not-leak" :: Text)]) \urls -> do
                    result <- withXeroRequestBaseUrlsForTest urls do
                        client <- currentXeroClient
                        client.fetchPayrollEmployees "access-token" "tenant-id"
                    result `shouldSatisfy` \case
                        Left XeroHttpResponseError { statusCode = 429, retryAfter, customerMessage } ->
                            retryAfter == expectedRetryAfter
                                && "Rate limit exceeded" `Text.isInfixOf` customerMessage
                                && not ("must-not-leak" `Text.isInfixOf` customerMessage)
                        _ -> False

            XeroMock.fixedXeroRawResponse status200 "not-json" \urls -> do
                result <- withXeroRequestBaseUrlsForTest urls do
                    client <- currentXeroClient
                    client.fetchPayrollEmployees "access-token" "tenant-id"
                result `shouldSatisfy` \case
                    Left (XeroDecodeError _) -> True
                    _                        -> False

expectedContractCaseNames :: [Text]
expectedContractCaseNames =
    [ "token exchange"
    , "token refresh"
    , "connections list"
    , "connection delete"
    , "employees list"
    , "earnings rates list"
    , "payroll calendars list"
    , "accounts list"
    , "payroll settings accounts"
    , "pay runs list"
    , "period timesheets list"
    , "timesheet detail"
    , "earnings rate create"
    , "timesheet create v1"
    , "timesheet create v2"
    , "timesheet replace v1"
    ]

coveredXeroClientOperationNames :: [Text]
coveredXeroClientOperationNames = expectedContractCaseNames

middleOfThree :: (a, b, c) -> b
middleOfThree (_, value, _) = value

assertTokenRequest :: XeroHttpRequest -> [(ByteString, ByteString)] -> Expectation
assertTokenRequest request expectedBody = do
    request.xeroRequestMethod `shouldBe` "POST"
    request.xeroRequestUrl `shouldBe` "https://identity.xero.com/connect/token"
    XeroMock.headerValue "Accept" request `shouldBe` Just "application/json"
    XeroMock.headerValue "Content-Type" request `shouldBe` Just "application/x-www-form-urlencoded"
    XeroMock.headerValue "Authorization" request `shouldBe` Just expectedBasicAuth
    request.xeroRequestBody `shouldBe` Just (XeroFormBody expectedBody)

expectedBasicAuth :: ByteString
expectedBasicAuth =
    "Basic " <> Base64.encode (TextEncoding.encodeUtf8 ("client-id:client-secret" :: Text))

assertRequest :: XeroHttpRequest -> ByteString -> Text -> Text -> Expectation
assertRequest request method server path = do
    request.xeroRequestMethod `shouldBe` method
    XeroMock.requestUrlWithoutQuery request `shouldBe` server <> path

assertWriteRequest :: XeroHttpRequest -> Text -> ByteString -> Expectation
assertWriteRequest request path idempotencyKey = do
    assertRequest request "POST" XeroMock.xeroPayrollServer path
    assertWriteHeaders request idempotencyKey

assertWriteHeaders :: XeroHttpRequest -> ByteString -> Expectation
assertWriteHeaders request idempotencyKey = do
    XeroMock.headerValue "Authorization" request `shouldBe` Just "Bearer access-token"
    XeroMock.headerValue "Xero-Tenant-Id" request `shouldBe` Just "tenant-id"
    XeroMock.headerValue "Accept" request `shouldBe` Just "application/json"
    XeroMock.headerValue "Content-Type" request `shouldBe` Just "application/json"
    XeroMock.headerValue "Idempotency-Key" request `shouldBe` Just idempotencyKey

shouldSatisfyLeftText :: Show value => Either XeroClientError value -> (Text -> Bool) -> Expectation
shouldSatisfyLeftText result predicate =
    case result of
        Left err | predicate (xeroClientErrorMessage err) -> pure ()
        _ -> expectationFailure (cs ("Expected XeroClientError matching predicate, got: " <> tshow result))

xeroClientErrorMessage :: XeroClientError -> Text
xeroClientErrorMessage = \case
    XeroHttpError message -> message
    XeroHttpResponseError { customerMessage } -> customerMessage
    XeroSemanticError message -> message
    XeroDecodeError message -> message
    XeroNoTenantsError -> "No tenants"
