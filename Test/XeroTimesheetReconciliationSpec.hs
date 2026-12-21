module Test.XeroTimesheetReconciliationSpec where

import Application.Helper.Xero.Types (XeroTimesheetRef (..))
import Application.Xero.Timesheets.Reconciliation
import Application.Xero.Timesheets.ReconciliationReview
import qualified Data.Aeson as Aeson
import Data.Either (isLeft)
import qualified Data.List as List
import Data.Time.Calendar (fromGregorian)
import Generated.Types
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests =
    describe "Xero timesheet reconciliation" do
        it "classifies the complete local-status and remote-state matrix" do
            forM_ terminalLocalStates \(_label, local, emptyDecision) -> do
                reconcileXeroTimesheet local [] `shouldBe` emptyDecision
                reconcileXeroTimesheet local [remote "draft-id" (Just "DRAFT")] `shouldBe` UpdateXeroDraft "draft-id"
                forM_ knownNonDraftStatuses \status ->
                    reconcileXeroTimesheet local [remote "non-draft-id" (Just status)]
                        `shouldBe` BlockXeroNonDraft "non-draft-id" status
                reconcileXeroTimesheet local [remote "unknown-id" (Just "FUTURE_PROVIDER_STATUS")]
                    `shouldBe` BlockUnknownXeroStatus "unknown-id" (Just "FUTURE_PROVIDER_STATUS")
                reconcileXeroTimesheet local [remote "missing-status-id" Nothing]
                    `shouldBe` BlockUnknownXeroStatus "missing-status-id" Nothing
                reconcileXeroTimesheet local [remote "same-id" (Just "draft"), remote "same-id" (Just "draft")]
                    `shouldBe` UpdateXeroDraft "same-id"
                reconcileXeroTimesheet local [remote "first-id" (Just "DRAFT"), remote "second-id" (Just "DRAFT")]
                    `shouldBe` BlockDistinctXeroTimesheets ["first-id", "second-id"]

        it "reports every pending local submission as in progress across the remote-state matrix" do
            let pending = localSubmission XeroTimesheetSubmissionStatusEnumPending Nothing
                remoteStates =
                    [ []
                    , [remote "draft-id" (Just "DRAFT")]
                    , [remote "same-id" (Just "draft"), remote "same-id" (Just "DRAFT")]
                    , [remote "unknown-id" (Just "NEW_STATUS")]
                    , [remote "missing-status-id" Nothing]
                    , [remote "first-id" (Just "DRAFT"), remote "second-id" (Just "DRAFT")]
                    ]
                        <> map (\status -> [remote "non-draft-id" (Just status)]) knownNonDraftStatuses
            forM_ remoteStates \remotes ->
                reconcileXeroTimesheet (Just pending) remotes `shouldBe` XeroSubmissionInProgress

        it "treats DRAFT case-insensitively and no other provider status as mutable" do
            forM_ ["DRAFT", "draft", "Draft", "dRaFt"] \status ->
                reconcileXeroTimesheet Nothing [remote "draft-id" (Just status)]
                    `shouldBe` UpdateXeroDraft "draft-id"
            reconcileXeroTimesheet Nothing [remote "draft-id" (Just "DRAFT"), remote "draft-id" (Just "draft")]
                `shouldBe` UpdateXeroDraft "draft-id"
            reconcileXeroTimesheet Nothing [remote "draft-id" (Just " DRAFT ")]
                `shouldBe` BlockUnknownXeroStatus "draft-id" (Just " DRAFT ")

        it "blocks Payroll AU v2 Approved and Completed timesheets as known non-drafts" do
            forM_ ["Approved", "Completed", "COMPLETED", "completed"] \status ->
                reconcileXeroTimesheet Nothing [remote "v2-id" (Just status)]
                    `shouldBe` BlockXeroNonDraft "v2-id" status
            reconcileXeroTimesheet Nothing [remote "same-id" (Just "Draft"), remote "same-id" (Just "Completed")]
                `shouldBe` BlockXeroNonDraft "same-id" "Completed"

        it "preserves unknown provider status text exactly" do
            let providerStatus = "Awaiting Employer Review v2"
            reconcileXeroTimesheet Nothing [remote "unknown-id" (Just providerStatus)]
                `shouldBe` BlockUnknownXeroStatus "unknown-id" (Just providerStatus)

        it "deduplicates conflicting copies of one remote id to the safest deterministic status" do
            reconcileXeroTimesheet
                Nothing
                [remote "same-id" (Just "DRAFT"), remote "same-id" (Just "APPROVED")]
                `shouldBe` BlockXeroNonDraft "same-id" "APPROVED"
            reconcileXeroTimesheet
                Nothing
                [remote "same-id" (Just "PROCESSED"), remote "same-id" (Just "APPROVED")]
                `shouldBe` reconcileXeroTimesheet
                    Nothing
                    [remote "same-id" (Just "APPROVED"), remote "same-id" (Just "PROCESSED")]
            reconcileXeroTimesheet
                Nothing
                [remote "same-id" (Just "DRAFT"), remote "same-id" (Just "FUTURE_STATUS")]
                `shouldBe` BlockUnknownXeroStatus "same-id" (Just "FUTURE_STATUS")
            reconcileXeroTimesheet
                Nothing
                [remote "same-id" Nothing, remote "same-id" (Just "FUTURE_STATUS")]
                `shouldBe` BlockUnknownXeroStatus "same-id" (Just "FUTURE_STATUS")
            reconcileXeroTimesheet
                Nothing
                [remote "same-id" (Just "Z_STATUS"), remote "same-id" (Just "A_STATUS")]
                `shouldBe` reconcileXeroTimesheet
                    Nothing
                    [remote "same-id" (Just "A_STATUS"), remote "same-id" (Just "Z_STATUS")]

        it "reopens only an Approved timesheet that Bepis itself approved" do
            -- Bepis recorded prior-id as Approved: revert, replace, approve.
            forM_ ["Approved", "APPROVED"] \status ->
                reconcileXeroTimesheetAllowingReopen (Just (submittedSubmission (Just "Approved"))) [remote "prior-id" (Just status)]
                    `shouldBe` ReopenBepisApprovedXeroTimesheet "prior-id"
            -- Bepis left it a Draft and someone approved it by hand: never reopen.
            reconcileXeroTimesheetAllowingReopen (Just (submittedSubmission (Just "Draft"))) [remote "prior-id" (Just "Approved")]
                `shouldBe` BlockXeroNonDraft "prior-id" "Approved"
            -- A different timesheet id is not Bepis's.
            reconcileXeroTimesheetAllowingReopen (Just (submittedSubmission (Just "Approved"))) [remote "other-id" (Just "Approved")]
                `shouldBe` BlockXeroNonDraft "other-id" "Approved"
            -- Posted pay runs stay locked even for Bepis-approved timesheets.
            forM_ ["Completed", "PROCESSED"] \status ->
                reconcileXeroTimesheetAllowingReopen (Just (submittedSubmission (Just "Approved"))) [remote "prior-id" (Just status)]
                    `shouldBe` BlockXeroNonDraft "prior-id" status
            -- No local history (recovery reconciles without it): never reopen.
            reconcileXeroTimesheetAllowingReopen Nothing [remote "prior-id" (Just "Approved")]
                `shouldBe` BlockXeroNonDraft "prior-id" "Approved"
            -- A venue that is not switched on never reopens, even Bepis's own.
            reconcileXeroTimesheet (Just (submittedSubmission (Just "Approved"))) [remote "prior-id" (Just "Approved")]
                `shouldBe` BlockXeroNonDraft "prior-id" "Approved"
            -- The decision survives the review snapshot round trip.
            let review = XeroTimesheetReconciliationReview "employee-id" (ReopenBepisApprovedXeroTimesheet "prior-id")
            reconciliationReviewNotices (reconciliationReviewSnapshotJson [review]) `shouldBe` Right []

        it "replaces only a confirmed-missing prior draft" do
            forM_ knownNonDraftStatuses \status ->
                reconcileXeroTimesheet (Just (submittedSubmission (Just status))) []
                    `shouldBe` BlockXeroNonDraft "prior-id" status
            reconcileXeroTimesheet (Just (submittedSubmission (Just "FUTURE_STATUS"))) []
                `shouldBe` BlockUnknownXeroStatus "prior-id" (Just "FUTURE_STATUS")
            reconcileXeroTimesheet (Just (submittedSubmission Nothing)) []
                `shouldBe` BlockUnknownXeroStatus "prior-id" Nothing
            reconcileXeroTimesheet
                (Just (ExistingXeroTimesheetSubmission XeroTimesheetSubmissionStatusEnumSubmitted Nothing (Just "DRAFT")))
                []
                `shouldBe` BlockMissingXeroTimesheetId (Just "DRAFT")

        it "blocks a remote reference without a TimesheetID" do
            reconcileXeroTimesheet Nothing [remoteWithTimesheetId Nothing (Just "DRAFT")]
                `shouldBe` BlockMissingXeroTimesheetId (Just "DRAFT")

        describe "review snapshots" do
            it "persists a stable employee-ordered snapshot and warns before replacement" do
                let snapshot = reconciliationReviewSnapshotJson
                        [ XeroTimesheetReconciliationReview "employee-b" (UpdateXeroDraft "draft-b")
                        , XeroTimesheetReconciliationReview "employee-a" (ReplaceMissingXeroDraft "missing-a")
                        ]
                reconciliationReviewNotices snapshot
                    `shouldBe` Right
                        [ XeroTimesheetReconciliationNotice
                            { reconciliationNoticeEmployeeId = "employee-a"
                            , reconciliationNoticeSeverity = ReconciliationWarning
                            , reconciliationNoticeMessage = "Bepis previously created Xero draft missing-a, but it is now missing. Confirm to create a replacement draft."
                            }
                        ]
                snapshot `shouldBe` reconciliationReviewSnapshotJson
                    [ XeroTimesheetReconciliationReview "employee-a" (ReplaceMissingXeroDraft "missing-a")
                    , XeroTimesheetReconciliationReview "employee-b" (UpdateXeroDraft "draft-b")
                    ]

            it "blocks every unsafe or in-progress decision with actionable copy" do
                let snapshot = reconciliationReviewSnapshotJson
                        [ XeroTimesheetReconciliationReview "non-draft" (BlockXeroNonDraft "approved-id" "APPROVED")
                        , XeroTimesheetReconciliationReview "ambiguous" (BlockDistinctXeroTimesheets ["one", "two"])
                        , XeroTimesheetReconciliationReview "unknown" (BlockUnknownXeroStatus "future-id" (Just "FUTURE"))
                        , XeroTimesheetReconciliationReview "missing-id" (BlockMissingXeroTimesheetId (Just "DRAFT"))
                        , XeroTimesheetReconciliationReview "pending" XeroSubmissionInProgress
                        ]
                notices <- reconciliationReviewNotices snapshot |> either (\message -> expectationFailure (cs message) >> pure []) pure
                map (.reconciliationNoticeSeverity) notices `shouldBe` replicate 5 ReconciliationBlocker
                List.sort (map (.reconciliationNoticeMessage) notices)
                    `shouldBe` List.sort
                        [ "Xero timesheet approved-id is APPROVED and cannot be changed by Bepis. A separate draft pay run does not make a processed timesheet editable. Use a custom workbook containing the Xero pay-items sheet for manual entry in Xero."
                        , "Xero has multiple distinct timesheets for this employee and period (one, two). Resolve them in Xero, then review again."
                        , "Xero returned an unsupported status for timesheet future-id (status FUTURE). Review it in Xero or contact support."
                        , "Xero returned a timesheet without an ID (status DRAFT). Refresh Xero data or contact support."
                        , "A Bepis Xero timesheet submission is still in progress. Wait for it to finish, then review again."
                        ]

            it "retains historical state-change notices for either confirmation flag" do
                forM_ [False, True] \confirmed -> do
                    let snapshot = Aeson.object
                            [ "version" Aeson..= (1 :: Int)
                            , "confirmed" Aeson..= confirmed
                            , "stateChanged" Aeson..= True
                            , "employees" Aeson..= ([] :: [Aeson.Value])
                            ]
                    reconciliationReviewNotices snapshot `shouldBe` Right
                        [XeroTimesheetReconciliationNotice "" ReconciliationWarning "Xero timesheet state changed after confirmation. Review the latest reconciliation outcome before submitting."]

            it "still requires a Boolean confirmation field in persisted snapshots" do
                let fields =
                        [ "version" Aeson..= (1 :: Int)
                        , "stateChanged" Aeson..= False
                        , "employees" Aeson..= ([] :: [Aeson.Value])
                        ]
                reconciliationReviewNotices (Aeson.object fields) `shouldSatisfy` isLeft
                forM_ [Aeson.Null, Aeson.String "true", Aeson.Number 1] \invalid ->
                    reconciliationReviewNotices (Aeson.object (("confirmed" Aeson..= invalid) : fields)) `shouldSatisfy` isLeft

            it "rejects missing and malformed reviewed snapshots" do
                reconciliationReviewNotices (Aeson.object []) `shouldSatisfy` isLeft
                reconciliationReviewNotices Aeson.Null `shouldSatisfy` isLeft
  where
    terminalLocalStates =
        [ ("no local submission", Nothing, CreateXeroTimesheet)
        , ("blocked", Just (localSubmission XeroTimesheetSubmissionStatusEnumBlocked Nothing), CreateXeroTimesheet)
        , ("submitted", Just (submittedSubmission (Just "draft")), ReplaceMissingXeroDraft "prior-id")
        , ("failed", Just (localSubmission XeroTimesheetSubmissionStatusEnumFailed Nothing), CreateXeroTimesheet)
        , ("skipped", Just (localSubmission Skipped Nothing), CreateXeroTimesheet)
        , ("superseded", Just (localSubmission XeroTimesheetSubmissionStatusEnumSuperseded Nothing), CreateXeroTimesheet)
        ]
    knownNonDraftStatuses = ["APPROVED", "PROCESSED", "REJECTED", "REQUESTED"]

