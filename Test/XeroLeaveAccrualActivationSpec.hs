module Test.XeroLeaveAccrualActivationSpec where

import Application.Fixture.PayrollFixtures (approveEntryWithVersions)
import Application.Helper.Audit.Vocabulary (AuditEventType (TimesheetApprovedAudit, XeroLeaveAccrualActivatedAudit),
                                            AuditSourceChannel (SystemAuditSource),
                                            auditEventTypeText)
import Application.Helper.Pay (ensurePayVersionsForTimesheetApproval,
                               lockPayVersionsForApproval)
import Application.Helper.TimesheetPayLedger (backfillApprovedTimesheetPayCalculations)
import Application.TimesheetApproval
import Application.VenueTime.Model (decodeTimesheetTiming)
import Application.Xero.LeaveAccrualActivation
import Application.Xero.LeaveAccrualActivation.Status (venueLeaveAccrualActive)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Time.Calendar (addDays, fromGregorian)
import Data.Time.Clock (UTCTime (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking
import Test.Hspec
import Test.Support
import qualified Test.XeroTimesheetReadinessSpec as Readiness

-- Roster weeks start on Monday (the fixture venue's default).
activationWeekStart :: Day
activationWeekStart = fromGregorian 2026 12 14

-- Wednesday of that week, mid-afternoon in Melbourne.
activationInstant :: UTCTime
activationInstant = UTCTime (fromGregorian 2026 12 16) (4 * 3600)

tests :: Spec
tests = aroundAll withDatabaseTestContext $ describe "Xero leave accrual activation" do
    it "computes the conversion start from the venue's roster week and operational day" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            config <- query @VenueConfig |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
            leaveAccrualConversionFromDate config activationInstant `shouldBe` Right activationWeekStart
            -- 04:00 Melbourne on Monday is still Sunday's operational day,
            -- so the roster week is the previous one.
            let earlyMonday = UTCTime (fromGregorian 2026 12 13) (17 * 3600)
            leaveAccrualConversionFromDate config earlyMonday `shouldBe` Right (addDays (-7) activationWeekStart)
            -- Venues whose roster week starts on Wednesday.
            leaveAccrualConversionFromDate (config |> set #rosterWeekStartsOn 3) activationInstant `shouldBe` Right (fromGregorian 2026 12 16)

    it "keeps new approvals at a dormant venue on hospitality-award-v1" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            entry <- approveFreshEntry fixture (addDays 1 activationWeekStart)
            calculation <- maybe (fail "missing calculation") fetch entry.activePayCalculationId
            calculation.calculationVersion `shouldBe` "hospitality-award-v1"

    it "previews without writing anything" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            current <- createLegacyV1Entry fixture (addDays 1 activationWeekStart)
            calculationCount <- query @TimesheetPayCalculation |> fetchCount
            auditCount <- query @AuditEvent |> fetchCount

            Right report <- runLeaveAccrualActivationAt activationInstant PreviewLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource

            report.reportMode `shouldBe` PreviewLeaveAccrualActivation
            map (.conversionEntryId) report.reportConversions `shouldBe` [unpackId current.id]
            venueLeaveAccrualActive (unpackId fixture.venue.id) >>= (`shouldBe` False)
            query @TimesheetPayCalculation |> fetchCount >>= (`shouldBe` calculationCount)
            query @AuditEvent |> fetchCount >>= (`shouldBe` auditCount)
            reloaded <- fetch current.id
            reloaded.activePayCalculationId `shouldBe` current.activePayCalculationId

    it "converts this week's and later v1 entries, leaves earlier weeks, and audits the switch" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            earlier <- createLegacyV1Entry fixture (addDays (-1) activationWeekStart)
            current <- createLegacyV1Entry fixture (addDays 2 activationWeekStart)
            later <- createLegacyV1Entry fixture (addDays 8 activationWeekStart)
            currentTotal <- maybe (fail "missing calculation") calculationTotal current.activePayCalculationId

            Right report <-
                runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource

            report.reportConversionFromDate `shouldBe` activationWeekStart
            map (.conversionEntryId) report.reportConversions `shouldMatchList` [unpackId current.id, unpackId later.id]
            report.reportFailures `shouldBe` []
            calculationVersionFor earlier >>= (`shouldBe` "hospitality-award-v1")
            calculationVersionFor current >>= (`shouldBe` "hospitality-award-v2")
            calculationVersionFor later >>= (`shouldBe` "hospitality-award-v2")
            converted <- fetch current.id
            maybe (fail "missing calculation") calculationTotal converted.activePayCalculationId >>= (`shouldBe` currentTotal)

            activation <- query @XeroLeaveAccrualActivation |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
            activation.conversionFromDate `shouldBe` activationWeekStart
            activation.convertedEntryCount `shouldBe` 2
            activation.activatedByUserId `shouldBe` unpackId fixture.owner.id
            query @AuditEvent |> filterWhere (#eventType, auditEventTypeText XeroLeaveAccrualActivatedAudit) |> fetchCount >>= (`shouldBe` 1)
            approvals <- query @AuditEvent
                |> filterWhere (#eventType, auditEventTypeText TimesheetApprovedAudit)
                |> filterWhere (#targetId, unpackId current.id)
                |> fetch
            approvals `shouldSatisfy` any (hasUpgradeReason . (.payload))

            -- New approvals at the venue now seal v2.
            fresh <- approveFreshEntry fixture (addDays 3 activationWeekStart)
            calculationVersionFor fresh >>= (`shouldBe` "hospitality-award-v2")

    it "refuses a second activation and changes nothing" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            Right _ <- runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource
            calculationCount <- query @TimesheetPayCalculation |> fetchCount

            result <- runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource

            result `shouldSatisfy` \case
                Left (LeaveAccrualAlreadyActive _) -> True
                _ -> False
            query @TimesheetPayCalculation |> fetchCount >>= (`shouldBe` calculationCount)

    it "refuses while a Xero timesheet write is pending" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            _ <- createPendingSubmission fixture

            result <- runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource

            result `shouldBe` Left LeaveAccrualProviderWritePending
            venueLeaveAccrualActive (unpackId fixture.venue.id) >>= (`shouldBe` False)

    it "cancels unfinished preparations and asks for reconnection only when the scope is missing" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            _ <- fixture.connection |> set #scopes ("offline_access payroll.employees.read payroll.timesheets" :: Text) |> updateRecord
            run <- newRecord @XeroTimesheetPreparationRun
                |> set #venueId (unpackId fixture.venue.id)
                |> set #xeroConnectionId (unpackId fixture.connection.id)
                |> set #createdByUserId (unpackId fixture.owner.id)
                |> set #status Preparing
                |> createRecord

            Right report <- runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource

            report.reportCancelledPreparations `shouldBe` 1
            report.reportReconnectRequired `shouldBe` True
            cancelled <- fetch run.id
            cancelled.status `shouldBe` Cancelled
            cancelled.completedAt `shouldSatisfy` isJust
            connection <- fetch fixture.connection.id
            connection.connectionStatus `shouldBe` "reauthorization_required"
            connection.encryptedRefreshToken `shouldBe` fixture.connection.encryptedRefreshToken

    it "leaves a connection that already grants pay-template access active" $ withContext do
        withCleanDb do
            fixture <- createDormantFixture
            Right report <- runLeaveAccrualActivationAt activationInstant ApplyLeaveAccrualActivation fixture.owner.id fixture.venue.id SystemAuditSource
            report.reportReconnectRequired `shouldBe` False
            connection <- fetch fixture.connection.id
            connection.connectionStatus `shouldBe` "active"

    it "matches the payroll.employees scope exactly" \_ -> do
        payrollEmployeesScopeGranted "offline_access payroll.employees payroll.timesheets" `shouldBe` True
        payrollEmployeesScopeGranted "offline_access payroll.employees.read payroll.timesheets" `shouldBe` False
        payrollEmployeesScopeGranted "" `shouldBe` False

-- | A realistic venue that has not been switched on: Award staff, an active
-- Xero connection and FWC rates, with no activation row.
createDormantFixture :: (?modelContext :: ModelContext) => IO Readiness.ReadinessFixture
createDormantFixture = do
    fixture <- Readiness.createReadinessFixture "weekly" activationWeekStart (addDays 6 activationWeekStart)
    query @XeroLeaveAccrualActivation |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetch >>= deleteRecords
    -- The readiness fixture approved its entry while active; drop it so each
    -- example controls exactly which entries exist.
    entries <- query @TimesheetEntry |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetch
    forM_ entries \entry -> entry |> set #deletedAt (Just (UTCTime activationWeekStart 0)) |> updateRecord
    pure fixture

approveFreshEntry :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Day -> IO TimesheetEntry
approveFreshEntry fixture workedOn = do
    draft <- createFixtureDraft fixture workedOn
    Right result <- withTransaction (runApprovalEngineInCurrentTransaction fixture.owner.id InitialApproval (\payload -> payload) SystemAuditSource draft)
    pure result.approvalEngineEntry

-- | Seal a genuine hospitality-award-v1 ledger, as production approvals made
-- before ADR 0012 did, through the historical backfill path.
createLegacyV1Entry :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Day -> IO TimesheetEntry
createLegacyV1Entry fixture workedOn = do
    now <- getCurrentTime
    draft <- createFixtureDraft fixture workedOn
    timing <- either (\reason -> expectationFailure (cs (tshow reason)) >> fail "invalid test timing") pure (decodeTimesheetTiming draft)
    (staffVersion, shiftVersion) <- ensurePayVersionsForTimesheetApproval fixture.owner.id timing draft
    lockPayVersionsForApproval fixture.owner.id now staffVersion shiftVersion
    _ <- withLegacyPayBackfillFixture do
        draft |> approveEntryWithVersions staffVersion shiftVersion fixture.owner now |> updateRecord
    backfillApprovedTimesheetPayCalculations >>= \case
        Right _ -> pure ()
        Left failures -> expectationFailure (cs (tshow failures))
    entry <- fetch draft.id
    calculationVersionFor entry >>= (`shouldBe` "hospitality-award-v1")
    pure entry

createFixtureDraft :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Day -> IO TimesheetEntry
createFixtureDraft fixture workedOn = do
    shiftType <- query @ShiftType |> filterWhere (#venueId, unpackId fixture.venue.id) |> fetchOne
    createTimesheetEntryRecord fixture.venue fixture.staff workedOn
        >>= updateRecord . set #shiftTypeId (unpackId shiftType.id)

calculationVersionFor :: (?modelContext :: ModelContext) => TimesheetEntry -> IO Text
calculationVersionFor entry = do
    reloaded <- fetch entry.id
    calculation <- maybe (fail "missing calculation") fetch reloaded.activePayCalculationId
    pure calculation.calculationVersion

calculationTotal :: (?modelContext :: ModelContext) => Id TimesheetPayCalculation -> IO Rational
calculationTotal calculationId =
    query @TimesheetPayEarningsComponent
        |> filterWhere (#timesheetPayCalculationId, unpackId calculationId)
        |> fetch
        |> fmap (sum . map (toRational . (.exactAmount)))

hasUpgradeReason :: Aeson.Value -> Bool
hasUpgradeReason = \case
    Aeson.Object payload -> KeyMap.lookup "upgradeReason" payload == Just (Aeson.String "xero_leave_accrual_activation")
    _ -> False

createPendingSubmission :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> IO XeroTimesheetSubmission
createPendingSubmission fixture = do
    run <- newRecord @XeroSubmissionRun
        |> set #venueId (unpackId fixture.venue.id)
        |> set #xeroConnectionId (unpackId fixture.connection.id)
        |> set #submittedByUserId (unpackId fixture.owner.id)
        |> set #payPeriodStart activationWeekStart
        |> set #payPeriodEnd (addDays 6 activationWeekStart)
        |> set #status XeroSubmissionRunStatusEnumPending
        |> createRecord
    newRecord @XeroTimesheetSubmission
        |> set #venueId (unpackId fixture.venue.id)
        |> set #xeroConnectionId (unpackId fixture.connection.id)
        |> set #xeroSubmissionRunId (unpackId run.id)
        |> set #staffId (unpackId fixture.staff.id)
        |> set #xeroEmployeeId ("employee-ready" :: Text)
        |> set #payPeriodStart activationWeekStart
        |> set #payPeriodEnd (addDays 6 activationWeekStart)
        |> set #idempotencyKey ("activation-test-pending" :: Text)
        |> set #status XeroTimesheetSubmissionStatusEnumPending
        |> createRecord
