module Test.XeroPayTemplateSpec where

import Application.Helper.Xero
import Application.Helper.Xero.Types (XeroEmployeePayTemplateResponse (..))
import qualified Data.Vector as Vector
import Application.Xero.GeneralPayItems
import Application.Xero.PayTemplate
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.Map.Strict as Map
import Data.Scientific (Scientific)
import qualified Data.Aeson.Types as Aeson (parseEither)
import qualified Data.Set as Set
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests = do
    describe "Xero pay-template planning" do
        it "sends the complete earnings section, changing only Bepis lines and appending missing ones" do
            let plan = planEmployeePayTemplate "ordinary-id" (Map.fromList [("ordinary-id", 28.5), ("saturday-id", 7.13)]) template
            map lineRateId plan.planWrite.payTemplateWriteEarningsLines
                `shouldBe` [Just "deputy-ordinary", Just "allowance-id", Just "ordinary-id", Just "saturday-id"]
            (plan.planWrite.payTemplateWriteEarningsLines !! 0) `shouldBe` deputyLine
            (plan.planWrite.payTemplateWriteEarningsLines !! 1) `shouldBe` allowanceLine
            lineRate (plan.planWrite.payTemplateWriteEarningsLines !! 2) `shouldBe` Just 28.5
            plan.planWrite.payTemplateWriteOrdinaryEarningsRateId `shouldBe` "ordinary-id"
            plan.planChangedLines `shouldBe` 0
            plan.planAddedLines `shouldBe` 2
            plan.planNeedsWrite `shouldBe` True

        it "skips the write when the template already matches" do
            let settled =
                    template
                        { employeePayTemplateOrdinaryEarningsRateId = Just "ORDINARY-ID"
                        , employeePayTemplateEarningsLines = [enteredLine "ordinary-id" 28.5]
                        }
            (planEmployeePayTemplate "ordinary-id" (Map.singleton "ordinary-id" 28.5) settled).planNeedsWrite
                `shouldBe` False

        it "keeps the rate covering the most hours and reports the adjustment" do
            let rates =
                    employeeTemplateRates
                        [ PayTemplateRateObservation "Ordinary-ID" 30 10
                        , PayTemplateRateObservation "ordinary-id" 28 2
                        , PayTemplateRateObservation "saturday-id" 7 4
                        ]
            rates.templateRatesByEarningsRateId `shouldBe` Map.fromList [("ordinary-id", 30), ("saturday-id", 7)]
            rates.templateRateConflicts `shouldBe` [PayTemplateRateConflict "ordinary-id" 30 (-4)]

        it "confirms tolerated normalisation and rejects lost lines or unapplied rates" do
            let rates = Map.singleton "ordinary-id" 28.5
                plan = planEmployeePayTemplate "ordinary-id" rates template
                normalised =
                    template
                        { employeePayTemplateOrdinaryEarningsRateId = Just "ORDINARY-ID"
                        , employeePayTemplateEarningsLines =
                            [ deputyLine
                            , allowanceLine
                            , KeyMap.fromList [("EarningsRateID", Aeson.String "ORDINARY-ID"), ("RatePerUnit", Aeson.String "28.5"), ("CalculationType", Aeson.String "EnterEarningsRate")]
                            ]
                        }
            confirmEmployeePayTemplate rates template plan normalised `shouldBe` PayTemplateConfirmed
            confirmEmployeePayTemplate rates template plan normalised { employeePayTemplateEarningsLines = [enteredLine "ordinary-id" 28.5] }
                `shouldBe` PayTemplateLinesLost 2
            confirmEmployeePayTemplate rates template plan normalised { employeePayTemplateOrdinaryEarningsRateId = Just "deputy-ordinary" }
                `shouldBe` PayTemplateOrdinaryRateNotSet
            confirmEmployeePayTemplate rates template plan normalised { employeePayTemplateEarningsLines = [deputyLine, allowanceLine, enteredLine "ordinary-id" 27] }
                `shouldBe` PayTemplateRatesNotApplied ["ordinary-id"]

        it "writes only EarningsLines and the Ordinary Earnings Rate to Payroll AU v1" do
            let urls = XeroRequestBaseUrls "" "" "https://payroll.test/1.0" "" ""
                request =
                    buildWriteEmployeePayTemplateRequestWith urls "token" "tenant" "key" "employee-1"
                        (XeroEmployeePayTemplateWrite "ordinary-id" [enteredLine "ordinary-id" 28.5])
            request.xeroRequestUrl `shouldBe` "https://payroll.test/1.0/Employees/employee-1"
            request.xeroRequestMethod `shouldBe` "POST"
            case request.xeroRequestBody of
                Just (XeroJsonBody (Aeson.Array employees)) ->
                    case Vector.toList employees of
                        [Aeson.Object employee] -> do
                            KeyMap.lookup "OrdinaryEarningsRateID" employee `shouldBe` Just (Aeson.String "ordinary-id")
                            case KeyMap.lookup "PayTemplate" employee of
                                Just (Aeson.Object payTemplate) -> KeyMap.keys payTemplate `shouldBe` ["EarningsLines"]
                                other -> expectationFailure (cs (show other))
                        other -> expectationFailure (cs (show other))
                other -> expectationFailure (cs (show other))

        it "decodes the employee's earnings lines verbatim" do
            let body =
                    Aeson.object
                        [ "Employees" Aeson..=
                            [ Aeson.object
                                [ "EmployeeID" Aeson..= ("employee-1" :: Text)
                                , "OrdinaryEarningsRateID" Aeson..= ("deputy-ordinary" :: Text)
                                , "PayTemplate" Aeson..= Aeson.object ["EarningsLines" Aeson..= [deputyLine], "SuperLines" Aeson..= [Aeson.object []]]
                                ]
                            ]
                        ]
            fmap unXeroEmployeePayTemplateResponse (Aeson.parseEither Aeson.parseJSON body)
                `shouldBe` Right (XeroEmployeePayTemplate "employee-1" (Just "deputy-ordinary") [deputyLine])

    describe "general Xero pay items" do
        it "has one uniquely keyed and named item per general pay item" do
            length generalPayItems `shouldBe` 38
            Set.size (Set.fromList (map generalPayItemBucketKey generalPayItems)) `shouldBe` 38
            Set.size (Set.fromList (map generalPayItemName generalPayItems)) `shouldBe` 38
            forM_ generalPayItems \item ->
                generalPayItemFromBucketKey (generalPayItemBucketKey item) `shouldBe` Just item
            generalPayItemName OrdinaryHoursItem `shouldBe` "Ordinary Hours - Bepis"

template :: XeroEmployeePayTemplate
template =
    XeroEmployeePayTemplate
        { employeePayTemplateEmployeeId = "employee-1"
        , employeePayTemplateOrdinaryEarningsRateId = Just "deputy-ordinary"
        , employeePayTemplateEarningsLines = [deputyLine, allowanceLine]
        }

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

lineRateId :: Aeson.Object -> Maybe Text
lineRateId = earningsLineRateId

lineRate :: Aeson.Object -> Maybe Scientific
lineRate line = case KeyMap.lookup "RatePerUnit" line of
    Just (Aeson.Number value) -> Just value
    _ -> Nothing