localSubmission :: XeroTimesheetSubmissionStatusEnum -> Maybe Text -> ExistingXeroTimesheetSubmission
localSubmission status timesheetId =
    ExistingXeroTimesheetSubmission
        { existingSubmissionStatus = status
        , existingSubmissionTimesheetId = timesheetId
        , existingSubmissionTimesheetStatus = Nothing
        }

submittedSubmission :: Maybe Text -> ExistingXeroTimesheetSubmission
submittedSubmission providerStatus =
    ExistingXeroTimesheetSubmission
        { existingSubmissionStatus = XeroTimesheetSubmissionStatusEnumSubmitted
        , existingSubmissionTimesheetId = Just "prior-id"
        , existingSubmissionTimesheetStatus = providerStatus
        }

remote :: Text -> Maybe Text -> XeroTimesheetRef
remote timesheetId = remoteWithTimesheetId (Just timesheetId)

remoteWithTimesheetId :: Maybe Text -> Maybe Text -> XeroTimesheetRef
remoteWithTimesheetId timesheetId status =
    XeroTimesheetRef
        { xeroTimesheetId = timesheetId
        , xeroTimesheetEmployeeId = "employee-id"
        , xeroTimesheetStartDate = fromGregorian 2026 8 3
        , xeroTimesheetEndDate = fromGregorian 2026 8 9
        , xeroTimesheetStatus = status
        , xeroTimesheetHours = Nothing
        , xeroTimesheetRaw = Aeson.Null
        }
