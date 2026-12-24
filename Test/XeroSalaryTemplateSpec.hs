module Test.XeroSalaryTemplateSpec where

import Application.Helper.Xero
import Application.Xero.SalaryTemplate
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Either (isLeft)
import IHP.Prelude
import Test.Hspec

tests :: Spec
tests = describe "Xero salary pay template" do
    it "sets the salary and both leave lines and returns every other line untouched" do
        plan <- planned WeeklySalaryPeriod employee
        plan.salaryPlanNeedsWrite `shouldBe` True
        drop 1 plan.salaryPlanEarningsLines `shouldBe` [allowance]
        map (KeyMap.lookup "AnnualSalary") (take 1 plan.salaryPlanEarningsLines) `shouldBe` [Just (Aeson.Number 85000)]
        map (KeyMap.lookup "AnnualNumberOfUnits") (take 2 plan.salaryPlanLeaveLines) `shouldBe` [Just (Aeson.Number 152), Just (Aeson.Number 76)]
        drop 2 plan.salaryPlanLeaveLines `shouldBe` [longService]

    it "never leaves a second salary line, whichever pay item it uses" do
        plan <- planned WeeklySalaryPeriod employee { salaryEmployeeEarningsLines = [oldSalary "other-rate", oldSalary "ORDINARY", allowance] }
        length (filter ((== Just (Aeson.String "ANNUALSALARY")) . KeyMap.lookup "CalculationType") plan.salaryPlanEarningsLines) `shouldBe` 1

    it "does nothing once Xero matches, and rejects lost, extra or changed lines" do
        plan <- planned WeeklySalaryPeriod employee
        let after = employee { salaryEmployeeEarningsLines = plan.salaryPlanEarningsLines, salaryEmployeeLeaveLines = plan.salaryPlanLeaveLines }
        salaryPlanConfirmed plan after `shouldBe` True
        again <- planned WeeklySalaryPeriod after
        again.salaryPlanNeedsWrite `shouldBe` False
        salaryPlanConfirmed plan after { salaryEmployeeLeaveLines = drop 1 plan.salaryPlanLeaveLines } `shouldBe` False
        salaryPlanConfirmed plan after { salaryEmployeeEarningsLines = oldSalary "ordinary" : plan.salaryPlanEarningsLines } `shouldBe` False
        salaryPlanConfirmed plan after { salaryEmployeeEarningsLines = [oldSalary "ordinary", allowance] } `shouldBe` False

    it "uses 76 full-time hours for a fortnight and refuses other pay periods" do
        plan <- planned FortnightlySalaryPeriod employee
        map (KeyMap.lookup "FullTimeNumberOfUnitsPerPeriod") (take 1 plan.salaryPlanLeaveLines) `shouldBe` [Just (Aeson.Number 76)]
        salaryPayPeriod (Just "MONTHLY") `shouldBe` Nothing

    it "stops when Xero is not ready for a full-time salary" do
        planSalaryTemplate WeeklySalaryPeriod 85000 choice employee { salaryEmployeeBasis = Just "PARTTIME" } `shouldBe` Left SalaryEmployeeNotFullTime
        planSalaryTemplate WeeklySalaryPeriod 85000 choice employee { salaryEmployeeOrdinaryRateId = Nothing } `shouldBe` Left SalaryNoOrdinaryRate
        planSalaryTemplate WeeklySalaryPeriod 85000 choice { personalLeaveTypeId = "ANNUAL" } employee `shouldSatisfy` isLeft

    it "notices any relevant change in Xero, but not a different line order" do
        let changed update = salaryTemplateFingerprint (update employee) /= salaryTemplateFingerprint employee
        changed (\current -> current { salaryEmployeeEarningsLines = [allowance, oldSalary "ordinary"] }) `shouldBe` False
        changed (\current -> current { salaryEmployeeEarningsLines = [allowance] }) `shouldBe` True
        changed (\current -> current { salaryEmployeeCalendarId = Just "another" }) `shouldBe` True

    it "waits for the previous pay run and never changes a started or paid period" do
        let timing = salaryTiming "calendar" start start
        timing [] `shouldBe` SalaryReady
        salaryTiming "calendar" (addDays (-1) start) start [] `shouldBe` SalaryWaitingForPayRun
        nextPayPeriodStart WeeklySalaryPeriod start (addDays 8 start) `shouldBe` addDays 14 start
        nextPayPeriodStart FortnightlySalaryPeriod start (addDays (-3) start) `shouldBe` start
        timing [run "POSTED" (-7)] `shouldBe` SalaryReady
        timing [run "DRAFT" (-7), run "POSTED" (-14)] `shouldBe` SalaryWaitingForPayRun
        timing [run "POSTED" (-14)] `shouldBe` SalaryWaitingForPayRun
        timing [run "POSTED" (-7), run "DRAFT" 0] `shouldBe` SalaryDraftAlreadyCreated
        timing [run "POSTED" (-7), run "POSTED" 0] `shouldBe` SalaryPeriodAlreadyPaid
        timing [(run "DRAFT" (-7)) { xeroPayRunCalendarId = "another" }] `shouldBe` SalaryReady
        salaryStartsPayPeriod WeeklySalaryPeriod start (addDays 21 start) `shouldBe` True
        salaryStartsPayPeriod FortnightlySalaryPeriod start (addDays (-7) start) `shouldBe` False

    it "warns about missing super without making it part of the approval" do
        let superLine kind = KeyMap.fromList [("ContributionType", Aeson.String kind)]
            withSuper kind = employee { salaryEmployeeSuperLines = [superLine kind] }
        map salaryMissingSuperGuarantee [employee, withSuper "SALARYSACRIFICE", withSuper "SGC"] `shouldBe` [True, True, False]
        salaryTemplateFingerprint (withSuper "SGC") `shouldBe` salaryTemplateFingerprint employee

    it "offers paid leave types by name" do
        let leaveType name = XeroLeaveTypeRef name name
            (annual, personal) = leaveTypeCandidates [leaveType "Annual Leave" True, leaveType "Personal (Sick/Carer's) Leave" True, leaveType "Unpaid sick leave" False, leaveType "Long Service Leave" True]
        map (.xeroLeaveTypeName) annual `shouldBe` ["Annual Leave"]
        map (.xeroLeaveTypeName) personal `shouldBe` ["Personal (Sick/Carer's) Leave"]
  where
    start = fromGregorian 2027 2 1
    choice = SalaryLeaveChoice { annualLeaveTypeId = "annual", personalLeaveTypeId = "personal" }
    planned period current = case planSalaryTemplate period 85000 choice current of
        Right plan -> pure plan
        Left problem -> fail (cs (salaryPlanProblemText problem))
    employee = XeroSalaryEmployee
        { salaryEmployeeId = "employee"
        , salaryEmployeeOrdinaryRateId = Just "ordinary"
        , salaryEmployeeCalendarId = Just "calendar"
        , salaryEmployeeBasis = Just "FULLTIME"
        , salaryEmployeeEarningsLines = [oldSalary "ordinary", allowance]
        , salaryEmployeeLeaveLines = [longService]
        , salaryEmployeeSuperLines = []
        }
    oldSalary rateId = KeyMap.fromList [("EarningsRateID", Aeson.String rateId), ("CalculationType", Aeson.String "ANNUALSALARY"), ("AnnualSalary", Aeson.Number 70000), ("NumberOfUnitsPerWeek", Aeson.Number 38)]
    allowance = KeyMap.fromList [("EarningsRateID", Aeson.String "allowance"), ("CalculationType", Aeson.String "ENTEREARNINGSRATE"), ("RatePerUnit", Aeson.Number 12.5)]
    longService = KeyMap.fromList [("LeaveTypeID", Aeson.String "long-service"), ("CalculationType", Aeson.String "NOCALCULATIONREQUIRED")]
    run status offset = XeroPayRunRef status "calendar" (addDays offset start) (addDays (offset + 6) start) Nothing (Just status) Aeson.Null
