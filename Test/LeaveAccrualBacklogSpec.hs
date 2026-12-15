module Test.LeaveAccrualBacklogSpec where

import Application.Helper.Xero.Types (XeroClientError (..),
                                      XeroEmployeeRef (..),
                                      XeroTimesheetDetailRef (..),
                                      XeroTimesheetLineRef (..),
                                      XeroTimesheetRef (..))
import Application.LeaveAccrual.Backlog
import Application.LeaveAccrual.BacklogSource
import Application.LeaveAccrual.Calculate
import Application.LeaveAccrual.Types
import Application.Xero.Timesheets.Reservation
import qualified Data.Aeson as Aeson
import qualified Data.IORef as IORef
import Data.Scientific (Scientific)
import qualified Data.Set as Set
import Data.Time.LocalTime (TimeOfDay (..))
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking (withContext)
import Test.Hspec
import Test.Support
import Test.Support.XeroTimesheet (EntrySpec (..), PreviewFixture (..),
                                   createPreviewFixture, fixtureStaffA)

tests :: Spec
tests =
    aroundAll withDatabaseTestContext do
        describe "Leave accrual backlog" do
            it "reports leave for a processed part-time submission and makes one list request" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    requests <- IORef.newIORef (0 :: Int)
                    let deps = (stub fixture "Completed" (Just 4)) {fetchTimesheets = counting requests (\_ _ -> pure (Right [remote fixture "Completed" (Just 4)]))}
                    report <- runOrFail deps (scopeFor fixture)
                    case reportRows report of
                        [row] -> do
                            countedSecondsTotal (rowCounted row) `shouldBe` 4 * 3600
                            rowAnnualLeaveHours row `shouldBe` 0.3077
                            rowPersonalLeaveHours row `shouldBe` 0.1538
                            rowFlags row `shouldBe` Set.empty
                        other -> expectationFailure (cs ("expected one row, got " <> tshow (length other)))
                    IORef.readIORef requests >>= (`shouldBe` 1)

            it "counts nothing for a submission Xero has not processed" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    report <- runOrFail (stub fixture "Draft" (Just 4)) (scopeFor fixture)
                    map (countedSecondsTotal . rowCounted) (reportRows report) `shouldBe` [0]
                    map rowFlags (reportRows report) `shouldBe` [Set.singleton NotProcessed]

            it "counts nothing and flags a timesheet missing from Xero" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    let deps = (stub fixture "Completed" (Just 4)) {fetchTimesheets = \_ _ -> pure (Right [])}
                    report <- runOrFail deps (scopeFor fixture)
                    map rowFlags (reportRows report) `shouldBe` [Set.singleton NotProcessed]

            it "fetches lines only when totals differ and flags non-Bepis lines" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    lineRequests <- IORef.newIORef (0 :: Int)
                    let lines' = [lineRef "owner-added" 1]
                        deps =
                            (stub fixture "Completed" (Just 5))
                                { fetchLines = \_ -> IORef.modifyIORef lineRequests (+ 1) >> pure (Right (detail fixture "Completed" 5 lines'))
                                }
                    report <- runOrFail deps (scopeFor fixture)
                    IORef.readIORef lineRequests >>= (`shouldBe` 1)
                    map rowFlags (reportRows report)
                        `shouldBe` [Set.fromList [XeroHoursDiffer, NonBepisLines]]
                    -- Bepis's hours still win.
                    map (countedSecondsTotal . rowCounted) (reportRows report) `shouldBe` [4 * 3600]

            it "makes no line requests when totals agree" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    lineRequests <- IORef.newIORef (0 :: Int)
                    let deps = (stub fixture "Completed" (Just 4)) {fetchLines = \_ -> IORef.modifyIORef lineRequests (+ 1) >> pure (Left (XeroHttpError "unexpected"))}
                    _ <- runOrFail deps (scopeFor fixture)
                    IORef.readIORef lineRequests >>= (`shouldBe` 0)

            it "flags a terminated employee" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    let deps = (stub fixture "Completed" (Just 4)) {fetchEmployees = pure (Right [employee "employee-a" (Just "TERMINATED")])}
                    report <- runOrFail deps (scopeFor fixture)
                    map rowFlags (reportRows report) `shouldBe` [Set.singleton Terminated]

            it "fails with a clear result when Xero cannot be read" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    _ <- submit fixture
                    let deps = (stub fixture "Completed" (Just 4)) {fetchTimesheets = \_ _ -> pure (Left (XeroHttpError "down"))}
                    result <- runLeaveBacklog deps (scopeFor fixture)
                    either describeFailure (const "report") result `shouldBe` "xero_unavailable"

            it "reports nothing to do when no submission exists" $ withContext do
                withCleanDb do
                    fixture <- fourHourFixture
                    result <- runLeaveBacklog (stub fixture "Completed" (Just 4)) (scopeFor fixture)
                    either describeFailure (const "report") result `shouldBe` "no_submissions"

runOrFail :: (?modelContext :: ModelContext) => BacklogDependencies -> BacklogScope -> IO BacklogReport
runOrFail deps scope =
    runLeaveBacklog deps scope >>= \case
        Right report -> pure report
        Left failure -> expectationFailure (cs ("backlog failed: " <> describeFailure failure)) >> fail "backlog failed"

describeFailure :: BacklogFailure -> Text
describeFailure (BacklogXeroUnavailable _) = "xero_unavailable"
describeFailure BacklogNoSubmissions       = "no_submissions"

fourHourFixture :: (?modelContext :: ModelContext) => IO PreviewFixture
fourHourFixture =
    createPreviewFixture "weekly" [EntrySpec 0 fixtureStaffA (TimeOfDay 9 0 0) (TimeOfDay 13 0 0)]

scopeFor :: PreviewFixture -> BacklogScope
scopeFor fixture = BacklogScope fixture.venue.id Nothing Nothing Nothing

submit :: (?modelContext :: ModelContext) => PreviewFixture -> IO XeroTimesheetSubmission
submit fixture = do
    let template =
            newRecord @XeroSubmissionRun
                |> set #venueId (unpackId fixture.venue.id)
                |> set #xeroConnectionId (unpackId fixture.connection.id)
                |> set #submittedByUserId (unpackId fixture.owner.id)
                |> set #payPeriodStart fixture.periodStart
                |> set #payPeriodEnd fixture.periodEnd
                |> set #sourceKind ApprovedTimesheets
                |> set #status XeroSubmissionRunStatusEnumPending
                |> set #previewPayloadJson (Aeson.object [])
                |> set #readinessSnapshotJson (Aeson.object [])
                |> set #xeroDuplicateCheckJson (Aeson.object [])
        reservation =
            XeroTimesheetReservation
                { reservationConnectionId = unpackId fixture.connection.id
                , reservationStaffId = unpackId fixture.staffA.id
                , reservationXeroEmployeeId = "employee-a"
                , reservationPayPeriodStart = fixture.periodStart
                , reservationPayPeriodEnd = fixture.periodEnd
                , reservationRequestPayloadJson = sentRequest fixture
                , reservationSourceEntries = fixture.entries
                }
    outcome <- reserveXeroTimesheetSubmissionRun template [reservation] []
    case outcome of
        XeroTimesheetReservationsCreated _ [submission] ->
            submission |> set #status XeroTimesheetSubmissionStatusEnumSubmitted |> updateRecord
        _ -> fail "expected one reservation"

-- A persisted v1 request with the four hours Bepis sent on the first day.
sentRequest :: PreviewFixture -> Aeson.Value
sentRequest fixture =
    Aeson.toJSON
        [ Aeson.object
            [ "EmployeeID" Aeson..= ("employee-a" :: Text)
            , "StartDate" Aeson..= fixture.periodStart
            , "EndDate" Aeson..= fixture.periodEnd
            , "TimesheetLines"
                Aeson..= [Aeson.object ["EarningsRateID" Aeson..= ("bepis-rate" :: Text), "NumberOfUnits" Aeson..= ([4, 0, 0, 0, 0, 0, 0] :: [Double])]]
            ]
        ]

stub :: PreviewFixture -> Text -> Maybe Scientific -> BacklogDependencies
stub fixture status hours =
    BacklogDependencies
        { fetchTimesheets = \_ _ -> pure (Right [remote fixture status hours])
        , fetchEmployees = pure (Right [employee "employee-a" (Just "ACTIVE")])
        , fetchLines = \_ -> pure (Left (XeroHttpError "lines were not expected"))
        , pauseBetweenRequests = pure ()
        , bepisRateIds = Set.singleton "bepis-rate"
        }

counting :: IORef.IORef Int -> (Day -> Day -> IO a) -> Day -> Day -> IO a
counting counter action from to = IORef.modifyIORef counter (+ 1) >> action from to

remote :: PreviewFixture -> Text -> Maybe Scientific -> XeroTimesheetRef
remote fixture status hours =
    XeroTimesheetRef
        { xeroTimesheetId = Just "timesheet-1"
        , xeroTimesheetEmployeeId = "employee-a"
        , xeroTimesheetStartDate = fixture.periodStart
        , xeroTimesheetEndDate = fixture.periodEnd
        , xeroTimesheetStatus = Just status
        , xeroTimesheetHours = hours
        , xeroTimesheetRaw = Aeson.object []
        }

detail :: PreviewFixture -> Text -> Scientific -> [XeroTimesheetLineRef] -> XeroTimesheetDetailRef
detail fixture status hours lines' =
    XeroTimesheetDetailRef {xeroTimesheetDetailSummary = remote fixture status (Just hours), xeroTimesheetLines = lines'}

lineRef :: Text -> Scientific -> XeroTimesheetLineRef
lineRef rateId quantity =
    XeroTimesheetLineRef
        { xeroTimesheetLineId = Nothing
        , xeroTimesheetLineDate = fromGregorian 2026 5 4
        , xeroTimesheetLineEarningsRateId = rateId
        , xeroTimesheetLineTrackingItemId = Nothing
        , xeroTimesheetLineQuantity = quantity
        , xeroTimesheetLineRaw = Aeson.object []
        }

employee :: Text -> Maybe Text -> XeroEmployeeRef
employee employeeId status =
    XeroEmployeeRef
        { xeroEmployeeId = employeeId
        , xeroEmployeeName = "Ada Lovelace"
        , xeroEmployeeEmail = Nothing
        , xeroEmployeeStatus = status
        , xeroEmployeeRaw = Aeson.object []
        }
