module Test.TimesheetApprovalSpec where

import Application.Error.Types (appErrorCode)
import Application.Helper.Audit.Vocabulary (AuditEventType (TimesheetApprovedAudit),
                                            auditEventTypeText)
import Application.Fixture.PayrollFixtures (approveEntryWithVersions)
import Application.Helper.Pay (ensurePayVersionsForTimesheetApproval,
                               lockPayVersionsForApproval)
import Application.Helper.TimesheetPayLedger (backfillApprovedTimesheetPayCalculations)
import Application.TimesheetApproval
import Application.VenueTime.Model (decodeTimesheetTiming)
import Control.Concurrent (newEmptyMVar, putMVar, takeMVar)
import Control.Monad (void)
import Control.Concurrent.Async (concurrently, wait, withAsync)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Text as Text
import Data.Time.Calendar (addDays, fromGregorian)
import Data.Time.Clock (addUTCTime)
import Generated.Types
import IHP.ControllerPrelude
import IHP.ModelSupport (sqlQuery)
import IHP.Test.Mocking
import qualified System.Timeout as Timeout
import Test.Hspec
import Test.Support
import Test.Support.XeroTimesheet (PreviewFixture (..))
import qualified Test.XeroTimesheetReadinessSpec as Readiness
import qualified Test.XeroTimesheetReservationSpec as Reservation

