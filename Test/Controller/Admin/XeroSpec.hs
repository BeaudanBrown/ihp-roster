module Test.Controller.Admin.XeroSpec where

import Application.Async.Queue (EnqueueAppJobResult (EnqueuedAppJob))
import qualified Application.Fixture as Fixture
import Application.Fixture.PayrollFixtures (approveEntryWithVersions,
                                            createAndApproveEntry)
import qualified Application.Helper.FrontendContract.Surface.Admin.Live as AdminLive
import Application.Helper.FrontendContract.Surface.Admin.Resource
import Application.Helper.LiveUpdate
import Application.Helper.Pay (ensurePayVersionsForTimesheetApproval,
                               lockPayVersionsForApproval)
import Application.Helper.RosterGroups (createVenueRosterGroupWithDefaults,
                                        fetchActiveRosterGroupSlotNames)
import Application.Helper.SurfaceResource
import Application.Helper.TimesheetPayLedger (backfillApprovedTimesheetPayCalculations)
import Application.Helper.TimesheetSelection (TimesheetSelectionIdentity (..),
                                              encodeTimesheetSelectionIdentity,
                                              timesheetSelectionIdentity)
import Application.Helper.Xero
import qualified Application.Helper.Xero as Xero
import Application.Helper.XeroAdminTypes (XeroLocalEarningsBucket (..))
import Application.Helper.XeroTimesheetReadiness (readinessBlockerCodes,
                                                  validateXeroTimesheetReadiness)
import Application.PayAssignment
import Application.VenueTime.Model (decodeTimesheetTiming)
import Application.Xero.Connection (refreshXeroConnectionAccess)
import Application.Xero.Keepalive (XeroKeepaliveSweepSummary (..),
                                   enqueueDueXeroMaintenanceJobsAt)
