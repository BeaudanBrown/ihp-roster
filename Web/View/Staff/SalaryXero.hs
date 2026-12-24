module Web.View.Staff.SalaryXero (SalaryXeroView (..)) where

import Application.Helper.Xero (XeroLeaveTypeRef (..), XeroSalaryEmployee (..))
import Application.Xero.SalaryTemplate
import Application.Xero.SalaryUpdate (SalaryReview (..), salaryFingerprintHash,
                                      salaryTimingText)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Scientific (Scientific)
import qualified Data.Scientific as Scientific
import qualified Data.Text as Text
import Web.View.Prelude

data SalaryXeroView = SalaryXeroView
    { salaryXeroStaff  :: !Staff
    , salaryXeroSalary :: !StaffSalary
    , salaryXeroUpdate :: !(Maybe StaffSalaryXeroUpdate)
    , salaryXeroReview :: !(Either Text SalaryReview)
    }

instance View SalaryXeroView where
    html SalaryXeroView { .. } = renderAppPage AppPageConfig
        { appPageTitle = "Set up salary in Xero"
        , appPageDescription = Just (salaryXeroStaff.firstName <> " " <> salaryXeroStaff.lastName <> ", from " <> dayText salaryXeroSalary.effectiveFrom)
        , appPageActions = [hsx|<a class="btn btn-outline-secondary" href={EditStaffAction salaryXeroStaff.id}>Back to staff profile</a>|]
        , appPageWidthClass = "app-form-width"
        , appPageBody = simpleAppPanel "Xero pay template" Nothing [hsx|
            {forEach salaryXeroUpdate renderStatus}
            {either renderBlocked (renderReview salaryXeroSalary) salaryXeroReview}
        |]
        }

dayText :: Day -> Text
dayText = cs . formatTime defaultTimeLocale "%-d %B %Y"

renderStatus :: StaffSalaryXeroUpdate -> Html
renderStatus update = case update.status of
    "applied"        -> [hsx|<div class="alert alert-success" data-salary-xero-status="applied">Xero is set up for this salary.</div>|]
    "approved"       -> [hsx|<div class="alert alert-info" data-salary-xero-status="approved">Approved. {fromMaybe "" update.note}</div>|]
    "needs_approval" -> [hsx|<div class="alert alert-warning" data-salary-xero-status="needs_approval">{fromMaybe "Check this salary and approve again." update.note}</div>|]
    _                -> mempty

renderBlocked :: Text -> Html
renderBlocked message = [hsx|<div class="alert alert-warning mb-0">{message}</div>|]

renderReview :: StaffSalary -> SalaryReview -> Html
renderReview salary review
    | review.reviewTiming == SalaryPeriodAlreadyPaid = [hsx|{currentPay}{renderBlocked (salaryTimingText SalaryPeriodAlreadyPaid)}|]
    | otherwise = [hsx|
        {currentPay}
        <h3 class="h6">What Bepis will set</h3>
        <ul>
            <li>Salary of {money salary.annualSalary} a year, 38 hours a week</li>
            <li>Annual leave: 152 hours a year, paid out when they leave</li>
            <li>Sick and carer’s leave: 76 hours a year, not paid out</li>
        </ul>
        <p>This replaces their current ordinary pay, any other salary, and these two leave types. Everything else on their pay template stays the same, including leave balances.</p>
        {when (salaryMissingSuperGuarantee review.reviewEmployee) missingSuper}
        <form method="POST" action={CreateStaffSalaryXeroApprovalAction salary.id}>
            <input type="hidden" name="fingerprint" value={salaryFingerprintHash review.reviewEmployee}/>
            {leaveSelect "annualLeaveTypeId" "Annual leave in Xero" annualCandidates}
            {leaveSelect "personalLeaveTypeId" "Sick and carer’s leave in Xero" personalCandidates}
            <p>{salaryTimingText review.reviewTiming}</p>
            <button type="submit" class="btn btn-primary">Approve Xero changes</button>
        </form>
    |]
  where
    (annualCandidates, personalCandidates) = leaveTypeCandidates review.reviewLeaveTypes
    currentLines = mapMaybe describeEarnings review.reviewEmployee.salaryEmployeeEarningsLines <> mapMaybe describeLeave review.reviewEmployee.salaryEmployeeLeaveLines
    currentPay = [hsx|
        <h3 class="h6">In Xero now</h3>
        {currentPayLines}
    |]

    missingSuper = [hsx|<div class="alert alert-warning" data-salary-xero-missing-super="true">Super isn’t set up for this person in Xero, and Bepis doesn’t set it up. Add it in Xero before their first salaried pay run.</div>|]
    currentPayLines
        | null currentLines = [hsx|<p>No salary, ordinary pay or leave is set up.</p>|]
        | otherwise = [hsx|<ul>{forEach currentLines renderLine}</ul>|]
    renderLine :: Text -> Html
    renderLine line = [hsx|<li>{line}</li>|]

    describeEarnings line
        | (Text.toUpper <$> text "CalculationType" line) == Just "ANNUALSALARY" = Just ("Salary of " <> maybe "an unknown amount" money (number "AnnualSalary" line) <> " a year")
        | (Text.toLower <$> text "EarningsRateID" line) == fmap Text.toLower review.reviewEmployee.salaryEmployeeOrdinaryRateId = Just ("Ordinary pay" <> maybe "" (\rate -> " at " <> money rate <> " an hour") (number "RatePerUnit" line))
        | otherwise = Nothing
    describeLeave line = do
        leaveTypeId <- text "LeaveTypeID" line
        leaveType <- find ((== Text.toLower leaveTypeId) . Text.toLower . (.xeroLeaveTypeId)) review.reviewLeaveTypes
        Just (leaveType.xeroLeaveTypeName <> maybe "" (\hours -> ": " <> plainNumber hours <> " hours a year") (number "AnnualNumberOfUnits" line))

    -- Preselected only when there is one obvious match.
    leaveSelect :: Text -> Text -> [XeroLeaveTypeRef] -> Html
    leaveSelect fieldName label candidates = [hsx|
        <div class="mb-3">
            <label class="form-label" for={fieldName}>{label}</label>
            <select class="form-select" id={fieldName} name={fieldName} required={True}>
                <option value="">Choose a leave type</option>
                {forEach review.reviewLeaveTypes option}
            </select>
        </div>
    |]
      where
        option leaveType = [hsx|<option value={leaveType.xeroLeaveTypeId} selected={map (.xeroLeaveTypeId) candidates == [leaveType.xeroLeaveTypeId]}>{leaveType.xeroLeaveTypeName}</option>|]

    text key line = case KeyMap.lookup (Key.fromText key) line of
        Just (Aeson.String value) -> Just value
        _                         -> Nothing
    number key line = case KeyMap.lookup (Key.fromText key) line of
        Just (Aeson.Number value) -> Just value
        _                         -> Nothing

plainNumber :: Scientific -> Text
plainNumber value = fromMaybe rendered (Text.stripSuffix ".00" rendered)
  where rendered = cs (Scientific.formatScientific Scientific.Fixed (Just 2) value)

money :: Scientific -> Text
money value = "$" <> grouped whole <> cents
  where
    (whole, cents) = Text.breakOn "." (plainNumber value)
    grouped digits
        | Text.length digits <= 3 = digits
        | otherwise = grouped (Text.dropEnd 3 digits) <> "," <> Text.takeEnd 3 digits
