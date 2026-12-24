-- | An approved salary reaches Xero once, only when it is safe, and only when
-- Xero still matches what the owner approved.
module Test.XeroSalaryUpdateSpec where

import Application.Async.Queue
import Application.Helper.Xero
import Application.Xero.SalaryTemplate (SalaryLeaveChoice (..))
import Application.Xero.SalaryUpdate
import qualified Control.Exception as Exception
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IORef as IORef
import Generated.Types
import IHP.ControllerPrelude
import IHP.Test.Mocking
import System.Environment (lookupEnv, setEnv, unsetEnv)
import Test.Hspec
import Test.Support
import Test.Support.XeroAdmin (testXeroConfig)
import qualified Test.XeroTimesheetReadinessSpec as Readiness

data World = World
    { worldEmployee :: !(IORef.IORef XeroSalaryEmployee)
    , worldPayRuns  :: !(IORef.IORef [XeroPayRunRef])
    , worldWrites   :: !(IORef.IORef Int)
    , worldApplies  :: !(IORef.IORef Bool)
    }

tests :: Spec
tests = aroundAll withDatabaseTestContext $ describe "Approved Xero salary updates" do
    it "waits for the previous pay run, then writes once and confirms it" $ withContext $ withApproved \world update salary -> do
        IORef.writeIORef world.worldPayRuns [payRun "DRAFT" (-7)]
        runNextJob update
        waiting <- fetch update.id
        (waiting.status, waiting.note) `shouldBe` ("approved", Just "Bepis will update Xero once the pay run before the start date is posted.")
        IORef.readIORef world.worldWrites >>= (`shouldBe` 0)

        IORef.writeIORef world.worldPayRuns [payRun "POSTED" (-7)]
        runNextJob update
        applied <- fetch update.id
        applied.status `shouldBe` "applied"
        applied.appliedAt `shouldSatisfy` isJust
        IORef.readIORef world.worldWrites >>= (`shouldBe` 1)
        employee <- IORef.readIORef world.worldEmployee
        map (KeyMap.lookup "AnnualSalary") employee.salaryEmployeeEarningsLines `shouldBe` [Just (Aeson.Number salary.annualSalary)]
        length employee.salaryEmployeeLeaveLines `shouldBe` 2
        activeJobs update >>= (`shouldBe` 0) . length

    it "asks again when Xero changed after the approval" $ withContext $ withApproved \world update _ -> do
        IORef.modifyIORef' world.worldEmployee \employee -> employee { salaryEmployeeEarningsLines = [hourlyLine 99] }
        runNextJob update
        (.status) <$> fetch update.id >>= (`shouldBe` "needs_approval")
        IORef.readIORef world.worldWrites >>= (`shouldBe` 0)

    it "never touches Xero for a cancelled salary or a paid period" $ withContext do
        withApproved \world update salary -> do
            _ <- salary |> set #cancelledAt (Just salary.createdAt) |> set #cancelledByUserId (Just salary.createdByUserId) |> updateRecord
            runNextJob update
            (.status) <$> fetch update.id >>= (`shouldBe` "cancelled")
            IORef.readIORef world.worldWrites >>= (`shouldBe` 0)
        withApproved \world update _ -> do
            IORef.writeIORef world.worldPayRuns [payRun "POSTED" 0]
            runNextJob update
            (.status) <$> fetch update.id >>= (`shouldBe` "needs_approval")
            IORef.readIORef world.worldWrites >>= (`shouldBe` 0)

    it "reports a write Xero did not keep instead of repeating it" $ withContext $ withApproved \world update _ -> do
        IORef.writeIORef world.worldApplies False
        runNextJob update
        (.status) <$> fetch update.id >>= (`shouldBe` "needs_approval")
        IORef.readIORef world.worldWrites >>= (`shouldBe` 1)
        activeJobs update >>= (`shouldBe` 0) . length

    it "does nothing while Xero salary writes are switched off" $ withContext $ withApproved \world update _ -> do
        withWrites Nothing do
            enqueueApprovedSalaryUpdates >>= (`shouldBe` 0)
            runNextJob update
        IORef.readIORef world.worldWrites >>= (`shouldBe` 0)
        -- The approval survives, and the daily sweep picks it up again.
        enqueueApprovedSalaryUpdates >>= (`shouldBe` 1)

    it "refuses a salary that starts partway through a pay period" $ withContext $ withApproved \_ _ salary -> do
        moved <- salary |> set #effectiveFrom (addDays 2 start) |> updateRecord
        fetchSalaryReview moved >>= \case
            Left message -> message `shouldBe` "This salary doesn\8217t start on the first day of a pay period. Use 11 May 2026 or another first day."
            Right _ -> expectationFailure "Expected a pay period problem"
  where
    -- A Monday far enough back that the job is always due.
    start = fromGregorian 2026 5 4
    payRun status offset = XeroPayRunRef status "calendar" (addDays offset start) (addDays (offset + 6) start) Nothing (Just status) Aeson.Null
    hourlyLine rate = KeyMap.fromList [("EarningsRateID", Aeson.String "ordinary"), ("CalculationType", Aeson.String "ENTEREARNINGSRATE"), ("RatePerUnit", Aeson.Number rate)]

    withApproved :: (?modelContext :: ModelContext) => ((?modelContext :: ModelContext) => World -> StaffSalaryXeroUpdate -> StaffSalary -> IO ()) -> IO ()
    withApproved check = withCleanDb do
        fixture <- Readiness.createReadyMappedFixture "WEEKLY" (addDays (-7) start) (addDays (-1) start)
        encrypted <- encryptXeroToken testXeroConfig.tokenEncryptionKey "refresh-token"
        connection <- fixture.connection |> set #encryptedRefreshToken encrypted |> set #scopes requiredXeroScopesText |> updateRecord
        existing <- query @XeroStaffMapping |> filterWhere (#staffId, unpackId fixture.staff.id) |> fetchOneOrNothing
        when (isNothing existing) do
            void $ newRecord @XeroStaffMapping
                |> set #venueId (unpackId fixture.venue.id)
                |> set #staffId (unpackId fixture.staff.id)
                |> set #xeroConnectionId (unpackId connection.id)
                |> set #xeroEmployeeId (Just "employee")
                |> set #mappingStatus XeroStaffMappingStatusEnumVerified
                |> createRecord
        salary <- newRecord @StaffSalary
            |> set #venueId (unpackId fixture.venue.id)
            |> set #staffId (unpackId fixture.staff.id)
            |> set #annualSalary 85000
            |> set #effectiveFrom start
            |> set #createdByUserId (unpackId fixture.owner.id)
            |> createRecord
        worldEmployee <- IORef.newIORef (XeroSalaryEmployee "employee" (Just "ordinary") (Just "calendar") (Just "FULLTIME") [hourlyLine 30] [] [])
        worldPayRuns <- IORef.newIORef [payRun "POSTED" (-7)]
        worldWrites <- IORef.newIORef 0
        worldApplies <- IORef.newIORef True
        base <- currentXeroClient
        let client = base
                { refreshXeroToken = \_ _ -> pure (Right (XeroTokenResponse "access" "refresh" 1800 (Just requiredXeroScopesText)))
                , fetchPayrollCalendars = \_ _ -> pure (Right [XeroPayrollCalendarRef "calendar" "Weekly" (Just "WEEKLY") (Just (addDays (-70) start)) Nothing Aeson.Null])
                , fetchPayRuns = \_ _ _ -> Right <$> IORef.readIORef worldPayRuns
                , fetchLeaveTypes = \_ _ -> pure (Right [XeroLeaveTypeRef "annual" "Annual Leave" True, XeroLeaveTypeRef "personal" "Personal Leave" True])
                , fetchSalaryEmployee = \_ _ employeeId -> Right . (\employee -> employee { salaryEmployeeId = employeeId }) <$> IORef.readIORef worldEmployee
                , writeSalaryTemplate = \_ _ _ _ write -> do
                    IORef.modifyIORef' worldWrites (+ 1)
                    applies <- IORef.readIORef worldApplies
                    when applies $ IORef.modifyIORef' worldEmployee \employee -> employee
                        { salaryEmployeeEarningsLines = write.salaryTemplateWriteEarningsLines
                        , salaryEmployeeLeaveLines = write.salaryTemplateWriteLeaveLines
                        }
                    pure (Right ())
                }
        withWrites (Just "true") $ withXeroConfigForTest (Right testXeroConfig) $ withXeroClientForTest client do
            review <- fetchSalaryReview salary >>= either (fail . cs) pure
            update <- approveSalaryUpdate fixture.owner.id salary review (SalaryLeaveChoice "annual" "personal")
            check World { .. } update salary

    activeJobs :: (?modelContext :: ModelContext) => StaffSalaryXeroUpdate -> IO [AppJob]
    activeJobs update = query @AppJob
        |> filterWhere (#relatedId, Just (unpackId update.id))
        |> filterWhereIn (#status, activeAppJobStatuses)
        |> fetch

    runNextJob :: (?modelContext :: ModelContext) => StaffSalaryXeroUpdate -> IO ()
    runNextJob update = activeJobs update >>= \case
        [job] -> performSalaryUpdateJob job
        jobs -> fail (cs ("expected one queued job, found " <> tshow (length jobs)))

    withWrites :: Maybe String -> IO a -> IO a
    withWrites value action = Exception.bracket (lookupEnv name <* change value) change (const action)
      where
        name = "XERO_SALARY_WRITES"
        change = maybe (unsetEnv name) (setEnv name)
