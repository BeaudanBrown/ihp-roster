{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

module Web.View.Admin.Xero.TimesheetPreparation.Review
    ( renderPreparationPreview
    ) where

import Application.Helper.XeroAdminTypes
import Data.Scientific (FPFormat (Fixed), Scientific, formatScientific)
import qualified Data.Text as Text
import Web.View.Prelude

renderPreparationPreview :: XeroTimesheetPreparationView -> Html
renderPreparationPreview view
    | null view.preparationPreviewRows = mempty
    | otherwise = [hsx|
        <section>
            <h6 class="mb-2">Preview</h6>
            {renderGeneralItemNote view}
            <div class="table-responsive">
                <table class="table table-sm align-middle mb-0">
                    <thead>
                        <tr>
                            <th>Employee</th>
                            <th>Action</th>
                            <th class="text-end">Units</th>
                            <th>Earnings lines</th>
                        </tr>
                    </thead>
                    <tbody>{forEach view.preparationPreviewRows renderPreviewRow}</tbody>
                </table>
            </div>
        </section>
    |]

renderPreviewRow :: XeroTimesheetPreviewRowView -> Html
renderPreviewRow row = [hsx|
    <tr>
        <td>
            <div class="fw-semibold">{row.previewRowEmployeeName}</div>
        </td>
        <td>{renderPreviewOperation row}</td>
        <td class="text-end">{formatUnits row.previewRowTotalUnits}</td>
        <td>{Text.intercalate ", " (map lineSummary row.previewRowLines)}</td>
    </tr>
|]

renderPreviewOperation :: XeroTimesheetPreviewRowView -> Html
renderPreviewOperation row
    | row.previewRowOperation == "update" = [hsx|<span class="badge text-bg-info">Updated in Xero</span>|]
    | otherwise = [hsx|<span class="badge text-bg-success">Sent to Xero</span>|]

-- | ADR 0012 lines read differently on payslips; explain them once.
renderGeneralItemNote :: XeroTimesheetPreparationView -> Html
renderGeneralItemNote view
    | any (any (Text.isSuffixOf " - Bepis" . (.previewLineViewEarningsRateName)) . (.previewRowLines)) view.preparationPreviewRows = [hsx|
        <p class="small app-muted mb-2">
            Every paid hour is on Ordinary Hours, so Xero accrues part-time leave. Weekend, public holiday and higher-level hours add a separate loading or higher duties line on top.
        </p>
    |]
    | otherwise = mempty

lineSummary :: XeroTimesheetPreviewLineView -> Text
lineSummary line =
    line.previewLineViewEarningsRateName <> " (" <> formatUnits line.previewLineViewTotalUnits <> ")"

formatUnits :: Scientific -> Text
formatUnits value = cs (formatScientific Fixed (Just 2) value)
