module Test.XeroOwnerMessageSpec where

import Application.Xero.Timesheets.OwnerMessage
import qualified Data.Text as Text
import IHP.Prelude
import Test.Hspec

-- Words that describe Bepis internals and must never reach a venue owner.
internalVocabulary :: [Text]
internalVocabulary =
    [ "ledger", "sealed", "bucket", "provider", "xero:", "general-pay-item"
    , "re-approve", "reapprove", "custom workbook", "hospitality-award"
    ]

tests :: Spec
tests = describe "Xero owner messages" do
    it "names the staff member whose hours could not be sent, without internal detail" do
        let message = ownerIssueMessage VenueOwnerAudience (Just "Alex Smith") "wage_publication_failed" "The approved pay ledger has no sealed Xero earnings mapping; unapprove and reapprove the timesheet after mappings are ready."
        message `shouldBe` "We couldn't send Alex Smith's hours to Xero. We've been notified and will follow up."

    it "collapses every internal blocker into the same plain message" do
        forM_ ["wage_publication_failed", "wage_source_policy", "earnings_mapping_not_verified", "managed_pay_item_not_ready", "award_breakdown_outdated", "missing_pay_item_account_code"] \code -> do
            let message = ownerIssueMessage VenueOwnerAudience Nothing code "Pay item \"xero:general-pay-item:ordinary\" is ignored for this Xero connection."
            message `shouldBe` "Some hours couldn't be sent to Xero. We've been notified and will follow up."

    it "keeps actionable messages specific" do
        ownerIssueMessage VenueOwnerAudience Nothing "missing_draft_pay_run" "raw" `shouldBe` "Create a draft pay run in Xero for this pay period, then try again."
        ownerIssueMessage VenueOwnerAudience Nothing "xero_connection_not_active" "raw" `shouldBe` "Reconnect Xero to upload timesheets."
        ownerIssueMessage VenueOwnerAudience (Just "Alex Smith") "existing_xero_timesheet" "raw"
            `shouldBe` "Alex Smith already has an approved timesheet in Xero for this pay period, so Bepis left it unchanged."

    it "never shows internal vocabulary or hints to owners" do
        let codes = ["wage_publication_failed", "wage_source_policy", "earnings_mapping_not_verified", "managed_pay_item_not_ready", "award_breakdown_outdated", "existing_xero_timesheet", "stale_reference_snapshot", "selection_changed", "unknown_code"]
        forM_ codes \code -> do
            let message = Text.toLower (ownerIssueMessage VenueOwnerAudience (Just "Alex") code "sealed ledger bucket provider xero:general-pay-item custom workbook")
            forM_ internalVocabulary \word -> message `shouldSatisfy` (not . Text.isInfixOf word)
        ownerIssueHint VenueOwnerAudience (Just "Correct and reapprove this timesheet before preparing payroll.") `shouldBe` Nothing

    it "passes actionable blocked messages through and hides the rest" do
        ownerBlockedMessage VenueOwnerAudience "The selected shifts changed. Review the checklist and confirm again."
            `shouldBe` "The selected shifts changed. Review the checklist and confirm again."
        ownerBlockedMessage VenueOwnerAudience "Xero pay-run check failed: provider request could not be completed."
            `shouldBe` "Bepis couldn't reach Xero. Try again in a few minutes."
        ownerBlockedMessage VenueOwnerAudience "Missing sealed earnings component ordinal 3 for entry 0b0f2c1e-0000-4000-8000-000000000000"
            `shouldBe` "Bepis couldn't prepare these timesheets for Xero. We've been notified and will follow up."

    it "keeps the raw detail for platform support" do
        ownerIssueMessage PlatformSupportAudience (Just "Alex") "wage_publication_failed" "raw ledger detail" `shouldBe` "raw ledger detail"
        ownerBlockedMessage PlatformSupportAudience "raw blocked detail" `shouldBe` "raw blocked detail"
        ownerIssueHint PlatformSupportAudience (Just "hint") `shouldBe` Just "hint"
