module Test.Controller.ExportsSpec where

import Application.EmailDelivery (emailDeliveryJobKind)
import Application.Fixture.PayrollFixtures (createAndApproveEntry,
                                            seedWeekDayNames)
import Application.Helper.Export
import Application.Helper.Export.Failure
import Application.Helper.Export.WorkbookGeneration (generateWorkbookForVenue)
import Application.Helper.Export.XeroPayItems (fetchWorkbookXeroQuantities)
import Application.Helper.FrontendContract.Surface.Admin.Resource (adminExportsResource)
import Application.Helper.SurfaceResource
import Application.Helper.TimesheetPayLedger (loadApprovedTimesheetPayCalculation)
import Application.Helper.TimesheetReview
import Application.Helper.TimesheetSelection
import Application.Helper.View.Overlay (dialogOverlayMountId,
                                        renderDialogOverlay)
import Application.VenueTime.Model (BoundaryModelError (BoundaryUnsupportedTimezone),
                                    TimesheetIntegrityError (TimesheetTimingInvalid))
import qualified Application.WageEngine as Wage
import qualified "zip-archive" Codec.Archive.Zip as Zip
import Config
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Base64 as Base64
import qualified Data.ByteString.Lazy as LBS
import Data.Either (isLeft, isRight)
import qualified Data.Map.Strict as Map
import qualified Data.Text as Text
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Data.Time.Calendar (Day, fromGregorian)
import Data.Time.Clock (UTCTime (..), addUTCTime, secondsToDiffTime)
import Data.Time.LocalTime (LocalTime (..), TimeOfDay (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.FrameworkConfig
import IHP.HaskellSupport
import IHP.Hspec
import IHP.HSX.Markup (renderMarkupLazyText)
import IHP.Prelude
import IHP.Test.Mocking
import Network.HTTP.Types.Header (hContentDisposition, hContentType)
import Network.HTTP.Types.Status
import Network.Wai (responseHeaders)
import Test.Hspec
import Test.Support
import Web.Controller.Exports ()
import Web.Exports.Mutations (exportJobTouchedResources)
import Web.FrontController ()
import Web.Routes
import Web.Types
import Web.View.Admin.ExportFailure (BlockedExportRequest (..),
                                     exportFailureDialog)

archiveEntryText :: FilePath -> Zip.Archive -> IO Text
archiveEntryText path archive =
    case Zip.findEntryByPath path archive of
        Nothing -> expectationFailure ("Missing XLSX archive entry: " <> path) >> pure ""
        Just entry -> pure (decodeUtf8 (LBS.toStrict (Zip.fromEntry entry)))

emailFixture :: (?modelContext :: ModelContext) => IO (Venue, User, PayrollWorkbookConfiguration, RecipientGroup)
emailFixture = do
    venue <- createVenueWithConfig "Export email"
    admin <- createUserRecord "export-email-admin@example.com" "staff" True
    _ <- createVenueMembershipRecord venue admin VenueAdmin
    template <- newRecord @PayrollWorkbookConfiguration |> set #venueId (unpackId venue.id)
        |> set #name "Email template" |> set #createdByUserId (unpackId admin.id) |> createRecord
    _ <- newRecord @PayrollWorkbookConfigurationFamily |> set #configurationId (unpackId template.id)
        |> set #familyKey "summary" |> set #position 0 |> createRecord
    group <- newRecord @RecipientGroup |> set #venueId (unpackId venue.id) |> set #name "Email group"
        |> set #recipients ["email-fixture@example.com"] |> set #createdByUserId (unpackId admin.id)
        |> set #updatedByUserId (unpackId admin.id) |> createRecord
    pure (venue, admin, template, group)

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "ExportsController" do
        it "renders the blocked export dialog without timesheet identifiers or internal reasons" $ withContext $ withCurrentControllerContext do
            let request = BlockedExportRequest (fromGregorian 2026 11 2) (fromGregorian 2026 11 8) PayrollWorkbookXlsx Nothing []
                rendered = cs (renderMarkupLazyText (renderDialogOverlay (exportFailureDialog request))) :: Text
            rendered `shouldSatisfy` Text.isInfixOf "Payroll export blocked"
            rendered `shouldSatisfy` Text.isInfixOf "Something in the timesheet data needs our attention. Send the details to Bepis support"
            rendered `shouldSatisfy` Text.isInfixOf "Send to support"
            rendered `shouldSatisfy` Text.isInfixOf "Close"
            rendered `shouldSatisfy` Text.isInfixOf "hx-post=\"/SendBlockedExportToSupport\""
            rendered `shouldSatisfy` Text.isInfixOf "hx-sync=\"#blocked-export-support-form:drop\""
            rendered `shouldSatisfy` (not . Text.isInfixOf "EditTimesheetEntry")
            rendered `shouldSatisfy` (not . Text.isInfixOf "contact support")
            rendered `shouldSatisfy` (not . Text.isInfixOf "<textarea")
        it "renders every blocked timesheet into a bounded private support report" \_ -> do
            let venueId = textToId ("00000000-0000-0000-0000-0000000000a1" :: Text) :: Id Venue
                staffId = unpackId (textToId ("00000000-0000-0000-0000-0000000000b1" :: Text) :: Id Staff)
                entryId index = textToId ("00000000-0000-0000-0000-" <> Text.justifyRight 12 '0' (tshow index)) :: Id TimesheetEntry
                day = fromGregorian 2026 11 4
                start = LocalTime day (TimeOfDay 9 0 0)
                end = LocalTime day (TimeOfDay 17 0 0)
                failure index message = ExportEntryFailure (entryId index) day staffId (Just "Staff <Name>") (Just start) (Just end) message
                report failures = ExportSupportReport venueId "Report Venue" "payroll_workbook_xlsx" "Default Payroll Workbook" (fromGregorian 2026 11 2) (fromGregorian 2026 11 8) "All approved timesheets in the period" failures
                complete = renderExportSupportReport 3000 (report [failure (1 :: Int) "Saved interval <invalid> segment 42", failure 2 "Entry: wage sources are not ready"])
            exportSupportReportTitle `shouldBe` "Payroll export blocked"
            forM_ ["Report Venue (" <> tshow venueId <> ")", "2026-11-02 to 2026-11-08", "payroll_workbook_xlsx", "Default Payroll Workbook", "Affected timesheets: 2", tshow (entryId (1 :: Int)), tshow (entryId (2 :: Int)), "Staff <Name> (" <> tshow staffId <> ")", "2026-11-04 09:00:00 to 2026-11-04 17:00:00", "Saved interval <invalid> segment 42", "wage sources are not ready"] \expected ->
                complete `shouldSatisfy` Text.isInfixOf expected
            let truncated = renderExportSupportReport 3000 (report [failure index (Text.replicate 1500 "x") | index <- [1 .. 40 :: Int]])
            Text.length truncated `shouldSatisfy` (<= 3000)
            truncated `shouldSatisfy` Text.isInfixOf "Affected timesheets: 40"
            truncated `shouldSatisfy` Text.isInfixOf (tshow (entryId (1 :: Int)))
            truncated `shouldSatisfy` Text.isInfixOf "more affected timesheets omitted"
        it "emails a full selected template without settings, refreshes stale recipients and deduplicates confirmation retries" $ withContext do
            withCleanDb do
                (venue, admin, template, group) <- emailFixture
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                let previewParams = [("reportTemplate", cs (tshow template.id)), ("reportGroup", cs (tshow group.id)), ("reportWeek", "2025-01-06")]
                let sendParams = previewParams <> [("reportConfigurationRevision", cs (tshow template.revision)), ("reportRosterStart", cs (tshow config.rosterWeekStartsOn)), ("reportTimezone", cs config.timezone), ("reportConfirmation", "99999999-9999-4999-8999-999999999901")]
                opened <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction (EmailPayrollReportAction template.id "2025-01-06"))
                opened `responseBodyShouldContain` "Review recipients"
                opened `responseBodyShouldContain` "Email template"
                opened `responseBodyShouldNotContain` "Manage recipient groups"
                opened `responseBodyShouldNotContain` "download filters do not apply"
                preview <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams PreviewPayrollReportAction previewParams)
                preview `responseBodyShouldContain` "email-fixture@example.com"
                preview `responseBodyShouldContain` "2025-01-06"
                preview `responseBodyShouldContain` "2025-01-12"
                preview `responseBodyShouldNotContain` "Approved only"
                _ <- group |> set #recipients ["changed-fixture@example.com"] |> set #revision 1 |> updateRecord
                stale <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction (sendParams <> [("reportGroupRevision", "0")]))
                stale `responseBodyShouldContain` "Review the send confirmation again"
                stale `responseBodyShouldContain` "changed-fixture@example.com"
                query @PayrollReportRun |> fetchCount `shouldReturn` 0
                sent <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction (sendParams <> [("reportGroupRevision", "1")]))
                sent `responseBodyShouldContain` "Report queued for delivery"
                sent `responseBodyShouldContain` "hx-swap-oob"
                sent `responseBodyShouldNotContain` "This does not confirm inbox delivery"
                _ <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction (sendParams <> [("reportGroupRevision", "1")]))
                query @PayrollReportRun |> fetchCount `shouldReturn` 1
                query @PayrollReportSetting |> fetchCount `shouldReturn` 0
                run <- query @PayrollReportRun |> fetchOne
                run.configurationId `shouldBe` Just (unpackId template.id)
                run.recipients `shouldBe` ["changed-fixture@example.com"]
                run.reportingWeek `shouldBe` fromGregorian 2025 1 6
                run.exportJobId `shouldBe` Nothing

        it "requires whole-group repeat acknowledgement across groups and defaults disabled schedule groups" $ withContext do
            withCleanDb do
                (venue, admin, template, group) <- emailFixture
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                other <- newRecord @RecipientGroup |> set #venueId (unpackId venue.id) |> set #name "Another group"
                    |> set #recipients ["another-fixture@example.com"] |> set #createdByUserId (unpackId admin.id)
                    |> set #updatedByUserId (unpackId admin.id) |> createRecord
                _ <- newRecord @PayrollReportSetting |> set #venueId (unpackId venue.id) |> set #enabled False
                    |> set #recipientGroupId (Just (unpackId group.id)) |> set #updatedByUserId (unpackId admin.id) |> createRecord
                opened <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction (EmailPayrollReportAction template.id "2025-01-06"))
                opened `responseBodyShouldContain` cs ("value=\"" <> tshow group.id <> "\" selected")
                back <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id
                    (callActionWithParams (EmailPayrollReportAction template.id "2025-01-06") [("reportGroup", cs (tshow other.id))])
                back `responseBodyShouldContain` cs ("value=\"" <> tshow other.id <> "\" selected")
                let base = [("reportTemplate", cs (tshow template.id)), ("reportWeek", "2025-01-06"), ("reportConfigurationRevision", cs (tshow template.revision)), ("reportGroupRevision", "0"), ("reportRosterStart", cs (tshow config.rosterWeekStartsOn)), ("reportTimezone", cs config.timezone)]
                _ <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction (base <> [("reportGroup", cs (tshow group.id)), ("reportConfirmation", "99999999-9999-4999-8999-999999999902")]))
                let repeatParams = base <> [("reportGroup", cs (tshow other.id)), ("reportConfirmation", "99999999-9999-4999-8999-999999999903")]
                denied <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction repeatParams)
                denied `responseBodyShouldContain` "Send again"
                denied `responseBodyShouldContain` "This sends a new copy to this group."
                denied `responseBodyShouldNotContain` "type=\"checkbox\""
                denied `responseBodyShouldContain` "another-fixture@example.com"
                query @PayrollReportRun |> fetchCount `shouldReturn` 1
                accepted <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SendPayrollReportAction (repeatParams <> [("reportRepeat", "true")]))
                accepted `responseBodyShouldContain` "Report queued for delivery"
                query @PayrollReportRun |> fetchCount `shouldReturn` 2

        it "rejects malformed, incomplete, misaligned and foreign email selections without leaking recipients" $ withContext do
            withCleanDb do
                (venue, admin, template, group) <- emailFixture
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- config |> set #rosterWeekStartsOn 3 |> updateRecord
                forM_ ["not-a-date", "2999-01-01", "2025-01-06"] \week -> do
                    response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction (EmailPayrollReportAction template.id week))
                    response `responseBodyShouldContain` "Choose a completed roster week"
                foreignVenue <- createVenueWithConfig "Foreign email group"
                foreignGroup <- group |> set #venueId (unpackId foreignVenue.id) |> updateRecord
                rejected <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams PreviewPayrollReportAction [("reportTemplate", cs (tshow template.id)), ("reportGroup", cs (tshow group.id)), ("reportWeek", "2025-01-01")]
                rejected `responseBodyShouldContain` "unavailable"
                rejected `responseBodyShouldNotContain` "email-fixture@example.com"
                restored <- foreignGroup |> set #venueId (unpackId venue.id) |> updateRecord
                valid <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams PreviewPayrollReportAction [("reportTemplate", cs (tshow template.id)), ("reportGroup", cs (tshow group.id)), ("reportWeek", "2025-01-01")]
                valid `responseBodyShouldContain` "2025-01-01"
                valid `responseBodyShouldContain` "2025-01-07"
                valid `responseBodyShouldContain` "Send email"
                now <- getCurrentTime
                _ <- restored |> set #archivedAt (Just now) |> updateRecord
                archived <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction (EmailPayrollReportAction template.id "2025-01-01"))
                archived `responseBodyShouldContain` "Create a recipient group"
                archived `responseBodyShouldNotContain` "email-fixture@example.com"
                malformed <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams PreviewPayrollReportAction [("reportTemplate", cs (tshow template.id)), ("reportGroup", "not-a-uuid"), ("reportWeek", "2025-01-01")]
                malformed `responseStatusShouldBe` status200
                query @PayrollReportRun |> fetchCount `shouldReturn` 0

        it "shows grouped 06:00 scheduling without inline recipients, time input, manual sends or history" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Scheduled controls"
                admin <- createUserRecord "selector@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction PayrollReportsAction)
                response `responseBodyShouldContain` "Enable automatic weekly reports"
                response `responseBodyShouldContain` "Export template"
                response `responseBodyShouldContain` "Recipient group"
                response `responseBodyShouldNotContain` "New schedules send"
                response `responseBodyShouldNotContain` "Next automatic report"
                response `responseBodyShouldNotContain` "Manage recipient groups"
                response `responseBodyShouldNotContain` "report-manual-week"
                response `responseBodyShouldNotContain` "report-recipient-entry"
                response `responseBodyShouldNotContain` "report-time"
                response `responseBodyShouldNotContain` "Last four reporting weeks"
                response `responseBodyShouldNotContain` "Review and send"

        it "saves group scheduling at 06:00, preserves disabled selections, and ignores submitted times" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Scheduled modal"
                admin <- createUserRecord "scheduled-modal@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [("exportAnchorDate", "2025-01-06"), ("payrollWorkbookConfigurationName", "Payroll"), ("payrollWorkbookSheetFamilies", "[\"summary\"]")]
                template <- query @PayrollWorkbookConfiguration |> fetchOne
                group <- newRecord @RecipientGroup |> set #venueId (unpackId venue.id) |> set #name "Payroll group"
                    |> set #recipients ["payroll@example.com"] |> set #createdByUserId (unpackId admin.id) |> set #updatedByUserId (unpackId admin.id) |> createRecord
                let params = [("reportTemplate", cs (tshow template.id)), ("reportGroup", cs (tshow group.id)), ("reportEnabled", "true"), ("reportMinute", "15:45")]
                beforeEvents <- query @LiveInvalidationEvent |> fetchCount
                saved <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id
                    (withRequestHeaders [("HX-Request", "true")] (callActionWithParams SavePayrollReportsAction params))
                saved `responseBodyShouldContain` "Scheduled reports saved"
                saved `responseBodyShouldNotContain` "payroll-report-settings-form"
                query @LiveInvalidationEvent |> fetchCount `shouldReturn` (beforeEvents + 1)
                setting <- query @PayrollReportSetting |> fetchOne
                setting.enabled `shouldBe` True
                setting.minuteOfDay `shouldBe` 360
                setting.recipientGroupId `shouldBe` Just (unpackId group.id)
                stale <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callActionWithParams SavePayrollReportsAction params)
                stale `responseBodyShouldContain` "Settings changed"
                stale `responseBodyShouldContain` "Payroll group"
                query @LiveInvalidationEvent |> fetchCount `shouldReturn` (beforeEvents + 1)
                _ <- setting |> set #minuteOfDay 570 |> updateRecord
                summary <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction ShowadminExportsLiveFragmentAction)
                summary `responseBodyShouldContain` "Report email scheduled for"
                summary `responseBodyShouldContain` "09:30"
                disabledResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] (callActionWithParams SavePayrollReportsAction [("reportRevision", cs (tshow setting.revision)), ("reportMinute", "23:59")])
                disabledResponse `responseBodyShouldContain` "Scheduled reports saved"
                query @LiveInvalidationEvent |> fetchCount `shouldReturn` (beforeEvents + 2)
                hidden <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id (callAction ShowadminExportsLiveFragmentAction)
                hidden `responseBodyShouldNotContain` "Report email scheduled for"
                disabled <- fetch setting.id
                disabled.enabled `shouldBe` False
                disabled.configurationId `shouldBe` setting.configurationId
                disabled.recipientGroupId `shouldBe` setting.recipientGroupId
                disabled.minuteOfDay `shouldBe` 570
                opened <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id
                    (callActionWithParams PayrollReportsAction [("reportWeek", "2025-01-06")])
                opened `responseBodyShouldContain` "name=\"reportWeek\" value=\"2025-01-06\""
                native <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id
                    (callActionWithParams SavePayrollReportsAction [("reportRevision", cs (tshow disabled.revision)), ("reportWeek", "2025-01-06")])
                native `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders native) `shouldSatisfy` maybe False (Text.isInfixOf "anchorDate=2025-01-06" . cs)
                legacySend <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams SendPayrollReportAction [("reportWeek", "2025-01-06"), ("reportRevision", cs (tshow disabled.revision)), ("reportConfirmation", "99999999-9999-4999-8999-999999999999")]
                legacySend `responseBodyShouldContain` "reportTemplate"
                query @PayrollReportRun |> fetchCount `shouldReturn` 0

        it "denies managers access to every payroll modal endpoint before parsing" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager denied"
                manager <- createUserRecord "report-manager-modal@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                forM_ [PayrollReportsAction, SavePayrollReportsAction, EmailPayrollReportAction (Id (unpackId venue.id)) "invalid", PreviewPayrollReportAction, SendPayrollReportAction] \action -> do
                    response <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id (callAction action)
                    response `responseStatusShouldBe` status302
                    response `responseBodyShouldNotContain` "report-recipients"
                query @PayrollReportSetting |> fetchCount `shouldReturn` 0

        it "requires explicit payroll-disable confirmation before deleting a scheduled template" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Report deletion"
                admin <- createUserRecord "report-delete@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [("exportAnchorDate", "2025-01-06"), ("payrollWorkbookConfigurationName", "Reports"), ("payrollWorkbookSheetFamilies", "[\"summary\"]")]
                response `responseStatusShouldBe` status302
                configuration <- query @PayrollWorkbookConfiguration |> fetchOne
                setting <- newRecord @PayrollReportSetting
                    |> set #venueId (unpackId venue.id)
                    |> set #configurationId (Just (unpackId configuration.id))
                    |> set #recipients ["payroll@example.com"]
                    |> set #enabled True
                    |> set #updatedByUserId (unpackId admin.id)
                    |> createRecord
                confirmation <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (ConfirmDeletePayrollWorkbookConfigurationAction configuration.id "2025-01-06")
                confirmation `responseBodyShouldContain` "disables automatic reports"
                confirmation `responseBodyShouldContain` "confirmDisablePayrollReports"
                unconfirmed <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction (DeletePayrollWorkbookConfigurationAction configuration.id "2025-01-06")
                unconfirmed `responseStatusShouldBe` status302
                query @PayrollWorkbookConfiguration |> fetchCount `shouldReturn` 1
                retained <- fetch setting.id
                retained.enabled `shouldBe` True
                confirmed <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DeletePayrollWorkbookConfigurationAction configuration.id "2025-01-06") [("confirmDisablePayrollReports", "true")]
                confirmed `responseStatusShouldBe` status302
                query @PayrollWorkbookConfiguration |> fetchCount `shouldReturn` 0
                disabled <- fetch setting.id
                disabled.enabled `shouldBe` False
                disabled.configurationId `shouldBe` Nothing
                disabled.recipients `shouldBe` ["payroll@example.com"]

        it "warns before normal and filtered exports, with scoped approved-only continuations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export review"
                admin <- createUserRecord "export-review@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                approvedStaff <- createStaffRecord venue (Just admin) "Approved" "Worker"
                draftStaff <- createStaffRecord venue Nothing "Unapproved" "Worker"
                let start = fromGregorian 2025 1 6
                    end = fromGregorian 2025 1 12
                approved <- createApprovedTimesheetEntryRecordAt venue approvedStaff admin start (UTCTime end 0)
                draft <- createTimesheetEntryRecord venue draftStaff end
                _ <- createTimesheetEntryRecord venue draftStaff (addDays (-1) start)
                _ <- createTimesheetEntryRecord venue draftStaff (addDays 1 end)
                deleted <- createTimesheetEntryRecord venue draftStaff start
                _ <- deleted |> set #deletedAt (Just (UTCTime end 0)) |> updateRecord
                foreignVenue <- createVenueWithConfig "Foreign review"
                foreignStaff <- createStaffRecord foreignVenue Nothing "Foreign" "Worker"
                _ <- createTimesheetEntryRecord foreignVenue foreignStaff start
                rows <- fetchUnapprovedTimesheets venue.id start end
                map (.unapprovedTimesheetEntry.id) rows `shouldBe` [draft.id]
                let downloadParams = [("exportType", "approved_timesheets_csv"), ("rangeStart", "2025-01-06"), ("rangeEnd", "2025-01-12")]
                    selectionParams = [("selectionExportType", "approved_timesheets_csv"), ("selectionRangeStart", "2025-01-06"), ("selectionRangeEnd", "2025-01-12"), ("selectedTimesheetEntries", "[]")]
                withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    forM_ [(CreateExportJobAction, downloadParams), (OpenTimesheetExportSelectionAction, selectionParams)] \(entry, fields) -> do
                        native <- callActionWithParams entry fields
                        native `responseStatusShouldBe` status302
                        lookup "Location" (responseHeaders native) `shouldBe` Just "http://localhost/Admin?showExports=true&anchorDate=2025-01-06#exports"
                        native `responseBodyShouldNotContain` "Continue anyway"
                    warning <- withRequestHeaders [("HX-Request", "true")] (callActionWithParams CreateExportJobAction downloadParams)
                    warning `responseStatusShouldBe` status200
                    warning `responseBodyShouldContain` "Unapproved timesheets in this export period"
                    warning `responseBodyShouldContain` "Unapproved Worker"
                    warning `responseBodyShouldNotContain` "Foreign Worker"
                    warning `responseBodyShouldContain` "Continue anyway"
                    warning `responseBodyShouldContain` "These timesheets are unapproved and will not be included in the export."
                    warning `responseBodyShouldNotContain` "Continue with the approved timesheets only?"
                    warning `responseBodyShouldContain` ("/ApproveExportReviewTimesheet?timesheetEntryId=" <> tshow draft.id)
                    warning `responseBodyShouldContain` "Approve all"
                    warning `responseBodyShouldContain` "Cancel"
                    warning `responseBodyShouldContain` "hx-post=\"/ConfirmTimesheetExportDownload\""
                    lookup "HX-Retarget" (responseHeaders warning) `shouldBe` Just (cs ("#" <> dialogOverlayMountId))
                    lookup "HX-Reswap" (responseHeaders warning) `shouldBe` Just "innerHTML"
                    lookup "HX-Redirect" (responseHeaders warning) `shouldBe` Nothing
                    query @ExportJob |> fetchCount >>= (`shouldBe` 0)
                    -- Cancel/close has no server write. Reopening rechecks drafts.
                    filtered <- withRequestHeaders [("HX-Request", "true")] (callActionWithParams OpenTimesheetExportSelectionAction selectionParams)
                    filtered `responseBodyShouldContain` "/ConfirmTimesheetExportSelection"
                    filtered `responseBodyShouldNotContain` "Choose shifts for export"
                    checklist <- callActionWithParams ConfirmTimesheetExportSelectionAction selectionParams
                    checklist `responseBodyShouldContain` "Choose shifts for export"
                    checklist `responseBodyShouldNotContain` "Unapproved Worker"
                    query @ExportJob |> fetchCount >>= (`shouldBe` 0)
                    downloaded <- withRequestHeaders [("HX-Request", "true")] (callActionWithParams ConfirmTimesheetExportDownloadAction selectionParams)
                    downloaded `responseStatusShouldBe` status200
                    lookup "HX-Redirect" (responseHeaders downloaded) `shouldSatisfy` isJust
                job <- query @ExportJob |> fetchOne
                sources <- query @ExportJobEntry |> filterWhere (#exportJobId, unpackId job.id) |> fetch
                map (.timesheetEntryId) sources `shouldBe` [unpackId approved.id]

        it "approves reviewed export rows in place, keeps refused rows, and continues once none remain" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export review approval"
                admin <- createUserRecord "export-review-approval@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                importedPayItem <- createImportedXeroPayItemRecord venue admin "Review approval" "review-approval" 30
                payable <- createStaffRecord venue Nothing "Payable" "Worker"
                    >>= updateRecord . set #payAssignmentMode XeroRate . set #importedXeroPayItemId (Just importedPayItem.id)
                blocked <- createStaffRecord venue Nothing "Blocked" "Worker"
                first <- createTimesheetEntryRecord venue payable (fromGregorian 2025 1 7)
                second <- createTimesheetEntryRecord venue payable (fromGregorian 2025 1 8)
                refused <- createTimesheetEntryRecord venue blocked (fromGregorian 2025 1 9)
                outside <- createTimesheetEntryRecord venue payable (fromGregorian 2025 1 14)
                foreignVenue <- createVenueWithConfig "Foreign review approval"
                foreignStaff <- createStaffRecord foreignVenue Nothing "Foreign" "Worker"
                foreignEntry <- createTimesheetEntryRecord foreignVenue foreignStaff (fromGregorian 2025 1 7)
                let continuation =
                        [ ("selectionRangeStart", "2025-01-06"), ("selectionRangeEnd", "2025-01-12")
                        , ("selectionExportType", "approved_timesheets_csv"), ("exportReviewFiltered", "false")
                        ]
                    idsParam entries = ("reviewTimesheetEntryIds", cs (Aeson.encode (map (.id) entries)))
                    approvalEvents = query @LiveInvalidationEvent |> filterWhere (#source, "timesheet.approve" :: Text) |> fetchCount
                withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        rowApproved <- callActionWithParams (ApproveExportReviewTimesheetAction first.id) continuation
                        rowApproved `responseStatusShouldBe` status200
                        rowApproved `responseBodyShouldContain` "Unapproved timesheets in this export period"
                        rowApproved `responseBodyShouldNotContain` ("data-unapproved-timesheet-id=\"" <> tshow first.id)
                        rowApproved `responseBodyShouldContain` ("data-unapproved-timesheet-id=\"" <> tshow second.id)
                        rowApproved `responseBodyShouldContain` "Continue anyway"
                        rowApproved `responseBodyShouldContain` "hx-post=\"/ConfirmTimesheetExportDownload\""
                        lookup "HX-Redirect" (responseHeaders rowApproved) `shouldBe` Nothing
                        (.isApproved) <$> fetch first.id >>= (`shouldBe` True)
                        approvalEvents >>= (`shouldBe` 1)

                        refusedRow <- callActionWithParams (ApproveExportReviewTimesheetAction refused.id) continuation
                        refusedRow `responseStatusShouldBe` status200
                        refusedRow `responseBodyShouldContain` ("data-unapproved-timesheet-id=\"" <> tshow refused.id)
                        refusedRow `responseBodyShouldContain` "This Timesheet approval is still blocked by current pay facts or Xero mappings."
                        (.isApproved) <$> fetch refused.id >>= (`shouldBe` False)

                        allApproved <- callActionWithParams ApproveAllExportReviewTimesheetsAction
                            (continuation <> [idsParam [second, refused, outside, foreignEntry]])
                        allApproved `responseStatusShouldBe` status200
                        allApproved `responseBodyShouldNotContain` ("data-unapproved-timesheet-id=\"" <> tshow second.id)
                        allApproved `responseBodyShouldContain` ("data-unapproved-timesheet-id=\"" <> tshow refused.id)
                        allApproved `responseBodyShouldContain` "This Timesheet approval is still blocked by current pay facts or Xero mappings."
                        allApproved `responseBodyShouldContain` "Continue anyway"
                        (.isApproved) <$> fetch second.id >>= (`shouldBe` True)
                        (.isApproved) <$> fetch outside.id >>= (`shouldBe` False)
                        (.isApproved) <$> fetch foreignEntry.id >>= (`shouldBe` False)
                        approvalEvents >>= (`shouldBe` 2)

                        _ <- blocked |> set #payAssignmentMode XeroRate |> set #importedXeroPayItemId (Just importedPayItem.id) |> updateRecord
                        cleared <- callActionWithParams ApproveAllExportReviewTimesheetsAction
                            (map (\(name, value) -> if name == "exportReviewFiltered" then (name, "true") else (name, value)) continuation <> [idsParam [refused]])
                        -- Approve all clears the list: the filtered review continues straight
                        -- to its checklist, which preselects every approved shift.
                        cleared `responseStatusShouldBe` status200
                        cleared `responseBodyShouldNotContain` "Unapproved timesheets in this export period"
                        cleared `responseBodyShouldNotContain` "Continue anyway"
                        cleared `responseBodyShouldContain` "Choose shifts for export"
                        cleared `responseBodyShouldContain` ">3</output> shifts selected"
                        (.isApproved) <$> fetch refused.id >>= (`shouldBe` True)
                query @ExportJob |> fetchCount >>= (`shouldBe` 0)

        it "starts the reviewed download once the last listed row is approved" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export review download"
                admin <- createUserRecord "export-review-download@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                importedPayItem <- createImportedXeroPayItemRecord venue admin "Review download" "review-download" 30
                payable <- createStaffRecord venue Nothing "Payable" "Worker"
                    >>= updateRecord . set #payAssignmentMode XeroRate . set #importedXeroPayItemId (Just importedPayItem.id)
                entry <- createTimesheetEntryRecord venue payable (fromGregorian 2025 1 7)
                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams (ApproveExportReviewTimesheetAction entry.id)
                            [ ("selectionRangeStart", "2025-01-06"), ("selectionRangeEnd", "2025-01-12")
                            , ("selectionExportType", "approved_timesheets_csv"), ("exportReviewFiltered", "false")
                            ]
                response `responseStatusShouldBe` status200
                response `responseBodyShouldNotContain` "Unapproved timesheets in this export period"
                (.isApproved) <$> fetch entry.id >>= (`shouldBe` True)
                job <- query @ExportJob |> fetchOne
                (cs <$> lookup "HX-Redirect" (responseHeaders response) :: Maybe Text)
                    `shouldSatisfy` maybe False (\url -> "/DownloadExportJob" `Text.isInfixOf` url && tshow job.id `Text.isInfixOf` url)
                sources <- query @ExportJobEntry |> filterWhere (#exportJobId, unpackId job.id) |> fetch
                map (.timesheetEntryId) sources `shouldBe` [unpackId entry.id]

        it "reports approval authority refusals and malformed continuation fields on export review approvals" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export review authority"
                admin <- createUserRecord "export-review-authority@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- createStaffRecord venue (Just admin) "Linked" "Admin"
                _ <- newRecord @UserPreference |> set #userId (unpackId admin.id) |> set #managerModeEnabled False |> createRecord
                staff <- createStaffRecord venue Nothing "Pending" "Worker"
                entry <- createTimesheetEntryRecord venue staff (fromGregorian 2025 1 7)
                let continuation =
                        [ ("selectionRangeStart", "2025-01-06"), ("selectionRangeEnd", "2025-01-12")
                        , ("selectionExportType", "approved_timesheets_csv"), ("exportReviewFiltered", "false")
                        ]
                withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        refused <- callActionWithParams (ApproveExportReviewTimesheetAction entry.id) continuation
                        refused `responseStatusShouldBe` status200
                        refused `responseBodyShouldContain` ("data-unapproved-timesheet-id=\"" <> tshow entry.id)
                        refused `responseBodyShouldContain` "Turn on Manager mode to use management actions."
                        malformed <- callActionWithParams (ApproveAllExportReviewTimesheetsAction)
                            (continuation <> [("reviewTimesheetEntryIds", "[\"not-a-uuid\"]")])
                        malformed `responseStatusShouldBe` status200
                        malformed `responseBodyShouldNotContain` "Unapproved timesheets in this export period"
                        missing <- callActionWithParams (ApproveExportReviewTimesheetAction entry.id) []
                        missing `responseStatusShouldBe` status200
                        missing `responseBodyShouldContain` "is required by the Surface request contract"
                (.isApproved) <$> fetch entry.id >>= (`shouldBe` False)
                query @TimesheetEntryVersion |> fetchCount >>= (`shouldBe` 0)
                query @LiveInvalidationEvent |> filterWhere (#source, "timesheet.approve" :: Text) |> fetchCount >>= (`shouldBe` 0)

        forM_ [ConfirmTimesheetExportDownloadAction, ConfirmTimesheetExportSelectionAction] \confirmation -> do
            it ("rejects missing/malformed continuation fields for " <> cs (tshow confirmation)) $ withContext do
                withCleanDb do
                    venue <- createVenueWithConfig "Invalid export review"
                    admin <- createUserRecord "invalid-export-review@example.com" "staff" True
                    _ <- createVenueMembershipRecord venue admin VenueAdmin
                    withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                        forM_ [[], [("selectionRangeStart", "not-a-day"), ("selectionRangeEnd", "2025-01-12"), ("selectionExportType", "unknown"), ("selectedTimesheetEntries", "[]")]] \params -> do
                            response <- withRequestHeaders [("HX-Request", "true")] (callActionWithParams confirmation params)
                            response `responseStatusShouldBe` status200
                    query @ExportJob |> fetchCount >>= (`shouldBe` 0)

            it ("denies managers continuation access for " <> cs (tshow confirmation)) $ withContext do
                withCleanDb do
                    venue <- createVenueWithConfig "Denied export review"
                    manager <- createUserRecord "denied-export-review@example.com" "staff" True
                    _ <- createVenueMembershipRecord venue manager Manager
                    response <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id (callAction confirmation)
                    response `responseStatusShouldBe` status302
                    lookup "Location" (responseHeaders response) `shouldBe` Just "http://localhost/RosterWeeks"
                    query @ExportJob |> fetchCount >>= (`shouldBe` 0)

        it "exports manual Xero pay-item names and sealed units without any Xero setup" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Unlinked manual workbook"
                admin <- createUserRecord "manual-workbook@example.com" "staff" True
                activateLeaveAccrualForTest venue admin
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Level 1" 30 2.5 3 1 1.5 1.75
                shift <- createShiftTypeRecord venue level "Bar"
                staffUser <- createUserRecord "manual-workbook-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) 0
                first <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [set #shiftTypeId (unpackId shift.id), setTestStartTime (TimeOfDay 9 0 0), setTestEndTime (TimeOfDay 12 0 0)]
                second <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [set #shiftTypeId (unpackId shift.id), setTestStartTime (TimeOfDay 19 0 0), setTestEndTime (TimeOfDay 21 0 0)]
                result <- fetchWorkbookXeroQuantities venue.id [first, second]
                case result of
                    Left message -> expectationFailure (cs message)
                    Right quantities -> do
                        sum (map (.xeroQuantityUnits) (filter ((== "Ordinary Hours - Bepis") . (.xeroQuantityPayItemName)) quantities)) `shouldBe` 5
                        sum (map (.xeroQuantityUnits) (filter ((== "Evening Work Addition - Bepis") . (.xeroQuantityPayItemName)) quantities)) `shouldBe` 2
                        map (.xeroQuantityDate) quantities `shouldSatisfy` all (== defaultWeekEpoch)
                        map (.xeroQuantityStaffName) quantities `shouldSatisfy` all (== "Ava Worker")
                selected <- fetchWorkbookXeroQuantities venue.id [first]
                fmap (sum . map (.xeroQuantityUnits)) selected `shouldBe` Right 3
                mismatchedVersion <- fetchWorkbookXeroQuantities venue.id [first |> set #staffPayVersionId Nothing]
                mismatchedVersion `shouldSatisfy` isLeft
                mismatchedApproval <- fetchWorkbookXeroQuantities venue.id [first |> set #approvedAt (Just (addUTCTime 1 approvedAt))]
                mismatchedApproval `shouldSatisfy` isLeft
                components <- query @TimesheetPayEarningsComponent |> fetch
                map (.xeroMappingLegacyFallback) components `shouldSatisfy` all not
                map (.xeroEarningsRateId) components `shouldSatisfy` all isNothing
                query @XeroConnection |> fetchCount >>= (`shouldBe` 0)
                query @TimesheetPayComponentXeroBinding |> fetchCount >>= (`shouldBe` 0)
                withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    created <- callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [("exportAnchorDate", "2025-01-06"), ("payrollWorkbookConfigurationName", "Manual Xero"), ("payrollWorkbookSheetFamilies", "[\"xero-pay-items\"]")]
                    created `responseStatusShouldBe` status302
                    configuration <- query @PayrollWorkbookConfiguration |> fetchOne
                    generated <- withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateExportJobAction
                            [("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx)), ("rangeStart", "2025-01-06"), ("rangeEnd", "2025-01-12"), ("payrollWorkbookConfigurationId", cs (tshow configuration.id))]
                    generated `responseStatusShouldBe` status200
                    generated `responseBodyShouldNotContain` "toast"
                exportJob <- query @ExportJob |> fetchOne
                let archive = Zip.toArchive . LBS.fromStrict . Base64.decodeLenient . encodeUtf8 . fromMaybe "" $ exportJob.fileContents
                strings <- archiveEntryText "xl/sharedStrings.xml" archive
                strings `shouldSatisfy` Text.isInfixOf "Ordinary Hours - Bepis"
                strings `shouldSatisfy` Text.isInfixOf "Evening Work Addition - Bepis"
                sheet <- archiveEntryText "xl/worksheets/sheet1.xml" archive
                sheet `shouldSatisfy` Text.isInfixOf "<v>5</v>"
                sheet `shouldSatisfy` Text.isInfixOf "<v>2</v>"
                let lastDay = fromGregorian 2025 1 12
                overnight <- createAndApproveEntry venue staff lastDay admin approvedAt
                    [set #shiftTypeId (unpackId shift.id), setTestStartTime (TimeOfDay 22 0 0), setTestEndTime (TimeOfDay 2 0 0)]
                overnightQuantities <- fetchWorkbookXeroQuantities venue.id [overnight]
                case overnightQuantities of
                    Left message -> expectationFailure (cs message)
                    Right quantities -> do
                        quantities `shouldSatisfy` (not . null)
                        map (.xeroQuantityDate) quantities `shouldSatisfy` all (== lastDay)
                        sum (map (.xeroQuantityUnits) (filter ((== "Early Morning Work Addition - Bepis") . (.xeroQuantityPayItemName)) quantities)) `shouldBe` 2

        forM_ [ApprovedTimesheetsCsv, StaffPayCsv, HourlyBreakdownZip, HourlyWageTotalsZip, PayrollEarningsCsv, PayrollWorkbookXlsx] \exportType ->
            it (cs ("uses precisely the reviewed selection for " <> exportJobTypeToText exportType)) $ withContext do
                withCleanDb do
                    venue <- createVenueWithConfig "Selected export"
                    owner <- createUserRecord "selected-export@example.com" "staff" True
                    _ <- createVenueMembershipRecord venue owner VenueOwner
                    staff <- createStaffRecord venue (Just owner) "Selected" "Worker"
                    let day = fromGregorian 2025 1 10
                    first <- createApprovedTimesheetEntryRecordAt venue staff owner day (UTCTime day 0)
                    second <- createApprovedTimesheetEntryRecordAt venue staff owner (addDays 1 day) (UTCTime day 0)
                    let directParams = [("exportType", cs (exportJobTypeToText exportType)), ("rangeStart", "2025-01-06"), ("rangeEnd", "2025-01-12")]
                        selectedParams entries =
                            [ ("selectionExportType", cs (exportJobTypeToText exportType))
                            , ("selectionRangeStart", "2025-01-06")
                            , ("selectionRangeEnd", "2025-01-12")
                            , ("selectedTimesheetEntries", cs (Aeson.encode (map (encodeTimesheetSelectionIdentity . timesheetSelectionIdentity) entries)))
                            ]
                        newestJob = query @ExportJob |> orderByDesc #createdAt |> fetchOne
                    direct <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id (callActionWithParams CreateExportJobAction directParams)
                    direct `responseStatusShouldBe` status302
                    allJob <- newestJob
                    allSelected <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id (callActionWithParams GenerateSelectedTimesheetExportAction (selectedParams [first, second]))
                    allSelected `responseStatusShouldBe` status302
                    selectedAllJob <- newestJob
                    selectedAllJob.fileContents `shouldBe` allJob.fileContents
                    selectedResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id (callActionWithParams GenerateSelectedTimesheetExportAction (selectedParams [first]))
                    selectedResponse `responseStatusShouldBe` status302
                    selectedJob <- newestJob
                    sources <- query @ExportJobEntry |> filterWhere (#exportJobId, unpackId selectedJob.id) |> fetch
                    map (.timesheetEntryId) sources `shouldBe` [unpackId first.id]
                    -- Stale and empty filtered requests never create ready jobs.
                    _ <- first |> set #updatedAt (addUTCTime 1 first.updatedAt) |> updateRecord
                    _ <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id (callActionWithParams GenerateSelectedTimesheetExportAction (selectedParams [first]))
                    _ <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id (callActionWithParams GenerateSelectedTimesheetExportAction (selectedParams []))
                    query @ExportJob |> fetchCount >>= (`shouldBe` 3)

        it "redirects unauthenticated users from export jobs page" $ withContext do
            response <- callAction ExportJobsAction
            response `responseStatusShouldBe` status302

        it "redirects unauthenticated users from create export job action" $ withContext do
            response <- callAction CreateExportJobAction
            response `responseStatusShouldBe` status302

        it "redirects unauthenticated users from download export job action" $ withContext do
            let exportJobId = Id "00000000-0000-0000-0000-000000000000"
            response <- callAction DownloadExportJobAction { exportJobId }
            response `responseStatusShouldBe` status302

        it "creates an approved-timesheets export job and audits generation" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Export Venue"
                admin <- createUserRecord "exports-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                staff <- createStaffRecord venue Nothing "Ava" "Hours"
                approvedEntry <- createApprovedTimesheetEntryRecordAt venue staff admin (fromGregorian 2025 1 10) approvedAt
                let breakStartsAt = addUTCTime (60 * 60) approvedEntry.startsAt
                _ <- approvedEntry
                    |> set #breakStartsAt (Just breakStartsAt)
                    |> set #breakEndsAt (Just (addUTCTime 15 breakStartsAt))
                    |> updateRecord
                _ <- createTimesheetEntryRecord venue staff (fromGregorian 2025 1 11)

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    warning <- withRequestHeaders [("HX-Request", "true")] $ callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText ApprovedTimesheetsCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                    warning `responseBodyShouldContain` "Unapproved timesheets in this export period"
                    callActionWithParams ConfirmTimesheetExportDownloadAction
                        [ ("selectionExportType", cs (exportJobTypeToText ApprovedTimesheetsCsv))
                        , ("selectionRangeStart", "2025-01-06")
                        , ("selectionRangeEnd", "2025-01-12")
                        , ("selectedTimesheetEntries", "[]")
                        ]

                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> fetchOne
                exportJob.venueId `shouldBe` unpackId venue.id
                exportJob.requestedByUserId `shouldBe` unpackId admin.id
                exportJob.exportType `shouldBe` exportJobTypeToText ApprovedTimesheetsCsv
                exportJob.schemaVersion `shouldBe` 4
                exportJob.status `shouldBe` exportJobStatusToText ExportReady
                exportJob.rangeStart `shouldBe` Just (fromGregorian 2025 1 6)
                exportJob.rangeEnd `shouldBe` Just (fromGregorian 2025 1 12)
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust
                exportJob.fileName `shouldBe` Just "approved-timesheets-2025-01-06-to-2025-01-12.csv"
                exportJob.fileContents `shouldSatisfy` isJust
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    Text.isInfixOf "worked_on,staff_name,start_time,end_time,break_seconds,pay_config_version_manifest,approved_at,approved_by_email"
                fromMaybe "" exportJob.fileContents `shouldSatisfy` Text.isInfixOf ",15.0,"
                fromMaybe "" exportJob.fileContents `shouldSatisfy` Text.isInfixOf "2025-01-10"
                fromMaybe "" exportJob.fileContents `shouldSatisfy` Text.isInfixOf ("," <> fromMaybe "" exportJob.payConfigVersionManifest <> ",")
                fromMaybe "" exportJob.fileContents `shouldSatisfy` (not . Text.isInfixOf "2025-01-11")

                auditEvent <- query @AuditEvent |> fetchOne
                auditEvent.eventType `shouldBe` "export_generated"
                auditEvent.targetTable `shouldBe` "export_jobs"
                auditEvent.targetId `shouldBe` unpackId exportJob.id

        it "records touched resources for export job changes" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export Touch Venue"
                admin <- createUserRecord "exports-touch@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText ApprovedTimesheetsCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> fetchOne
                exportJobTouchedResources exportJob `shouldBe` [adminExportsResource (unpackId venue.id)]

        it "creates a staff-hours payroll export grouped by effective pay level" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Payroll Venue"
                admin <- createUserRecord "payroll-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                dayNames <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "LVL 1"
                levelTwo <- createPayLevelRecord venue "LVL 2"
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                let friday =
                        dayNames
                            |> find (\dayName -> dayName.weekdayIndex == 5)
                            |> fromMaybe (error "Missing Friday day name")
                _ <- createPayLevelDayRuleRecord barShift friday levelTwo
                staffUser <- createUserRecord "payroll-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"
                trialStaff <- createStaffRecord venue Nothing "Trial" "Worker"

                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 17 0 0)
                    ]
                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 10) admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                        , setTestStartTime (TimeOfDay 19 0 0)
                        , setTestEndTime (TimeOfDay 1 0 0)
                    ]
                _ <- createAndApproveEntry venue trialStaff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 10 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders response) `shouldSatisfy` maybe False (Text.isInfixOf "/DownloadExportJob" . cs)

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                exportJob.exportType `shouldBe` exportJobTypeToText StaffPayCsv
                exportJob.fileName `shouldBe` Just "staff_hrs_starting-2025-01-06.csv"
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    Text.isInfixOf "'Employee,'Mon Ord,'Mon 7-12,'Mon 12+"
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    Text.isInfixOf "\"Worker, Ava LVL 2\",8.000000,0.000000,0.000000"
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    (not . Text.isInfixOf "Trial")

        it "aggregates different shift types that resolve to the same pay level" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Shared Level Payroll Venue"
                admin <- createUserRecord "shared-level-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "LVL 1"
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                floorShift <- createShiftTypeRecord venue levelOne "Floor"
                staffUser <- createUserRecord "shared-level-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 11 0 0)
                    ]
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId floorShift.id)
                    , setTestStartTime (TimeOfDay 12 0 0)
                    , setTestEndTime (TimeOfDay 15 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                let csvContents = fromMaybe "" exportJob.fileContents
                Text.count "\"Worker, Ava LVL 1\"," csvContents `shouldBe` 1
                csvContents `shouldSatisfy` Text.isInfixOf "\"Worker, Ava LVL 1\",5.000000,0.000000,0.000000"
                csvContents `shouldSatisfy` (not . Text.isInfixOf "Worker, Ava Bar")
                csvContents `shouldSatisfy` (not . Text.isInfixOf "Worker, Ava Floor")

        it "uses the approval-pinned Xero pay-item name for imported Staff Hours rows" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Imported Payroll Venue"
                admin <- createUserRecord "imported-payroll-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "LVL 1"
                importedItem <- createImportedXeroPayItemRecord venue admin "Xero Weekend Rate" "weekend-rate" 52
                shiftType <- createShiftTypeRecord venue levelOne "Bar"
                    >>= updateRecord
                        . set #payAssignmentMode XeroRate
                        . set #overrideAwardLevelId Nothing
                        . set #importedXeroPayItemId (Just importedItem.id)
                staffUser <- createUserRecord "imported-payroll-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"
                entry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 17 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    Text.isInfixOf "\"Worker, Ava Xero Weekend Rate\",8.000000,0.000000,0.000000"
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    (not . Text.isInfixOf "Worker, Ava Bar")
                connection <- fetch (Id importedItem.xeroConnectionId :: Id XeroConnection)
                _ <- connection |> set #connectionStatus ("disconnected" :: Text) |> updateRecord
                manual <- fetchWorkbookXeroQuantities venue.id [entry]
                fmap (map (\quantity -> (quantity.xeroQuantityPayItemName, quantity.xeroQuantityUnits))) manual
                    `shouldBe` Right [("Xero Weekend Rate", 8)]

        it "limits staff-hours payroll exports to the requested date range" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Payroll Range Venue"
                admin <- createUserRecord "payroll-range-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "LVL 1"
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                staffUser <- createUserRecord "payroll-range-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"

                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 17 0 0)
                    ]
                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 8) admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 10 0 0)
                    , setTestEndTime (TimeOfDay 13 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-08")
                        , ("rangeEnd", "2025-01-08")
                        ]

                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                exportJob.fileName `shouldBe` Just "staff_hrs_starting-2025-01-06.csv"
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    Text.isInfixOf "\"Worker, Ava LVL 1\",0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,3.000000"
                fromMaybe "" exportJob.fileContents `shouldSatisfy`
                    (not . Text.isInfixOf "8.00")

        it "packages multi-week staff-hours payroll exports as weekly CSV files in a ZIP" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 19) (secondsToDiffTime 3600)
                venue <- createVenueWithConfig "Payroll Multi Week Venue"
                admin <- createUserRecord "payroll-multi-week-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "LVL 1"
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                staffUser <- createUserRecord "payroll-multi-week-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Ava" "Worker"

                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 8) admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 10 0 0)
                    , setTestEndTime (TimeOfDay 13 0 0)
                    ]
                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 15) admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 17 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-08")
                        , ("rangeEnd", "2025-01-15")
                        ]

                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                exportJob.exportType `shouldBe` exportJobTypeToText StaffPayCsv
                exportJob.fileName `shouldBe` Just "staff_hrs-2025-01-08-to-2025-01-15.zip"
                exportJob.contentType `shouldBe` Just "application/zip"
                exportJob.fileEncoding `shouldBe` "base64"
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust

                let archive =
                        fromMaybe Zip.emptyArchive do
                            fileContents <- exportJob.fileContents
                            either (const Nothing) (Just . Zip.toArchive . LBS.fromStrict) (Base64.decode (encodeUtf8 fileContents))
                Zip.filesInArchive archive `shouldContain` ["2025-01-06-to-2025-01-12/staff_hrs_starting-2025-01-06.csv"]
                Zip.filesInArchive archive `shouldContain` ["2025-01-13-to-2025-01-19/staff_hrs_starting-2025-01-13.csv"]
                let firstWeekCsv =
                        archive
                            |> Zip.findEntryByPath "2025-01-06-to-2025-01-12/staff_hrs_starting-2025-01-06.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                let secondWeekCsv =
                        archive
                            |> Zip.findEntryByPath "2025-01-13-to-2025-01-19/staff_hrs_starting-2025-01-13.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                firstWeekCsv `shouldSatisfy` Text.isInfixOf "\"Worker, Ava LVL 1\",0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,3.000000"
                firstWeekCsv `shouldSatisfy` (not . Text.isInfixOf "8.00")
                secondWeekCsv `shouldSatisfy` Text.isInfixOf "\"Worker, Ava LVL 1\",0.000000,0.000000,0.000000,0.000000,0.000000,0.000000,8.000000"
                secondWeekCsv `shouldSatisfy` (not . Text.isInfixOf "3.00")

        it "creates a payroll earnings export grouped by staff date earnings and tracking code" $ withContext do
            withCleanDb do
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 7200)
                venue <- createVenueWithConfig "Payroll Earnings Venue"
                admin <- createUserRecord "payroll-earnings-admin@example.com" "staff" True
                activateLeaveAccrualForTest venue admin
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecordWithRates venue "LVL 1" 30 0 0 1.25 1.5 1.75
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                kitchenShift <- createShiftTypeRecord venue levelOne "Kitchen"
                staffUser <- createUserRecord "payroll-earnings-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Rae" "Worker"
                trialStaff <- createStaffRecord venue Nothing "Trial" "Worker"
                _ <- newRecord @PublicHoliday
                    |> set #jurisdiction "VIC"
                    |> set #holidayDate (fromGregorian 2025 1 10)
                    |> set #name "Test Holiday"
                    |> set #isRegional False
                    |> createRecord

                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 13 0 0)
                    , setTestEndTime (TimeOfDay 15 0 0)
                    ]
                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 10) admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 13 0 0)
                    ]
                _ <- createAndApproveEntry venue staff (fromGregorian 2025 1 11) admin approvedAt
                    [ set #shiftTypeId (unpackId kitchenShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 11 0 0)
                    ]
                _ <- createAndApproveEntry venue trialStaff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 10 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollEarningsCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                let csvContents = fromMaybe "" exportJob.fileContents
                exportJob.exportType `shouldBe` exportJobTypeToText PayrollEarningsCsv
                exportJob.fileName `shouldBe` Just "payroll_earnings-2025-01-06-to-2025-01-12.csv"
                exportJob.contentType `shouldBe` Just "text/csv; charset=utf-8"
                exportJob.fileEncoding `shouldBe` "utf8"
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust
                csvContents `shouldSatisfy`
                    Text.isInfixOf "staff_first_name,staff_last_name,operational_date,component_date,earnings_rate_name,exact_quantity,quantity,unit,rate_per_unit,exact_amount,amount,tracking_code"
                csvContents `shouldSatisfy`
                    Text.isInfixOf "Rae,Worker,2025-01-06,2025-01-06,Bar - Ordinary,5/1,5.000000,hours,"
                -- hospitality-award-v2: ordinary hours plus a separate
                -- loading line priced from the published penalty source.
                csvContents `shouldSatisfy`
                    Text.isInfixOf "Rae,Worker,2025-01-10,2025-01-10,Bar - Ordinary,4/1,4.000000,hours,"
                csvContents `shouldSatisfy`
                    Text.isInfixOf "Rae,Worker,2025-01-10,2025-01-10,Bar - Public Holiday Loading,4/1,4.000000,hours,"
                csvContents `shouldSatisfy`
                    Text.isInfixOf "Rae,Worker,2025-01-11,2025-01-11,Kitchen - Saturday Loading,2/1,2.000000,hours,"
                csvContents `shouldSatisfy`
                    Text.isInfixOf ",loading:public_holiday,bepis-projection:award_level_penalty_rates:"
                csvContents `shouldSatisfy`
                    (not . Text.isInfixOf "Trial")

        it "rounds the venue window outward and expands it for approved timesheets" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly Window Venue"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                configured <- venueConfig
                    |> set #timePickerStartMinuteOfDay (9 * 60 + 15)
                    |> set #timePickerFinalSelectableMinuteOfDay (2 * 60 + 45)
                    |> updateRecord
                buildHourlyReportWindow configured [] `shouldBe` Right (HourlyReportWindow 9 27)

                staff <- createStaffRecord venue Nothing "Window" "Worker"
                entry <- createTimesheetEntryRecord venue staff (fromGregorian 2025 1 6)
                    >>= updateRecord
                        . setTestStartTime (TimeOfDay 8 37 0)
                        . setTestEndTime (TimeOfDay 3 10 0)
                buildHourlyReportWindow configured [entry] `shouldBe` Right (HourlyReportWindow 8 28)
                buildHourlyReportWindow configured [entry |> set #timezone "not-a-zone"]
                    `shouldBe` Left (TimesheetTimingInvalid (BoundaryUnsupportedTimezone "not-a-zone"))

        it "accepts ledger-rounded repeating hourly quantities in wage totals" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly Repeating Quantity Venue"
                admin <- createUserRecord "hourly-repeating-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Bar Level" 30 0 0 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Bar"
                staff <- createStaffRecord venue Nothing "Rae" "Repeating"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                entry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 11 1 0)
                    ]
                assertSealedPayrollEntries venue

                calculationResult <- loadApprovedTimesheetPayCalculation entry
                let calculation = case calculationResult of
                        Right (Just value) -> value
                        _ -> error "Expected sealed wage calculation"
                buildHourlyWageCents [entry] (Map.singleton (unpackId entry.id) calculation) `shouldSatisfy` isRight

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyWageTotalsZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                response `responseStatusShouldBe` status302
                exportJobs <- query @ExportJob |> fetch
                map (.exportType) exportJobs `shouldBe` [exportJobTypeToText HourlyWageTotalsZip]

        it "buckets exact repeated and skipped DST hours in hourly breakdowns" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly DST Venue"
                staff <- createStaffRecord venue Nothing "Hourly" "DST"
                level <- createPayLevelRecord venue "Level 1"
                shiftType <- createShiftTypeRecord venue level "Bar"
                autumnEntry <- createTimesheetEntryRecord venue staff (fromGregorian 2026 4 4)
                    >>= updateRecord
                        . set #shiftTypeId (unpackId shiftType.id)
                        . setTestTimesheetBoundaries (fromGregorian 2026 4 4) (TimeOfDay 22 0 0) (TimeOfDay 4 0 0)
                springEntry <- createTimesheetEntryRecord venue staff (fromGregorian 2026 10 3)
                    >>= updateRecord
                        . set #shiftTypeId (unpackId shiftType.id)
                        . setTestTimesheetBoundaries (fromGregorian 2026 10 3) (TimeOfDay 22 0 0) (TimeOfDay 4 0 0)

                let window = HourlyReportWindow 8 28
                let columns = [HourlyShiftTypeColumn (unpackId shiftType.id) "Bar"]
                let autumnCsv = Text.lines (renderHourlyBreakdownDateCsv (fromGregorian 2026 4 4) window columns [autumnEntry])
                let springCsv = Text.lines (renderHourlyBreakdownDateCsv (fromGregorian 2026 10 3) window columns [springEntry])

                autumnCsv `shouldContain` ["02:00-03:00+1,2.000000,2.000000"]
                autumnCsv `shouldContain` ["03:00-04:00+1,1.000000,1.000000"]
                springCsv `shouldContain` ["02:00-03:00+1,,0.000000"]
                springCsv `shouldContain` ["03:00-04:00+1,1.000000,1.000000"]

        it "creates and downloads an hourly breakdown ZIP export" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly Venue"
                admin <- createUserRecord "hourly-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                barLevel <- createPayLevelRecordWithRates venue "Bar Level" 30 0 0 1.25 1.5 1.75
                floorLevel <- createPayLevelRecordWithRates venue "Floor Level" 28 0 0 1.25 1.5 1.75
                barShift <- createShiftTypeRecord venue barLevel "Bar" >>= updateRecord . set #sortOrder 10
                floorShift <- createShiftTypeRecord venue floorLevel "Floor" >>= updateRecord . set #sortOrder 20
                let duplicateColumns = buildHourlyShiftTypeColumns [barShift, floorShift |> set #name "Bar"] [] [] Map.empty
                map (.hourlyShiftTypeLabel) duplicateColumns `shouldBe` ["Bar (1)", "Bar (2)"]
                let reservedColumns = buildHourlyShiftTypeColumns [barShift |> set #name "Time", floorShift |> set #name "Total"] [] [] Map.empty
                map (.hourlyShiftTypeLabel) reservedColumns `shouldBe` ["Time (1)", "Total (1)"]
                staffUser <- createUserRecord "hourly-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Nia" "Night"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                barEntry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 8 0 0)
                    , setTestEndTime (TimeOfDay 10 30 0)
                    ]
                floorEntry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId floorShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 11 0 0)
                    ]
                assertSealedPayrollEntries venue
                archivedFloorShift <-
                    floorShift
                        |> set #name "Renamed archived Floor"
                        |> set #isActive False
                        |> updateRecord
                let historicalColumns =
                        buildHourlyShiftTypeColumns
                            [barShift]
                            [archivedFloorShift]
                            [barEntry, floorEntry]
                            (Map.fromList [(unpackId barEntry.id, "Bar"), (unpackId floorEntry.id, "Floor")])
                map (.hourlyShiftTypeLabel) historicalColumns `shouldBe` ["Bar", "Floor"]

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyBreakdownZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                exportJob.exportType `shouldBe` exportJobTypeToText HourlyBreakdownZip
                exportJob.fileName `shouldBe` Just "hourly_staff_hours-2025-01-06-to-2025-01-12.zip"
                exportJob.contentType `shouldBe` Just "application/zip"
                exportJob.fileEncoding `shouldBe` "base64"
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust

                downloadResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction exportJob.id)
                        [("token", cs (tshow exportJob.downloadToken))]

                downloadResponse `responseStatusShouldBe` status200
                lookup hContentType (responseHeaders downloadResponse) `shouldBe` Just "application/zip"
                lookup hContentDisposition (responseHeaders downloadResponse) `shouldBe` Just "attachment; filename=\"hourly_staff_hours-2025-01-06-to-2025-01-12.zip\""

                downloadBody <- responseBody downloadResponse
                let archive = Zip.toArchive downloadBody
                Zip.filesInArchive archive `shouldContain` ["2025-01-06_Monday_staff_hours.csv"]
                let mondayCsv =
                        archive
                            |> Zip.findEntryByPath "2025-01-06_Monday_staff_hours.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                mondayCsv `shouldSatisfy` Text.isInfixOf "Time,Bar,Floor,Total"
                mondayCsv `shouldSatisfy` Text.isInfixOf "08:00-09:00,1.000000,,1.000000"
                mondayCsv `shouldSatisfy` Text.isInfixOf "09:00-10:00,1.000000,1.000000,2.000000"
                mondayCsv `shouldSatisfy` Text.isInfixOf "10:00-11:00,0.500000,1.000000,1.500000"
                mondayCsv `shouldSatisfy` Text.isInfixOf "Total,2.500000,2.000000,4.500000"

                wageResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyWageTotalsZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                wageResponse `responseStatusShouldBe` status302

                wageExportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                wageExportJob.exportType `shouldBe` exportJobTypeToText HourlyWageTotalsZip
                wageExportJob.fileName `shouldBe` Just "hourly_wage_totals-2025-01-06-to-2025-01-12.zip"
                wageDownloadResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction wageExportJob.id)
                        [("token", cs (tshow wageExportJob.downloadToken))]
                wageDownloadBody <- responseBody wageDownloadResponse
                let wageArchive = Zip.toArchive wageDownloadBody
                Zip.filesInArchive wageArchive `shouldContain` ["2025-01-06_Monday_wage_totals.csv"]
                let mondayWages =
                        wageArchive
                            |> Zip.findEntryByPath "2025-01-06_Monday_wage_totals.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                mondayWages `shouldSatisfy` Text.isInfixOf "Time,Bar,Floor,Total"
                mondayWages `shouldSatisfy` Text.isInfixOf "08:00-09:00,37.50,,37.50"
                mondayWages `shouldSatisfy` Text.isInfixOf "09:00-10:00,37.50,37.50,75.00"
                mondayWages `shouldSatisfy` Text.isInfixOf "10:00-11:00,18.75,37.50,56.25"
                mondayWages `shouldSatisfy` Text.isInfixOf "Total,93.75,75.00,168.75"

                workbookResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateExportJobAction
                            [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                            , ("rangeStart", "2025-01-06")
                            , ("rangeEnd", "2025-01-12")
                            ]
                workbookBody <- responseBody workbookResponse
                workbookBody `shouldBe` ""
                workbookExportJob <-
                    query @ExportJob
                        |> filterWhere (#exportType, exportJobTypeToText PayrollWorkbookXlsx)
                        |> fetchOne
                let workbookArchive =
                        workbookExportJob.fileContents
                            |> fromMaybe ""
                            |> encodeUtf8
                            |> Base64.decodeLenient
                            |> LBS.fromStrict
                            |> Zip.toArchive
                sharedStrings <- workbookArchive |> archiveEntryText "xl/sharedStrings.xml"
                sharedStrings `shouldSatisfy` Text.isInfixOf "Floor"
                sharedStrings `shouldNotSatisfy` Text.isInfixOf "Renamed archived Floor"
                workbookXml <- workbookArchive |> archiveEntryText "xl/workbook.xml"
                workbookXml `shouldSatisfy` Text.isInfixOf "Shift Type Hours Mon 2025-01-06"
                workbookXml `shouldSatisfy` Text.isInfixOf "Shift Type Wages Mon 2025-01-06"

        it "spreads minimum top-ups and commenced-hour additions across worked wage buckets" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly Wage Attribution Venue"
                admin <- createUserRecord "hourly-attribution-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Bar Level" 30 2.5 3 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Bar"
                staff <- createStaffRecord venue Nothing "Ari" "Attribution"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 18 30 0)
                    , setTestEndTime (TimeOfDay 20 15 0)
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyWageTotalsZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                response `responseStatusShouldBe` status302

                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                downloadResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction exportJob.id)
                        [("token", cs (tshow exportJob.downloadToken))]
                downloadBody <- responseBody downloadResponse
                let archive = Zip.toArchive downloadBody
                let mondayWages =
                        archive
                            |> Zip.findEntryByPath "2025-01-06_Monday_wage_totals.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                mondayWages `shouldSatisfy` Text.isInfixOf "18:00-19:00,21.43,21.43"
                mondayWages `shouldSatisfy` Text.isInfixOf "19:00-20:00,46.86,46.86"
                mondayWages `shouldSatisfy` Text.isInfixOf "20:00-21:00,11.71,11.71"
                mondayWages `shouldSatisfy` Text.isInfixOf "Total,80.00,80.00"

        it "allocates missed-meal-break additions only during the penalised interval" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Hourly Missed Break Venue"
                admin <- createUserRecord "hourly-missed-break-admin@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Bar Level" 30 0 0 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Bar"
                staff <- createStaffRecord venue Nothing "Mia" "Mealbreak"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 16 0 0)
                    , setTestHadBreak True
                    , setTestBreakMinutes 15
                    , setTestBreakStartTime (Just (TimeOfDay 15 15 0))
                    , setTestBreakEndTime (Just (TimeOfDay 15 30 0))
                    ]
                assertSealedPayrollEntries venue

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyWageTotalsZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                response `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                downloadResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction exportJob.id)
                        [("token", cs (tshow exportJob.downloadToken))]
                downloadBody <- responseBody downloadResponse
                let mondayWages =
                        Zip.toArchive downloadBody
                            |> Zip.findEntryByPath "2025-01-06_Monday_wage_totals.csv"
                            |> fmap (decodeUtf8 . LBS.toStrict . Zip.fromEntry)
                            |> fromMaybe ""
                mondayWages `shouldSatisfy` Text.isInfixOf "14:00-15:00,37.50,37.50"
                mondayWages `shouldSatisfy` Text.isInfixOf "15:00-16:00,43.12,43.12"
                mondayWages `shouldSatisfy` Text.isInfixOf "Total,268.12,268.12"

        it "exports a persisted ten-minute missed-break penalty without nanosecond overrun" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Rounded missed break"
                admin <- createUserRecord "rounded-missed-break@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Bar Level" 30 0 0 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Bar"
                staff <- createStaffRecord venue (Just admin) "Rounded" "Duration"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) 0
                entry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 19 30 0)
                    , setTestEndTime (TimeOfDay 1 40 0)
                    , setTestHadBreak True
                    , setTestBreakMinutes 30
                    , setTestBreakStartTime (Just (TimeOfDay 21 5 0))
                    , setTestBreakEndTime (Just (TimeOfDay 21 35 0))
                    ]
                calculationResult <- loadApprovedTimesheetPayCalculation entry
                calculation <- case calculationResult of
                    Right (Just value) -> pure value
                    other -> expectationFailure (cs (tshow other)) >> fail "Expected sealed calculation"
                let missed = filter (isMissedMealBreak . (.sourceCondition)) calculation.earningsComponents
                    isMissedMealBreak = \case
                        Wage.MissedMealBreakAdditionCondition -> True
                        Wage.MissedMealBreakLevelCondition _ -> True
                        _ -> False
                map (.quantity) missed `shouldBe` [166666666667 / 1000000000000]
                cents <- case buildHourlyWageCents [entry] (Map.singleton (unpackId entry.id) calculation) of
                    Right value -> pure value
                    Left failure -> expectationFailure (cs failure) >> fail "Hourly allocation failed"
                sum (Map.elems cents) `shouldBe` round ((Wage.deriveFinalEarnings calculation.earningsComponents).finalEarningsTotalAmount * 100)
                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText HourlyWageTotalsZip))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                response `responseStatusShouldBe` status302
                job <- query @ExportJob |> orderByDesc #createdAt |> fetchOne
                job.status `shouldBe` exportJobStatusToText ExportReady
                download <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction job.id) [("token", cs (tshow job.downloadToken))]
                download `responseStatusShouldBe` status200
                after <- loadApprovedTimesheetPayCalculation entry
                after `shouldBe` calculationResult
                buildHourlyWageCents [entry |> set #endsAt (addUTCTime (-60) entry.endsAt)] (Map.singleton (unpackId entry.id) calculation)
                    `shouldSatisfy` isLeft
                second <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 11 0 0) ]
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                blocked <- generateWorkbookForVenue venue.id config
                    [ entry |> set #endsAt (addUTCTime (-60) entry.endsAt)
                    , second |> set #activePayCalculationId Nothing ]
                    defaultPayrollWorkbookDefinition (fromGregorian 2025 1 6) (fromGregorian 2025 1 12)
                case blocked of
                    Left (ExportEntryFailures failures) -> do
                        map (.entryFailureId) failures `shouldMatchList` [entry.id, second.id]
                        map (.entryFailureStaffName) failures `shouldBe` replicate 2 (Just "Rounded Duration")
                    _ -> expectationFailure "Expected all source and interval failures, not a partial workbook"
                query @ExportJob |> fetchCount `shouldReturn` 1

        it "downloads a ready export and audits the download" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export Venue"
                admin <- createUserRecord "exports-download@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                staff <- createStaffRecord venue Nothing "Bea" "Hours"
                _ <- createApprovedTimesheetEntryRecordAt venue staff admin (fromGregorian 2025 1 10) (UTCTime (fromGregorian 2025 1 10) (secondsToDiffTime 0))
                _ <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText ApprovedTimesheetsCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                exportJob <- query @ExportJob |> fetchOne

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction exportJob.id)
                        [("token", cs (tshow exportJob.downloadToken))]

                response `responseStatusShouldBe` status200
                lookup hContentType (responseHeaders response) `shouldBe` Just "text/csv; charset=utf-8"
                lookup hContentDisposition (responseHeaders response) `shouldBe` Just "attachment; filename=\"approved-timesheets-2025-01-06-to-2025-01-12.csv\""
                response `responseBodyShouldContain` "Hours, Bea"

                updatedExportJob <- fetch exportJob.id
                updatedExportJob.downloadedByUserId `shouldBe` Just (unpackId admin.id)
                updatedExportJob.downloadedAt `shouldSatisfy` isJust

                auditEvents <- query @AuditEvent |> orderByAsc #createdAt |> fetch
                map (.eventType) auditEvents `shouldBe` ["export_generated", "export_downloaded"]

        it "persists and downloads a deterministic Payroll Workbook XLSX" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Payroll Workbook Venue"
                admin <- createUserRecord "payroll-workbook@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin

                emptyResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]
                emptyResponse `responseStatusShouldBe` status302
                emptyJobs <- query @ExportJob |> fetch
                emptyJobs `shouldBe` []

                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Workbook Level" 30 2.5 3 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Workbook Shift"
                secondShiftType <- createShiftTypeRecord venue level "Workbook Kitchen"
                staffUser <- createUserRecord "payroll-workbook-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Pay" "Roll"
                trialStaff <- createStaffRecord venue Nothing "Trial" "Excluded"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 18 30 0)
                    , setTestEndTime (TimeOfDay 20 15 0)
                    ]
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId secondShiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 10 0 0)
                    ]
                _ <- createAndApproveEntry venue trialStaff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 10 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue

                createResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                createResponse `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> fetchOne
                exportJob.exportType `shouldBe` exportJobTypeToText PayrollWorkbookXlsx
                exportJob.status `shouldBe` exportJobStatusToText ExportReady
                exportJob.fileName `shouldBe` Just "payroll-workbook-2025-01-06-to-2025-01-12.xlsx"
                exportJob.contentType `shouldBe` Just "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                exportJob.fileEncoding `shouldBe` "base64"
                exportJob.fileContents `shouldSatisfy` maybe False (not . Text.null)
                exportJob.payConfigVersionManifest `shouldSatisfy` isJust
                let encodedScope = decodeUtf8 (LBS.toStrict (Aeson.encode exportJob.scope))
                encodedScope `shouldSatisfy` Text.isInfixOf "\"dataModel\":\"normalized_hourly_facts_v2\""
                encodedScope `shouldSatisfy` Text.isInfixOf "\"definitionKey\":\"builtin-default\""
                encodedScope `shouldSatisfy` Text.isInfixOf "\"definitionVersion\":1"
                encodedScope `shouldSatisfy` Text.isInfixOf "\"sheetFamilies\":[\"summary\",\"employee-pay-bucket-hours\",\"shift-type-hours\",\"employee-pay-bucket-wages\",\"shift-type-wages\"]"
                encodedScope `shouldSatisfy` Text.isInfixOf "\"entryCount\":2"
                encodedScope `shouldSatisfy` Text.isInfixOf "\"factCount\":48"
                encodedScope `shouldSatisfy` Text.isInfixOf "\"rowCount\":1"
                linkedEntries <- query @ExportJobEntry |> filterWhere (#exportJobId, unpackId exportJob.id) |> fetch
                length linkedEntries `shouldBe` 2

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (DownloadExportJobAction exportJob.id)
                        [("token", cs (tshow exportJob.downloadToken))]

                response `responseStatusShouldBe` status200
                lookup hContentType (responseHeaders response) `shouldBe` Just "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
                lookup hContentDisposition (responseHeaders response) `shouldBe` Just "attachment; filename=\"payroll-workbook-2025-01-06-to-2025-01-12.xlsx\""
                workbookBytes <- responseBody response
                LBS.take 2 workbookBytes `shouldBe` "PK"
                let workbookArchive = Zip.toArchive workbookBytes
                forM_ ["xl/worksheets/sheet15.xml", "xl/worksheets/sheet30.xml"] \path ->
                    Zip.filesInArchive workbookArchive `shouldSatisfy` (path `elem`)
                workbookXml <- workbookArchive |> archiveEntryText "xl/workbook.xml"
                workbookXml `shouldSatisfy` Text.isInfixOf "Summary 2025-01-06"
                workbookXml `shouldSatisfy` Text.isInfixOf "Hours Mon 2025-01-06"
                workbookXml `shouldSatisfy` Text.isInfixOf "Shift Type Hours Mon 2025-01-06"
                workbookXml `shouldSatisfy` Text.isInfixOf "Wages Sun 2025-01-12"
                workbookXml `shouldSatisfy` Text.isInfixOf "Shift Type Wages Sun 2025-01-12"
                workbookXml `shouldSatisfy` Text.isInfixOf "name=\"Data\""
                workbookXml `shouldSatisfy` Text.isInfixOf "state=\"hidden\""
                hoursXml <- workbookArchive |> archiveEntryText "xl/worksheets/sheet2.xml"
                hoursXml `shouldSatisfy` Text.isInfixOf "SUM("

                updatedExportJob <- fetch exportJob.id
                updatedExportJob.downloadedByUserId `shouldBe` Just (unpackId admin.id)
                updatedExportJob.downloadedAt `shouldSatisfy` isJust
                auditEvents <- query @AuditEvent |> orderByAsc #createdAt |> fetch
                map (.eventType) auditEvents `shouldBe` ["export_generated", "export_downloaded"]

        it "saves, renders, generates, and safely deletes ordered Payroll Workbook configurations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Configured Payroll Workbook Venue"
                otherVenue <- createVenueWithConfig "Configured Payroll Workbook Other Venue"
                admin <- createUserRecord "configured-payroll-workbook@example.com" "staff" True
                otherAdmin <- createUserRecord "configured-payroll-workbook-other@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- createVenueMembershipRecord otherVenue otherAdmin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecordWithRates venue "Configured Workbook Level" 30 2.5 3 1 1.5 1.75
                shiftType <- createShiftTypeRecord venue level "Configured Workbook Shift"
                staffUser <- createUserRecord "configured-payroll-workbook-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Configured" "Staff"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                _ <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue

                createConfigurationResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "  Wages then Summary  ")
                        , ("payrollWorkbookSheetFamilies", "[\"shift-type-wages\",\"summary\"]")
                        ]
                createConfigurationResponse `responseStatusShouldBe` status302
                configuration <- query @PayrollWorkbookConfiguration |> fetchOne
                configuration.name `shouldBe` "Wages then Summary"
                familyRows <- query @PayrollWorkbookConfigurationFamily |> orderByAsc #position |> fetch
                map (.familyKey) familyRows `shouldBe` ["shift-type-wages", "summary"]

                fragmentResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams ShowadminExportsLiveFragmentAction [("anchorDate", "2025-01-06")]
                fragmentResponse `responseStatusShouldBe` status200
                fragmentResponse `responseBodyShouldContain` "Payroll Workbook exports"
                fragmentResponse `responseBodyShouldContain` "Wages then Summary"
                fragmentResponse `responseBodyShouldContain` "Wages by Shift Type → Summary"
                fragmentResponse `responseBodyShouldContain` "Edit"
                fragmentResponse `responseBodyShouldContain` "Delete"
                fragmentResponse `responseBodyShouldNotContain` "Payroll Earnings CSV"

                editDialogResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction (EditPayrollWorkbookConfigurationAction configuration.id "2025-01-06")
                editDialogResponse `responseStatusShouldBe` status200
                editDialogResponse `responseBodyShouldContain` "Edit export"
                editDialogResponse `responseBodyShouldContain` "Wages then Summary"
                editDialogResponse `responseBodyShouldContain` "Wages by Shift Type"

                updateResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (UpdatePayrollWorkbookConfigurationAction configuration.id)
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "Summary then Wages")
                        , ("payrollWorkbookSheetFamilies", "[\"summary\",\"shift-type-wages\"]")
                        , ("payrollWorkbookConfigurationRevision", "0")
                        ]
                updateResponse `responseStatusShouldBe` status302
                updatedConfiguration <- fetch configuration.id
                updatedConfiguration.name `shouldBe` "Summary then Wages"
                updatedConfiguration.revision `shouldBe` 1
                updatedFamilyRows <- query @PayrollWorkbookConfigurationFamily |> orderByAsc #position |> fetch
                map (.familyKey) updatedFamilyRows `shouldBe` ["summary", "shift-type-wages"]

                staleUpdateResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (UpdatePayrollWorkbookConfigurationAction configuration.id)
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "Stale overwrite")
                        , ("payrollWorkbookSheetFamilies", "[\"employee-pay-bucket-hours\"]")
                        , ("payrollWorkbookConfigurationRevision", "0")
                        ]
                staleUpdateResponse `responseStatusShouldBe` status302
                configurationAfterStaleUpdate <- fetch configuration.id
                configurationAfterStaleUpdate.name `shouldBe` "Summary then Wages"
                configurationAfterStaleUpdate.revision `shouldBe` 1

                generateResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        , ("payrollWorkbookConfigurationId", cs (tshow configuration.id))
                        ]
                generateResponse `responseStatusShouldBe` status302
                exportJob <- query @ExportJob |> fetchOne
                exportJob.fileName `shouldBe` Just "summary-then-wages-2025-01-06-to-2025-01-12.xlsx"
                auditEventsAfterGeneration <- query @AuditEvent |> fetch
                map (.eventType) auditEventsAfterGeneration `shouldBe` ["export_generated"]
                let encodedScope = decodeUtf8 (LBS.toStrict (Aeson.encode exportJob.scope))
                encodedScope `shouldSatisfy` Text.isInfixOf ("\"definitionKey\":\"saved-" <> tshow configuration.id <> "\"")
                encodedScope `shouldSatisfy` Text.isInfixOf "\"sheetFamilies\":[\"summary\",\"shift-type-wages\"]"
                let workbookArchive = Zip.toArchive . LBS.fromStrict . Base64.decodeLenient . encodeUtf8 . fromMaybe "" $ exportJob.fileContents
                workbookXml <- workbookArchive |> archiveEntryText "xl/workbook.xml"
                workbookXml `shouldSatisfy` Text.isInfixOf "Shift Type Wages Mon 2025-01-06"
                workbookXml `shouldSatisfy` Text.isInfixOf "Summary 2025-01-06"
                workbookXml `shouldNotSatisfy` Text.isInfixOf "Hours Mon 2025-01-06"

                deleteResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction (DeletePayrollWorkbookConfigurationAction configuration.id "2025-01-06")
                deleteResponse `responseStatusShouldBe` status302
                query @PayrollWorkbookConfiguration |> fetchCount `shouldReturn` 0
                retainedExport <- fetch exportJob.id
                retainedExport.scope `shouldBe` exportJob.scope

                staleDeleteResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction (DeletePayrollWorkbookConfigurationAction configuration.id "2025-01-06")
                staleDeleteResponse `responseStatusShouldBe` status302

                foreignCreateResponse <- withPasskeyVerifiedUserAndCurrentVenue otherAdmin otherVenue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "Other Venue Configuration")
                        , ("payrollWorkbookSheetFamilies", "[\"summary\"]")
                        ]
                foreignCreateResponse `responseStatusShouldBe` status302
                foreignConfiguration <-
                    query @PayrollWorkbookConfiguration
                        |> filterWhere (#venueId, unpackId otherVenue.id)
                        |> fetchOne
                foreignGenerateResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        , ("payrollWorkbookConfigurationId", cs (tshow foreignConfiguration.id))
                        ]
                foreignGenerateResponse `responseStatusShouldBe` status302
                query @ExportJob |> fetchCount `shouldReturn` 1

        it "rejects the complete Payroll Workbook when an imported wage source becomes unavailable" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blocked Payroll Workbook Venue"
                admin <- createUserRecord "blocked-payroll-workbook@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- seedWeekDayNames venue
                level <- createPayLevelRecord venue "Fallback Level"
                importedItem <- createImportedXeroPayItemRecord venue admin "Pinned Workbook Rate" "pinned-workbook-rate" 52
                shiftType <- createShiftTypeRecord venue level "Imported Workbook Shift"
                    >>= updateRecord
                        . set #payAssignmentMode XeroRate
                        . set #overrideAwardLevelId Nothing
                        . set #importedXeroPayItemId (Just importedItem.id)
                staffUser <- createUserRecord "blocked-payroll-workbook-staff@example.com" "staff" True
                staff <- createStaffRecord venue (Just staffUser) "Source" "Blocked"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 0)
                entry <- createAndApproveEntry venue staff defaultWeekEpoch admin approvedAt
                    [ set #shiftTypeId (unpackId shiftType.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue
                _ <- importedItem
                    |> set #providerAvailable False
                    |> set #providerUnavailableAt (Just (addUTCTime 60 approvedAt))
                    |> updateRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Payroll export blocked"
                response `responseBodyShouldContain` "Something in the timesheet data needs our attention."
                response `responseBodyShouldContain` "Send to support"
                response `responseBodyShouldNotContain` "Source Blocked"
                response `responseBodyShouldNotContain` tshow entry.id
                response `responseBodyShouldNotContain` "no longer available"
                fragment <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateExportJobAction
                            [ ("exportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                            , ("rangeStart", "2025-01-06"), ("rangeEnd", "2025-01-12") ]
                lookup "HX-Retarget" (responseHeaders fragment) `shouldBe` Just (cs ("#" <> dialogOverlayMountId))
                lookup "HX-Reswap" (responseHeaders fragment) `shouldBe` Just "innerHTML"
                fragment `responseBodyShouldContain` "SendBlockedExportToSupport"
                fragment `responseBodyShouldNotContain` "Source Blocked"
                fragment `responseBodyShouldNotContain` "EditTimesheetEntry"
                fragment `responseBodyShouldNotContain` tshow entry.id
                fragment `responseBodyShouldNotContain` tshow staff.id

                _ <- createUserRecordWithPlatformRole "blocked-export-support@example.com" "staff" (Just SuperAdmin) True
                worker <- createUserRecord "blocked-export-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue worker Worker
                let supportParams =
                        [ ("selectionRangeStart", "2025-01-06"), ("selectionRangeEnd", "2025-01-12")
                        , ("selectionExportType", cs (exportJobTypeToText PayrollWorkbookXlsx))
                        , ("payrollWorkbookConfigurationId", ""), ("selectedTimesheetEntries", "[]") ]
                    sendToSupport user = withPasskeyVerifiedUserAndCurrentVenue user venue.id do
                        withRequestHeaders [("HX-Request", "true")] (callActionWithParams SendBlockedExportToSupportAction supportParams)
                _ <- sendToSupport worker
                query @UserFeedbackItem |> fetchCount >>= (`shouldBe` 0)

                sent <- sendToSupport admin
                sent `responseStatusShouldBe` status200
                -- The dialog closes (out-of-band clear) and the confirmation is a success toast.
                lookup "HX-Reswap" (responseHeaders sent) `shouldBe` Just "none"
                sent `responseBodyShouldContain` ("id=\"" <> dialogOverlayMountId <> "\"")
                sent `responseBodyShouldContain` "app-toast-success"
                sent `responseBodyShouldContain` "Sent to Bepis support. We'll look into it."
                sent `responseBodyShouldNotContain` "Payroll export blocked"
                sent `responseBodyShouldNotContain` "Send to support"
                sent `responseBodyShouldNotContain` tshow entry.id
                sent `responseBodyShouldNotContain` "no longer available"
                items <- query @UserFeedbackItem |> fetch
                case items of
                    [item] -> do
                        item.lifecycle `shouldBe` Private
                        item.feedbackType `shouldBe` Bug
                        item.venueId `shouldBe` unpackId venue.id
                        item.submittedByUserId `shouldBe` unpackId admin.id
                        item.title `shouldBe` "Payroll export blocked"
                        forM_ ["Blocked Payroll Workbook Venue (" <> tshow venue.id <> ")", "Period: 2025-01-06 to 2025-01-12", "Export type: payroll_workbook_xlsx", "Default Payroll Workbook", "All approved timesheets", "Timesheet " <> tshow entry.id, "Source Blocked (" <> tshow staff.id <> ")", "Date: " <> tshow entry.operationalDate, "Xero earnings rate that is no longer available"] \expected ->
                            item.content `shouldSatisfy` Text.isInfixOf expected
                    _ -> expectationFailure ("Expected one support report, found " <> cs (tshow (length items)))
                query @AppJob |> filterWhere (#jobKind, emailDeliveryJobKind) |> fetchCount >>= (`shouldBe` 1)

                -- Repeated clicks converge on the first private report and notification.
                again <- sendToSupport admin
                again `responseBodyShouldContain` "app-toast-success"
                again `responseBodyShouldContain` "Sent to Bepis support. We'll look into it."
                again `responseBodyShouldNotContain` "app-toast-error"
                query @UserFeedbackItem |> fetchCount >>= (`shouldBe` 1)
                query @AppJob |> filterWhere (#jobKind, emailDeliveryJobKind) |> fetchCount >>= (`shouldBe` 1)

                exportJobs <- query @ExportJob |> fetch
                exportJobs `shouldBe` []

        it "hides export history while retaining direct legacy download compatibility" $ withContext do
            withCleanDb do
                venueA <- createVenueWithConfig "Venue A"
                venueB <- createVenueWithConfig "Venue B"
                admin <- createUserRecord "exports-scope@example.com" "staff" True
                _ <- createVenueMembershipRecord venueA admin VenueOwner
                _ <- createVenueMembershipRecord venueB admin VenueOwner
                exportJobA <- newRecord @ExportJob
                    |> set #venueId (unpackId venueA.id)
                    |> set #requestedByUserId (unpackId admin.id)
                    |> set #exportType (exportJobTypeToText ApprovedTimesheetsCsv)
                    |> set #status (exportJobStatusToText ExportReady)
                    |> set #scope (Aeson.object [])
                    |> set #deliveryMethod browserDownloadMethod
                    |> set #destinationMetadata (Aeson.object [])
                    |> set #fileName (Just "venue-a.csv")
                    |> set #contentType (Just "text/csv; charset=utf-8")
                    |> set #fileContents (Just "header")
                    |> set #expiresAt (UTCTime (fromGregorian 2030 2 1) (secondsToDiffTime 0))
                    |> createRecord
                exportJobB <- newRecord @ExportJob
                    |> set #venueId (unpackId venueB.id)
                    |> set #requestedByUserId (unpackId admin.id)
                    |> set #exportType (exportJobTypeToText PayrollWorkbookXlsx)
                    |> set #status (exportJobStatusToText ExportReady)
                    |> set #scope (Aeson.object [])
                    |> set #deliveryMethod browserDownloadMethod
                    |> set #destinationMetadata (Aeson.object [])
                    |> set #fileName (Just "payroll_workbook-2025-01-06-to-2025-01-12.xlsx")
                    |> set #contentType (Just "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
                    |> set #fileEncoding "base64"
                    |> set #fileContents (Just (decodeUtf8 (Base64.encode "workbook")))
                    |> set #expiresAt (UTCTime (fromGregorian 2030 2 1) (secondsToDiffTime 0))
                    |> createRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venueB.id do
                    callAction ShowadminExportsLiveFragmentAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Payroll Workbook exports"
                response `responseBodyShouldContain` "Create new export"
                response `responseBodyShouldNotContain` "Payroll Earnings CSV"
                response `responseBodyShouldNotContain` "Recent Exports"
                response `responseBodyShouldNotContain` "payroll_workbook-2025-01-06-to-2025-01-12.xlsx"
                response `responseBodyShouldNotContain` tshow (unpackId exportJobB.id)
                response `responseBodyShouldNotContain` "Staff Hours CSV"
                response `responseBodyShouldNotContain` "Hourly Breakdown ZIP"
                response `responseBodyShouldNotContain` "venue-a.csv"

                legacyDownload <- withPasskeyVerifiedUserAndCurrentVenue admin venueA.id do
                    callActionWithParams (DownloadExportJobAction exportJobA.id)
                        [("token", cs (tshow exportJobA.downloadToken))]
                legacyDownload `responseStatusShouldBe` status200

        it "redirects the legacy export jobs page to the admin exports section" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Export Venue"
                admin <- createUserRecord "exports-definitions@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction ExportJobsAction

                response `responseStatusShouldBe` status302

        it "shows an error toast when the selected week has no approved staff hours" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Empty Staff Hours Venue"
                admin <- createUserRecord "empty-staff-hours@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateExportJobAction
                            [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                            , ("rangeStart", "2025-01-06")
                            , ("rangeEnd", "2025-01-12")
                            ]

                response `responseStatusShouldBe` status200
                lookup "HX-Reswap" (responseHeaders response) `shouldBe` Just "none"
                lookup "HX-Redirect" (responseHeaders response) `shouldBe` Nothing
                response `responseBodyShouldContain` "No approved staff hours were found for the selected roster week."
                exportJobCount <- query @ExportJob |> fetchCount
                exportJobCount `shouldBe` 0

        it "rejects invalid export date ranges without creating a job" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Invalid Range Venue"
                admin <- createUserRecord "exports-invalid-range@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText ApprovedTimesheetsCsv))
                        , ("rangeStart", "2025-01-12")
                        , ("rangeEnd", "2025-01-06")
                        ]

                response `responseStatusShouldBe` status302
                exportJobCount <- query @ExportJob |> fetchCount
                exportJobCount `shouldBe` 0

        it "allows founder support to access the visible Payroll Workbook catalog for a current venue" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Founder Support Export Venue"
                founder <- createUserRecordWithPlatformRole "exports-founder@example.com" "staff" (Just SuperAdmin) True

                response <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    callAction ShowadminExportsLiveFragmentAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Payroll Workbook exports"
                response `responseBodyShouldContain` "Create new export"
                response `responseBodyShouldNotContain` "Payroll Earnings CSV"
                response `responseBodyShouldNotContain` "Staff Hours CSV"
                response `responseBodyShouldNotContain` "Hourly Breakdown ZIP"

                createConfigurationResponse <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "Founder Configuration")
                        , ("payrollWorkbookSheetFamilies", "[\"summary\"]")
                        ]
                createConfigurationResponse `responseStatusShouldBe` status302
                founderConfiguration <- query @PayrollWorkbookConfiguration |> fetchOne
                deleteConfigurationResponse <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    callAction (DeletePayrollWorkbookConfigurationAction founderConfiguration.id "2025-01-06")
                deleteConfigurationResponse `responseStatusShouldBe` status302
                query @PayrollWorkbookConfiguration |> fetchCount `shouldReturn` 0

        it "denies managers access to export generation" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager Venue"
                manager <- createUserRecord "exports-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- seedWeekDayNames venue
                levelOne <- createPayLevelRecord venue "Level 1"
                barShift <- createShiftTypeRecord venue levelOne "Bar"
                staff <- createStaffRecord venue Nothing "Mira" "Worker"
                let approvedAt = UTCTime (fromGregorian 2025 1 12) (secondsToDiffTime 3600)
                _ <- createAndApproveEntry venue staff defaultWeekEpoch manager approvedAt
                    [ set #shiftTypeId (unpackId barShift.id)
                    , setTestStartTime (TimeOfDay 9 0 0)
                    , setTestEndTime (TimeOfDay 12 0 0)
                    ]
                assertSealedPayrollEntries venue

                pageResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction ExportJobsAction

                pageResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders pageResponse) `shouldBe` Just "http://localhost/RosterWeeks"

                createExportResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams CreateExportJobAction
                        [ ("exportType", cs (exportJobTypeToText StaffPayCsv))
                        , ("rangeStart", "2025-01-06")
                        , ("rangeEnd", "2025-01-12")
                        ]

                createExportResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders createExportResponse) `shouldBe` Just "http://localhost/RosterWeeks"

                createConfigurationResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams CreatePayrollWorkbookConfigurationAction
                        [ ("exportAnchorDate", "2025-01-06")
                        , ("payrollWorkbookConfigurationName", "Denied Configuration")
                        , ("payrollWorkbookSheetFamilies", "[\"summary\"]")
                        ]
                createConfigurationResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders createConfigurationResponse) `shouldBe` Just "http://localhost/RosterWeeks"
                query @PayrollWorkbookConfiguration |> fetchCount `shouldReturn` 0

        it "denies downloading another venue's export job" $ withContext do
            withCleanDb do
                venueA <- createVenueWithConfig "Venue A"
                venueB <- createVenueWithConfig "Venue B"
                admin <- createUserRecord "exports-foreign@example.com" "staff" True
                _ <- createVenueMembershipRecord venueA admin VenueAdmin
                foreignJob <- newRecord @ExportJob
                    |> set #venueId (unpackId venueB.id)
                    |> set #requestedByUserId (unpackId admin.id)
                    |> set #exportType (exportJobTypeToText ApprovedTimesheetsCsv)
                    |> set #status (exportJobStatusToText ExportReady)
                    |> set #scope (Aeson.object [])
                    |> set #deliveryMethod browserDownloadMethod
                    |> set #destinationMetadata (Aeson.object [])
                    |> set #fileName (Just "foreign.csv")
                    |> set #contentType (Just "text/csv; charset=utf-8")
                    |> set #fileContents (Just "header")
                    |> set #expiresAt (UTCTime (fromGregorian 2030 2 1) (secondsToDiffTime 0))
                    |> createRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venueA.id do
                    callActionWithParams (DownloadExportJobAction foreignJob.id)
                        [("token", cs (tshow foreignJob.downloadToken))]

                response `responseStatusShouldBe` status403