import Application.Xero.ReferenceSyncJob
import Application.Xero.ReferenceSyncRequest
import Application.Xero.Timesheets.ApprovalRecovery (recoverPreparationApprovals)
import Application.Xero.Timesheets.Prepare (loadXeroTimesheetPreparationView)
import Config
import qualified Control.Exception as Exception
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as AesonKey
import qualified Data.Aeson.KeyMap as AesonKeyMap
import qualified Data.Aeson.Types as AesonTypes
import qualified Data.ByteString.Lazy.Char8 as LByteString
import Data.Either (isRight)
import qualified Data.IORef as IORef
import qualified Data.List as List
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Time.Calendar (addDays, fromGregorian)
import Data.Time.Clock (NominalDiffTime, addUTCTime, diffUTCTime,
                        getCurrentTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Data.Time.LocalTime (TimeOfDay (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.FrameworkConfig
import IHP.HaskellSupport
import IHP.Hspec
import IHP.Prelude
import IHP.Test.Mocking
import Network.HTTP.Types.Status
import Network.Wai (Response, responseHeaders)
import Test.Hspec
import Test.Support
import Test.Support.SurfaceContract (liveFragmentResponseShouldRenderTarget)
import Test.Support.XeroAdmin
import qualified Test.Support.XeroTimesheet as Preview
import qualified Test.XeroMock as XeroMock
import Web.Admin.FrontendSurface (adminXeroShellFragment,
                                  adminXeroStaffMappingsWaitFragment)
import Web.Admin.Xero.Mutations (xeroConnectionTouchedResources,
                                 xeroPayItemsTouchedResources,
                                 xeroReferenceSyncTouchedResources)
import Web.Controller.Admin ()
import Web.FrontController ()
import Web.Routes
import Web.Types

continueSelectedShifts :: ContextParameters WebApplication => Id XeroTimesheetPreparationRun -> IO Response
continueSelectedShifts runId = do
    run <- fetch runId
    let Aeson.Success identities = Aeson.fromJSON (fromMaybe Aeson.Null run.selectedEntriesJson) :: Aeson.Result [TimesheetSelectionIdentity]
    callActionWithParams (SaveXeroShiftSelectionAction runId)
        ([("selectionRunUpdatedAt", cs (tshow run.updatedAt))]
            <> map (\identity -> ("selectedTimesheetEntries", cs (encodeTimesheetSelectionIdentity identity))) identities)

submitSelectedShifts :: ContextParameters WebApplication => Id XeroTimesheetPreparationRun -> IO Response
submitSelectedShifts runId = do
    run <- fetch runId
    let Aeson.Success identities = Aeson.fromJSON (fromMaybe Aeson.Null run.selectedEntriesJson) :: Aeson.Result [TimesheetSelectionIdentity]
    callActionWithParams (SubmitXeroShiftSelectionAction runId)
        ([("selectionRunUpdatedAt", cs (tshow run.updatedAt))]
            <> map (\identity -> ("selectedTimesheetEntries", cs (encodeTimesheetSelectionIdentity identity))) identities)

assertEveryDialogSubmitUsesLoading :: Response -> IO ()
assertEveryDialogSubmitUsesLoading response = do
    html <- cs . LByteString.unpack <$> responseBody response
    let submitCount = Text.count "type=\"submit\"" html
        loadingCount = Text.count "data-bepis-dialog-submit=\"true\"" html
    submitCount `shouldSatisfy` (> 0)
    loadingCount `shouldBe` submitCount

withFastXeroReferenceSyncRuntime :: ActionWith () -> IO ()
withFastXeroReferenceSyncRuntime action =
    withXeroReferenceSyncRuntimeForTest
        XeroReferenceSyncRuntime
            { currentReferenceSyncTime = getCurrentTime
            , sleepForReferenceSyncMicros = const (pure ())
            , referenceSyncJitterSeconds = pure 0
            }
        (withInlineXeroReferenceSyncRequestsForTest (action ()))

-- Observe real provider publication independently of the dialog-local result.
fetchPassivePublicationState :: (?modelContext :: ModelContext) => IO ([LiveInvalidationEvent], [LiveInvalidationEventResource], [LiveResourceVersion])
fetchPassivePublicationState =
    (,,) <$> (query @LiveInvalidationEvent |> orderByAsc #sequenceNumber |> fetch)
         <*> (query @LiveInvalidationEventResource |> orderByAsc #eventId |> orderByAsc #resourceKey |> fetch)
         <*> (query @LiveResourceVersion |> orderByAsc #resourceKey |> fetch)

assertOnlyConnectionRefreshPublication :: (?modelContext :: ModelContext) => UUID -> IO ()
assertOnlyConnectionRefreshPublication venueId = do
    (events, resources, versions) <- fetchPassivePublicationState
    map (.source) events `shouldBe` ["xero.connection.token_refresh"]
    let key = "xero-connection:{\"venueId\":\"" <> tshow venueId <> "\"}"
        payload = Aeson.object
            [ "version" Aeson..= (1 :: Int)
            , "resource" Aeson..= ("xero-connection" :: Text)
            , "fields" Aeson..= Aeson.object ["venueId" Aeson..= venueId]
            ]
    map (\resource -> (resource.resourceKey, resource.resourcePayload)) resources `shouldBe` [(key, payload)]
    map (.eventId) resources `shouldBe` map (unpackId . (.id)) events
    map (\version -> (unpackId version.resourceKey, version.resourcePayload)) versions `shouldBe` [(key, payload)]
    map (.latestEventId) versions `shouldBe` map (unpackId . (.id)) events
    map (.latestEventSequence) versions `shouldBe` map (.sequenceNumber) events

tests :: Spec
tests = aroundAll withFastXeroReferenceSyncRuntime $ aroundAll withDatabaseTestContext do
    describe "AdminController Xero" do
        it "shows the Xero page as not connected" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Admin Venue"
                admin <- createUserRecord "xero-admin-page@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner

                adminResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction AdminAction

                adminResponse `responseStatusShouldBe` status200
                adminResponse `responseBodyShouldContain` "href=\"/Xero\""
                adminResponse `responseBodyShouldNotContain` "id=\"admin-xero-fragment\""

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction XeroAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Xero"
                response `responseBodyShouldContain` "not connected"
                response `responseBodyShouldContain` "Connect Xero"
                response `responseBodyShouldContain` "id=\"admin-xero-fragment\""
                response `responseBodyShouldContain` "admin-xero"
                response `responseBodyShouldContain` "Connection status"
                response `responseBodyShouldNotContain` "Status:"
                response `responseBodyShouldNotContain` "app-accordion-section-header"
                response `responseBodyShouldNotContain` "Staff mappings"
                response `responseBodyShouldNotContain` "Draft timesheet submission"
                response `responseBodyShouldNotContain` "id=\"xero-timesheets-data\""

                fragmentResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction ShowadminXeroShellLiveFragmentAction
                fragmentResponse `responseStatusShouldBe` status200
                fragmentResponse `responseBodyShouldContain` "id=\"admin-xero-fragment\""
                fragmentResponse `responseBodyShouldContain` "not connected"
                fragmentResponse `responseBodyShouldNotContain` "Staff mappings"
                fragmentResponse `responseBodyShouldNotContain` "Draft timesheet submission"
                fragmentResponse `responseBodyShouldNotContain` "id=\"xero-timesheets-data\""
                fragmentResponse `responseBodyShouldNotContain` "id=\"app\""

        it "loads the connected Xero shell without materializing disconnected panel data" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Shell Read Boundary Venue"
                owner <- createUserRecord "xero-shell-read-boundary@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                _ <- createXeroConnectionRecord venue owner "xero-shell-read-boundary-tenant"

                response <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction XeroAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Upload timesheets"
                response `responseBodyShouldContain` "Staff mappings"
                response `responseBodyShouldContain` "Import pay items"
                response `responseBodyShouldNotContain` "Sync Xero data"
                response `responseBodyShouldNotContain` "hx-post=\"/SyncXeroPayrollReferenceData\""
                response `responseBodyShouldNotContain` "data-bepis-surface-action=\"sync-xero-payroll-reference-data\""
                response `responseBodyShouldNotContain` "hx-trigger=\"load\""
                response `responseBodyShouldNotContain` "xero-staff-mappings-data"
                response `responseBodyShouldNotContain` "xero-pay-items-data"
                response `responseBodyShouldNotContain` "xero-timesheets-data"
                mappingCount <- query @XeroStaffMapping |> fetchCount
                payItemRequirementCount <- query @XeroPayItemRequirementRecord |> fetchCount
                mappingCount `shouldBe` 0
                payItemRequirementCount `shouldBe` 0

        it "rejects owner manual reference refresh requests" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Owner Refresh Block Venue"
                owner <- createUserRecord "xero-owner-refresh-block@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                _ <- createSyncableXeroConnection venue owner

                response <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                jobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                jobCount `shouldBe` 0

        it "shows sanitized reference-sync diagnostics and coalescing refresh only to founders" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Founder Diagnostics Venue"
                founder <- createUserRecordWithPlatformRole "xero-founder-diagnostics@example.com" "staff" (Just SuperAdmin) True
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue founder >>= \record ->
                    record |> set #lastSyncAt (Just (addUTCTime (negate (2 * 24 * 60 * 60)) now)) |> updateRecord
                EnqueuedAppJob job <- enqueueXeroReferenceSyncJob Nothing connection
                _ <- job
                    |> set #status JobStatusFailed
                    |> set #progress (Aeson.object ["phase" Aeson..= ("accounts" :: Text), "completedPayItemsPage" Aeson..= (7 :: Int)])
                    |> set #lastError (Just "unsafe provider body token=secret")
                    |> updateRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    callAction XeroAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Reference sync diagnostics"
                response `responseBodyShouldContain` "Last successful reference sync"
                response `responseBodyShouldContain` "Stopped"
                response `responseBodyShouldContain` "Fetching Xero accounts"
                response `responseBodyShouldContain` "Completed earnings-rate page 7"
                response `responseBodyShouldContain` "Xero reference sync stopped after the accounts phase failed."
                response `responseBodyShouldNotContain` "token=secret"
                response `responseBodyShouldContain` "Sync Xero data"
                response `responseBodyShouldContain` "hx-post=\"/SyncXeroPayrollReferenceData\""

                withQueuedXeroReferenceSyncRequestsForTest do
                    firstRefresh <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction SyncXeroPayrollReferenceDataAction
                    secondRefresh <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction SyncXeroPayrollReferenceDataAction
                    firstRefresh `responseStatusShouldBe` status200
                    secondRefresh `responseStatusShouldBe` status200
                activeJobCount <-
                    query @AppJob
                        |> filterWhere (#jobKind, xeroReferenceSyncJobKind)
                        |> filterWhereIn (#status, [JobStatusNotStarted, JobStatusRunning, JobStatusRetry])
                        |> fetchCount
                activeJobCount `shouldBe` 1

        it "refetches the Xero shell as its replaceable fragment root without a nested surface mount" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Shell Fragment Root Venue"
                founder <- createUserRecordWithPlatformRole "xero-shell-fragment-root@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue founder VenueOwner
                _ <- createSyncableXeroConnection venue founder

                -- The live runtime replaces #admin-xero-fragment with this body.
                -- A body that re-wraps it in a new surface mount nests a second
                -- admin-xero mount inside the first, after which reference-sync
                -- invalidations target the outer (stale) owner and the status
                -- panel stops updating until a full page reload.
                response <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction ShowadminXeroShellLiveFragmentAction
                liveFragmentResponseShouldRenderTarget response adminXeroShellFragment
                response `responseBodyShouldContain` "id=\"admin-xero-reference-sync-fragment\""
                response `responseBodyShouldNotContain` "data-bepis-surface-config"

        it "serves canonical reference-sync state through an owner-scoped read-only fragment" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Reference Sync Fragment Venue"
                founder <- createUserRecordWithPlatformRole "xero-reference-fragment@example.com" "staff" (Just SuperAdmin) True
                connection <- createSyncableXeroConnection venue founder
                EnqueuedAppJob job <- enqueueXeroReferenceSyncJob Nothing connection
                _ <- job
                    |> set #status JobStatusRunning
                    |> set #progress (Aeson.object ["phase" Aeson..= ("pay_items" :: Text), "completedPayItemsPage" Aeson..= (3 :: Int)])
                    |> updateRecord
                otherVenue <- createVenueWithConfig "Other Xero Reference Sync Fragment Venue"
                otherConnection <- createSyncableXeroConnection otherVenue founder
                EnqueuedAppJob otherJob <- enqueueXeroReferenceSyncJob Nothing otherConnection
                _ <- otherJob
                    |> set #status JobStatusRunning
                    |> set #progress (Aeson.object ["phase" Aeson..= ("accounts" :: Text)])
                    |> updateRecord
                jobCountBeforeObservation <- query @AppJob |> fetchCount

                response <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    callAction ShowadminXeroReferenceSyncLiveFragmentAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "id=\"admin-xero-reference-sync-fragment\""
                response `responseBodyShouldContain` "Reference sync diagnostics"
                response `responseBodyShouldContain` "Running"
                response `responseBodyShouldContain` "Completed earnings-rate page 3"
                response `responseBodyShouldNotContain` "Fetching Xero accounts"
                response `responseBodyShouldNotContain` "Upload timesheets"
                query @AppJob |> fetchCount >>= (`shouldBe` jobCountBeforeObservation)

                owner <- createUserRecord "xero-reference-fragment-owner@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                ownerResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction ShowadminXeroReferenceSyncLiveFragmentAction
                ownerResponse `responseStatusShouldBe` status200
                ownerResponse `responseBodyShouldContain` "id=\"admin-xero-reference-sync-fragment\""
                ownerResponse `responseBodyShouldNotContain` "Reference sync diagnostics"

                manager <- createUserRecord "xero-reference-fragment-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                managerResponse <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callAction ShowadminXeroReferenceSyncLiveFragmentAction
                managerResponse `responseStatusShouldBe` status302

        it "opens pay-item import from a fresh local snapshot without calling Xero" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Trusted Import Venue"
                owner <- createUserRecord "xero-trusted-import@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record |> set #lastSyncAt (Just now) |> updateRecord
                rate <- createXeroEarningsRateRecord connection "Trusted Ordinary Hours" "trusted-rate"
                _ <- rate
                    |> set #rawPayload
                        ( Aeson.object
                            [ "EarningsRateID" Aeson..= ("trusted-rate" :: Text)
                            , "Name" Aeson..= ("Trusted Ordinary Hours" :: Text)
                            , "EarningsType" Aeson..= ("ORDINARYTIMEEARNINGS" :: Text)
                            , "RateType" Aeson..= ("RATEPERUNIT" :: Text)
                            , "AccountCode" Aeson..= ("477" :: Text)
                            , "TypeOfUnits" Aeson..= ("Hours" :: Text)
                            , "RatePerUnit" Aeson..= (30 :: Scientific)
                            , "IsActive" Aeson..= True
                            ]
                        )
                    |> updateRecord

                response <- withXeroConfigForTest (Left "Xero must not be called for a fresh snapshot") do
                    withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroPayItemImportAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Trusted Ordinary Hours"
                response `responseBodyShouldNotContain` "Xero must not be called"
                appJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                appJobCount `shouldBe` 0

                importResponse <- withXeroConfigForTest (Left "Xero must not be called while importing a trusted local candidate") do
                    withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams ImportXeroPayItemsAction [("xeroEarningsRateId", "trusted-rate")]
                importResponse `responseBodyShouldContain` "Imported 1 Xero pay item"
                [importedItem] <- query @XeroImportedPayItem |> fetch
                importedItem.xeroEarningsRateId `shouldBe` "trusted-rate"

        it "rejects importing a provider-unavailable earnings rate from a stale form" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Unavailable Import Venue"
                owner <- createUserRecord "xero-unavailable-import@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record |> set #lastSyncAt (Just now) |> updateRecord
                rate <- createXeroEarningsRateRecord connection "Removed Ordinary Hours" "removed-rate"
                _ <- rate
                    |> set #providerAvailable False
                    |> set #providerUnavailableAt (Just now)
                    |> updateRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams ImportXeroPayItemsAction [("xeroEarningsRateId", "removed-rate")]

                response `responseBodyShouldContain` "no longer available"
                importedCount <- query @XeroImportedPayItem |> fetchCount
                importedCount `shouldBe` 0

        it "queues stale pay-item import refresh, shows honest progress, and resumes from the snapshot" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Waiting Import Venue"
                owner <- createUserRecord "xero-waiting-import@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record |> set #lastSyncAt (Just (addUTCTime (negate (8 * 24 * 60 * 60)) now)) |> updateRecord

                waitingResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroPayItemImportAction

                waitingResponse `responseStatusShouldBe` status200
                waitingResponse `responseBodyShouldContain` "id=\"admin-xero-pay-item-import-wait-fragment\""
                waitingResponse `responseBodyShouldContain` "Refreshing Xero reference data"
                waitingResponse `responseBodyShouldContain` "Queued"
                waitingResponse `responseBodyShouldNotContain` "hx-trigger=\"load delay:1s\""
                [job] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                _ <- job
                    |> set #status JobStatusRunning
                    |> set #progress (Aeson.object ["phase" Aeson..= ("pay_items" :: Text), "completedPayItemsPage" Aeson..= (3 :: Int)])
                    |> updateRecord

                forM_ [1 .. 2 :: Int] \_ -> do
                    progressResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction ShowadminXeroPayItemImportWaitLiveFragmentAction
                    progressResponse `responseBodyShouldContain` "Fetching Xero earnings rates"
                    progressResponse `responseBodyShouldContain` "Completed page 3"
                joinedJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                joinedJobCount `shouldBe` 1

                trustedConnection <- connection |> set #lastSyncAt (Just now) |> updateRecord
                rate <- createXeroEarningsRateRecord trustedConnection "Resumed Ordinary Hours" "resumed-rate"
                _ <- rate
                    |> set #rawPayload
                        ( Aeson.object
                            [ "EarningsRateID" Aeson..= ("resumed-rate" :: Text)
                            , "Name" Aeson..= ("Resumed Ordinary Hours" :: Text)
                            , "EarningsType" Aeson..= ("ORDINARYTIMEEARNINGS" :: Text)
                            , "RateType" Aeson..= ("RATEPERUNIT" :: Text)
                            , "TypeOfUnits" Aeson..= ("Hours" :: Text)
                            , "RatePerUnit" Aeson..= (31 :: Scientific)
                            , "IsActive" Aeson..= True
                            ]
                        )
                    |> updateRecord
                resumedResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction ShowadminXeroPayItemImportWaitLiveFragmentAction
                resumedResponse `responseBodyShouldContain` "id=\"admin-xero-pay-item-import-wait-fragment\""
                resumedResponse `responseBodyShouldContain` "Resumed Ordinary Hours"

        it "renders pay-item import retry and sanitized failure through read-only live fragments" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Import Retry Venue"
                owner <- createUserRecord "xero-import-retry@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record |> set #lastSyncAt (Just (addUTCTime (negate (8 * 24 * 60 * 60)) now)) |> updateRecord
                EnqueuedAppJob job <- enqueueXeroReferenceSyncJob Nothing connection
                _ <- job |> set #status JobStatusRetry |> set #runAt (addUTCTime 60 now) |> updateRecord

                retryResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction ShowadminXeroPayItemImportWaitLiveFragmentAction
                retryResponse `responseBodyShouldContain` "Retry scheduled for"
                retryResponse `responseBodyShouldContain` "admin-xero-pay-item-import-wait-fragment"
                retryResponse `responseBodyShouldNotContain` "load delay:1s"

                _ <- job |> set #status JobStatusFailed |> set #lastError (Just "unsafe provider response") |> updateRecord
                failureResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction ShowadminXeroPayItemImportWaitLiveFragmentAction
                failureResponse `responseBodyShouldContain` "Open Import pay items again to retry"
                failureResponse `responseBodyShouldNotContain` "unsafe provider response"
                query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount >>= (`shouldBe` 1)

                manager <- createUserRecord "xero-import-wait-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                managerResponse <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callAction ShowadminXeroPayItemImportWaitLiveFragmentAction
                managerResponse `responseStatusShouldBe` status302

        it "lets owners retry exhausted preparation and coalesces import into the same delayed refresh" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Exhausted Trust Venue"
                owner <- createUserRecord "xero-exhausted-trust@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record |> set #lastSyncAt (Just (addUTCTime (negate (8 * 24 * 60 * 60)) now)) |> updateRecord
                EnqueuedAppJob job <- enqueueXeroReferenceSyncJob Nothing connection
                _ <- job
                    |> set #status JobStatusFailed
                    |> set #lastError (Just "Xero payroll_settings sync failed: provider request returned status 503.")
                    |> updateRecord

                importResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroPayItemImportAction
                preparationResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroTimesheetPreparationAction

                importResponse `responseBodyShouldContain` "Retry scheduled for"
                preparationResponse `responseBodyShouldContain` "Retry scheduled for"
                importResponse `responseBodyShouldNotContain` "provider request returned"
                preparationResponse `responseBodyShouldNotContain` "provider request returned"
                query @AppJob |> filterWhere (#status, JobStatusNotStarted) |> fetchCount >>= (`shouldBe` 1)
                query @AppJob |> filterWhere (#status, JobStatusFailed) |> fetchCount >>= (`shouldBe` 1)
                query @XeroTimesheetPreparationRun |> fetchCount >>= (`shouldBe` 0)

        it "prioritizes reconnect over stale support guidance" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Reconnect Trust Venue"
                owner <- createUserRecord "xero-reconnect-trust@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                now <- getCurrentTime
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record
                        |> set #lastSyncAt (Just (addUTCTime (negate (8 * 24 * 60 * 60)) now))
                        |> set #connectionStatus ("reauthorization_required" :: Text)
                        |> updateRecord
                EnqueuedAppJob job <- enqueueXeroReferenceSyncJob Nothing connection
                _ <- job |> set #status JobStatusFailed |> set #lastError (Just "safe terminal failure") |> updateRecord

                importResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroPayItemImportAction
                preparationResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroTimesheetPreparationAction

                importResponse `responseBodyShouldContain` "Reconnect Xero before importing pay items"
                preparationResponse `responseBodyShouldContain` "Reconnect Xero before preparing draft timesheets"
                importResponse `responseBodyShouldNotContain` "Contact support"
                preparationResponse `responseBodyShouldNotContain` "Contact support"

        it "refreshes and manages all eligible linked staff without creating a preparation run" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Standalone Staff Mappings Venue"
                owner <- createUserRecord "xero-standalone-mappings-owner@example.com" "staff" True
                eligibleUser <- createUserRecord "xero-standalone-mappings-eligible@example.com" "staff" True
                inactiveUser <- createUserRecord "xero-standalone-mappings-inactive@example.com" "staff" True
                archivedUser <- createUserRecord "xero-standalone-mappings-archived@example.com" "staff" True
                manager <- createUserRecord "xero-standalone-mappings-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                _ <- createVenueMembershipRecord venue eligibleUser Worker
                _ <- createVenueMembershipRecord venue inactiveUser Worker
                _ <- createVenueMembershipRecord venue archivedUser Worker
                _ <- createVenueMembershipRecord venue manager Manager
                eligibleStaff <- createStaffRecord venue (Just eligibleUser) "Eligible" "Worker"
                _ <- createStaffRecord venue Nothing "Trial" "Worker"
                _ <- createStaffRecord venue (Just inactiveUser) "Inactive" "Worker" >>= updateRecord . set #isActive False
                now <- getCurrentTime
                _ <-
                    createStaffRecord venue (Just archivedUser) "Archived" "Worker"
                        >>= updateRecord . set #isActive False . set #archivedAt (Just now)
                connection <- createSyncableXeroConnection venue owner
                let employee =
                        XeroEmployeeRef
                            "standalone-employee"
                            "Xero Eligible Worker"
                            (Just "xero-eligible@example.com")
                            (Just "ACTIVE")
                            (Aeson.object ["EmployeeID" Aeson..= ("standalone-employee" :: Text)])
                    tokenResponse = XeroTokenResponse "staff-access-token" "staff-refresh-token" 1800 (Just requiredXeroScopesText)
                    client = referenceSyncXeroClient tokenResponse [employee] [] []

                waitingResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroStaffMappingsAction

                waitingResponse `responseStatusShouldBe` status200
                waitingResponse `responseBodyShouldContain` "Refreshing Xero staff"
                [job] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        performXeroReferenceSyncJob job
                dialogResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ShowadminXeroStaffMappingsWaitLiveFragmentAction job.id)

                dialogResponse `responseStatusShouldBe` status200
                dialogResponse `responseBodyShouldContain` "Eligible Worker"
                dialogResponse `responseBodyShouldContain` "Xero Eligible Worker"
                dialogResponse `responseBodyShouldContain` "Unmapped"
                dialogResponse `responseBodyShouldNotContain` "Trial Worker"
                dialogResponse `responseBodyShouldNotContain` "Inactive Worker"
                dialogResponse `responseBodyShouldNotContain` "Archived Worker"
                dialogResponse `responseBodyShouldContain` ">Close<"
                query @XeroTimesheetPreparationRun |> fetchCount >>= (`shouldBe` 0)
                query @XeroTimesheetPreparationDecision |> fetchCount >>= (`shouldBe` 0)

                mappingResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams ApplyXeroStaffMappingAction
                            [ ("staffId", idToParam eligibleStaff.id)
                            , ("xeroEmployeeSelection", "standalone-employee")
                            ]

                mappingResponse `responseStatusShouldBe` status200
                mappingResponse `responseBodyShouldContain` "Verified"
                mapping <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId eligibleStaff.id) |> fetchOne
                mapping.mappingStatus `shouldBe` XeroStaffMappingStatusEnumVerified
                mapping.xeroEmployeeId `shouldBe` Just "standalone-employee"

                unmapResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams ApplyXeroStaffMappingAction
                            [ ("staffId", idToParam eligibleStaff.id)
                            , ("xeroEmployeeSelection", "unmapped")
                            ]
                unmapResponse `responseBodyShouldContain` "Unmapped"
                unmapped <- fetch mapping.id
                unmapped.mappingStatus `shouldBe` XeroStaffMappingStatusEnumUnmapped
                unmapped.xeroEmployeeId `shouldBe` Nothing
                query @XeroTimesheetPreparationRun |> fetchCount >>= (`shouldBe` 0)
                query @XeroTimesheetPreparationDecision |> fetchCount >>= (`shouldBe` 0)

                managerResponse <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callAction OpenXeroStaffMappingsAction
                managerResponse `responseStatusShouldBe` status302
                refreshedConnection <- fetch connection.id
                refreshedConnection.lastSyncAt `shouldBe` Nothing

        it "keeps the Staff mappings wait fragment root on live refetch while waiting and once ready" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Staff Mapping Fragment Root Venue"
                owner <- createUserRecord "xero-staff-mapping-fragment-root@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner
                EnqueuedAppJob job <- enqueueXeroReferenceSyncCategories (Just owner.id) connection (Set.singleton XeroStaff)
                let waitFragment = adminXeroStaffMappingsWaitFragment job.id

                -- The live runtime replaces the mounted fragment root with this
                -- response. A response without that root (or wrapped in a new
                -- surface mount) orphans the fragment, so the completion
                -- invalidation can never swap in the mapping table.
                waitingResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ShowadminXeroStaffMappingsWaitLiveFragmentAction job.id)
                waitingResponse `responseBodyShouldContain` "Refreshing Xero staff"
                liveFragmentResponseShouldRenderTarget waitingResponse waitFragment
                waitingResponse `responseBodyShouldNotContain` "data-bepis-surface-config"

                now <- getCurrentTime
                _ <- newRecord @XeroReferenceSyncCategoryState
                    |> set #venueId (unpackId venue.id)
                    |> set #xeroConnectionId (unpackId connection.id)
                    |> set #category XeroStaff
                    |> set #lastSuccessAt (addUTCTime 1 now)
                    |> createRecord
                readyResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ShowadminXeroStaffMappingsWaitLiveFragmentAction job.id)
                readyResponse `responseBodyShouldContain` "id=\"xero-staff-mappings\""
                liveFragmentResponseShouldRenderTarget readyResponse waitFragment

        it "closes the Staff mappings loading overlay and shows a safe toast after refresh failure" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Standalone Staff Mapping Failure Venue"
                owner <- createUserRecord "xero-standalone-mapping-failure@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner
                EnqueuedAppJob job <- enqueueXeroReferenceSyncCategories (Just owner.id) connection (Set.singleton XeroStaff)
                failedJob <-
                    job
                        |> set #status JobStatusFailed
                        |> set #lastError (Just "Xero staff sync failed: provider request could not be completed.")
                        |> updateRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ShowadminXeroStaffMappingsWaitLiveFragmentAction failedJob.id)

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "dialog-overlay-mount"
                response `responseBodyShouldContain` "hx-swap-oob=\"innerHTML\""
                response `responseBodyShouldContain` "Xero staff sync failed"
                response `responseBodyShouldNotContain` "Staff mappings</h"

        it "records touched resources for Xero connection mutations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Connection Touch Venue"

                Set.fromList (xeroConnectionTouchedResources venue.id)
                    `shouldBe` Set.fromList
                        [ xeroConnectionResource (unpackId venue.id)
                        , xeroReferenceSyncStateResource (unpackId venue.id)
                        ]

        it "records touched resources for Xero pay item mutations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Touched Venue"

                Set.fromList (xeroPayItemsTouchedResources venue.id)
                    `shouldBe` Set.fromList
                        [adminShiftTypesResource (unpackId venue.id)]

        it "records touched resources for Xero reference sync mutations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Reference Touch Venue"

                Set.fromList (xeroReferenceSyncTouchedResources venue.id)
                    `shouldBe` Set.fromList
                        [xeroReferenceSyncStateResource (unpackId venue.id)]

        it "decodes Xero payroll calendar dates from API date wrappers" $ withContext do
            let decoded =
                    Aeson.eitherDecode
                        (LByteString.pack "{\"PayrollCalendarID\":\"calendar-1\",\"Name\":\"Weekly\",\"StartDate\":\"/Date(1760313600000+0000)/\",\"PaymentDate\":\"\"}") ::
                        Either String XeroPayrollCalendarRef
            fmap xeroPayrollCalendarStartDate decoded `shouldBe` Right (Just (fromGregorian 2025 10 13))
            fmap xeroPayrollCalendarPaymentDate decoded `shouldBe` Right Nothing

        it "keeps missing Xero config local to the connect action" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Missing Config Venue"
                admin <- createUserRecord "xero-missing-config@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner

                response <- withXeroConfigForTest (Left "Xero test config missing") do
                    withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                        callAction StartXeroConnectionAction

                response `responseStatusShouldBe` status302
                stateCount <- query @XeroOauthState |> fetchCount
                stateCount `shouldBe` 0

        it "starts Xero OAuth by storing venue-scoped state and redirecting to Xero" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Start Venue"
                admin <- createUserRecord "xero-start@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                        callAction StartXeroConnectionAction

                response `responseStatusShouldBe` status302
                [oauthState] <- query @XeroOauthState |> fetch
                oauthState.venueId `shouldBe` unpackId venue.id
                oauthState.userId `shouldBe` unpackId admin.id
                oauthState.requestedScopes `shouldBe` requiredXeroScopesText
                oauthState.redirectUri `shouldBe` testXeroConfig.redirectUri
                oauthState.consumedAt `shouldBe` Nothing
                responseHeaders response `shouldSatisfy` any (\(name, value) ->
                    let location = cs value :: String
                     in name == "Location" && "login.xero.com" `List.isInfixOf` location && "state=" `List.isInfixOf` location
                    )

        it "rejects invalid, expired, and consumed Xero OAuth states" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Invalid State Venue"
                admin <- createUserRecord "xero-invalid-state@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                expiredState <- createTestXeroOauthState venue admin "expired-state" (-60) Nothing
                consumedAt <- getCurrentTime
                consumedState <- createTestXeroOauthState venue admin "consumed-state" 600 (Just consumedAt)

                invalidResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams XeroOAuthCallbackAction [("state", "missing-state"), ("code", "code")]
                expiredResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams XeroOAuthCallbackAction [("state", cs expiredState.stateToken), ("code", "code")]
                consumedResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams XeroOAuthCallbackAction [("state", cs consumedState.stateToken), ("code", "code")]

                invalidResponse `responseStatusShouldBe` status302
                expiredResponse `responseStatusShouldBe` status302
                consumedResponse `responseStatusShouldBe` status302
                connectionCount <- query @XeroConnection |> fetchCount
                connectionCount `shouldBe` 0

        it "handles Xero error callbacks without storing tokens" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Error Venue"
                admin <- createUserRecord "xero-error@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                oauthState <- createTestXeroOauthState venue admin "xero-error-state" 600 Nothing

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams XeroOAuthCallbackAction
                        [ ("state", cs oauthState.stateToken)
                        , ("error", "access_denied")
                        ]

                response `responseStatusShouldBe` status302
                connectionCount <- query @XeroConnection |> fetchCount
                connectionCount `shouldBe` 0
                updatedState <- fetch oauthState.id
                updatedState.consumedAt `shouldSatisfy` isJust

        it "stores encrypted token material and tenant metadata on successful Xero callback" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Success Venue"
                admin <- createUserRecord "xero-success@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                oauthState <- createTestXeroOauthState venue admin "xero-success-state" 600 Nothing
                let tokenResponse = XeroTokenResponse "raw-access-token" "raw-refresh-token" 1800 (Just requiredXeroScopesText)
                let tenant = XeroTenant "connection-123" "tenant-123" (Just "Demo Company")

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (successfulXeroClient tokenResponse [tenant]) do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            callActionWithParams XeroOAuthCallbackAction
                                [ ("state", cs oauthState.stateToken)
                                , ("code", "auth-code")
                                ]

                response `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders response) `shouldBe` Just "http://localhost/Xero"
                connection <- query @XeroConnection |> fetchOne
                connection.venueId `shouldBe` unpackId venue.id
                connection.tenantId `shouldBe` "tenant-123"
                connection.tenantName `shouldBe` Just "Demo Company"
                connection.xeroConnectionRemoteId `shouldBe` Just "connection-123"
                connection.connectionStatus `shouldBe` "active"
                connection.connectedByUserId `shouldBe` Just (unpackId admin.id)
                connection.encryptedRefreshToken `shouldNotBe` "raw-refresh-token"
                connection.encryptedAccessToken `shouldNotBe` Just "raw-access-token"
                decryptXeroToken testXeroConfig.tokenEncryptionKey connection.encryptedRefreshToken `shouldBe` Right "raw-refresh-token"
                fmap (decryptXeroToken testXeroConfig.tokenEncryptionKey) connection.encryptedAccessToken `shouldBe` Just (Right "raw-access-token")
                updatedState <- fetch oauthState.id
                updatedState.consumedAt `shouldSatisfy` isJust
                auditEvents <- query @AuditEvent |> filterWhere (#eventType, "xero_connection_completed" :: Text) |> fetch
                length auditEvents `shouldBe` 1
                [initialSyncJob] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                initialSyncJob.relatedId `shouldBe` Just (unpackId connection.id)
                initialSyncJob.requestedByUserId `shouldBe` Just (unpackId admin.id)
                initialSyncJob.status `shouldBe` JobStatusNotStarted
                sweepNow <- getCurrentTime
                sweepSummary <- enqueueDueXeroMaintenanceJobsAt sweepNow
                sweepSummary.referenceSyncDueConnectionCount `shouldBe` 1
                sweepSummary.referenceSyncEnqueuedJobCount `shouldBe` 0
                sweepSummary.referenceSyncExistingJobCount `shouldBe` 1

        it "reuses a cached Xero access token with sufficient remaining lifetime" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Cached Access Venue"
                admin <- createUserRecord "xero-cached-access@example.com" "staff" True
                connection <- createSyncableXeroConnection venue admin
                now <- getCurrentTime
                cachedConnection <-
                    connection
                        |> set #accessTokenExpiresAt (Just (addUTCTime 900 now))
                        |> updateRecord
                refreshCalls <- IORef.newIORef (0 :: Int)
                let tokenResponse = XeroTokenResponse "new-access-token" "new-refresh-token" 1800 (Just requiredXeroScopesText)
                    client =
                        (successfulXeroClient tokenResponse [])
                            { refreshXeroToken = \_ _ -> do
                                IORef.modifyIORef' refreshCalls (+ 1)
                                pure (Right tokenResponse)
                            }
                result <- withXeroClientForTest client (refreshXeroConnectionAccess testXeroConfig cachedConnection)

                fmap snd result `shouldBe` Right "existing-access-token"
                IORef.readIORef refreshCalls `shouldReturn` 0

        it "completes Xero OAuth callback through the strict localhost Xero mock" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Mock Callback Venue"
                admin <- createUserRecord "xero-mock-callback@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                oauthState <- createTestXeroOauthState venue admin "xero-mock-callback-state" 600 Nothing

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withAdminStrictXeroMock \urls -> do
                        withXeroRequestBaseUrlsForTest urls do
                            withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                                callActionWithParams XeroOAuthCallbackAction
                                    [ ("state", cs oauthState.stateToken)
                                    , ("code", "auth-code")
                                    ]

                response `responseStatusShouldBe` status302
                connection <- query @XeroConnection |> fetchOne
                connection.tenantId `shouldBe` XeroMock.testTenantId
                connection.tenantName `shouldBe` Just "Demo Company"
                connection.xeroConnectionRemoteId `shouldBe` Just XeroMock.testConnectionId
                connection.connectionStatus `shouldBe` "active"
                decryptXeroToken testXeroConfig.tokenEncryptionKey connection.encryptedRefreshToken `shouldBe` Right "refresh-token"
                fmap (decryptXeroToken testXeroConfig.tokenEncryptionKey) connection.encryptedAccessToken `shouldBe` Just (Right "access-token")
                updatedState <- fetch oauthState.id
                updatedState.consumedAt `shouldSatisfy` isJust

        it "disconnects an active Xero connection without hard deleting history" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Disconnect Venue"
                admin <- createUserRecord "xero-disconnect@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                staleConnection <- createSyncableXeroConnection venue admin >>= \record ->
                    record
                        |> set #connectionStatus "reauthorization_required"
                        |> set #lastError (Just "Earlier expired refresh token")
                        |> updateRecord
                connection <- createSyncableXeroConnection venue admin
                let tokenResponse = XeroTokenResponse "disconnect-access-token" "disconnect-refresh-token" 1800 (Just requiredXeroScopesText)

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (referenceSyncXeroClient tokenResponse [] [] []) do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            callAction DisconnectXeroConnectionAction

                response `responseStatusShouldBe` status302
                updatedConnection <- fetch connection.id
                updatedConnection.connectionStatus `shouldBe` "disconnected"
                updatedConnection.disconnectedByUserId `shouldBe` Just (unpackId admin.id)
                updatedConnection.disconnectedAt `shouldSatisfy` isJust
                updatedConnection.encryptedAccessToken `shouldBe` Nothing
                updatedConnection.xeroConnectionRemoteId `shouldBe` Just "connection-existing"
                updatedStaleConnection <- fetch staleConnection.id
                updatedStaleConnection.connectionStatus `shouldBe` "disconnected"
                updatedStaleConnection.lastError `shouldBe` Just "Superseded by local disconnect"
                connectionCount <- query @XeroConnection |> fetchCount
                connectionCount `shouldBe` 2
                currentConnectionCount <- query @XeroConnection |> filterWhereIn (#connectionStatus, ["active" :: Text, "reauthorization_required", "error"]) |> fetchCount
                currentConnectionCount `shouldBe` 0
                [auditEvent] <- query @AuditEvent |> filterWhere (#eventType, "xero_connection_disconnected" :: Text) |> fetch
                let remoteDisconnect = AesonTypes.parseMaybe (Aeson.withObject "payload" (Aeson..: "remoteDisconnect")) auditEvent.payload
                remoteDisconnect `shouldBe` Just ("succeeded" :: Text)

        it "uses effective owner authority with actual founder attribution for Xero mutations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Impersonated Owner Venue"
                founder <- createUserRecordWithPlatformRole "xero-impersonated-founder@example.com" "staff" (Just SuperAdmin) True
                owner <- createUserRecord "xero-impersonated-owner@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                _ <- createStaffRecord venue (Just owner) "Xero" "Owner"
                connection <- createSyncableXeroConnection venue owner
                let tokenResponse = XeroTokenResponse "impersonated-disconnect-access" "impersonated-disconnect-refresh" 1800 (Just requiredXeroScopesText)

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (referenceSyncXeroClient tokenResponse [] [] []) do
                        withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                            _ <- callActionWithParams
                                StartSupportImpersonationAction
                                [("userId", cs (inputValue owner.id))]
                            callAction DisconnectXeroConnectionAction

                response `responseStatusShouldBe` status302
                updatedConnection <- fetch connection.id
                updatedConnection.connectionStatus `shouldBe` "disconnected"
                updatedConnection.disconnectedByUserId `shouldBe` Just (unpackId founder.id)
                [auditEvent] <- query @AuditEvent |> filterWhere (#eventType, "xero_connection_disconnected" :: Text) |> fetch
                auditEvent.actorUserId `shouldBe` unpackId founder.id
                let requestContext = AesonTypes.parseMaybe (Aeson.withObject "payload" (Aeson..: "requestContext")) auditEvent.payload
                requestContext `shouldSatisfy` \case
                    Just (Aeson.Object fields) ->
                        AesonKeyMap.lookup "accessMode" fields == Just (Aeson.String "impersonation")
                            && AesonKeyMap.lookup "effectiveUserId" fields == Just (Aeson.toJSON owner.id)
                            && case AesonKeyMap.lookup "impersonationSessionId" fields of
                                Just (Aeson.String value) -> not (Text.null value)
                                _ -> False
                    _ -> False

        it "disconnects locally when the Xero refresh token has expired" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Expired Disconnect Venue"
                owner <- createUserRecord "xero-expired-disconnect@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record
                        |> set #xeroConnectionRemoteId Nothing
                        |> updateRecord

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (failingRefreshXeroClient "{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token not found\"}") do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            callAction DisconnectXeroConnectionAction

                response `responseStatusShouldBe` status302
                updatedConnection <- fetch connection.id
                updatedConnection.connectionStatus `shouldBe` "disconnected"
                updatedConnection.disconnectedByUserId `shouldBe` Just (unpackId owner.id)
                updatedConnection.disconnectedAt `shouldSatisfy` isJust
                updatedConnection.encryptedAccessToken `shouldBe` Nothing
                updatedConnection.xeroConnectionRemoteId `shouldBe` Nothing
                updatedConnection.lastError `shouldBe` Nothing
                [auditEvent] <- query @AuditEvent |> filterWhere (#eventType, "xero_connection_disconnected" :: Text) |> fetch
                let remoteDisconnect = AesonTypes.parseMaybe (Aeson.withObject "payload" (Aeson..: "remoteDisconnect")) auditEvent.payload
                remoteDisconnect `shouldBe` Just ("skipped_token_invalid" :: Text)

        it "rejects venue admins from Xero connection management actions" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Venue Admin Blocked Venue"
                admin <- createUserRecord "xero-venue-admin-blocked@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                oauthState <- createTestXeroOauthState venue admin "admin-state" 600 Nothing
                connection <- createActiveXeroConnection venue admin

                startResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction StartXeroConnectionAction
                callbackResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams XeroOAuthCallbackAction [("state", cs oauthState.stateToken), ("code", "code")]
                disconnectResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction DisconnectXeroConnectionAction

                startResponse `responseStatusShouldBe` status302
                callbackResponse `responseStatusShouldBe` status302
                disconnectResponse `responseStatusShouldBe` status302
                stateCount <- query @XeroOauthState |> fetchCount
                stateCount `shouldBe` 1
                retainedState <- fetch oauthState.id
                retainedState.consumedAt `shouldBe` Nothing
                retainedConnection <- fetch connection.id
                retainedConnection.connectionStatus `shouldBe` "active"

        it "syncs Xero payroll reference data for an active connection" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Sync Venue"
                admin <- createUserRecordWithPlatformRole "xero-sync@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                connection <- createSyncableXeroConnection venue admin
                let tokenResponse = XeroTokenResponse "new-access-token" "new-refresh-token" 1800 (Just requiredXeroScopesText)
                let employees =
                        [ XeroEmployeeRef
                            "employee-1"
                            "Ada Lovelace"
                            (Just "ada@example.com")
                            (Just "ACTIVE")
                            (Aeson.object ["EmployeeID" Aeson..= ("employee-1" :: Text)])
                        ]
                let earningsRates =
                        [ XeroEarningsRateRef
                            "earnings-1"
                            "Ordinary Hours"
                            (Just "REGULAR")
                            (Just "RATEPERUNIT")
                            (Just "477")
                            (Just "Hours")
                            (Just 30)
                            True
                            (Aeson.object ["EarningsRateID" Aeson..= ("earnings-1" :: Text)])
                        ]
                let payrollCalendars =
                        [ XeroPayrollCalendarRef
                            "calendar-1"
                            "Weekly"
                            (Just "WEEKLY")
                            (Just (fromGregorian 2026 4 27))
                            (Just (fromGregorian 2026 5 1))
                            (Aeson.object ["PayrollCalendarID" Aeson..= ("calendar-1" :: Text)])
                        ]

                pageResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction XeroAction
                pageResponse `responseBodyShouldContain` "id=\"admin-xero-fragment\""
                pageResponse `responseBodyShouldContain` "admin-xero"
                pageResponse `responseBodyShouldNotContain` "admin-xero-timesheets"
                pageResponse `responseBodyShouldContain` "id=\"xero-connection-status-badge\""
                pageResponse `responseBodyShouldContain` "xero-connection-sync-label"
                pageResponse `responseBodyShouldNotContain` "id=\"xero-timesheets-data\""
                pageResponse `responseBodyShouldNotContain` "id=\"xero-timesheet-submission-indicator\""
                pageResponse `responseBodyShouldContain` "hx-post=\"/OpenXeroTimesheetPreparation\""
                pageResponse `responseBodyShouldContain` "hx-target=\"#dialog-overlay-mount\""
                pageResponse `responseBodyShouldNotContain` "Working on Xero draft timesheets"
                pageResponse `responseBodyShouldNotContain` "Tenant ID"
                pageResponse `responseBodyShouldNotContain` "Connected</dt>"
                pageResponse `responseBodyShouldNotContain` "Last sync:"

                xeroVersionBefore <- currentLiveUpdateVersion (AdminLive.adminXeroLiveScope (unpackId venue.id))
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (referenceSyncXeroClient tokenResponse employees earningsRates payrollCalendars) do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                xeroVersionAfter <- currentLiveUpdateVersion (AdminLive.adminXeroLiveScope (unpackId venue.id))
                xeroVersionAfter `shouldBe` xeroVersionBefore
                employeeCount <- query @XeroEmployee |> fetchCount
                employeeCount `shouldBe` 1
                syncedEmployee <- query @XeroEmployee |> fetchOne
                syncedEmployee.rawPayload `shouldSatisfy` Preview.jsonContainsKey "EmployeeID"
                earningsRateCount <- query @XeroEarningsRate |> fetchCount
                earningsRateCount `shouldBe` 1
                payrollCalendarCount <- query @XeroPayrollCalendar |> fetchCount
                payrollCalendarCount `shouldBe` 1
                accountCodeSelection <- query @XeroPayItemAccountCodeSelection |> fetchOne
                accountCodeSelection.selectionStatus `shouldBe` XeroPayItemAccountCodeSelectionStatusEnumVerified
                accountCodeSelection.accountCode `shouldBe` Just "477"
                syncRun <- query @XeroSyncRun |> fetchOne
                syncRun.syncStatus `shouldBe` Succeeded
                syncRun.employeesCount `shouldBe` 1
                syncRun.earningsRatesCount `shouldBe` 1
                syncRun.payrollCalendarsCount `shouldBe` 1
                updatedConnection <- fetch connection.id
                updatedConnection.lastSyncAt `shouldSatisfy` isJust
                decryptXeroToken testXeroConfig.tokenEncryptionKey updatedConnection.encryptedRefreshToken `shouldBe` Right "new-refresh-token"

        it "publishes each successful provider-availability category while preserving archival and locked pay history" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Availability Reconciliation Venue"
                owner <- createUserRecordWithPlatformRole "xero-availability@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner
                let tokenResponse = XeroTokenResponse "availability-access-token" "availability-refresh-token" 1800 (Just requiredXeroScopesText)
                    employee = XeroEmployeeRef "employee-availability" "Available Worker" (Just "worker@example.com") (Just "ACTIVE") (Aeson.object ["EmployeeID" Aeson..= ("employee-availability" :: Text)])
                    rate = XeroEarningsRateRef "rate-availability" "Venue ordinary" (Just "ORDINARYTIMEEARNINGS") (Just "RATEPERUNIT") (Just "477") (Just "Hours") (Just 30) True (Aeson.object ["EarningsRateID" Aeson..= ("rate-availability" :: Text)])
                    calendar = XeroPayrollCalendarRef "calendar-availability" "Weekly" (Just "WEEKLY") (Just (fromGregorian 2026 4 27)) (Just (fromGregorian 2026 5 1)) (Aeson.object ["PayrollCalendarID" Aeson..= ("calendar-availability" :: Text)])
                    runSync client = withXeroConfigForTest (Right testXeroConfig) do
                        withXeroClientForTest client do
                            withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                                callAction SyncXeroPayrollReferenceDataAction

                initialResponse <- runSync (referenceSyncXeroClient tokenResponse [employee] [rate] [calendar])
                initialResponse `responseStatusShouldBe` status302
                syncedEmployee <- query @XeroEmployee |> fetchOne
                syncedRate <- query @XeroEarningsRate |> fetchOne
                syncedAccount <- query @XeroAccount |> fetchOne
                syncedCalendar <- query @XeroPayrollCalendar |> fetchOne
                now <- getCurrentTime
                importedItem <-
                    newRecord @XeroImportedPayItem
                        |> set #venueId (unpackId venue.id)
                        |> set #xeroConnectionId (unpackId connection.id)
                        |> set #xeroEarningsRateId rate.xeroEarningsRateId
                        |> set #name rate.xeroEarningsRateName
                        |> set #accountCode rate.xeroEarningsRateAccountCode
                        |> set #earningsType "ORDINARYTIMEEARNINGS"
                        |> set #rateType "RATEPERUNIT"
                        |> set #typeOfUnits "Hours"
                        |> set #ratePerUnit 30
                        |> set #rawPayload rate.xeroEarningsRateRaw
                        |> set #importedByUserId (unpackId owner.id)
                        |> createRecord
                staff <- createStaffRecord venue Nothing "Pinned" "Worker"
                    >>= updateRecord . set #payAssignmentMode XeroRate . set #importedXeroPayItemId (Just importedItem.id)
                lockedVersion <-
                    newRecord @StaffPayVersion
                        |> set #venueId (unpackId venue.id)
                        |> set #staffId (unpackId staff.id)
                        |> set #payAssignmentMode XeroRate
                        |> set #importedXeroPayItemId (Just importedItem.id)
                        |> set #employmentBasis Permanent
                        |> set #effectiveFrom (fromGregorian 2026 4 27)
                        |> set #createdByUserId (unpackId owner.id)
                        |> set #lockedAt (Just now)
                        |> set #lockedByUserId (Just (unpackId owner.id))
                        |> createRecord
                _ <-
                    newRecord @XeroStaffMapping
                        |> set #venueId (unpackId venue.id)
                        |> set #staffId (unpackId staff.id)
                        |> set #xeroConnectionId (unpackId connection.id)
                        |> set #xeroEmployeeId (Just employee.xeroEmployeeId)
                        |> set #mappingStatus XeroStaffMappingStatusEnumVerified
                        |> set #lastVerifiedAt (Just now)
                        |> createRecord
                _ <-
                    newRecord @XeroEarningsRateMapping
                        |> set #venueId (unpackId venue.id)
                        |> set #xeroConnectionId (unpackId connection.id)
                        |> set #localBucketKey "availability-bucket"
                        |> set #localBucketLabel "Availability bucket"
                        |> set #xeroEarningsRateId (Just rate.xeroEarningsRateId)
                        |> set #mappingStatus XeroEarningsRateMappingStatusEnumVerified
                        |> set #lastVerifiedAt (Just now)
                        |> createRecord
                _ <-
                    newRecord @XeroPayItemRequirementRecord
                        |> set #venueId (unpackId venue.id)
                        |> set #xeroConnectionId (unpackId connection.id)
                        |> set #requirementKey "availability-requirement"
                        |> set #displayName "Availability requirement"
                        |> set #earningsType "ORDINARYTIMEEARNINGS"
                        |> set #rateType "RATEPERUNIT"
                        |> set #sourceDescription "availability test"
                        |> set #requirementStatus Matched
                        |> set #xeroEarningsRateId (Just rate.xeroEarningsRateId)
                        |> set #lastVerifiedAt (Just now)
                        |> createRecord

                let incompleteError = XeroHttpResponseError 400 Nothing "incomplete earnings-rate pull"
                    failedClient = (referenceSyncXeroClient tokenResponse [] [] [])
                        { fetchEarningsRates = \_ _ -> pure (Left incompleteError)
                        , fetchEarningsRatesPage = \_ _ _ -> pure (Left incompleteError)
                        }
                failedResponse <- runSync failedClient
                failedResponse `responseStatusShouldBe` status302
                fetch syncedEmployee.id >>= (\record -> record.providerAvailable `shouldBe` False)
                fetch syncedRate.id >>= (\record -> record.providerAvailable `shouldBe` True)
                fetch syncedAccount.id >>= (\record -> record.providerAvailable `shouldBe` False)
                fetch syncedCalendar.id >>= (\record -> record.providerAvailable `shouldBe` False)
                failedSyncMapping <- query @XeroStaffMapping |> fetchOne
                failedSyncMapping.referenceRefreshedAt `shouldSatisfy` isJust

                let inactiveEmployee = employee { xeroEmployeeStatus = Just "INACTIVE" }
                    inactiveRate = rate { xeroEarningsRateIsActive = False }
                    unavailableClient = (referenceSyncXeroClient tokenResponse [inactiveEmployee] [inactiveRate] [])
                        { fetchAccounts = \_ _ -> pure (Right [])
                        , fetchPayrollSettingsAccounts = \_ _ -> pure (Right [])
                        }
                unavailableResponse <- runSync unavailableClient
                unavailableResponse `responseStatusShouldBe` status302

                unavailableEmployee <- fetch syncedEmployee.id
                unavailableRate <- fetch syncedRate.id
                unavailableAccount <- fetch syncedAccount.id
                unavailableCalendar <- fetch syncedCalendar.id
                unavailableImport <- fetch importedItem.id
                unavailableEmployee.providerAvailable `shouldBe` False
                unavailableRate.providerAvailable `shouldBe` False
                unavailableAccount.providerAvailable `shouldBe` False
                unavailableCalendar.providerAvailable `shouldBe` False
                unavailableImport.providerAvailable `shouldBe` False
                map (.providerUnavailableAt) [unavailableEmployee] `shouldSatisfy` all isJust
                unavailableImport.providerUnavailableAt `shouldSatisfy` isJust
                unavailableImport.archivedAt `shouldBe` Nothing
                unavailableImport.archivedByUserId `shouldBe` Nothing
                fetch lockedVersion.id >>= (\version -> version.importedXeroPayItemId `shouldBe` Just importedItem.id)
                staffMapping <- query @XeroStaffMapping |> fetchOne
                staffMapping.mappingStatus `shouldBe` XeroStaffMappingStatusEnumStale
                staffMapping.referenceRefreshedAt `shouldSatisfy` isJust
                earningsMapping <- query @XeroEarningsRateMapping |> fetchOne
                earningsMapping.mappingStatus `shouldBe` XeroEarningsRateMappingStatusEnumStale
                managedRequirement <- query @XeroPayItemRequirementRecord |> fetchOne
                managedRequirement.requirementStatus `shouldBe` XeroPayItemRequirementStatusEnumStale
                managedRequirement.lastVerifiedAt `shouldBe` Nothing
                staffEditResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callActionWithParams (EditStaffAction staff.id) [("anchorDate", "2025-01-06")]
                staffEditResponse `responseBodyShouldContain` "Pay configuration required"
                staffEditResponse `responseBodyShouldNotContain` "Venue ordinary"
                staffPayAssignmentRequiresRemediation [] [] (StaffPayAssignment XeroRate Nothing (Just importedItem.id)) `shouldBe` True
                staffPayAssignmentRequiresRemediation [] [] (StaffPayAssignment RosterOnly Nothing Nothing) `shouldBe` False
                shiftPayAssignmentRequiresRemediation [] [] (ShiftPayAssignment StaffDefault Nothing Nothing) `shouldBe` False

                reappearedResponse <- runSync (referenceSyncXeroClient tokenResponse [employee] [rate] [calendar])
                reappearedResponse `responseStatusShouldBe` status302
                reappearedEmployee <- fetch syncedEmployee.id
                reappearedRate <- fetch syncedRate.id
                reappearedAccount <- fetch syncedAccount.id
                reappearedCalendar <- fetch syncedCalendar.id
                reappearedImport <- fetch importedItem.id
                map (.providerAvailable) [reappearedEmployee] `shouldBe` [True]
                reappearedRate.providerAvailable `shouldBe` True
                reappearedAccount.providerAvailable `shouldBe` True
                reappearedCalendar.providerAvailable `shouldBe` True
                reappearedImport.providerAvailable `shouldBe` True
                reappearedImport.providerUnavailableAt `shouldBe` Nothing
                reappearedImport.archivedAt `shouldBe` Nothing

        it "syncs Xero payroll reference data over HTMX with actor-local shell invalidation" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero HTMX Sync Venue"
                admin <- createUserRecordWithPlatformRole "xero-htmx-sync@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                _connection <- createSyncableXeroConnection venue admin
                let tokenResponse = XeroTokenResponse "htmx-access-token" "htmx-refresh-token" 1800 (Just requiredXeroScopesText)

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (referenceSyncXeroClient tokenResponse [] [] []) do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldNotContain` "id=\"admin-xero-fragment\""
                response `responseBodyShouldNotContain` "id=\"xero-pay-items-data\""
                response `responseBodyShouldContain` "Synced Xero payroll reference data"
                let triggerHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "bepis:live-fragments-refresh")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "admin-xero-reference-sync")
                triggerHeader `shouldSatisfy` maybe False (not . Text.isInfixOf "admin-xero-shell")
                triggerHeader `shouldSatisfy` maybe False (not . Text.isInfixOf "admin-xero-fragment")
                triggerHeader `shouldSatisfy` maybe False (not . Text.isInfixOf "/ShowadminXeroShellLiveFragment")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf ("admin-xero:" <> tshow (unpackId venue.id)))

        it "preselects the Xero wages expense account while retaining ambiguous payroll calendars" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Multiple Defaults Venue"
                admin <- createUserRecordWithPlatformRole "xero-multiple-defaults@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                connection <- createSyncableXeroConnection venue admin
                let tokenResponse = XeroTokenResponse "new-access-token" "new-refresh-token" 1800 (Just requiredXeroScopesText)
                let employees = []
                let earningsRates =
                        [ XeroEarningsRateRef
                            "earnings-1"
                            "Ordinary Hours"
                            (Just "REGULAR")
                            (Just "RATEPERUNIT")
                            (Just "477")
                            (Just "Hours")
                            (Just 30)
                            True
                            (Aeson.object ["EarningsRateID" Aeson..= ("earnings-1" :: Text)])
                        , XeroEarningsRateRef
                            "earnings-2"
                            "Saturday Hours"
                            (Just "REGULAR")
                            (Just "RATEPERUNIT")
                            (Just "478")
                            (Just "Hours")
                            (Just 35)
                            True
                            (Aeson.object ["EarningsRateID" Aeson..= ("earnings-2" :: Text)])
                        ]
                let payrollCalendars =
                        [ XeroPayrollCalendarRef
                            "calendar-1"
                            "Weekly"
                            (Just "WEEKLY")
                            (Just (fromGregorian 2026 4 27))
                            (Just (fromGregorian 2026 5 1))
                            (Aeson.object ["PayrollCalendarID" Aeson..= ("calendar-1" :: Text)])
                        , XeroPayrollCalendarRef
                            "calendar-2"
                            "Fortnightly"
                            (Just "FORTNIGHTLY")
                            (Just (fromGregorian 2026 4 27))
                            (Just (fromGregorian 2026 5 8))
                            (Aeson.object ["PayrollCalendarID" Aeson..= ("calendar-2" :: Text)])
                        ]

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (referenceSyncXeroClient tokenResponse employees earningsRates payrollCalendars) do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                accountCodeSelection <- query @XeroPayItemAccountCodeSelection |> fetchOne
                accountCodeSelection.selectionStatus `shouldBe` XeroPayItemAccountCodeSelectionStatusEnumVerified
                accountCodeSelection.accountCode `shouldBe` Just "477"
                payrollCalendarCount <- query @XeroPayrollCalendar |> fetchCount
                payrollCalendarCount `shouldBe` 2

        it "syncs Xero payroll reference data through the strict localhost Xero mock" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Mock Sync Venue"
                admin <- createUserRecordWithPlatformRole "xero-mock-sync@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                connection <- createSyncableXeroConnection venue admin

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withAdminStrictXeroMock \urls -> do
                        withXeroRequestBaseUrlsForTest urls do
                            withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                                callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                employeeCount <- query @XeroEmployee |> fetchCount
                employeeCount `shouldBe` 1
                earningsRateCount <- query @XeroEarningsRate |> fetchCount
                earningsRateCount `shouldBe` 1
                payrollCalendarCount <- query @XeroPayrollCalendar |> fetchCount
                payrollCalendarCount `shouldBe` 1
                syncRun <- query @XeroSyncRun |> fetchOne
                syncRun.syncStatus `shouldBe` Succeeded
                syncRun.employeesCount `shouldBe` 1
                syncRun.earningsRatesCount `shouldBe` 1
                syncRun.payrollCalendarsCount `shouldBe` 1
                updatedConnection <- fetch connection.id
                updatedConnection.lastSyncAt `shouldSatisfy` isJust
                decryptXeroToken testXeroConfig.tokenEncryptionKey updatedConnection.encryptedRefreshToken `shouldBe` Right "refresh-token"

        it "offers paginated live draft periods without local shifts, deduplicated and using provider dates" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixtureAtPeriod "weekly" (fromGregorian 2026 1 5) []
                unavailable <- createXeroPayrollCalendarRecord fixture.connection "Unavailable calendar" "calendar-unavailable"
                unavailableAt <- getCurrentTime
                _ <- unavailable |> set #providerAvailable False |> set #providerUnavailableAt (Just unavailableAt) |> updateRecord
                payRun <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetchOne
                let draft :: XeroPayRunRef
                    draft = xeroPayRunRefFromRecord payRun
                    irregular :: XeroPayRunRef
                    irregular = draft { xeroPayRunId = "irregular-draft", xeroPayRunPeriodStart = fromGregorian 2026 2 3, xeroPayRunPeriodEnd = fromGregorian 2026 2 12 }
                    irregularKey = "calendar-preview:2026-02-03:2026-02-12"
                    secondPage =
                        [ irregular
                        , draft { xeroPayRunId = "unavailable-calendar-draft", xeroPayRunCalendarId = "calendar-unavailable" }
                        , draft { xeroPayRunId = "unknown-calendar-draft", xeroPayRunCalendarId = "calendar-unknown" }
                        , irregular { Xero.xeroPayRunId = "posted-run", Xero.xeroPayRunStatus = Just "POSTED" }
                        ]
                encryptedToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <- fixture.connection |> set #encryptedRefreshToken encryptedToken |> updateRecord
                baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "access-token" "refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                pages <- IORef.newIORef []
                let client = baseClient
                        { fetchPayRuns = \_ _ query -> do
                            query.xeroPayRunWhere `shouldBe` Just "PayRunStatus==DRAFT"
                            IORef.modifyIORef' pages (<> [query.xeroPayRunPage])
                            pure $ Right $ case query.xeroPayRunPage of
                                Just 1 -> [draft { Xero.xeroPayRunId = "same-period-draft-" <> tshow index } | index <- [1 .. 100 :: Int]]
                                Just 2 -> secondPage
                                _ -> []
                        }
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction OpenXeroTimesheetPreparationAction
                response `responseStatusShouldBe` status200
                IORef.readIORef pages `shouldReturn` [Just 1, Just 2]
                html <- cs . LByteString.unpack <$> responseBody response
                let option key = "value=\"" <> key <> "\""
                Text.count (option (fixturePeriodKey fixture)) html `shouldBe` 1
                Text.count (option irregularKey) html `shouldBe` 1
                html `shouldSatisfy` (not . Text.isInfixOf "value=\"calendar-unavailable:")
                html `shouldSatisfy` (not . Text.isInfixOf "value=\"calendar-unknown:")
                snd (Text.breakOn (option irregularKey) html) `shouldSatisfy` Text.isInfixOf (option (fixturePeriodKey fixture))
                query @TimesheetEntry |> fetchCount `shouldReturn` 0

        it "queues missing-mapping refresh only for approval-pinned payroll-eligible work" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA
                entry <- maybe (error "Expected fixture entry") pure (listToMaybe fixture.entries)
                _ <- entry |> set #approvedAt (Just (addUTCTime 1 now)) |> set #updatedAt (addUTCTime 1 now) |> updateRecord
                _ <- fixture.staffA
                    |> set #payAssignmentMode RosterOnly
                    |> set #defaultAwardLevelId Nothing
                    |> set #importedXeroPayItemId Nothing
                    |> updateRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroTimesheetPreparationAction

                response `responseBodyShouldContain` "Refreshing Xero reference data"
                jobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                jobCount `shouldBe` 1

        it "does not request missing-mapping refresh for effective roster-only work" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                entry <- maybe (error "Expected fixture entry") pure (listToMaybe fixture.entries)
                _ <- entry
                    |> set #isApproved False
                    |> set #activePayCalculationId Nothing
                    |> set #legacyPayBackfillPending False
                    |> set #staffPayVersionId Nothing
                    |> set #shiftTypePayVersionId Nothing
                    |> set #approvedAt Nothing
                    |> set #approvedByUserId Nothing
                    |> updateRecord
                _ <- fixture.staffA
                    |> set #payAssignmentMode RosterOnly
                    |> set #defaultAwardLevelId Nothing
                    |> set #importedXeroPayItemId Nothing
                    |> updateRecord
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just (addUTCTime (-1) now)) |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA

                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction

                response `responseBodyShouldNotContain` "Refreshing Xero reference data"
                response `responseBodyShouldContain` "name=\"periodKey\""
                jobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                jobCount `shouldBe` 0

        it "opens preparation with a live draft query but no reference refresh for a fresh snapshot" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord

                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Prepare Xero draft timesheets"
                response `responseBodyShouldContain` ("value=\"" <> fixturePeriodKey fixture <> "\"")
                appJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                appJobCount `shouldBe` 0

        it "does not resync a missing staff mapping after a successful fresh snapshot" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                awardLevel <- query @AwardLevel |> fetchOne
                unmappedStaff <- Preview.createMappedStaff fixture.venue awardLevel "Fresh" "Unmapped"
                approvedAt <- getCurrentTime
                _ <- createAndApproveEntry fixture.venue unmappedStaff fixture.periodStart fixture.owner approvedAt []
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord

                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Prepare Xero draft timesheets"
                response `responseBodyShouldNotContain` "Refreshing Xero reference data"
                appJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                appJobCount `shouldBe` 0

        it "does not resync an unresolved placeholder created after a successful snapshot" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA
                placeholder <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetchOne
                _ <- placeholder |> set #updatedAt (addUTCTime 1 now) |> updateRecord

                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Prepare Xero draft timesheets"
                response `responseBodyShouldNotContain` "Refreshing Xero reference data"
                appJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                appJobCount `shouldBe` 0

        it "uses a fresh snapshot when actual missing-staff demand has an active retry" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA
                entry <- maybe (error "Expected fixture entry") pure (listToMaybe fixture.entries)
                _ <- entry |> set #approvedAt (Just (addUTCTime 1 now)) |> set #updatedAt (addUTCTime 1 now) |> updateRecord
                EnqueuedAppJob retryJob <- enqueueXeroReferenceSyncJob (Just fixture.owner.id) fixture.connection
                _ <- retryJob
                    |> set #runAt (addUTCTime 3600 now)
                    |> set #payload (Aeson.object ["xeroConnectionId" Aeson..= tshow fixture.connection.id, "tenantId" Aeson..= fixture.connection.tenantId, "requestedAt" Aeson..= now, "retryNumber" Aeson..= (1 :: Int)])
                    |> updateRecord

                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Prepare Xero draft timesheets"
                response `responseBodyShouldNotContain` "Refreshing Xero reference data"
                appJobCount <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount
                appJobCount `shouldBe` 1

        it "waits for stale preparation references through a read-only live fragment and resumes once" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                now <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just (addUTCTime (negate (8 * 24 * 60 * 60)) now)) |> updateRecord

                waitingResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction OpenXeroTimesheetPreparationAction
                waitingResponse `responseBodyShouldContain` "Refreshing Xero reference data"
                waitingResponse `responseBodyShouldContain` "Queued"
                waitingResponse `responseBodyShouldContain` "admin-xero-timesheet-preparation-wait"
                waitingResponse `responseBodyShouldNotContain` "load delay:1s"
                [job] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                _ <- job
                    |> set #status JobStatusRunning
                    |> set #progress (Aeson.object ["phase" Aeson..= ("payroll_calendars" :: Text), "completedPayItemsPage" Aeson..= (4 :: Int)])
                    |> updateRecord

                forM_ [1 .. 2 :: Int] \_ -> do
                    progressResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction ShowadminXeroTimesheetPreparationWaitLiveFragmentAction
                    progressResponse `responseBodyShouldContain` "Fetching Xero payroll calendars"
                    progressResponse `responseBodyShouldContain` "Completed page 4"
                query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount >>= (`shouldBe` 1)

                _ <- job
                    |> set #status JobStatusRetry
                    |> set #runAt (addUTCTime 60 now)
                    |> updateRecord
                retryResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    callAction ShowadminXeroTimesheetPreparationWaitLiveFragmentAction
                retryResponse `responseBodyShouldContain` "Retry scheduled for"
                retryResponse `responseBodyShouldContain` "admin-xero-timesheet-preparation-wait-fragment"

                _ <- job
                    |> set #status JobStatusFailed
                    |> set #lastError (Just "unsafe provider response")
                    |> updateRecord
                failureResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    callAction ShowadminXeroTimesheetPreparationWaitLiveFragmentAction
                failureResponse `responseBodyShouldContain` "Choose Upload timesheets again to retry"
                failureResponse `responseBodyShouldNotContain` "unsafe provider response"
                query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount >>= (`shouldBe` 1)

                _ <- fixture.connection |> set #lastSyncAt (Just now) |> updateRecord
                readyResponse <- withXeroConfigForTest (Left "Xero must not be called from the read-only fragment") do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction ShowadminXeroTimesheetPreparationWaitLiveFragmentAction
                readyResponse `responseBodyShouldContain` "hx-trigger=\"load\""
                readyResponse `responseBodyShouldContain` "RunXeroTimesheetPreparation"
                readyResponse `responseBodyShouldNotContain` "Xero must not be called"
                query @XeroTimesheetPreparationRun |> fetchCount >>= (`shouldBe` 0)

                resumedResponse <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction RunXeroTimesheetPreparationAction
                resumedResponse `responseBodyShouldContain` "Prepare Xero draft timesheets"
                resumedResponse `responseBodyShouldContain` ("value=\"" <> fixturePeriodKey fixture <> "\"")
                query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetchCount >>= (`shouldBe` 1)

        it "opens the guided Xero preparation modal for a selected pay period" $ withContext do
            withCleanDb do
                fixture <-
                    Preview.createPreviewFixture
                        "weekly"
                        [ Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                        , Preview.EntrySpec 1 Preview.fixtureStaffB (TimeOfDay 9 0 0) (TimeOfDay 12 0 0)
                        ]
                firstEntry <- maybe (error "Expected a fixture timesheet entry") pure (listToMaybe fixture.entries)
                _ <- firstEntry |> set #endsAt (addUTCTime 30 firstEntry.endsAt) |> updateRecord
                markOtherFixtureStaffNotPaid fixture
                now <- getCurrentTime
                _ <- createAndApproveEntry fixture.venue fixture.staffA (addDays (-60) fixture.periodStart) fixture.owner now []
                employeeB <-
                    query @XeroEmployee
                        |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id)
                        |> filterWhere (#xeroEmployeeId, "employee-b" :: Text)
                        |> fetchOne
                _ <-
                    employeeB
                        |> set #rawPayload (Aeson.object ["EmployeeID" Aeson..= employeeB.xeroEmployeeId])
                        |> updateRecord
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord

                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                fetchPassivePublicationState `shouldReturn` ([], [], [])
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams OpenXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Pay period"
                response `responseBodyShouldContain` "Choose the Xero payroll period to upload."
                response `responseBodyShouldNotContain` "Show past and future periods"
                response `responseBodyShouldContain` "name=\"periodKey\""
                response `responseBodyShouldContain` ("value=\"" <> fixturePeriodKey fixture <> "\" selected=\"selected\"")
                let oldPeriodKey = "calendar-preview:" <> tshow (addDays (-63) fixture.periodStart) <> ":" <> tshow (addDays (-57) fixture.periodStart)
                response `responseBodyShouldNotContain` ("value=\"" <> oldPeriodKey <> "\"")
                response `responseBodyShouldNotContain` "hidden=\"hidden\""
                response `responseBodyShouldNotContain` "Step "
                response `responseBodyShouldNotContain` "Staff mappings"
                preparationRun <- query @XeroTimesheetPreparationRun |> fetchOne

                selectionReads <- IORef.newIORef ([] :: [Text])
                let unexpectedPayrollCall :: Text -> IO (Either XeroClientError result)
                    unexpectedPayrollCall name = do
                        IORef.modifyIORef' selectionReads (<> [name])
                        pure (Left (XeroHttpError "selection must not read or write payroll timesheets"))
                    summaryClient = xeroClient
                        { fetchPayRuns = \token tenant query -> do
                            IORef.modifyIORef' selectionReads (<> ["drafts"])
                            fetchPayRuns xeroClient token tenant query
                        , fetchTimesheetsForPeriod = \_ _ _ _ _ -> unexpectedPayrollCall "timesheets"
                        , createEarningsRate = \_ _ _ _ -> unexpectedPayrollCall "pay items"
                        , createTimesheetDraftV1 = \_ _ _ _ -> unexpectedPayrollCall "create v1"
                        , createTimesheetDraftV2 = \_ _ _ _ -> unexpectedPayrollCall "create v2"
                        , replaceTimesheetDraft = \_ _ _ _ _ -> unexpectedPayrollCall "update"
                        }
                summaryResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest summaryClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction preparationRun.id)
                                    [("periodKey", fixturePeriodKey fixture)]

                summaryResponse `responseStatusShouldBe` status200
                IORef.readIORef selectionReads `shouldReturn` ["drafts"]
                summaryResponse `responseBodyShouldContain` "Choose shifts for Xero"
                summaryResponse `responseBodyShouldContain` "timesheet-selection-form"
                summaryResponse `responseBodyShouldContain` "Confirm and submit"
                summaryResponse `responseBodyShouldContain` "Submitting to Xero"
                summaryResponse `responseBodyShouldNotContain` "Choose shifts…"
                summaryResponse `responseBodyShouldNotContain` "Unselected existing content for those employees is removed."
                summaryResponse `responseBodyShouldNotContain` "Timesheet summary"
                summaryResponse `responseBodyShouldNotContain` "Approved shifts"
                summaryResponse `responseBodyShouldContain` "Ada Lovelace"
                summaryResponse `responseBodyShouldNotContain` "Grace Hopper"
                summaryResponse `responseBodyShouldNotContain` "Readiness validation"
                summaryResponse `responseBodyShouldNotContain` "· payment"
                summaryResponse `responseBodyShouldNotContain` "Setup"
                summaryResponse `responseBodyShouldNotContain` "Sync reference data"
                summaryResponse `responseBodyShouldNotContain` "Earnings-rate mappings"
                summaryResponse `responseBodyShouldNotContain` "name=\"xeroEarningsRateSelection\""
                confirmation <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest summaryClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                continueSelectedShifts preparationRun.id
                confirmation `responseBodyShouldContain` "Confirm and submit"
                confirmation `responseBodyShouldContain` "Choose shifts for Xero"
                confirmation `responseBodyShouldNotContain` "Choose shifts…"
                confirmation `responseBodyShouldNotContain` "Unselected existing content for those employees is removed."
                -- Saving may recheck draft availability; only confirmation may
                -- reconcile remote timesheets or write provider payroll data.
                IORef.readIORef selectionReads >>= (`shouldSatisfy` all (== "drafts"))
                backResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (OpenXeroShiftSelectionAction preparationRun.id)
                backResponse `responseBodyShouldContain` "Choose shifts for Xero"
                backResponse `responseBodyShouldContain` "checked=\"checked\""
                preparationRun <- fetch preparationRun.id
                matchedResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ShowXeroTimesheetPreparationStaffMappingsFragmentAction preparationRun.id)
                            [("showMatched", "true")]
                matchedResponse `responseStatusShouldBe` status200
                matchedResponse `responseBodyShouldContain` "Ada Lovelace"
                matchedResponse `responseBodyShouldNotContain` "Show matched"
                matchedResponse `responseBodyShouldNotContain` "app-toggle-button btn-success"
                preparationRun.status `shouldBe` ReadyForPreview
                preparationRun.payPeriodStart `shouldBe` Just fixture.periodStart
                preparationRun.payPeriodEnd `shouldBe` Just fixture.periodEnd
                (AesonTypes.parseMaybe AesonTypes.parseJSON preparationRun.eventsJson :: Maybe [Aeson.Value]) `shouldSatisfy` maybe False (not . null)
                assertOnlyConnectionRefreshPublication (unpackId fixture.venue.id)

        it "routes approved wage facts without sealed Xero mapping into pay-item setup" $ withContext do
            withCleanDb do
                fixture <-
                    Preview.createPreviewFixture
                        "weekly"
                        [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                -- A venue without a saved account code must choose one.
                query @XeroPayItemAccountCodeSelection |> fetch >>= mapM_ (\selection -> selection |> set #accountCode Nothing |> set #selectionStatus (def :: XeroPayItemAccountCodeSelectionStatusEnum) |> updateRecord)
                entry <- maybe (error "Expected a fixture timesheet entry") pure (listToMaybe fixture.entries)
                _ <- fixture.connection |> set #connectionStatus ("disconnected" :: Text) |> updateRecord
                approvedAt <- getCurrentTime
                unmappedEntry <-
                    createAndApproveEntry
                        fixture.venue
                        fixture.staffA
                        fixture.periodStart
                        fixture.owner
                        approvedAt
                        [set #shiftTypeId entry.shiftTypeId]
                unmappedComponents <-
                    query @TimesheetPayEarningsComponent
                        |> filterWhereIn (#timesheetPayCalculationId, maybe [] (pure . unpackId) unmappedEntry.activePayCalculationId)
                        |> fetch
                unmappedComponents `shouldSatisfy` all (isNothing . (.xeroLocalBucketKey))
                unmappedComponents `shouldSatisfy` all (not . (.xeroMappingLegacyFallback))
                -- This case needs missing managed catalogue matches as well as
                -- missing approval-time routing. Do not rely on the predecessor
                -- fixture's differently named missed-meal item to create that gap.
                providerRates <- query @XeroEarningsRate |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ providerRates \rate -> do
                    _ <- rate |> set #name ("Unmanaged fixture rate " <> rate.xeroEarningsRateId) |> updateRecord
                    pure ()
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #connectionStatus ("active" :: Text)
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                openClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest openClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction OpenXeroTimesheetPreparationAction
                run <- query @XeroTimesheetPreparationRun |> fetchOne
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest openClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                checklist <- callActionWithParams (SelectXeroTimesheetPreparationPeriodAction run.id)
                                    [("periodKey", fixturePeriodKey fixture)]
                                checklist `responseBodyShouldContain` "Xero account"
                                pure checklist

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Xero account"
                response `responseBodyShouldContain` "Choose the account for new Xero pay items."
                response `responseBodyShouldContain` "Continue"
                response `responseBodyShouldNotContain` "Unapprove and reapprove"
                response `responseBodyShouldNotContain` tshow unmappedEntry.id
                response `responseBodyShouldNotContain` "Approved component has no sealed Xero earnings mapping"
                refreshedRun <- fetch run.id
                refreshedRun.status `shouldBe` ReadyForPreview
                refreshedRun.selectedPeriodKey `shouldBe` Just (fixturePeriodKey fixture)
        it "keeps staff rows visible while manual changes auto-save and Continue approves suggestions" $ withContext do
            withCleanDb do
                fixture <-
                    Preview.createPreviewFixture
                        "weekly"
                        [ Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                        , Preview.EntrySpec 1 Preview.fixtureStaffB (TimeOfDay 9 0 0) (TimeOfDay 12 0 0)
                        ]
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA
                resetXeroStaffMappingForPreparation (Preview.requiredFixtureStaff fixture Preview.fixtureStaffB)
                mappingRefreshCompletedAt <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just mappingRefreshCompletedAt) |> updateRecord
                refreshedMappings <- query @XeroStaffMapping |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ refreshedMappings \mapping -> do
                    _ <- mapping |> set #referenceRefreshedAt (Just mappingRefreshCompletedAt) |> updateRecord
                    pure ()

                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Staff mappings"
                response `responseBodyShouldNotContain` "Show matched"
                response `responseBodyShouldContain` "data-bepis-surface-action=\"show-xero-timesheet-preparation-staff-mappings\""
                response `responseBodyShouldContain` "Xero employee"
                response `responseBodyShouldContain` "Suggested match — Continue to confirm"
                response `responseBodyShouldContain` "Ada Lovelace"
                response `responseBodyShouldContain` "Edit"
                response `responseBodyShouldContain` "data-bepis-dialog-submit-config=\"{&quot;loadingLabel&quot;:&quot;Loading…&quot;}\""
                pendingStaffDecisions <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffAutoMatch) |> filterWhere (#decisionStatus, XeroTimesheetPreparationDecisionStatusEnumPending) |> fetchCount
                pendingStaffDecisions `shouldBe` 2
                preparationRun <- query @XeroTimesheetPreparationRun |> fetchOne
                preparationRun.status `shouldBe` NeedsApproval

                matchedResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ShowXeroTimesheetPreparationStaffMappingsFragmentAction preparationRun.id)
                            [("showMatched", "true")]

                matchedResponse `responseStatusShouldBe` status200
                matchedResponse `responseBodyShouldNotContain` "Show matched"
                matchedResponse `responseBodyShouldNotContain` ">Approve</button>"
                matchedResponse `responseBodyShouldNotContain` "Skip this time"
                matchedResponse `responseBodyShouldNotContain` "Manual employee"
                matchedResponse `responseBodyShouldNotContain` "name=\"xeroEmployeeId\""
                matchedResponse `responseBodyShouldNotContain` "value=\"approve_suggestion\""
                matchedResponse `responseBodyShouldNotContain` "value=\"manual\""

                editedResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ShowXeroTimesheetPreparationStaffMappingsFragmentAction preparationRun.id)
                            [ ("showMatched", "true")
                            , ("editStaffId", idToParam fixture.staffA.id)
                            ]
                editedResponse `responseStatusShouldBe` status200
                editedResponse `responseBodyShouldContain` "value=\"employee-a\" selected"
                editedResponse `responseBodyShouldContain` "value=\"not_applicable\""
                editedResponse `responseBodyShouldContain` "hx-trigger=\"change, submit\""
                editedResponse `responseBodyShouldContain` "hx-sync=\"#xero-preparation-staff-mappings:queue all\""
                editedResponse `responseBodyShouldNotContain` "Confirm match"
                editedResponse `responseBodyShouldNotContain` ">Save</button>"
                editedResponse `responseBodyShouldNotContain` "data-bepis-dialog-submit"

                continueResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ContinueXeroTimesheetPreparationStaffStepAction preparationRun.id)
                continueResponse `responseStatusShouldBe` status200
                appliedStaffDecisions <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffAutoMatch) |> filterWhere (#decisionStatus, Applied) |> fetchCount
                appliedStaffDecisions `shouldBe` 2
                staffStepApprovals <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffStepApproved) |> filterWhere (#decisionStatus, Applied) |> fetchCount
                staffStepApprovals `shouldBe` 1

        it "applies the selected suggested employee through the unified preparation dropdown" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixtureWithStaffFacts [Preview.fixtureStaffA, Preview.fixtureStaffB] "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                resetXeroStaffMappingForPreparation fixture.staffA
                mappingRefreshCompletedAt <- getCurrentTime
                _ <- fixture.connection |> set #lastSyncAt (Just mappingRefreshCompletedAt) |> updateRecord
                refreshedMappings <- query @XeroStaffMapping |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ refreshedMappings \mapping -> do
                    _ <- mapping |> set #referenceRefreshedAt (Just mappingRefreshCompletedAt) |> updateRecord
                    pure ()
                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]
                run <- query @XeroTimesheetPreparationRun |> fetchOne

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApplyXeroTimesheetPreparationStaffDecisionAction run.id)
                            [ ("staffId", idToParam fixture.staffA.id)
                            , ("decision", "select_employee")
                            , ("xeroEmployeeSelection", "employee-a")
                            ]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Staff mappings"
                response `responseBodyShouldContain` "Ada Lovelace"
                response `responseBodyShouldContain` "Approved"
                response `responseBodyShouldNotContain` "Confirm match"
                mapping <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetchOne
                mapping.mappingStatus `shouldBe` XeroStaffMappingStatusEnumVerified
                mapping.xeroEmployeeId `shouldBe` Just "employee-a"
                decision <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffAutoMatch) |> fetchOne
                decision.decisionStatus `shouldBe` Applied
                decision.xeroEmployeeId `shouldBe` Just "employee-a"

                duplicateResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApplyXeroTimesheetPreparationStaffDecisionAction run.id)
                            [ ("staffId", idToParam (Preview.requiredFixtureStaff fixture Preview.fixtureStaffB).id)
                            , ("decision", "select_employee")
                            , ("xeroEmployeeSelection", "employee-a")
                            ]
                duplicateResponse `responseStatusShouldBe` status200
                duplicateResponse `responseBodyShouldContain` "That Xero employee is already mapped to another staff member."
                duplicateResponse `responseBodyShouldContain` "Ada Lovelace"
                duplicateMapping <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId (Preview.requiredFixtureStaff fixture Preview.fixtureStaffB).id) |> fetchOne
                duplicateMapping.xeroEmployeeId `shouldNotBe` Just "employee-a"

        it "skips the account modal when the venue already saved an account code" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <- fixture.connection |> set #encryptedRefreshToken encryptedRefreshToken |> updateRecord
                existingRates <- query @XeroEarningsRate |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ existingRates \rate -> rate |> set #isActive False |> updateRecord >>= const (pure ())
                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction [("periodKey", fixturePeriodKey fixture)]
                preparationRun <- query @XeroTimesheetPreparationRun |> fetchOne
                checklist <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction preparationRun.id) [("periodKey", fixturePeriodKey fixture)]
                checklist `responseStatusShouldBe` status200
                checklist `responseBodyShouldContain` "Choose shifts for Xero"
                checklist `responseBodyShouldNotContain` "Account for new Xero pay items"

        it "shows proposed managed pay item creation instead of manual earnings-rate mapping in the preparation modal" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                -- A venue without a saved account code must choose one.
                query @XeroPayItemAccountCodeSelection |> fetch >>= mapM_ (\selection -> selection |> set #accountCode Nothing |> set #selectionStatus (def :: XeroPayItemAccountCodeSelectionStatusEnum) |> updateRecord)
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                existingRates <- query @XeroEarningsRate |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ existingRates \rate ->
                    rate
                        |> set #isActive False
                        |> updateRecord
                        >>= const (pure ())
                _ <- createXeroEarningsRateRecord fixture.connection "Ordinary Hours" "earnings-account-code"

                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Pay period"
                assertEveryDialogSubmitUsesLoading response
                preparationRun <- query @XeroTimesheetPreparationRun |> fetchOne
                payItemResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                checklist <- callActionWithParams (SelectXeroTimesheetPreparationPeriodAction preparationRun.id)
                                    [("periodKey", fixturePeriodKey fixture)]
                                checklist `responseBodyShouldContain` "Xero account"
                                pure checklist
                payItemResponse `responseStatusShouldBe` status200
                payItemResponse `responseBodyShouldContain` "Xero account"
                payItemResponse `responseBodyShouldContain` "Account for new Xero pay items"
                assertEveryDialogSubmitUsesLoading payItemResponse
                payItemResponse `responseBodyShouldNotContain` "Managed pay items"
                payItemResponse `responseBodyShouldNotContain` "will be created"
                payItemResponse `responseBodyShouldNotContain` "Ordinary - "
                payItemResponse `responseBodyShouldNotContain` "Approve creation"
                payItemResponse `responseBodyShouldNotContain` "Earnings-rate mappings"
                payItemResponse `responseBodyShouldNotContain` "name=\"xeroEarningsRateSelection\""
                pendingPayItemDecisions <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, PayItemCreate) |> filterWhere (#decisionStatus, XeroTimesheetPreparationDecisionStatusEnumPending) |> fetchCount
                pendingPayItemDecisions `shouldSatisfy` (> 0)
                refreshedPreparationRun <- fetch preparationRun.id
                refreshedPreparationRun.status `shouldBe` ReadyForPreview

        it "creates proposed managed Xero pay items automatically when submitting from preparation" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                previousConnection <-
                    newRecord @XeroConnection
                        |> set #venueId (unpackId fixture.venue.id)
                        |> set #tenantId ("previous-submit-tenant" :: Text)
                        |> set #tenantName (Just "Previous Submit Company")
                        |> set #connectionStatus ("disconnected" :: Text)
                        |> set #scopes requiredXeroScopesText
                        |> set #encryptedRefreshToken ("previous-submit-token" :: Text)
                        |> set #connectedByUserId (Just (unpackId fixture.owner.id))
                        |> createRecord
                previousPayItem <-
                    newRecord @XeroImportedPayItem
                        |> set #venueId (unpackId fixture.venue.id)
                        |> set #xeroConnectionId (unpackId previousConnection.id)
                        |> set #xeroEarningsRateId ("previous-submit-earnings" :: Text)
                        |> set #name ("Previous submit ordinary hours" :: Text)
                        |> set #earningsType ("ordinarytimeearnings" :: Text)
                        |> set #rateType ("rateperunit" :: Text)
                        |> set #typeOfUnits ("hours" :: Text)
                        |> set #ratePerUnit 34.5
                        |> set #rawPayload Aeson.Null
                        |> set #importedByUserId (unpackId fixture.owner.id)
                        |> createRecord
                previousStaff <-
                    fixture.staffA
                        |> set #payAssignmentMode XeroRate
                        |> set #defaultAwardLevelId Nothing
                        |> set #importedXeroPayItemId (Just previousPayItem.id)
                        |> updateRecord
                now <- getCurrentTime
                historicalEntry <- createTimesheetEntryRecord fixture.venue previousStaff (addDays 1 fixture.periodStart)
                historicalTiming <- either (\reason -> expectationFailure (cs (tshow reason)) >> fail "invalid test timing") pure (decodeTimesheetTiming historicalEntry)
                (historicalStaffPayVersion, historicalShiftTypePayVersion) <- ensurePayVersionsForTimesheetApproval fixture.owner.id historicalTiming historicalEntry
                lockPayVersionsForApproval fixture.owner.id now historicalStaffPayVersion historicalShiftTypePayVersion
                _ <- Test.Support.withLegacyPayBackfillFixture do
                    historicalEntry
                        |> approveEntryWithVersions historicalStaffPayVersion historicalShiftTypePayVersion fixture.owner now
                        |> updateRecord
                Right 1 <- backfillApprovedTimesheetPayCalculations
                pure ()
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #tenantId ("tenant-id" :: Text)
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                existingRates <- query @XeroEarningsRate |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ existingRates \rate ->
                    rate
                        |> set #isActive False
                        |> updateRecord
                        >>= const (pure ())
                existingMappings <- query @XeroEarningsRateMapping |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ existingMappings \mapping ->
                    mapping
                        |> set #mappingStatus XeroEarningsRateMappingStatusEnumStale
                        |> updateRecord
                        >>= const (pure ())
                _ <- createXeroEarningsRateRecord fixture.connection "Ordinary Hours" "earnings-account-code"
                requestsRef <- liftIO $ IORef.newIORef []
                remoteTimesheetsResultRef <- liftIO $ IORef.newIORef (Right [])
                timesheetFetchCountRef <- liftIO $ IORef.newIORef (0 :: Int)
                let tokenResponse = XeroTokenResponse "submit-access-token" "submit-refresh-token" 1800 (Just requiredXeroScopesText)
                baseClient <- referenceSyncXeroClientForFixture tokenResponse fixture.connection
                let xeroClient = (payItemCreateXeroClient tokenResponse requestsRef)
                        { fetchPayrollEmployees = baseClient.fetchPayrollEmployees
                        , fetchPayrollCalendars = baseClient.fetchPayrollCalendars
                        , fetchAccounts = baseClient.fetchAccounts
                        , fetchPayrollSettingsAccounts = baseClient.fetchPayrollSettingsAccounts
                        , fetchPayRuns = baseClient.fetchPayRuns
                        , fetchTimesheetsForPeriod = \_ _ _ _ _ -> do
                            IORef.modifyIORef' timesheetFetchCountRef (+ 1)
                            IORef.readIORef remoteTimesheetsResultRef
                        }
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]
                run <- query @XeroTimesheetPreparationRun |> fetchOne
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction run.id)
                                    [("periodKey", fixturePeriodKey fixture)]

                payItemDecisions <-
                    query @XeroTimesheetPreparationDecision
                        |> filterWhere (#xeroTimesheetPreparationRunId, unpackId run.id)
                        |> filterWhere (#decisionKind, PayItemCreate)
                        |> fetch
                forM_ payItemDecisions \decision ->
                    decision
                        |> set #decisionStatus Dismissed
                        |> updateRecord
                        >>= const (pure ())

                approvalResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (ApproveXeroTimesheetPreparationPayItemsAction run.id)
                                    [("accountCode", "477")]

                approvalResponse `responseStatusShouldBe` status200
                approvalResponse `responseBodyShouldContain` "Choose shifts for Xero"
                approvalResponse `responseBodyShouldNotContain` "Unselected existing content for those employees is removed."
                approvalResponse `responseBodyShouldNotContain` "Employees with no selected shifts remain untouched."
                approvalResponse `responseBodyShouldNotContain` "Choose shifts…"
                approvalResponse `responseBodyShouldContain` "Confirm and submit"
                approvalResponse `responseBodyShouldContain` "/SubmitXeroShiftSelection"
                approvalResponse `responseBodyShouldNotContain` "Approved shifts"
                approvalResponse `responseBodyShouldNotContain` "Estimated wages"
                approvalResponse `responseBodyShouldNotContain` "Managed Xero pay item requirements must be matched or created before timesheet readiness."
                approvalResponse `responseBodyShouldNotContain` "Employee-level preview rows will be finalized"
                approvalRequests <- liftIO $ IORef.readIORef requestsRef
                approvalRequests `shouldBe` []
                pendingAfterApproval <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, PayItemCreate) |> filterWhere (#decisionStatus, XeroTimesheetPreparationDecisionStatusEnumPending) |> fetchCount
                pendingAfterApproval `shouldBe` 0
                appliedAfterApproval <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, PayItemCreate) |> filterWhere (#decisionStatus, Applied) |> fetchCount
                appliedAfterApproval `shouldSatisfy` (> 0)

                priorRun <-
                    newRecord @XeroSubmissionRun
                        |> set #venueId (unpackId fixture.venue.id)
                        |> set #xeroConnectionId (unpackId fixture.connection.id)
                        |> set #submittedByUserId (unpackId fixture.owner.id)
                        |> set #payPeriodStart fixture.periodStart
                        |> set #payPeriodEnd fixture.periodEnd
                        |> set #sourceKind ApprovedTimesheets
                        |> set #status XeroSubmissionRunStatusEnumSubmitted
                        |> set #previewPayloadJson (Aeson.object [])
                        |> set #readinessSnapshotJson (Aeson.object [])
                        |> set #xeroDuplicateCheckJson (Aeson.object [])
                        |> createRecord
                priorSubmission <-
                    newRecord @XeroTimesheetSubmission
                        |> set #xeroSubmissionRunId (unpackId priorRun.id)
                        |> set #venueId (unpackId fixture.venue.id)
                        |> set #xeroConnectionId (unpackId fixture.connection.id)
                        |> set #staffId (unpackId fixture.staffA.id)
                        |> set #xeroEmployeeId ("employee-a" :: Text)
                        |> set #payPeriodStart fixture.periodStart
                        |> set #payPeriodEnd fixture.periodEnd
                        |> set #status XeroTimesheetSubmissionStatusEnumSubmitted
                        |> set #idempotencyKey ("prior-key" :: Text)
                        |> set #requestPayloadJson (Aeson.object [])
                        |> set #responsePayloadJson (Aeson.object [])
                        |> set #xeroTimesheetId (Just "missing-draft-id")
                        |> set #xeroTimesheetStatus (Just "DRAFT")
                        |> createRecord

                liftIO $ IORef.writeIORef remoteTimesheetsResultRef (Left (XeroHttpError "confirmation must not fetch Xero timesheets"))
                confirmationResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction (ConfirmXeroTimesheetPreparationSubmissionAction run.id)

                confirmationResponse `responseStatusShouldBe` status200
                confirmationResponse `responseBodyShouldNotContain` "Unselected existing content for those employees is removed."
                confirmationResponse `responseBodyShouldContain` "Confirm and submit"
                confirmationResponse `responseBodyShouldNotContain` "Latest Xero check"
                confirmationResponse `responseBodyShouldContain` "/SubmitXeroShiftSelection"
                liftIO (IORef.readIORef timesheetFetchCountRef) `shouldReturn` 0

                liftIO $ IORef.writeIORef remoteTimesheetsResultRef (Right [])
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                submitSelectedShifts run.id

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Submitted Xero draft timesheets."
                response `responseBodyShouldContain` "id=\"dialog-overlay-mount\" hx-swap-oob=\"innerHTML\""
                liftIO (IORef.readIORef timesheetFetchCountRef) `shouldReturn` 1
                createRequests <- liftIO $ IORef.readIORef requestsRef
                length createRequests `shouldSatisfy` (> 0)
                refreshedRun <- fetch run.id
                refreshedRun.status `shouldBe` XeroTimesheetPreparationRunStatusEnumSubmitted
                submissionRun <- query @XeroSubmissionRun |> filterWhere (#status, XeroSubmissionRunStatusEnumSubmitted) |> fetchOne
                submissionRun.status `shouldBe` XeroSubmissionRunStatusEnumSubmitted
                pendingPayItemDecisions <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, PayItemCreate) |> filterWhere (#decisionStatus, XeroTimesheetPreparationDecisionStatusEnumPending) |> fetchCount
                pendingPayItemDecisions `shouldBe` 0

        it "reports unverified managed pay item creation during submission" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #tenantId ("tenant-id" :: Text)
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                existingRates <- query @XeroEarningsRate |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetch
                forM_ existingRates \rate ->
                    rate
                        |> set #isActive False
                        |> updateRecord
                        >>= const (pure ())
                _ <- createXeroEarningsRateRecord fixture.connection "Ordinary Hours" "earnings-account-code"
                requestsRef <- liftIO $ IORef.newIORef []
                let tokenResponse = XeroTokenResponse "submit-access-token" "submit-refresh-token" 1800 (Just requiredXeroScopesText)
                baseClient <- referenceSyncXeroClientForFixture tokenResponse fixture.connection
                let xeroClient = (payItemCreateXeroClientWithVerifiedLimit tokenResponse requestsRef (Just 0))
                        { fetchPayrollEmployees = baseClient.fetchPayrollEmployees
                        , fetchPayrollCalendars = baseClient.fetchPayrollCalendars
                        , fetchAccounts = baseClient.fetchAccounts
                        , fetchPayrollSettingsAccounts = baseClient.fetchPayrollSettingsAccounts
                        , fetchPayRuns = baseClient.fetchPayRuns
                        }
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams RunXeroTimesheetPreparationAction
                                    [("periodKey", fixturePeriodKey fixture)]
                run <- query @XeroTimesheetPreparationRun |> fetchOne
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction run.id)
                                    [("periodKey", fixturePeriodKey fixture)]
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (ApproveXeroTimesheetPreparationPayItemsAction run.id)
                                    [("accountCode", "477")]

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                submitSelectedShifts run.id

                response `responseStatusShouldBe` status200
                -- Owners get a plain message; the pay-item detail is internal.
                response `responseBodyShouldContain` "Bepis couldn't prepare these timesheets for Xero."
                response `responseBodyShouldNotContain` "Still missing:"
                response `responseBodyShouldNotContain` "Managed Xero pay item requirements must be matched or created before timesheet readiness."
                createRequests <- liftIO $ IORef.readIORef requestsRef
                length createRequests `shouldBe` 1
                refreshedRun <- fetch run.id
                refreshedRun.status `shouldNotBe` XeroTimesheetPreparationRunStatusEnumSubmitted

        it "uses the preparation period without a global payroll-calendar selection" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord

                pageResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    callAction XeroAction

                pageResponse `responseStatusShouldBe` status200
                pageResponse `responseBodyShouldNotContain` "Draft timesheet submission"
                pageResponse `responseBodyShouldNotContain` "name=\"periodKey\""
                pageResponse `responseBodyShouldContain` "Upload timesheets"
                pageResponse `responseBodyShouldNotContain` "warns before replacing a missing Bepis-created draft"

                xeroClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction RunXeroTimesheetPreparationAction
                preparationRunBeforeSelect <- query @XeroTimesheetPreparationRun |> fetchOne
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest xeroClient do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction preparationRunBeforeSelect.id)
                                    [("periodKey", fixturePeriodKey fixture)]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldNotContain` "Setup"
                response `responseBodyShouldNotContain` "name=\"xeroPayrollCalendarSelection\""
                preparationRun <- query @XeroTimesheetPreparationRun |> fetchOne
                preparationRun.selectedPayrollCalendarId `shouldBe` Just "calendar-preview"
                preparationRun.status `shouldBe` ReadyForPreview

        it "offers native reconnection instead of period progression when credentials cannot be refreshed" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" []
                _ <- fixture.connection |> set #encryptedRefreshToken ("invalid-fixture-token" :: Text) |> updateRecord
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction OpenXeroTimesheetPreparationAction
                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "href=\"/StartXeroConnection\""
                response `responseBodyShouldNotContain` "xero-preparation-period-form"
                response `responseBodyShouldNotContain` ">Continue<"
                run <- query @XeroTimesheetPreparationRun |> fetchOne
                run.status `shouldBe` NeedsReconnect
                run.selectedPeriodKey `shouldBe` Nothing
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        forM_
            [ ("empty", const (Right []), "This period no longer has a draft pay run in Xero.")
            , ("posted", \draft -> Right [draft { Xero.xeroPayRunStatus = Just "POSTED" }], "This period no longer has a draft pay run in Xero.")
            , ("unavailable", const (Left (XeroHttpError "draft query unavailable")), "Bepis couldn't reach Xero. Try again in a few minutes.")
            ] \(label, liveResult, expectedMessage) -> do
            it ("does not fall back to cached drafts when the live draft query is " <> label) $ withContext do
                withCleanDb do
                    fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                    payRun <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetchOne
                    encryptedToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                    _ <- fixture.connection |> set #encryptedRefreshToken encryptedToken |> updateRecord
                    baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "access-token" "refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                    let client = baseClient { fetchPayRuns = \_ _ _ -> pure (liveResult (xeroPayRunRefFromRecord payRun)) }
                    response <- withXeroConfigForTest (Right testXeroConfig) do
                        withXeroClientForTest client do
                            withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                                withRequestHeaders [("HX-Request", "true")] do
                                    callAction OpenXeroTimesheetPreparationAction
                    response `responseStatusShouldBe` status200
                    response `responseBodyShouldNotContain` ("value=\"" <> fixturePeriodKey fixture <> "\"")
                    when (label /= "unavailable") do
                        response `responseBodyShouldContain` "form=\"xero-preparation-period-form\" disabled=\"disabled\""
                    run <- query @XeroTimesheetPreparationRun |> fetchOne
                    rejected <- withXeroConfigForTest (Right testXeroConfig) do
                        withXeroClientForTest client do
                            withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                                withRequestHeaders [("HX-Request", "true")] do
                                    callActionWithParams (SelectXeroTimesheetPreparationPeriodAction run.id) [("periodKey", fixturePeriodKey fixture)]
                    rejected `responseBodyShouldContain` "Choose a Xero pay period"
                    unchanged <- fetch run.id
                    unchanged.selectedPeriodKey `shouldBe` Nothing
                    unchanged.selectedEntriesJson `shouldBe` Nothing
                    query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

            it ("blocks confirmation before remote timesheet reads or writes when the draft query becomes " <> label) $ withContext do
                withCleanDb do
                    fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                    run <- createPreparationRunForFixture fixture ReadyForPreview
                    payRun <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetchOne
                    encryptedToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                    _ <- fixture.connection |> set #encryptedRefreshToken encryptedToken |> updateRecord
                    baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "access-token" "refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                    calls <- IORef.newIORef ([] :: [Text])
                    let unexpected :: Text -> IO (Either XeroClientError result)
                        unexpected name = IORef.modifyIORef' calls (<> [name]) >> pure (Left (XeroHttpError "unexpected payroll operation"))
                        client = baseClient
                            { fetchPayRuns = \_ _ _ -> do
                                IORef.modifyIORef' calls (<> ["drafts"])
                                pure (liveResult (xeroPayRunRefFromRecord payRun))
                            , fetchTimesheetsForPeriod = \_ _ _ _ _ -> unexpected "timesheets"
                            , createEarningsRate = \_ _ _ _ -> unexpected "pay items"
                            , createTimesheetDraftV1 = \_ _ _ _ -> unexpected "create v1"
                            , createTimesheetDraftV2 = \_ _ _ _ -> unexpected "create v2"
                            , replaceTimesheetDraft = \_ _ _ _ _ -> unexpected "update"
                            }
                    response <- withXeroConfigForTest (Right testXeroConfig) do
                        withXeroClientForTest client do
                            withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                                withRequestHeaders [("HX-Request", "true")] do
                                    submitSelectedShifts run.id
                    response `responseStatusShouldBe` status200
                    response `responseBodyShouldContain` expectedMessage
                    response `responseBodyShouldNotContain` "draft query unavailable"
                    IORef.readIORef calls `shouldReturn` ["drafts"]
                    query @XeroSubmissionRun |> fetchCount `shouldReturn` 0
                    unchanged <- fetch run.id
                    unchanged.status `shouldNotBe` XeroTimesheetPreparationRunStatusEnumSubmitted
                    unchanged.selectedEntriesJson `shouldBe` run.selectedEntriesJson

        it "checks the selected calendar and period for remote timesheets only after final confirmation" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                markOtherFixtureStaffNotPaid fixture
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <-
                    fixture.connection
                        |> set #encryptedRefreshToken encryptedRefreshToken
                        |> updateRecord
                fetchPassivePublicationState `shouldReturn` ([], [], [])
                let remoteTimesheet =
                        XeroTimesheetRef
                            { xeroTimesheetId = Just "ts-existing"
                            , xeroTimesheetEmployeeId = "employee-a"
                            , xeroTimesheetStartDate = fixture.periodStart
                            , xeroTimesheetEndDate = fixture.periodEnd
                            , xeroTimesheetStatus = Just "APPROVED"
                            , xeroTimesheetHours = Nothing
                            , xeroTimesheetRaw = Aeson.object []
                            }
                baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                let client =
                        baseClient
                            { fetchTimesheetsForPeriod = \_ _ maybeCalendarId periodStart periodEnd ->
                                if maybeCalendarId == Just "calendar-preview"
                                    && periodStart == fixture.periodStart
                                    && periodEnd == fixture.periodEnd
                                    then pure (Right [remoteTimesheet])
                                    else pure (Left (XeroHttpError "duplicate check was not scoped to the selected calendar and period"))
                            }

                _ <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction RunXeroTimesheetPreparationAction
                preparationRunBeforeSelect <- query @XeroTimesheetPreparationRun |> fetchOne
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams (SelectXeroTimesheetPreparationPeriodAction preparationRunBeforeSelect.id)
                                    [("periodKey", fixturePeriodKey fixture)]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Choose shifts for Xero"
                response `responseBodyShouldNotContain` "Xero already has a non-draft timesheet for this employee and period"

                submissionResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                submitSelectedShifts preparationRunBeforeSelect.id

                submissionResponse `responseStatusShouldBe` status200
                submissionResponse `responseBodyShouldContain` "Xero submission blocked"
                submissionResponse `responseBodyShouldContain` "already has an approved timesheet in Xero for this pay period"
                submissionResponse `responseBodyShouldNotContain` "custom workbook"
                submissionResponse `responseBodyShouldContain` ">Back<"
                submissionResponse `responseBodyShouldNotContain` "Confirm and submit"

                backResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ShowXeroTimesheetPreparationSummaryAction preparationRunBeforeSelect.id)
                backResponse `responseStatusShouldBe` status200
                backResponse `responseBodyShouldContain` ("value=\"" <> fixturePeriodKey fixture <> "\" selected=\"selected\"")
                assertOnlyConnectionRefreshPublication (unpackId fixture.venue.id)

        it "rejects missing, malformed, and repeated nominal preparation payloads without mutation" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                accountSelectionBefore <-
                    query @XeroPayItemAccountCodeSelection
                        |> filterWhere (#venueId, unpackId fixture.venue.id)
                        |> fetchOneOrNothing
                let callWith params action =
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams action params

                missingPeriod <- callWith [] (SelectXeroTimesheetPreparationPeriodAction run.id)
                malformedStaff <-
                    callWith
                        [ ("staffId", "not-a-uuid")
                        , ("decision", "select_employee")
                        , ("xeroEmployeeSelection", "employee-1")
                        ]
                        (ApplyXeroTimesheetPreparationStaffDecisionAction run.id)
                missingStaff <-
                    callWith
                        [ ("decision", "select_employee")
                        , ("xeroEmployeeSelection", "employee-1")
                        ]
                        (ApplyXeroTimesheetPreparationStaffDecisionAction run.id)
                repeatedAccountCode <-
                    callWith
                        [("accountCode", "200"), ("accountCode", "477")]
                        (ApproveXeroTimesheetPreparationPayItemsAction run.id)

                missingPeriod `responseStatusShouldBe` status200
                missingPeriod `responseBodyShouldContain` "periodKey is required by the Surface request contract"
                malformedStaff `responseStatusShouldBe` status200
                malformedStaff `responseBodyShouldContain` "staffId must be a UUID"
                missingStaff `responseStatusShouldBe` status200
                missingStaff `responseBodyShouldContain` "staffId is required by the Surface request contract"
                repeatedAccountCode `responseStatusShouldBe` status200
                repeatedAccountCode `responseBodyShouldContain` "accountCode must be submitted once"
                refreshedRun <- fetch run.id
                refreshedRun.selectedPeriodKey `shouldBe` run.selectedPeriodKey
                refreshedRun.status `shouldBe` run.status
                refreshedRun.updatedAt `shouldBe` run.updatedAt
                accountSelectionAfter <-
                    query @XeroPayItemAccountCodeSelection
                        |> filterWhere (#venueId, unpackId fixture.venue.id)
                        |> fetchOneOrNothing
                accountSelectionAfter `shouldBe` accountSelectionBefore
                query @XeroTimesheetPreparationDecision |> fetchCount `shouldReturn` 0

        it "adds review approvals to an untouched period selection and leaves finished runs alone" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly"
                    [ Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                    , Preview.EntrySpec 1 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                    , Preview.EntrySpec 2 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                    ]
                [kept, first, second] <- pure (List.sortOn (.operationalDate) fixture.entries)
                -- Return two entries to the state Unapprove leaves, then select the
                -- period: its default selection is the one remaining approved entry.
                forM_ [first, second] \entry ->
                    entry
                        |> set #isApproved False
                        |> set #activePayCalculationId Nothing
                        |> set #legacyPayBackfillPending False
                        |> set #staffPayVersionId Nothing
                        |> set #shiftTypePayVersionId Nothing
                        |> set #approvedAt Nothing
                        |> set #approvedByUserId Nothing
                        |> updateRecord
                run <- createPreparationRunForFixture fixture ReadyForPreview
                finished <- createPreparationRunForFixture fixture XeroTimesheetPreparationRunStatusEnumSubmitted
                completedAt <- getCurrentTime
                finished <- finished |> set #completedAt (Just completedAt) |> updateRecord
                payRun <- query @XeroPayRun |> filterWhere (#xeroConnectionId, unpackId fixture.connection.id) |> fetchOne
                encryptedToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <- fixture.connection |> set #encryptedRefreshToken encryptedToken |> updateRecord
                baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "access-token" "refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                let client = baseClient { fetchPayRuns = \_ _ _ -> pure (Right [xeroPayRunRefFromRecord payRun]) }
                    callWith params action =
                        withXeroConfigForTest (Right testXeroConfig) do
                            withXeroClientForTest client do
                                withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                                    withRequestHeaders [("HX-Request", "true")] do
                                        callActionWithParams action params
                    selectedIds preparation = case preparation.selectedEntriesJson of
                        Just value | Aeson.Success identities <- Aeson.fromJSON value ->
                            List.sort (map (\identity -> identity.entryId) (identities :: [TimesheetSelectionIdentity]))
                        _ -> []
                    idsOf = List.sort . map (unpackId . (.id))
                selectedIds run `shouldBe` idsOf [kept]

                -- A finished run keeps its saved selection even when its review
                -- endpoint approves a listed row.
                finishedResponse <- callWith [] (ApproveXeroReviewTimesheetAction finished.id first.id)
                finishedResponse `responseStatusShouldBe` status200
                (.isApproved) <$> fetch first.id >>= (`shouldBe` True)
                finishedAfter <- fetch finished.id
                finishedAfter.selectedEntriesJson `shouldBe` finished.selectedEntriesJson
                finishedAfter.status `shouldBe` XeroTimesheetPreparationRunStatusEnumSubmitted
                -- The review run's default no longer matches the approved set, so it is
                -- left alone too; restore the state the review dialog would show.
                _ <- fetch first.id >>= \entry -> entry
                    |> set #isApproved False |> set #activePayCalculationId Nothing |> set #legacyPayBackfillPending False
                    |> set #staffPayVersionId Nothing |> set #shiftTypePayVersionId Nothing
                    |> set #approvedAt Nothing |> set #approvedByUserId Nothing |> updateRecord

                rowApproved <- callWith [] (ApproveXeroReviewTimesheetAction run.id first.id)
                rowApproved `responseStatusShouldBe` status200
                rowApproved `responseBodyShouldContain` ("data-unapproved-timesheet-id=\"" <> tshow second.id)
                afterRow <- fetch run.id
                selectedIds afterRow `shouldBe` idsOf [kept, first]
                afterRow.previewPayloadJson `shouldBe` Aeson.object []
                afterRow.selectedPeriodKey `shouldBe` run.selectedPeriodKey
                afterRow.payPeriodStart `shouldBe` run.payPeriodStart
                afterRow.payPeriodEnd `shouldBe` run.payPeriodEnd
                afterRow.xeroSubmissionRunId `shouldBe` Nothing

                allApproved <- callWith [("reviewTimesheetEntryIds", cs (Aeson.encode [second.id]))] (ApproveAllXeroReviewTimesheetsAction run.id)
                allApproved `responseStatusShouldBe` status200
                -- The last row approved: the review continues straight to the
                -- checklist, with every approved shift selected.
                allApproved `responseBodyShouldNotContain` "Unapproved timesheets in this pay period"
                allApproved `responseBodyShouldContain` "Choose shifts for Xero"
                allApproved `responseBodyShouldContain` ">3</output> shifts selected"
                afterAll <- fetch run.id
                selectedIds afterAll `shouldBe` idsOf [kept, first, second]
                afterAll.selectedPeriodKey `shouldBe` run.selectedPeriodKey
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        it "approves reviewed pay-period rows in place, keeps refused rows, and continues once none remain" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly"
                    [ Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                    , Preview.EntrySpec 1 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)
                    ]
                run <- createPreparationRunForFixture fixture ReadyForPreview
                -- Return the fixture's approvable entries to the unapproved state
                -- the ordinary Unapprove action leaves behind.
                [first, second] <- forM (List.sortOn (.operationalDate) fixture.entries) \entry ->
                    entry
                        |> set #isApproved False
                        |> set #activePayCalculationId Nothing
                        |> set #legacyPayBackfillPending False
                        |> set #staffPayVersionId Nothing
                        |> set #shiftTypePayVersionId Nothing
                        |> set #approvedAt Nothing
                        |> set #approvedByUserId Nothing
                        |> updateRecord
                -- Roster-only staff on a staff-default shift type have no pay
                -- facts, so the ordinary approval engine refuses this entry.
                blocked <- createStaffRecord fixture.venue Nothing "Blocked" "Worker"
                    >>= updateRecord . set #payAssignmentMode RosterOnly . set #defaultAwardLevelId Nothing . set #importedXeroPayItemId Nothing
                unpaidShiftType <- newRecord @ShiftType
                    |> set #venueId (unpackId fixture.venue.id)
                    |> set #name ("Unpaid review" :: Text)
                    |> set #sortOrder 1
                    |> set #isActive True
                    |> createRecord
                refused <- Fixture.createTimesheetEntryRecordForShiftType fixture.venue blocked unpaidShiftType (addDays 2 fixture.periodStart)
                let callWith params action =
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callActionWithParams action params
                    rowMarker entry = "data-unapproved-timesheet-id=\"" <> tshow entry.id
                    idsParam entries = ("reviewTimesheetEntryIds", cs (Aeson.encode (map (.id) entries)))
                    refusalMessage = "This Timesheet approval is still blocked by current pay facts or Xero mappings."
                    approvalEvents = query @LiveInvalidationEvent |> filterWhere (#source, "timesheet.approve" :: Text) |> fetchCount

                rowApproved <- callWith [] (ApproveXeroReviewTimesheetAction run.id first.id)
                rowApproved `responseStatusShouldBe` status200
                rowApproved `responseBodyShouldContain` "Unapproved timesheets in this pay period"
                rowApproved `responseBodyShouldContain` "These timesheets are unapproved and will not be uploaded to Xero."
                rowApproved `responseBodyShouldNotContain` "Continue with the approved timesheets only?"
                rowApproved `responseBodyShouldContain` "Approve all"
                rowApproved `responseBodyShouldContain` ("/ApproveXeroReviewTimesheet?xeroTimesheetPreparationRunId=" <> tshow run.id <> "&amp;timesheetEntryId=" <> tshow second.id)
                rowApproved `responseBodyShouldNotContain` rowMarker first
                rowApproved `responseBodyShouldContain` rowMarker second
                rowApproved `responseBodyShouldContain` "Continue anyway"
                rowApproved `responseBodyShouldContain` ("/ConfirmXeroTimesheetPreparationSubmission?xeroTimesheetPreparationRunId=" <> tshow run.id)
                (.isApproved) <$> fetch first.id >>= (`shouldBe` True)
                approvalEvents >>= (`shouldBe` 1)

                allApproved <- callWith [idsParam [second, refused]] (ApproveAllXeroReviewTimesheetsAction run.id)
                allApproved `responseStatusShouldBe` status200
                allApproved `responseBodyShouldNotContain` rowMarker second
                allApproved `responseBodyShouldContain` rowMarker refused
                allApproved `responseBodyShouldContain` refusalMessage
                allApproved `responseBodyShouldContain` "Continue anyway"
                (.isApproved) <$> fetch second.id >>= (`shouldBe` True)
                (.isApproved) <$> fetch refused.id >>= (`shouldBe` False)
                approvalEvents >>= (`shouldBe` 2)

                deletedAt <- getCurrentTime
                _ <- refused |> set #deletedAt (Just deletedAt) |> updateRecord
                cleared <- callWith [] (ApproveXeroReviewTimesheetAction run.id refused.id)
                cleared `responseStatusShouldBe` status200
                -- No listed row remains, so the response is the review's
                -- continuation, not another review dialog.
                cleared `responseBodyShouldNotContain` "Unapproved timesheets in this pay period"
                cleared `responseBodyShouldNotContain` "Continue anyway"
                approvalEvents >>= (`shouldBe` 2)
                refreshedRun <- fetch run.id
                refreshedRun.status `shouldBe` run.status
                -- The saved selection no longer equals the approved default, as after
                -- a checklist edit, so review approvals leave it untouched.
                refreshedRun.selectedEntriesJson `shouldBe` run.selectedEntriesJson
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        it "automatically repairs only selected approvals and retains valid selection identities without repairing passive reads" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0), Preview.EntrySpec 1 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <- fixture.connection |> set #encryptedRefreshToken encryptedRefreshToken |> set #encryptedAccessToken Nothing |> updateRecord
                entries <- query @TimesheetEntry |> orderBy #startsAt |> fetch
                entry <- maybe (fail "expected selected entry") pure (listToMaybe entries)
                run <- run |> set #selectedEntriesJson (Just (Aeson.toJSON [timesheetSelectionIdentity entry])) |> updateRecord
                calculations <- query @TimesheetPayCalculation |> fetch
                Exception.bracket_
                    (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations DISABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations ENABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (forM_ calculations (\calculation -> calculation |> set #sealedAt Nothing |> updateRecord >>= const (pure ())))
                withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id $ withCurrentControllerContext do
                    _ <- loadXeroTimesheetPreparationView run.id
                    unchanged <- fetch entry.id
                    unchanged.activePayCalculationId `shouldBe` entry.activePayCalculationId
                    client <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                    response <- withXeroConfigForTest (Right testXeroConfig) do
                        withXeroClientForTest client do
                            withRequestHeaders [("HX-Request", "true")] do
                                submitSelectedShifts run.id
                    response `responseStatusShouldBe` status200
                    response `responseBodyShouldContain` "Approvals changed during preparation"
                    response `responseBodyShouldContain` "Confirm and submit"
                    response `responseBodyShouldNotContain` "Refresh approval"
                    query @XeroSubmissionRun |> fetchCount `shouldReturn` 0
                    repairedRun <- fetch run.id
                    repaired <- fetch entry.id
                    repaired.activePayCalculationId `shouldNotBe` entry.activePayCalculationId
                    repairedRun.selectedEntriesJson `shouldBe` Just (Aeson.toJSON [timesheetSelectionIdentity repaired])
                    forM_ (drop 1 entries) \unselected -> do
                        unchangedOther <- fetch unselected.id
                        unchangedOther.activePayCalculationId `shouldBe` unselected.activePayCalculationId
                    countBefore <- query @TimesheetPayCalculation |> fetchCount
                    _ <- recoverPreparationApprovals repairedRun
                    query @TimesheetPayCalculation |> fetchCount `shouldReturn` countBefore

        it "rejects stale and empty checklist confirmations before submitting" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                entry <- query @TimesheetEntry |> fetchOne
                let token = cs (encodeTimesheetSelectionIdentity (timesheetSelectionIdentity entry))
                stale <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (SubmitXeroShiftSelectionAction run.id)
                            [("selectionRunUpdatedAt", cs (tshow (addUTCTime (-1) run.updatedAt))), ("selectedTimesheetEntries", token)]
                stale `responseBodyShouldContain` "Preparation changed"
                empty <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (SubmitXeroShiftSelectionAction run.id)
                            [("selectionRunUpdatedAt", cs (tshow run.updatedAt)), ("selectedTimesheetEntries", "")]
                empty `responseBodyShouldContain` "Select at least one"
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0
                unchanged <- fetch run.id
                unchanged.selectedEntriesJson `shouldBe` run.selectedEntriesJson
                unchanged.updatedAt `shouldBe` run.updatedAt

        it "shows the empty checklist rather than a blocked dialog when no shifts are eligible" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" []
                run <- createPreparationRunForFixture fixture ReadyForPreview
                forM_ [Nothing, Just (Aeson.Array mempty)] \selection -> do
                    _ <- run |> set #selectedEntriesJson selection |> updateRecord
                    response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction (RunXeroTimesheetPreparationSubmissionAction run.id)
                    response `responseBodyShouldContain` "Choose shifts for Xero"
                    response `responseBodyShouldContain` "timesheet-selection-form"
                    response `responseBodyShouldContain` "Confirm and submit"
                    response `responseBodyShouldContain` "disabled=\"disabled\""
                    response `responseBodyShouldNotContain` "Xero submission blocked"
                    response `responseBodyShouldNotContain` "type=\"checkbox\""
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        it "reopens the checklist without writes for retired confirmation endpoints" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture ReadyForPreview
                forM_ [RunXeroTimesheetPreparationSubmissionAction run.id, SubmitXeroTimesheetPreparationAction run.id] \action -> do
                    response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callAction action
                    response `responseBodyShouldContain` "Choose shifts for Xero"
                    response `responseBodyShouldContain` "Confirm and submit"
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        it "rejects selection changes during remote reconciliation at the reservation lock before provider writes" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture ReadyForPreview
                encryptedRefreshToken <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
                _ <- fixture.connection |> set #encryptedRefreshToken encryptedRefreshToken |> set #encryptedAccessToken Nothing |> updateRecord
                baseClient <- referenceSyncXeroClientForFixture (XeroTokenResponse "prepare-access-token" "prepare-refresh-token" 1800 (Just requiredXeroScopesText)) fixture.connection
                writes <- IORef.newIORef (0 :: Int)
                reads <- IORef.newIORef (0 :: Int)
                let client = baseClient
                        { fetchTimesheetsForPeriod = \_ _ _ _ _ -> do
                            IORef.modifyIORef' reads (+ 1)
                            latest <- fetch run.id
                            _ <- latest |> set #selectedEntriesJson (Just (Aeson.toJSON ([] :: [TimesheetSelectionIdentity]))) |> updateRecord
                            pure (Right [])
                        , createTimesheetDraftV1 = \_ _ _ _ -> IORef.modifyIORef' writes (+ 1) >> pure (Right [])
                        , createTimesheetDraftV2 = \_ _ _ _ -> IORef.modifyIORef' writes (+ 1) >> pure (Right [])
                        , replaceTimesheetDraft = \_ _ _ _ _ -> IORef.modifyIORef' writes (+ 1) >> pure (Right [])
                        }
                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest client do
                        withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                submitSelectedShifts run.id
                response `responseBodyShouldNotContain` "Submitted Xero draft timesheets."
                IORef.readIORef reads `shouldReturn` 1
                IORef.readIORef writes `shouldReturn` 0
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0

        it "automatically attempted repairs roll back while mappings remain unavailable" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                calculation <- query @TimesheetPayCalculation |> fetchOne
                Exception.bracket_
                    (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations DISABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations ENABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (calculation |> set #sealedAt Nothing |> updateRecord >>= const (pure ()))
                mappings <- query @XeroEarningsRateMapping |> fetch
                forM_ mappings \mapping -> do
                    _ <- mapping |> set #mappingStatus XeroEarningsRateMappingStatusEnumStale |> set #xeroEarningsRateId Nothing |> updateRecord
                    pure ()
                requirements <- query @XeroPayItemRequirementRecord |> fetch
                forM_ requirements \requirement -> do
                    _ <- requirement |> set #requirementStatus XeroPayItemRequirementStatusEnumProposed |> set #xeroEarningsRateId Nothing |> updateRecord
                    pure ()
                countBefore <- query @TimesheetPayCalculation |> fetchCount
                response <- withFreshPreparationClient fixture do
                    withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams (SelectXeroTimesheetPreparationPeriodAction run.id)
                                [("periodKey", fixturePeriodKey fixture)]
                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Xero submission blocked"
                response `responseBodyShouldNotContain` "Refresh approval"
                repairedRun <- fetch run.id
                repairedRun.selectedEntriesJson `shouldBe` run.selectedEntriesJson
                query @TimesheetPayCalculation |> fetchCount `shouldReturn` countBefore
                query @XeroSubmissionRun |> fetchCount `shouldReturn` 0
                reloaded <- fetch calculation.id
                reloaded.sealedAt `shouldBe` Nothing

        forM_
            [ ("tolerates a lock timeout during approval recovery without partial writes",
               "CREATE TRIGGER test_reject_preparation_recovery BEFORE UPDATE ON xero_timesheet_preparation_runs FOR EACH ROW EXECUTE FUNCTION test_reject_preparation_recovery('55P03')",
               \result -> result `shouldSatisfy` isRight)
            , ("propagates non-lock database errors during approval recovery without partial writes",
               "CREATE TRIGGER test_reject_preparation_recovery BEFORE UPDATE ON xero_timesheet_preparation_runs FOR EACH ROW EXECUTE FUNCTION test_reject_preparation_recovery('23514')",
               \result -> result `shouldSatisfy` either (Text.isInfixOf "forced preparation recovery failure" . tshow) (const False))
            ] \(description, triggerSql, assertOutcome) ->
                it description $ withContext do
                    withCleanDb do
                        fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                        run <- createPreparationRunForFixture fixture NeedsApproval
                        calculation <- query @TimesheetPayCalculation |> fetchOne
                        Exception.bracket_
                            (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations DISABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                            (unsafeSqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations ENABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                            (calculation |> set #sealedAt Nothing |> updateRecord >>= const (pure ()))
                        countBefore <- query @TimesheetPayCalculation |> fetchCount
                        Exception.bracket_
                            (do
                                unsafeSqlExecDiscardResult "CREATE FUNCTION test_reject_preparation_recovery() RETURNS trigger AS $$ BEGIN RAISE EXCEPTION 'forced preparation recovery failure' USING ERRCODE = TG_ARGV[0]; END $$ LANGUAGE plpgsql" ()
                                unsafeSqlExecDiscardResult triggerSql ())
                            (do
                                unsafeSqlExecDiscardResult "DROP TRIGGER IF EXISTS test_reject_preparation_recovery ON xero_timesheet_preparation_runs" ()
                                unsafeSqlExecDiscardResult "DROP FUNCTION IF EXISTS test_reject_preparation_recovery()" ()) do
                                result <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id $ withCurrentControllerContext do
                                    Exception.try @HasqlSessionError (recoverPreparationApprovals run)
                                assertOutcome result
                        query @TimesheetPayCalculation |> fetchCount `shouldReturn` countBefore
                        unchanged <- fetch run.id
                        unchanged.selectedEntriesJson `shouldBe` run.selectedEntriesJson
                        unchanged.updatedAt `shouldBe` run.updatedAt
                        reloaded <- fetch calculation.id
                        reloaded.sealedAt `shouldBe` Nothing

        it "performs no pay-item decision or account-code writes when ledger requirements are blocked" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                _ <- ensureXeroAccountRecord fixture.connection "477" "Payroll expense"
                calculation <- query @TimesheetPayCalculation |> fetchOne
                Exception.bracket_
                    (sqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations DISABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (sqlExecDiscardResult "ALTER TABLE timesheet_pay_calculations ENABLE TRIGGER enforce_timesheet_pay_calculations_immutable" ())
                    (calculation |> set #sealedAt Nothing |> updateRecord >>= const (pure ()))
                selectionBefore <- query @XeroPayItemAccountCodeSelection |> fetchOne
                decisionCountBefore <- query @XeroTimesheetPreparationDecision |> fetchCount

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApproveXeroTimesheetPreparationPayItemsAction run.id) [("accountCode", "477")]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Bepis couldn't prepare these timesheets for Xero."
                response `responseBodyShouldNotContain` "pay-ledger"
                selectionAfter <- fetch selectionBefore.id
                selectionAfter.updatedAt `shouldBe` selectionBefore.updatedAt
                query @XeroTimesheetPreparationDecision |> fetchCount `shouldReturn` decisionCountBefore

        it "performs no pay-item writes for an invalid complete selected period" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                run <- createPreparationRunForFixture fixture NeedsApproval
                _ <- ensureXeroAccountRecord fixture.connection "477" "Payroll expense"
                invalidRun <- run |> set #selectedPeriodKey (Just "calendar-preview:malformed-period") |> updateRecord
                selectionBefore <- query @XeroPayItemAccountCodeSelection |> fetchOne
                decisionCountBefore <- query @XeroTimesheetPreparationDecision |> fetchCount

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApproveXeroTimesheetPreparationPayItemsAction invalidRun.id) [("accountCode", "477")]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "complete Xero pay period"
                selectionAfter <- fetch selectionBefore.id
                selectionAfter.updatedAt `shouldBe` selectionBefore.updatedAt
                query @XeroTimesheetPreparationDecision |> fetchCount `shouldReturn` decisionCountBefore

        it "saves untouched unmatched staff as not paid through Xero on Continue" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                mappings <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetch
                forM_ mappings \mapping ->
                    mapping
                        |> set #mappingStatus XeroStaffMappingStatusEnumStale
                        |> set #xeroEmployeeId Nothing
                        |> updateRecord
                        >>= const (pure ())
                run <- createPreparationRunForFixture fixture NeedsApproval

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ContinueXeroTimesheetPreparationStaffStepAction run.id)

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Choose shifts for Xero"
                response `responseBodyShouldNotContain` "Xero submission blocked"
                response `responseBodyShouldNotContain` "type=\"checkbox\""
                mapping <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetchOne
                mapping.mappingStatus `shouldBe` NotApplicable
                mapping.xeroEmployeeId `shouldBe` Nothing
                decision <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffNotPaid) |> fetchOne
                decision.decisionStatus `shouldBe` Applied
                staffStepApprovals <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffStepApproved) |> filterWhere (#decisionStatus, Applied) |> fetchCount
                staffStepApprovals `shouldBe` 1

        it "persists not-paid decisions from the guided preparation modal" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                mappings <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetch
                forM_ mappings \mapping ->
                    mapping
                        |> set #mappingStatus XeroStaffMappingStatusEnumStale
                        |> updateRecord
                        >>= const (pure ())
                run <- createPreparationRunForFixture fixture NeedsApproval

                response <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApplyXeroTimesheetPreparationStaffDecisionAction run.id)
                            [ ("staffId", idToParam fixture.staffA.id)
                            , ("decision", "select_employee")
                            , ("xeroEmployeeSelection", "not_applicable")
                            ]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldNotContain` "Persistently marked as not paid through Xero."
                matchedResponse <- withPasskeyVerifiedUserAndCurrentVenue fixture.owner fixture.venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ShowXeroTimesheetPreparationStaffMappingsFragmentAction run.id)
                            [ ("showMatched", "true")
                            , ("editStaffId", idToParam fixture.staffA.id)
                            ]
                matchedResponse `responseStatusShouldBe` status200
                matchedResponse `responseBodyShouldContain` "Not paid through Xero"
                matchedResponse `responseBodyShouldContain` "value=\"not_applicable\" selected"
                matchedResponse `responseBodyShouldContain` "hx-trigger=\"change, submit\""
                matchedResponse `responseBodyShouldNotContain` "Choose Xero employee"
                matchedResponse `responseBodyShouldNotContain` ">Save</button>"
                matchedResponse `responseBodyShouldNotContain` "Edit"
                mapping <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staffA.id) |> fetchOne
                mapping.mappingStatus `shouldBe` NotApplicable
                mapping.xeroEmployeeId `shouldBe` Nothing
                decision <- query @XeroTimesheetPreparationDecision |> filterWhere (#decisionKind, StaffNotPaid) |> fetchOne
                decision.decisionStatus `shouldBe` Applied
                decision.decidedByUserId `shouldBe` Just (unpackId fixture.owner.id)

        it "blocks non-owner venue roles from Xero preparation page and actions" $ withContext do
            withCleanDb do
                fixture <- Preview.createPreviewFixture "weekly" [Preview.EntrySpec 0 Preview.fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]
                manager <- createUserRecord "xero-timesheet-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord fixture.venue manager Manager

                pageResponse <- withPasskeyVerifiedUserAndCurrentVenue manager fixture.venue.id do
                    callAction XeroAction
                openPreparationResponse <- withPasskeyVerifiedUserAndCurrentVenue manager fixture.venue.id do
                    callAction OpenXeroTimesheetPreparationAction
                runPreparationResponse <- withPasskeyVerifiedUserAndCurrentVenue manager fixture.venue.id do
                    callAction RunXeroTimesheetPreparationAction
                waitFragmentResponse <- withPasskeyVerifiedUserAndCurrentVenue manager fixture.venue.id do
                    callAction ShowadminXeroTimesheetPreparationWaitLiveFragmentAction

                pageResponse `responseStatusShouldBe` status302
                openPreparationResponse `responseStatusShouldBe` status302
                runPreparationResponse `responseStatusShouldBe` status302
                waitFragmentResponse `responseStatusShouldBe` status302
                runCount <- query @XeroSubmissionRun |> fetchCount
                runCount `shouldBe` 0
                preparationRunCount <- query @XeroTimesheetPreparationRun |> fetchCount
                preparationRunCount `shouldBe` 0

        it "records Xero payroll reference sync failures without storing stale rows" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Sync Failure Venue"
                admin <- createUserRecordWithPlatformRole "xero-sync-failure@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue admin VenueOwner
                connection <- createSyncableXeroConnection venue admin

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (failingRefreshXeroClient "refresh denied") do
                        withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                            callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                employeeCount <- query @XeroEmployee |> fetchCount
                employeeCount `shouldBe` 0
                syncRun <- query @XeroSyncRun |> fetchOne
                syncRun.syncStatus `shouldBe` XeroSyncStatusEnumFailed
                syncRun.errorMessage `shouldBe` Just "Xero refresh_access sync failed: provider request could not be completed."
                updatedConnection <- fetch connection.id
                updatedConnection.lastError `shouldBe` Just "Xero refresh_access sync failed: provider request could not be completed."

        it "marks Xero connections as reconnect required when refresh tokens expire" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Expired Refresh Venue"
                owner <- createUserRecordWithPlatformRole "xero-expired-refresh@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (failingRefreshXeroClient "{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token has expired\"}") do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status302
                updatedConnection <- fetch connection.id
                updatedConnection.connectionStatus `shouldBe` "reauthorization_required"
                updatedConnection.encryptedAccessToken `shouldBe` Nothing
                updatedConnection.lastError `shouldSatisfy` maybe False ("refresh token expired" `Text.isInfixOf`)
                pageResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callAction ShowadminXeroShellLiveFragmentAction
                pageResponse `responseBodyShouldContain` "reconnect required"
                pageResponse `responseBodyShouldContain` "Reconnect Xero to keep uploading timesheets."
                -- A working Reconnect button, not only Disconnect.
                pageResponse `responseBodyShouldContain` ">Reconnect Xero</button>"
                pageResponse `responseBodyShouldContain` (cs (pathTo StartXeroConnectionAction))
                pageResponse `responseBodyShouldNotContain` "Draft timesheet submission"
                pageResponse `responseBodyShouldNotContain` "id=\"xero-timesheets-data\""

        it "sends HTMX sync requests into the reconnect flow when the refresh token is expired" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero HTMX Expired Refresh Venue"
                owner <- createUserRecordWithPlatformRole "xero-htmx-expired-refresh@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (failingRefreshXeroClient "{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token has expired\"}") do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            withRequestHeaders [("HX-Request", "true")] do
                                callAction SyncXeroPayrollReferenceDataAction

                response `responseStatusShouldBe` status200
                responseHeaders response `shouldSatisfy` any (\(name, value) ->
                    let redirectTarget = cs value :: String
                     in name == "HX-Redirect" && "login.xero.com" `List.isInfixOf` redirectTarget && "state=" `List.isInfixOf` redirectTarget
                    )
                updatedConnection <- fetch connection.id
                updatedConnection.connectionStatus `shouldBe` "reauthorization_required"
                syncRun <- query @XeroSyncRun |> fetchOne
                syncRun.syncStatus `shouldBe` XeroSyncStatusEnumFailed
                [referenceJob] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                referenceJob.status `shouldBe` JobStatusFailed
                stateCount <- query @XeroOauthState |> fetchCount
                stateCount `shouldBe` 1

        it "queues reference sync from OAuth without requiring a follow-up browser request" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Auto Sync After Connect Venue"
                owner <- createUserRecord "xero-auto-sync-after-connect@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                oauthState <- createTestXeroOauthState venue owner "auto-sync-state" 600 Nothing
                let tokenResponse = XeroTokenResponse "auto-sync-access-token" "auto-sync-refresh-token" 1800 (Just requiredXeroScopesText)
                let tenant = XeroTenant "connection-auto-sync" "tenant-auto-sync" (Just "Auto Sync Demo Company")

                callbackResponse <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (successfulXeroClient tokenResponse [tenant]) do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            callActionWithParams XeroOAuthCallbackAction [("state", cs oauthState.stateToken), ("code", "auto-sync-code")]

                callbackResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders callbackResponse) `shouldBe` Just "http://localhost/Xero"
                [initialSyncJob] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                initialSyncJob.status `shouldBe` JobStatusNotStarted
                pageResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callActionWithParams XeroAction [("syncAfterConnect", "true")]
                pageResponse `responseStatusShouldBe` status200
                pageResponse `responseBodyShouldNotContain` "id=\"xero-auto-reference-sync\""
                pageResponse `responseBodyShouldNotContain` "hx-trigger=\"load\""

        it "rejects reconnect callbacks when Xero returns a different tenant" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Wrong Tenant Reconnect Venue"
                owner <- createUserRecord "xero-wrong-tenant-reconnect@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner >>= \record ->
                    record
                        |> set #connectionStatus "reauthorization_required"
                        |> set #lastError (Just "Expired refresh token")
                        |> updateRecord
                oauthState <- createTestXeroOauthState venue owner "wrong-tenant-state" 600 Nothing
                let tokenResponse = XeroTokenResponse "wrong-tenant-access-token" "wrong-tenant-refresh-token" 1800 (Just requiredXeroScopesText)
                let tenant = XeroTenant "connection-other" "tenant-other" (Just "Other Demo Company")

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (successfulXeroClient tokenResponse [tenant]) do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            callActionWithParams XeroOAuthCallbackAction [("state", cs oauthState.stateToken), ("code", "wrong-tenant-code")]

                response `responseStatusShouldBe` status302
                retainedConnection <- fetch connection.id
                retainedConnection.connectionStatus `shouldBe` "reauthorization_required"
                retainedConnection.tenantId `shouldBe` "tenant-existing"
                retainedConnection.tenantName `shouldBe` Just "Existing Demo Company"
                retainedConnection.lastError `shouldBe` Just "Expired refresh token"
                decryptXeroToken testXeroConfig.tokenEncryptionKey retainedConnection.encryptedRefreshToken `shouldBe` Right "existing-refresh-token"
                updatedState <- fetch oauthState.id
                updatedState.consumedAt `shouldSatisfy` isJust
                [auditEvent] <- query @AuditEvent |> filterWhere (#eventType, "xero_connection_failed" :: Text) |> fetch
                let failure = AesonTypes.parseMaybe (Aeson.withObject "payload" (Aeson..: "failure")) auditEvent.payload
                failure `shouldSatisfy` maybe False ("Reconnect must authorize Existing Demo Company" `Text.isInfixOf`)

        it "repairs an existing same-tenant Xero connection during reconnect" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Reconnect Repair Venue"
                owner <- createUserRecord "xero-reconnect-repair@example.com" "staff" True
                _ <- createVenueMembershipRecord venue owner VenueOwner
                connection <- createSyncableXeroConnection venue owner
                staleConnection <-
                    connection
                        |> set #connectionStatus "reauthorization_required"
                        |> set #lastError (Just "Expired refresh token")
                        |> updateRecord
                staff <- createStaffRecord venue (Just owner) "Mapped" "Worker"
                _ <- newRecord @XeroStaffMapping
                    |> set #venueId (unpackId venue.id)
                    |> set #staffId (unpackId staff.id)
                    |> set #xeroConnectionId (unpackId staleConnection.id)
                    |> set #xeroEmployeeId (Just "employee-existing")
                    |> set #mappingStatus XeroStaffMappingStatusEnumVerified
                    |> createRecord
                oauthState <- createTestXeroOauthState venue owner "repair-state" 600 Nothing
                let tokenResponse = XeroTokenResponse "repair-access-token" "repair-refresh-token" 1800 (Just requiredXeroScopesText)
                let tenant = XeroTenant "connection-repaired" "tenant-existing" (Just "Existing Demo Company")

                response <- withXeroConfigForTest (Right testXeroConfig) do
                    withXeroClientForTest (successfulXeroClient tokenResponse [tenant]) do
                        withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                            callActionWithParams XeroOAuthCallbackAction [("state", cs oauthState.stateToken), ("code", "repair-code")]

                response `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders response) `shouldBe` Just "http://localhost/Xero"
                connectionCount <- query @XeroConnection |> fetchCount
                connectionCount `shouldBe` 1
                repaired <- fetch staleConnection.id
                repaired.connectionStatus `shouldBe` "active"
                repaired.xeroConnectionRemoteId `shouldBe` Just "connection-repaired"
                repaired.lastError `shouldBe` Nothing
                [repairSyncJob] <- query @AppJob |> filterWhere (#jobKind, xeroReferenceSyncJobKind) |> fetch
                repairSyncJob.relatedId `shouldBe` Just (unpackId repaired.id)
                repairSyncJob.dedupeKey `shouldBe` Just (xeroReferenceSyncDedupeKey repaired)
                mapping <- query @XeroStaffMapping |> fetchOne
                mapping.xeroConnectionId `shouldBe` unpackId staleConnection.id

        it "rejects non-admin Xero connection actions" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Xero Non Admin Venue"
                manager <- createUserRecord "xero-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                oauthState <- createTestXeroOauthState venue manager "manager-state" 600 Nothing
                connection <- createActiveXeroConnection venue manager

                startResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction StartXeroConnectionAction
                callbackResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams XeroOAuthCallbackAction [("state", cs oauthState.stateToken), ("code", "code")]
                disconnectResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction DisconnectXeroConnectionAction

                startResponse `responseStatusShouldBe` status302
                callbackResponse `responseStatusShouldBe` status302
                disconnectResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders startResponse) `shouldBe` Just "http://localhost/RosterWeeks"
                lookup "Location" (responseHeaders callbackResponse) `shouldBe` Just "http://localhost/RosterWeeks"
                lookup "Location" (responseHeaders disconnectResponse) `shouldBe` Just "http://localhost/RosterWeeks"
                retainedConnection <- fetch connection.id
                retainedConnection.connectionStatus `shouldBe` "active"


