module Application.Helper.View.TimesheetReview
    ( UnapprovedTimesheetsReview (..)
    , UnapprovedTimesheetReviewRow (..)
    , UnapprovedTimesheetReviewForm (..)
    , renderUnapprovedTimesheetsConfirmation
    ) where

import Application.Helper.FrontendContract.AppShell.Runtime (AppShellActionRoute,
                                                             renderAppShellActionForm)
import Application.Helper.FrontendContract.IR (AppShellActionIR)
import Application.Helper.TimesheetReview
import Application.Helper.View.Format (formatDateDisplay)
import Application.Helper.View.Overlay
import Application.VenueTime.Model (decodeTimesheetTiming,
                                    timesheetTimingEndTime,
                                    timesheetTimingStartTime)
import qualified Data.Text as Text
import Generated.Types
import qualified IHP.HSX.Markup as Markup
import IHP.ViewPrelude

-- | A caller-owned typed AppShell form. Callers choose the operation, route and
-- continuation fields; this helper owns the button markup and placement.
data UnapprovedTimesheetReviewForm = UnapprovedTimesheetReviewForm
    { reviewFormAction :: !AppShellActionIR
    , reviewFormRoute  :: !AppShellActionRoute
    }

data UnapprovedTimesheetReviewRow = UnapprovedTimesheetReviewRow
    { reviewRowTimesheet :: !UnapprovedTimesheetView
    , reviewRowApprove   :: !UnapprovedTimesheetReviewForm
    , reviewRowRefusal   :: !(Maybe Text)
    }

-- | Callers own wording, approval operations and typed continuation forms;
-- list, truncation, timing, refusal, cancellation and warning chrome have one
-- owner across exports and Xero.
data UnapprovedTimesheetsReview = UnapprovedTimesheetsReview
    { unapprovedReviewTitle            :: !Text
    , unapprovedReviewMessage          :: !Text
    , unapprovedReviewRows             :: ![UnapprovedTimesheetReviewRow]
    , unapprovedReviewApproveAll       :: !UnapprovedTimesheetReviewForm
    , unapprovedReviewContinuationId   :: !Text
    , unapprovedReviewContinuationForm :: !Markup.Html
    }

renderUnapprovedTimesheetsConfirmation :: UnapprovedTimesheetsReview -> Html
renderUnapprovedTimesheetsConfirmation review =
    renderConfirmationDialog
        (defaultConfirmationDialogConfig review.unapprovedReviewTitle body review.unapprovedReviewContinuationId review.unapprovedReviewContinuationForm)
            { confirmationDialogApproveLabel = if allApproved then "Continue" else "Continue anyway"
            , confirmationDialogApproveTone = if allApproved then ConfirmationPrimary else ConfirmationWarning
            , confirmationDialogLoadingLabel = "Continuing…"
            }
  where
    rows = review.unapprovedReviewRows
    allApproved = null rows
    visibleRows = take 8 rows
    remainingCount = length rows - length visibleRows
    body
        | allApproved = [hsx|
            <div class="d-flex flex-column gap-3" data-unapproved-timesheets-review="true">
                <div class="alert alert-success mb-0">No unapproved timesheets remain.</div>
            </div>
        |]
        | otherwise = [hsx|
            <div class="d-flex flex-column gap-3" data-unapproved-timesheets-review="true">
                <div class="alert alert-warning mb-0">{review.unapprovedReviewMessage}</div>
                <div class="d-flex justify-content-end">
                    {renderReviewForm review.unapprovedReviewApproveAll "Approve all"}
                </div>
                <ul class="list-group">{forEach visibleRows renderRow}</ul>
                {remainingRowsMessage}
            </div>
        |]
    remainingRowsMessage
        | remainingCount > 0 = [hsx|<p class="small app-muted mb-0">And {remainingCount} more unapproved timesheets.</p>|]
        | otherwise = mempty

renderRow :: UnapprovedTimesheetReviewRow -> Html
renderRow row = [hsx|
    <li class="list-group-item d-flex flex-column gap-1" data-unapproved-timesheet-id={tshow entry.id}>
        <div class="d-flex flex-column flex-sm-row justify-content-between align-items-sm-center gap-2">
            <span class="fw-semibold">{staffName}</span>
            <div class="d-flex align-items-center justify-content-between gap-2">
                <span>{formatDateDisplay entry.operationalDate} · {timeLabel}</span>
                {renderReviewForm row.reviewRowApprove "Approve"}
            </div>
        </div>
        {renderRefusal row.reviewRowRefusal}
    </li>
|]
  where
    entry = row.reviewRowTimesheet.unapprovedTimesheetEntry
    staffName = maybe "Unknown staff" (\staff -> staff.firstName <> " " <> staff.lastName) row.reviewRowTimesheet.unapprovedTimesheetStaff
    timeLabel = case decodeTimesheetTiming entry of
        Left _ -> "Time unavailable"
        Right timing -> formatClock (timesheetTimingStartTime timing) <> "–" <> formatClock (timesheetTimingEndTime timing)
    formatClock = Text.pack . formatTime defaultTimeLocale "%-I:%M %p"

renderRefusal :: Maybe Text -> Html
renderRefusal = \case
    Nothing -> mempty
    Just reason -> [hsx|<p class="small text-danger mb-0" role="alert" data-unapproved-timesheet-refusal="true">{reason}</p>|]

renderReviewForm :: UnapprovedTimesheetReviewForm -> Text -> Html
renderReviewForm form label =
    renderAppShellActionForm form.reviewFormAction form.reviewFormRoute
        [hsx|<button type="submit" class="btn btn-sm btn-outline-success">{label}</button>|]
