-- | Submission-level evidence for ADR 0012: Bepis writes each employee's
-- Xero pay template before the timesheet that Xero prices from it, keeps the
-- employee's other lines, and reports anything needing manual payroll
-- correction to super admins without blocking venue users.
module Test.XeroPayTemplateSubmissionSpec where


import Application.Helper.Xero
import Application.Helper.XeroTimesheetReadiness
import Application.WageEngine (BaseRateKind (..))
import Application.Xero.GeneralPayItems
import Application.Xero.Timesheets.ApprovalRecovery (recoverPreparationApprovals)
import Application.Xero.Timesheets.Submission
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IORef as IORef
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import qualified Data.Text as Text

import Data.Either (isRight)
import Data.Time.LocalTime (TimeOfDay (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking
import Test.Hspec
import Test.Support
import Test.Support.XeroAdmin (createPreparationRunForFixture)
import Test.Support.XeroTimesheet (EntrySpec (..), PreviewFixture (..),
                                   createDormantPreviewFixture,
                                   createLegacyV1PreviewEntry,
                                   createPreviewFixture,
                                   createPreviewFixtureWithHolidayOnFirstDay,
                                   fixtureStaffA, fixtureStaffB)

-- | Every provider call the submission makes, in order.
data ProviderCall
    = ReadEmployee !Text
    | WriteTemplate !Text !XeroEmployeePayTemplateWrite
    | WriteTimesheet !Text
    deriving (Eq, Show)

data ProviderBehaviour = ProviderBehaviour
    { behaviourTemplate    :: !(Text -> XeroEmployeePayTemplate)
    , behaviourWriteResult :: !(Text -> Either XeroClientError ())
    -- | Whether Xero applies a successful write when it is read back.
    , behaviourApplies     :: !Bool
    }

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "Xero pay-template writes during submission" do
        it "writes the template before the timesheet, keeps other lines and sets Ordinary Hours" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0), EntrySpec 5 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                (run, calls) <- submitRecording fixture healthyProvider

                run.status `shouldBe` XeroSubmissionRunStatusEnumSubmitted
                map callKind calls `shouldBe` ["read", "write-template", "read", "write-timesheet"]
                write <- expectOneWrite calls
                write.payTemplateWriteOrdinaryEarningsRateId `shouldBe` ordinaryId
                let lines = write.payTemplateWriteEarningsLines
                take 2 lines `shouldBe` [deputyLine, allowanceLine]
                rateFor ordinaryId lines `shouldBe` Just 25
                rateFor saturdayId lines `shouldBe` Just (31.25 - 25)
                map (KeyMap.lookup "CalculationType") (drop 2 lines) `shouldSatisfy` all (== Just (Aeson.String "ENTEREARNINGSRATE"))
                openAdjustmentIncidents >>= (`shouldBe` [])

        it "reads but does not write a template that already matches" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                let settled employeeId = XeroEmployeePayTemplate employeeId (Just ordinaryId) [deputyLine, enteredLine ordinaryId 25]
                (_, calls) <- submitRecording fixture healthyProvider { behaviourTemplate = settled }

                map callKind calls `shouldBe` ["read", "write-timesheet"]

        it "still submits the timesheet when the template write fails and alerts super admins" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                (run, calls) <- submitRecording fixture healthyProvider { behaviourWriteResult = const (Left (XeroHttpError "rejected")) }

                run.status `shouldBe` XeroSubmissionRunStatusEnumSubmitted
                map callKind calls `shouldBe` ["read", "write-template", "write-timesheet"]
                [incident] <- openAdjustmentIncidents
                incident.stableIdentity `shouldBe` tshow (unpackId run.id)
                incident.severity `shouldBe` "warning"
                incident.symptomCodes `shouldBe` Aeson.toJSON ["template_write_unconfirmed" :: Text]
                metadataCount "template_write_unconfirmed" incident `shouldBe` Just 1

        it "treats a write Xero did not apply as unconfirmed" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                (_, _) <- submitRecording fixture healthyProvider { behaviourApplies = False }

                [incident] <- openAdjustmentIncidents
                metadataCount "template_write_unconfirmed" incident `shouldBe` Just 1

        it "writes no template and alerts when Ordinary Hours has no Xero item" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                requirements <- query @XeroPayItemRequirementRecord |> filterWhere (#requirementKey, generalPayItemBucketKey OrdinaryHoursItem) |> fetch
                forM_ requirements \record -> record |> set #xeroEarningsRateId Nothing |> updateRecord
                (_, calls) <- submitRecording fixture healthyProvider

                filter ((== "write-template") . callKind) calls `shouldBe` []
                [incident] <- openAdjustmentIncidents
                metadataCount "template_write_unconfirmed" incident `shouldBe` Just 1

        it "writes each employee's own template once per run" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0), EntrySpec 1 fixtureStaffB (TimeOfDay 9 0 0) (TimeOfDay 12 0 0)]
                (_, calls) <- submitRecording fixture healthyProvider

                [employeeId | WriteTemplate employeeId _ <- calls] `shouldMatchList` ["employee-a", "employee-b"]
                let firstTimesheet = length (takeWhile ((/= "write-timesheet") . callKind) calls)
                    lastTemplate = length calls - length (takeWhile ((/= "write-template") . callKind) (reverse calls))
                lastTemplate `shouldSatisfy` (<= firstTimesheet)

        it "reports part-time public-holiday top-up hours as hours without leave" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixtureWithHolidayOnFirstDay "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 11 0 0)]
                (_, calls) <- submitRecording fixture healthyProvider

                write <- expectOneWrite calls
                rateFor (bucketEarningsRateId PublicHolidayMinimumTopUpItem) write.payTemplateWriteEarningsLines `shouldBe` Just (25 * 2.25)
                rateFor ordinaryId write.payTemplateWriteEarningsLines `shouldBe` Just 25
                [incident] <- openAdjustmentIncidents
                metadataCount "part_time_hours_without_leave" incident `shouldBe` Just 1

    describe "a venue that has not been switched on" do
        it "submits v1 lines without reading or writing any pay template" $ withContext do
            withCleanDb do
                -- Weekday and Saturday shifts at a dormant venue.
                fixture <- createDormantPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0), EntrySpec 5 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                versions <- forM fixture.entries \entry -> maybe (fail "missing calculation") fetch entry.activePayCalculationId
                map (.calculationVersion) versions `shouldSatisfy` all (== "hospitality-award-v1")

                readiness <- validateXeroTimesheetReadiness fixture.request >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "readiness") pure
                readinessBlockerCodes readiness `shouldNotSatisfy` elem "award_breakdown_outdated"

                (run, calls) <- submitRecording fixture healthyProvider

                run.status `shouldBe` XeroSubmissionRunStatusEnumSubmitted
                map callKind calls `shouldBe` ["write-timesheet"]
                openAdjustmentIncidents >>= (`shouldBe` [])

    describe "v1 to v2 transition during preparation" do
        it "blocks a mixed v1 and v2 period until preparation re-approves the v1 entry, then submits it as v2" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                legacy <- createLegacyV1PreviewEntry fixture 5 (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                let mixed = fixture { entries = fixture.entries <> [legacy] }

                before <- validateXeroTimesheetReadiness mixed.request >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "readiness") pure
                [entryId | blocker <- before.xeroReadinessBlockers, blocker.xeroBlockerCode == "award_breakdown_outdated", Just entryId <- [blocker.xeroBlockerTimesheetEntryId]]
                    `shouldBe` [unpackId legacy.id]
                legacyTotal <- maybe (fail "missing legacy calculation") ledgerTotal legacy.activePayCalculationId

                preparation <- createPreparationRunForFixture mixed ReadyForPreview
                _ <- withPasskeyVerifiedUserAndCurrentVenue mixed.owner mixed.venue.id $ withCurrentControllerContext do
                    recoverPreparationApprovals preparation

                repaired <- fetch legacy.id
                repairedCalculation <- maybe (fail "missing repaired calculation") fetch repaired.activePayCalculationId
                repairedCalculation.calculationVersion `shouldBe` "hospitality-award-v2"
                ledgerTotal repairedCalculation.id >>= (`shouldBe` legacyTotal)
                after <- validateXeroTimesheetReadiness mixed.request >>= either (\err -> expectationFailure (cs (tshow err)) >> fail "readiness") pure
                readinessBlockerCodes after `shouldNotSatisfy` elem "award_breakdown_outdated"

                (run, calls) <- submitRecording mixed { entries = fixture.entries <> [repaired] } healthyProvider
                run.status `shouldBe` XeroSubmissionRunStatusEnumSubmitted
                write <- expectOneWrite calls
                rateFor saturdayId write.payTemplateWriteEarningsLines `shouldBe` Just (31.25 - 25)
                openAdjustmentIncidents >>= (`shouldBe` [])

        it "reports a re-approval whose total changed beyond rounding" $ withContext do
            withCleanDb do
                fixture <- createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                legacy <- createLegacyV1PreviewEntry fixture 1 (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                -- The pay rate changed after the original approval.
                staffVersion <- maybe (fail "missing staff version") (fetch . (Id :: UUID -> Id StaffPayVersion)) legacy.staffPayVersionId
                levelId <- maybe (fail "missing level") pure staffVersion.defaultAwardLevelId
                baseRates <- query @AwardLevelBaseRate |> filterWhere (#awardLevelId, levelId) |> fetch
                forM_ baseRates \rate -> rate |> set #hourlyRate (rate.hourlyRate + 1) |> updateRecord
                let mixed = fixture { entries = fixture.entries <> [legacy] }

                preparation <- createPreparationRunForFixture mixed ReadyForPreview
                _ <- withPasskeyVerifiedUserAndCurrentVenue mixed.owner mixed.venue.id $ withCurrentControllerContext do
                    recoverPreparationApprovals preparation
                repaired <- fetch legacy.id
                (_, _) <- submitRecordingWithPreparation mixed { entries = fixture.entries <> [repaired] } healthyProvider preparation.id

                [incident] <- openAdjustmentIncidents
                metadataCount "reapproval_total_changed" incident `shouldBe` Just 1

-- The preview fixture maps each general item to @earnings-<bucket key>@.
bucketEarningsRateId :: GeneralPayItem -> Text
bucketEarningsRateId item = Text.toLower ("earnings-" <> generalPayItemBucketKey item)

ordinaryId, saturdayId :: Text
ordinaryId = bucketEarningsRateId OrdinaryHoursItem
saturdayId = bucketEarningsRateId (LoadingItem SaturdayRate)

healthyProvider :: ProviderBehaviour
healthyProvider =
    ProviderBehaviour
        { behaviourTemplate = \employeeId -> XeroEmployeePayTemplate employeeId (Just "deputy-ordinary") [deputyLine, allowanceLine]
        , behaviourWriteResult = const (Right ())
        , behaviourApplies = True
        }

submitRecording :: (?modelContext :: ModelContext) => PreviewFixture -> ProviderBehaviour -> IO (XeroSubmissionRun, [ProviderCall])
submitRecording fixture behaviour = do
    preparation <- createPreparationRunForFixture fixture ReadyForPreview
    submitRecordingWithPreparation fixture behaviour preparation.id

ledgerTotal :: (?modelContext :: ModelContext) => Id TimesheetPayCalculation -> IO Rational
ledgerTotal calculationId =
    query @TimesheetPayEarningsComponent
        |> filterWhere (#timesheetPayCalculationId, unpackId calculationId)
        |> fetch
        |> fmap (sum . map (toRational . (.exactAmount)))

submitRecordingWithPreparation :: (?modelContext :: ModelContext) => PreviewFixture -> ProviderBehaviour -> Id XeroTimesheetPreparationRun -> IO (XeroSubmissionRun, [ProviderCall])
submitRecordingWithPreparation fixture behaviour preparationId = do
    calls <- IORef.newIORef []
    written <- IORef.newIORef Map.empty
    encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
    _ <- fixture.connection |> set #encryptedRefreshToken encryptedRefreshToken |> updateRecord
    base <- currentXeroClient
    let record call = IORef.modifyIORef' calls (<> [call])
        readEmployee _ _ employeeId = do
            record (ReadEmployee employeeId)
            applied <- Map.lookup employeeId <$> IORef.readIORef written
            pure (Right (fromMaybe (behaviourTemplate behaviour employeeId) applied))
        writeTemplate _ _ _ employeeId write = do
            record (WriteTemplate employeeId write)
            let result = behaviourWriteResult behaviour employeeId
            when (isRight result && behaviourApplies behaviour) $
                IORef.modifyIORef' written (Map.insert employeeId (XeroEmployeePayTemplate employeeId (Just write.payTemplateWriteOrdinaryEarningsRateId) write.payTemplateWriteEarningsLines))
            pure result
        createTimesheet _ _ _ draft = do
            record (WriteTimesheet draft.xeroTimesheetDraftEmployeeId)
            pure (Right [XeroTimesheetRef (Just ("draft-" <> draft.xeroTimesheetDraftEmployeeId)) draft.xeroTimesheetDraftEmployeeId fixture.periodStart fixture.periodEnd (Just "DRAFT") Nothing Aeson.Null])
        client =
            base
                { refreshXeroToken = \_ _ -> pure (Right (XeroTokenResponse "access-token" "refresh-token" 1800 (Just requiredXeroScopesText)))
                , fetchTimesheetsForPeriod = \_ _ _ _ _ -> pure (Right [])
                , createTimesheetDraftV1 = createTimesheet
                , createTimesheetDraftV2 = createTimesheet
                , fetchEmployeePayTemplate = readEmployee
                , writeEmployeePayTemplate = writeTemplate
                }
    outcome <-
        withXeroConfigForTest (Right testXeroConfig) $
            withXeroClientForTest client $
                submitXeroDraftTimesheetsForPreparation fixture.owner.id preparationId fixture.request
    run <- case outcome of
        Right (XeroSubmissionSucceeded (XeroTimesheetReviewedSubmissionCompleted value)) -> pure value
        other -> expectationFailure (cs ("unexpected submission outcome: " <> show other)) >> fail "submission failed"
    (run,) <$> IORef.readIORef calls

callKind :: ProviderCall -> Text
callKind = \case
    ReadEmployee _ -> "read"
    WriteTemplate _ _ -> "write-template"
    WriteTimesheet _ -> "write-timesheet"

expectOneWrite :: [ProviderCall] -> IO XeroEmployeePayTemplateWrite
expectOneWrite calls = case [write | WriteTemplate _ write <- calls] of
    [write] -> pure write
    writes -> expectationFailure (cs ("expected one template write, got " <> tshow (length writes))) >> fail "unreachable"

rateFor :: Text -> [Aeson.Object] -> Maybe Scientific
rateFor rateId lines =
    listToMaybe
        [ rate
        | line <- lines
        , KeyMap.lookup "EarningsRateID" line == Just (Aeson.String rateId)
        , Just (Aeson.Number rate) <- [KeyMap.lookup "RatePerUnit" line]
        ]

openAdjustmentIncidents :: (?modelContext :: ModelContext) => IO [OperationalIncident]
openAdjustmentIncidents =
    query @OperationalIncident
        |> filterWhere (#category, "xero_pay_adjustment" :: Text)
        |> fetch

metadataCount :: Text -> OperationalIncident -> Maybe Int
metadataCount code incident = case incident.safeMetadata of
    Aeson.Object metadata
        | Just (Aeson.Object counts) <- KeyMap.lookup "findingCounts" metadata
        , Just (Aeson.Number count) <- KeyMap.lookup (fromString (cs code)) counts ->
            Just (round count)
    _ -> Nothing

deputyLine :: Aeson.Object
deputyLine =
    KeyMap.fromList
        [ ("EarningsRateID", Aeson.String "deputy-ordinary")
        , ("CalculationType", Aeson.String "USEEARNINGSRATE")
        , ("NormalNumberOfUnits", Aeson.Number 38)
        ]

allowanceLine :: Aeson.Object
allowanceLine =
    KeyMap.fromList
        [ ("EarningsRateID", Aeson.String "allowance-id")
        , ("CalculationType", Aeson.String "ENTEREARNINGSRATE")
        , ("RatePerUnit", Aeson.Number 1.5)
        ]

enteredLine :: Text -> Scientific -> Aeson.Object
enteredLine rateId rate =
    KeyMap.fromList
        [ ("EarningsRateID", Aeson.String rateId)
        , ("CalculationType", Aeson.String "ENTEREARNINGSRATE")
        , ("RatePerUnit", Aeson.Number rate)
        ]

testXeroConfig :: XeroConfig
testXeroConfig =
    XeroConfig
        { clientId = "client-id"
        , clientSecret = "client-secret"
        , redirectUri = "http://localhost:8000/XeroOAuthCallback"
        , tokenEncryptionKey = "test-secret"
        }

