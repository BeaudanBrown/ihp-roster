module Test.LeaveAccrualXeroEvidenceSpec where

import Application.Helper.Xero.Types (XeroEmployeeRef (..),
                                      XeroTimesheetLineRef (..),
                                      XeroTimesheetRef (..))
import Application.LeaveAccrual.Types
import Application.LeaveAccrual.XeroEvidence
import qualified Data.Aeson as Aeson
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import Data.Time.Calendar (fromGregorian)
import qualified Data.Vector as Vector
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests =
    describe "Leave accrual Xero evidence" do
        it "treats Completed (live v2) and PROCESSED (v1) as processed in any case" do
            classifyXeroTimesheetStatus (Just "Completed") `shouldBe` XeroProcessed
            classifyXeroTimesheetStatus (Just "COMPLETED") `shouldBe` XeroProcessed
            classifyXeroTimesheetStatus (Just "PROCESSED") `shouldBe` XeroProcessed

        it "treats draft and approved timesheets as not processed" do
            map (classifyXeroTimesheetStatus . Just) ["Draft", "DRAFT", "Approved", "Requested", "Rejected"]
                `shouldBe` replicate 5 XeroNotProcessed

        it "never guesses at an unfamiliar or missing status" do
            classifyXeroTimesheetStatus (Just "Archived") `shouldBe` XeroUnknownStatus
            classifyXeroTimesheetStatus Nothing `shouldBe` XeroUnknownStatus

        it "flags a missing Xero timesheet as not processed" do
            assessXeroEvidence (input [] Nothing)
                `shouldBe` XeroEvidence False False (Set.singleton NotProcessed)

        it "flags a draft Xero timesheet as not processed" do
            assessXeroEvidence (input [remote "Draft" (Just 10)] Nothing)
                `shouldBe` XeroEvidence False False (Set.singleton NotProcessed)

        it "flags an unfamiliar status without counting it" do
            assessXeroEvidence (input [remote "Archived" (Just 10)] Nothing)
                `shouldBe` XeroEvidence False False (Set.singleton UnknownXeroStatus)

        it "accepts a processed timesheet whose total matches what Bepis sent" do
            assessXeroEvidence (input [remote "Completed" (Just 10)] Nothing)
                `shouldBe` XeroEvidence True False Set.empty

        it "tolerates Xero rounding of the total to a hundredth of an hour" do
            assessXeroEvidence (input [remote "Completed" (Just 10.004)] Nothing)
                `shouldBe` XeroEvidence True False Set.empty

        it "flags differing totals and asks for the lines" do
            assessXeroEvidence (input [remote "Completed" (Just 12)] Nothing)
                `shouldBe` XeroEvidence True True (Set.singleton XeroHoursDiffer)

        it "asks for the lines when Xero reports no total" do
            assessXeroEvidence (input [remote "Completed" Nothing] Nothing)
                `shouldBe` XeroEvidence True True Set.empty

        it "flags lines on pay items Bepis does not own" do
            let lines' = [line "bepis-ordinary" 6, line "bepis-saturday" 4, line "owner-added" 0]
            assessXeroEvidence (input [remote "Completed" (Just 10)] (Just lines'))
                `shouldBe` XeroEvidence True False (Set.singleton NonBepisLines)

        it "flags line totals that differ even when the summary total matched" do
            let lines' = [line "bepis-ordinary" 6, line "bepis-saturday" 1]
            assessXeroEvidence (input [remote "Completed" (Just 10)] (Just lines'))
                `shouldBe` XeroEvidence True False (Set.singleton XeroHoursDiffer)

        it "reads the total from a persisted v1 request array" do
            sentTotalHours sentRequest `shouldBe` Just 10
            sentEarningsRateIds sentRequest `shouldBe` Set.fromList ["bepis-ordinary", "bepis-saturday"]

        it "reads the total from a persisted object request" do
            case sentRequest of
                Aeson.Array values | [object'] <- Vector.toList values ->
                    sentTotalHours object' `shouldBe` Just 10
                _ -> expectationFailure "expected a one-element array"

        it "does not read hours from a malformed request" do
            sentTotalHours (Aeson.String "nope") `shouldBe` Nothing

        it "recognises a terminated Xero employee only by the documented status" do
            xeroEmployeeIsTerminated (employee (Just "TERMINATED")) `shouldBe` True
            xeroEmployeeIsTerminated (employee (Just "terminated")) `shouldBe` True
            xeroEmployeeIsTerminated (employee (Just "ACTIVE")) `shouldBe` False
            xeroEmployeeIsTerminated (employee Nothing) `shouldBe` False

input :: [XeroTimesheetRef] -> Maybe [XeroTimesheetLineRef] -> XeroEvidenceInput
input remotes remoteLines =
    XeroEvidenceInput
        { evidenceSentRequest = sentRequest
        , evidenceRemoteTimesheets = remotes
        , evidenceRemoteLines = remoteLines
        , evidenceBepisRateIds = Set.fromList ["bepis-ordinary", "bepis-saturday"]
        }

sentRequest :: Aeson.Value
sentRequest =
    Aeson.toJSON
        [ Aeson.object
            [ "EmployeeID" Aeson..= ("employee-a" :: Text)
            , "StartDate" Aeson..= fromGregorian 2026 3 2
            , "EndDate" Aeson..= fromGregorian 2026 3 8
            , "TimesheetLines"
                Aeson..= [ Aeson.object ["EarningsRateID" Aeson..= ("bepis-ordinary" :: Text), "NumberOfUnits" Aeson..= ([4, 2, 0, 0, 0, 0, 0] :: [Double])]
                         , Aeson.object ["EarningsRateID" Aeson..= ("bepis-saturday" :: Text), "NumberOfUnits" Aeson..= ([0, 0, 0, 0, 0, 4, 0] :: [Double])]
                         ]
            ]
        ]

remote :: Text -> Maybe Scientific -> XeroTimesheetRef
remote status hours =
    XeroTimesheetRef
        { xeroTimesheetId = Just "timesheet-1"
        , xeroTimesheetEmployeeId = "employee-a"
        , xeroTimesheetStartDate = fromGregorian 2026 3 2
        , xeroTimesheetEndDate = fromGregorian 2026 3 8
        , xeroTimesheetStatus = Just status
        , xeroTimesheetHours = hours
        , xeroTimesheetRaw = Aeson.object []
        }

line :: Text -> Scientific -> XeroTimesheetLineRef
line rateId quantity =
    XeroTimesheetLineRef
        { xeroTimesheetLineId = Nothing
        , xeroTimesheetLineDate = fromGregorian 2026 3 2
        , xeroTimesheetLineEarningsRateId = rateId
        , xeroTimesheetLineTrackingItemId = Nothing
        , xeroTimesheetLineQuantity = quantity
        , xeroTimesheetLineRaw = Aeson.object []
        }

employee :: Maybe Text -> XeroEmployeeRef
employee status =
    XeroEmployeeRef
        { xeroEmployeeId = "employee-a"
        , xeroEmployeeName = "Ada Lovelace"
        , xeroEmployeeEmail = Nothing
        , xeroEmployeeStatus = status
        , xeroEmployeeRaw = Aeson.object []
        }