tests :: Spec
tests = aroundAll withDatabaseTestContext $ describe "Timesheet approval engine" do
    it "refreshes one approval atomically, retains its prior ledger, and audits both calculation ids" $ withContext do
        withCleanDb do
            fixture <- Readiness.createReadyMappedFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- fetchFixtureEntry fixture
            expected <- expectedIdentity entry
            oldCalculationId <- maybe (expectationFailure "expected active calculation" >> fail "missing calculation") (pure . unpackId) entry.activePayCalculationId
            oldApprovedAt <- maybe (expectationFailure "expected approval timestamp" >> fail "missing approval timestamp") pure entry.approvedAt

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected

            refreshed <- either (\appError -> expectationFailure (Text.unpack (tshow appError)) >> fail "approval refresh failed") (pure . (.approvalEngineEntry)) result
            refreshed.activePayCalculationId `shouldSatisfy` maybe False ((/= oldCalculationId) . unpackId)
            refreshed.approvedByUserId `shouldBe` Just (unpackId fixture.owner.id)
            refreshed.approvedAt `shouldSatisfy` maybe False (> oldApprovedAt)
            query @TimesheetPayCalculation |> filterWhere (#timesheetEntryId, unpackId entry.id) |> fetchCount >>= (`shouldBe` 2)
            oldCalculation <- fetch (Id oldCalculationId :: Id TimesheetPayCalculation)
            oldCalculation.sealedAt `shouldSatisfy` isJust
            audit <- query @AuditEvent
                |> filterWhere (#eventType, auditEventTypeText TimesheetApprovedAudit)
                |> orderByDesc #createdAt
                |> fetchOne
            newCalculationId <- maybe (expectationFailure "expected replacement calculation" >> fail "missing replacement") (pure . unpackId) refreshed.activePayCalculationId
            audit.payload `shouldSatisfy` payloadHasRefreshProvenance oldCalculationId newCalculationId
            auditCountAfterRefresh <- query @AuditEvent |> fetchCount
            let fabricatedOlderControl = expected { expectedActiveCalculationId = unpackId fixture.owner.id }
            staleResult <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id fabricatedOlderControl
            staleResult `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-control-stale") . appErrorCode) (const False)
            let fabricatedTimestampControl = expected { expectedApprovedAt = addUTCTime 1 expected.expectedApprovedAt }
            staleTimestampResult <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id fabricatedTimestampControl
            staleTimestampResult `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-control-stale") . appErrorCode) (const False)
            query @TimesheetPayCalculation |> filterWhere (#timesheetEntryId, unpackId entry.id) |> fetchCount >>= (`shouldBe` 2)
            query @AuditEvent |> fetchCount >>= (`shouldBe` auditCountAfterRefresh)

    it "re-approves as hospitality-award-v2 before its general Xero items exist" $ withContext do
        withCleanDb do
            -- ADR 0012: preparation creates the general items only after the
            -- refresh seals v2, then late-binds them by fixed key. Requiring
            -- sealed Xero routing here would trap every v1 entry.
            fixture <- Readiness.createReadinessFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- createLegacyV1Entry fixture (addDays 1 (fromGregorian 2026 4 27)) (\value -> value)
            expected <- expectedIdentity entry

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected

            refreshed <- either (\appError -> expectationFailure (Text.unpack (tshow appError)) >> fail "approval refresh failed") (pure . (.approvalEngineEntry)) result
            newCalculationId <- maybe (expectationFailure "expected replacement calculation" >> fail "missing replacement") pure refreshed.activePayCalculationId
            replacement <- fetch newCalculationId
            replacement.calculationVersion `shouldBe` "hospitality-award-v2"
            components <- query @TimesheetPayEarningsComponent |> filterWhere (#timesheetPayCalculationId, unpackId newCalculationId) |> fetch
            components `shouldSatisfy` all (isNothing . (.xeroEarningsRateId))

    it "preserves the exact pay total when a v1 weekday or weekend entry is re-approved as v2" $ withContext do
        withCleanDb do
            fixture <- Readiness.createReadinessFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            -- Tuesday, then Saturday: the Saturday splits into ordinary plus loading.
            forM_ [fromGregorian 2026 4 28, fromGregorian 2026 5 2] \workedOn -> do
                entry <- createLegacyV1Entry fixture workedOn (\value -> value)
                legacyId <- maybe (fail "missing legacy calculation") pure entry.activePayCalculationId
                legacyTotal <- calculationTotal legacyId
                expected <- expectedIdentity entry
                result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected
                refreshed <- either (\appError -> expectationFailure (Text.unpack (tshow appError)) >> fail "refresh failed") (pure . (.approvalEngineEntry)) result
                newId <- maybe (fail "missing replacement") pure refreshed.activePayCalculationId
                calculationTotal newId >>= (`shouldBe` legacyTotal)
                legacy <- fetch legacyId
                legacy.sealedAt `shouldSatisfy` isJust

    it "does not repeatedly re-approve a v2 entry whose general items are still missing" $ withContext do
        withCleanDb do
            -- Only the one-way v1 to v2 upgrade may skip sealed Xero routing.
            fixture <- Readiness.createReadinessFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- fetchFixtureEntry fixture
            current <- maybe (fail "missing calculation") fetch entry.activePayCalculationId
            current.calculationVersion `shouldBe` "hospitality-award-v2"
            expected <- expectedIdentity entry
            calculationCount <- query @TimesheetPayCalculation |> fetchCount

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected

            result `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-still-blocked") . appErrorCode) (const False)
            query @TimesheetPayCalculation |> fetchCount >>= (`shouldBe` calculationCount)

    it "pays the own level on re-approval when the shift type level is lower (cl 22.3)" $ withContext do
        withCleanDb do
            -- v1 paid the lower shift-type level; v2 pays the own level, so
            -- the total rises and preparation reports the change.
            fixture <- Readiness.createReadinessFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            lowerLevel <- query @AwardLevel |> filterWhere (#classificationFixedId, 243) |> fetchOne
            -- Fixture levels share rates; make Level 1 genuinely lower.
            lowerBaseRates <- query @AwardLevelBaseRate |> filterWhere (#awardLevelId, unpackId lowerLevel.id) |> fetch
            forM_ lowerBaseRates \rate -> rate |> set #hourlyRate (rate.hourlyRate - 2) |> updateRecord
            lowerPenaltyRates <- query @AwardLevelPenaltyRate |> filterWhere (#awardLevelId, unpackId lowerLevel.id) |> fetch
            forM_ lowerPenaltyRates \rate -> rate |> set #hourlyRate (rate.hourlyRate - 2) |> updateRecord
            template <- fetchFixtureEntry fixture
            shiftType <- fetch (Id template.shiftTypeId :: Id ShiftType)
            _ <- shiftType |> set #overrideAwardLevelId (Just lowerLevel.id) |> updateRecord
            entry <- createLegacyV1Entry fixture (fromGregorian 2026 4 28) (\value -> value)
            legacyId <- maybe (fail "missing legacy calculation") pure entry.activePayCalculationId
            legacyTotal <- calculationTotal legacyId
            expected <- expectedIdentity entry

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected

            refreshed <- either (\appError -> expectationFailure (Text.unpack (tshow appError)) >> fail "refresh failed") (pure . (.approvalEngineEntry)) result
            newId <- maybe (fail "missing replacement") pure refreshed.activePayCalculationId
            newTotal <- calculationTotal newId
            newTotal `shouldSatisfy` (> legacyTotal)

    it "rejects a stale control even when the prior approval is otherwise healthy" $ withContext do
        withCleanDb do
            fixture <- Readiness.createReadyMappedFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- fetchFixtureEntry fixture
            expected <- expectedIdentity entry
            let staleExpected = expected { expectedActiveCalculationId = unpackId fixture.owner.id }
            calculationCount <- query @TimesheetPayCalculation |> fetchCount

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id staleExpected

            result `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-control-stale") . appErrorCode) (const False)
            query @TimesheetPayCalculation |> fetchCount >>= (`shouldBe` calculationCount)

    it "returns a typed timeout after waiting five seconds for the Timesheet row lock" $ withContext do
        withCleanDb do
            fixture <- Readiness.createReadyMappedFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- fetchFixtureEntry fixture
            expected <- expectedIdentity entry
            locked <- newEmptyMVar
            release <- newEmptyMVar
            let holdLock = withTransaction do
                    (_ :: [Only UUID]) <- sqlQuery "SELECT id FROM timesheet_entries WHERE id = ? FOR UPDATE" (Only (unpackId entry.id))
                    putMVar locked ()
                    -- Bound the holder even if the application lock timeout regresses.
                    void (Timeout.timeout 6_000_000 (takeMVar release))
            withAsync holdLock \holder -> do
                takeMVar locked
                result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected
                result `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-refresh-lock-timed-out") . appErrorCode) (const False)
                putMVar release ()
                wait holder
            query @TimesheetPayCalculation |> filterWhere (#timesheetEntryId, unpackId entry.id) |> fetchCount >>= (`shouldBe` 1)

    it "blocks refresh only while a provider write is active" $ withContext do
        withCleanDb do
            fixture <- Reservation.reservationFixture
            entry <- maybe (expectationFailure "expected reservation source entry" >> fail "missing entry") pure (listToMaybe fixture.entries)
            expected <- expectedIdentity entry
            _ <- Reservation.reserve fixture [entry]
            calculationCount <- query @TimesheetPayCalculation |> fetchCount

            result <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected

            result `shouldSatisfy` either ((== "application.timesheet-approval.error.timesheet-approval/approval-provider-write-active") . appErrorCode) (const False)
            query @TimesheetPayCalculation |> fetchCount >>= (`shouldBe` calculationCount)
            submission <- query @XeroTimesheetSubmission |> fetchOne
            _ <- submission |> set #status XeroTimesheetSubmissionStatusEnumSubmitted |> updateRecord
            retry <- refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected
            retry `shouldSatisfy` either (const False) (const True)

    it "coalesces concurrent controls onto the first completed healthy replacement" $ withContext do
        withCleanDb do
            fixture <- Readiness.createReadyMappedFixture "weekly" (fromGregorian 2026 4 27) (fromGregorian 2026 5 3)
            entry <- fetchFixtureEntry fixture
            expected <- expectedIdentity entry

            (left, right) <- concurrently
                (refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected)
                (refreshProblemApproval fixture.owner.id fixture.venue.id entry.id expected)

            [left, right] `shouldSatisfy` all (either (const False) (const True))
            map (fmap (.approvalEngineChanged)) [left, right] `shouldMatchList` [Right True, Right False]
            query @TimesheetPayCalculation |> filterWhere (#timesheetEntryId, unpackId entry.id) |> fetchCount >>= (`shouldBe` 2)

fetchFixtureEntry :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> IO TimesheetEntry
fetchFixtureEntry fixture =
    query @TimesheetEntry
        |> filterWhere (#venueId, unpackId fixture.venue.id)
        |> filterWhere (#isApproved, True)
        |> fetchOne

expectedIdentity :: TimesheetEntry -> IO ExpectedApprovalIdentity
expectedIdentity entry = ExpectedApprovalIdentity
    <$> maybe (expectationFailure "expected active calculation" >> fail "missing calculation") (pure . unpackId) entry.activePayCalculationId
    <*> maybe (expectationFailure "expected approval timestamp" >> fail "missing timestamp") pure entry.approvedAt

payloadHasRefreshProvenance :: UUID -> UUID -> Aeson.Value -> Bool
payloadHasRefreshProvenance oldCalculationId newCalculationId (Aeson.Object object) =
    KeyMap.lookup "source" object == Just (Aeson.String "xero_preparation_refresh")
        && KeyMap.lookup "priorCalculationId" object == Just (Aeson.toJSON oldCalculationId)
        && KeyMap.lookup "newCalculationId" object == Just (Aeson.toJSON newCalculationId)
payloadHasRefreshProvenance _ _ _ = False

-- | Seal a genuine hospitality-award-v1 ledger, as production approvals made
-- before ADR 0012 did, through the historical backfill path.
createLegacyV1Entry :: (?modelContext :: ModelContext) => Readiness.ReadinessFixture -> Day -> (TimesheetEntry -> TimesheetEntry) -> IO TimesheetEntry
createLegacyV1Entry fixture workedOn adjust = do
    template <- fetchFixtureEntry fixture
    now <- getCurrentTime
    draft <- createTimesheetEntryRecord fixture.venue fixture.staff workedOn
        >>= updateRecord . adjust . set #shiftTypeId template.shiftTypeId
    timing <- either (\reason -> expectationFailure (cs (tshow reason)) >> fail "invalid test timing") pure (decodeTimesheetTiming draft)
    (staffVersion, shiftVersion) <- ensurePayVersionsForTimesheetApproval fixture.owner.id timing draft
    lockPayVersionsForApproval fixture.owner.id now staffVersion shiftVersion
    _ <- withLegacyPayBackfillFixture do
        draft |> approveEntryWithVersions staffVersion shiftVersion fixture.owner now |> updateRecord
    Right 1 <- backfillApprovedTimesheetPayCalculations
    entry <- fetch draft.id
    legacy <- maybe (expectationFailure "expected backfilled calculation" >> fail "missing") fetch entry.activePayCalculationId
    legacy.calculationVersion `shouldBe` "hospitality-award-v1"
    pure entry

calculationTotal :: (?modelContext :: ModelContext) => Id TimesheetPayCalculation -> IO Rational
calculationTotal calculationId =
    query @TimesheetPayEarningsComponent
        |> filterWhere (#timesheetPayCalculationId, unpackId calculationId)
        |> fetch
        |> fmap (sum . map (toRational . (.exactAmount)))
