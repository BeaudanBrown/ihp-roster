{-# LANGUAGE TypeApplications #-}

{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

module Web.View.Support.Index where

import Application.EmailDelivery.Support (NotificationDeliveryHealth (..),
                                          NotificationHealth (..),
                                          NotificationIncidentEventHealth (..))
import Application.Helper.FrontendContract.Surface.Runtime (FrontendSurfaceActionRoute (..),
                                                            defaultFrontendSurfaceActionRoute,
                                                            renderFrontendSurfaceActionForm,
                                                            renderFrontendSurfaceMount)
import qualified Application.Helper.FrontendContract.Surface.Support as Surface
import qualified Application.Helper.FrontendContract.Surface.Support.Action as SupportAction
import Application.Helper.FrontendContract.Surface.Values (noSurfaceFields,
                                                           surfaceFragmentTargetId)
import Application.Helper.FwcMapd (FwcMapdAdminData (..),
                                   FwcMapdDisplayPayRate (..))
import Application.Helper.InvitationStatus (invitationStatusAllowsRenewal)
import Application.Helper.JobStatus (jobStatusHasDiagnostic, jobStatusLabel)
import Application.PublicHolidays.Coverage (PublicHolidayCoverageStatus (..),
                                            PublicHolidayCoverageYear (..),
                                            publicHolidayCoverageHasWarning)
import Application.PublicHolidays.Override (PublicHolidayOverrideStatus (..))
import Application.Support.LiveUpdates (supportSurface)
import Application.Xero.LeaveAccrualActivation (LeaveAccrualActivationError,
                                                LeaveAccrualActivationMode (..),
                                                LeaveAccrualActivationReport (..),
                                                LeaveAccrualEntryConversion (..),
                                                LeaveAccrualEntryFailure (..),
                                                leaveAccrualActivationErrorMessage)
import Application.Xero.Timesheets.Diagnostic (XeroTimesheetDiagnostic (..),
                                               XeroTimesheetDiagnosticLine (..),
                                               XeroTimesheetDiagnosticSnapshot (..))
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import Web.View.Passkeys.Management (renderPasskeyManagementWithAddButton)
import Web.View.Prelude

supportActionRoute :: Text -> FrontendSurfaceActionRoute
supportActionRoute actionUrl =
    ((defaultFrontendSurfaceActionRoute (actionUrl))
        { actionRouteStandardUrl = Just actionUrl
        })

data IndexView = IndexView
    { onboardingInvitation         :: VenueOnboardingInvitation
    , onboardingInvitations        :: [VenueOnboardingInvitation]
    , passkeys                     :: [Passkey]
    , canAddPasskey                :: Bool
    , now                          :: UTCTime
    , fwcMapdAdminData             :: FwcMapdAdminData
    , latestFwcMapdRefreshJob      :: Maybe AppJob
    , activeFwcMapdRefreshJob      :: Maybe AppJob
    , publicHolidaySection         :: PublicHolidaySection
    , xeroDiagnosticSubmissionId   :: Text
    , xeroTimesheetDiagnostic      :: Maybe XeroTimesheetDiagnostic
    , xeroTimesheetDiagnosticError :: Maybe Text
    , notificationHealth           :: NotificationHealth
    , leaveAccrualPanel            :: LeaveAccrualPanel
    }

-- | ADR 0012 activation for the venue selected for support.
data LeaveAccrualPanel = LeaveAccrualPanel
    { leaveAccrualVenue      :: Maybe Venue
    , leaveAccrualActivation :: Maybe XeroLeaveAccrualActivation
    , leaveAccrualLastResult :: Maybe (Either LeaveAccrualActivationError LeaveAccrualActivationReport)
    }

data PublicHolidaySection = PublicHolidaySection
    { publicHolidayCoverage             :: [PublicHolidayCoverageYear]
    , latestPublicHolidayImportJob      :: Maybe AppJob
    , latestAcceptedPublicHolidayImport :: Maybe PublicHolidayImportBatch
    }

instance View IndexView where
    html IndexView { .. } =
        let inviteVenueOwnerPanel =
                simpleAppPanel
                    "Invite Venue Owner"
                    (Just "Send a one-time onboarding link so the owner can create their account and configure their venue before it exists.")
                    [hsx|
                        <form method="POST" action={CreateSupportVenueOnboardingInvitationAction} class="row g-3">
                            <div class="col-12 col-lg-7">
                                <label class="form-label" for="support-create-onboarding-email">Owner email</label>
                                <input
                                    id="support-create-onboarding-email"
                                    class={classes [("form-control", True), ("is-invalid", hasOnboardingInvitationErrorFor onboardingInvitation "email")]}
                                    type="email"
                                    name="email"
                                    value={onboardingInvitation.email}
                                    required="required"
                                />
                                {renderOnboardingInvitationError onboardingInvitation "email"}
                            </div>
                            <div class="col-12 col-lg-5 d-flex align-items-end">
                                <button class="btn btn-primary w-100" type="submit">Send Owner Invite</button>
                            </div>
                        </form>
                        {renderVenueOnboardingInvitationList now onboardingInvitations}
                    |]
            xeroLeaveBacklogPanel = renderXeroLeaveBacklogPanel
            xeroLeaveAccrualPanel = renderXeroLeaveAccrualPanel leaveAccrualPanel
            xeroDiagnosticPanel =
                renderXeroTimesheetDiagnosticPanel xeroDiagnosticSubmissionId xeroTimesheetDiagnostic xeroTimesheetDiagnosticError
            signInMethodsPanel =
                simpleAppPanel
                    "Sign-In Methods"
                    Nothing
                    (renderPasskeyManagementWithAddButton now canAddPasskey passkeys (pathTo SupportAction))
            awardRatesPanel =
                simpleAppPanel
                    "Award Rates"
                    (Just "Read-only Fair Work MAPD cache and refresh controls for platform support.")
                    (renderAwardRatesSection fwcMapdAdminData latestFwcMapdRefreshJob activeFwcMapdRefreshJob)
            publicHolidaysPanel =
                simpleAppPanel
                    "Public Holidays"
                    (Just "Victorian public holiday cache used by payroll penalty calculations.")
                    (renderPublicHolidaysSection publicHolidaySection)
            notificationHealthPanel = renderNotificationHealthPanel notificationHealth
            page =
                renderAppPage (AppPageConfig
                    { appPageTitle = "Support"
                    , appPageDescription = Nothing
                    , appPageActions = mempty
        , appPageHelpTopic = Nothing
                    , appPageWidthClass = ""
                    , appPageBody = [hsx|
                        <div class="app-page-stack">
                            {notificationHealthPanel}
                            {xeroLeaveAccrualPanel}
                            {xeroDiagnosticPanel}
                            {xeroLeaveBacklogPanel}
                            {signInMethodsPanel}
                            {awardRatesPanel}
                            {publicHolidaysPanel}
                            {inviteVenueOwnerPanel}
                        </div>
                    |]
                    })
         in [hsx|
            <section id="support-shell" hx-history-elt="true">
                {renderFrontendSurfaceMount supportSurface page}
            </section>
        |]

renderNotificationHealthPanel :: NotificationHealth -> Html
renderNotificationHealthPanel health =
    simpleAppPanel
        "Notification Health"
        (Just "Durable incident transitions, recipient outcomes and Resend delivery state. Delivered means accepted by the recipient's mail server, not inbox placement.")
        [hsx|
            <div class="d-flex flex-column gap-4">
                <div>
                    <h3 class="h6">Open incidents</h3>
                    {renderOpenIncidents health.openIncidents}
                </div>
                <div>
                    <h3 class="h6">Recent incident transitions</h3>
                    {renderRecentIncidentEvents health.recentIncidentEvents}
                </div>
                <div>
                    <h3 class="h6">Recent delivery outcomes</h3>
                    {renderRecentDeliveries health.recentDeliveries}
                </div>
                <div>
                    <h3 class="h6">Host watchdog and backup verification</h3>
                    {renderHostWatchdogStatus health.hostWatchdogStatus}
                    {renderHostWatchdogDispatches health.recentHostDispatches}
                </div>
                <p class="small text-muted mb-0">Transitions with no eligible recipient: {tshow (length health.zeroRecipientEvents)}. Delivery-disabled and unknown historical provider states are preserved explicitly.</p>
            </div>
        |]

renderOpenIncidents :: [OperationalIncident] -> Html
renderOpenIncidents [] = [hsx|<p class="small text-muted">No open operational incidents.</p>|]
renderOpenIncidents incidents = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle">
            <thead><tr><th>Category</th><th>Source</th><th>Severity</th><th>Last observed</th></tr></thead>
            <tbody>{forEach incidents renderIncidentRow}</tbody>
        </table>
    </div>
|]

renderIncidentRow :: OperationalIncident -> Html
renderIncidentRow incident = [hsx|
    <tr><td>{incident.category}</td><td>{incident.affectedSource}</td><td>{incident.severity}</td><td>{tshow incident.lastObservedAt}</td></tr>
|]

renderRecentIncidentEvents :: [NotificationIncidentEventHealth] -> Html
renderRecentIncidentEvents [] = [hsx|<p class="small text-muted">No durable incident transitions.</p>|]
renderRecentIncidentEvents events = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle">
            <thead><tr><th>Observed</th><th>Transition</th><th>Sequence</th><th>Eligible</th><th>Snapshot</th><th>Delivered</th><th>Failed</th><th>Pending</th></tr></thead>
            <tbody>{forEach events renderIncidentEventRow}</tbody>
        </table>
    </div>
|]

renderIncidentEventRow :: NotificationIncidentEventHealth -> Html
renderIncidentEventRow eventHealth = [hsx|
    <tr>
        <td>{tshow eventHealth.event.observedAt}</td>
        <td>{eventHealth.event.transition}</td>
        <td>{tshow eventHealth.event.eventSequence}</td>
        <td>{tshow eventHealth.event.eligibleRecipientCount}</td>
        <td>{tshow eventHealth.recipientSnapshotCount}</td>
        <td>{tshow eventHealth.deliveredCount}</td>
        <td>{tshow eventHealth.failedCount}</td>
        <td>{tshow eventHealth.pendingCount}</td>
    </tr>
|]

renderRecentDeliveries :: [NotificationDeliveryHealth] -> Html
renderRecentDeliveries [] = [hsx|<p class="small text-muted">No durable email deliveries.</p>|]
renderRecentDeliveries deliveries = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle">
            <thead><tr><th>Created</th><th>Kind</th><th>Queue</th><th>SMTP</th><th>Provider</th><th></th></tr></thead>
            <tbody>{forEach deliveries renderDeliveryRow}</tbody>
        </table>
    </div>
|]

renderDeliveryRow :: NotificationDeliveryHealth -> Html
renderDeliveryRow delivery = [hsx|
    <tr>
        <td>{tshow delivery.job.createdAt}</td>
        <td>{fromMaybe "unknown" delivery.mailKind}</td>
        <td>{jobStatusLabel delivery.job.status}</td>
        <td>{if isJust (delivery.providerState >>= (.smtpAcceptedAt)) then ("accepted" :: Text) else "not accepted"}</td>
        <td>{maybe "unknown" (.providerStatus) delivery.providerState}</td>
        <td>{renderResendControl delivery}</td>
    </tr>
|]

renderHostWatchdogStatus :: Maybe HostWatchdogStatus -> Html
renderHostWatchdogStatus Nothing = [hsx|<p class="small text-muted">No host watchdog status has been reconciled.</p>|]
renderHostWatchdogStatus (Just status) = [hsx|
    <dl class="row small mb-3">
        <dt class="col-sm-3">Latest backup snapshot</dt>
        <dd class="col-sm-9">{maybe "not observed" tshow status.lastBackupSnapshotAt}</dd>
        <dt class="col-sm-3">Latest isolated restore verification</dt>
        <dd class="col-sm-9">{maybe "not observed" tshow status.lastRestoreVerifiedAt}</dd>
        <dt class="col-sm-3">Unit results</dt>
        <dd class="col-sm-9">backup {status.backupResult}; verification {status.verificationResult}</dd>
        <dt class="col-sm-3">Observed</dt>
        <dd class="col-sm-9">{tshow status.observedAt}</dd>
    </dl>
|]

renderHostWatchdogDispatches :: [HostWatchdogDispatch] -> Html
renderHostWatchdogDispatches [] = [hsx|<p class="small text-muted">No host-local watchdog deliveries.</p>|]
renderHostWatchdogDispatches dispatches = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle">
            <thead><tr><th>Attempted</th><th>Status</th><th>Provider reference</th></tr></thead>
            <tbody>{forEach dispatches renderHostWatchdogDispatch}</tbody>
        </table>
    </div>
|]

renderHostWatchdogDispatch :: HostWatchdogDispatch -> Html
renderHostWatchdogDispatch dispatch = [hsx|
    <tr>
        <td>{tshow dispatch.attemptedAt}</td>
        <td>{dispatch.dispatchStatus}</td>
        <td>{fromMaybe "not available" dispatch.providerEmailId}</td>
    </tr>
|]

renderResendControl :: NotificationDeliveryHealth -> Html
renderResendControl delivery
    | not delivery.canResend = mempty
    | otherwise = [hsx|
        <form method="POST" action={CreateSupportEmailResendAction delivery.job.id} class="d-flex gap-2">
            <input class="form-control form-control-sm" type="text" name="reason" required="required" maxlength="240" placeholder="Reviewed reason" />
            <button class="btn btn-sm btn-outline-danger" type="submit">Resend</button>
        </form>
    |]

renderXeroTimesheetDiagnosticPanel :: Text -> Maybe XeroTimesheetDiagnostic -> Maybe Text -> Html
renderXeroTimesheetDiagnosticPanel submissionId maybeDiagnostic maybeError =
    simpleAppPanel
        "Xero Timesheet Diagnostic"
        (Just "Read the current Xero draft and compare it with Bepis's persisted request and response. Provider and employee identifiers remain redacted.")
        [hsx|
            <form method="POST" action={RunXeroTimesheetDiagnosticAction} class="row g-3">
                <div class="col-12 col-lg-9">
                    <label class="form-label" for="support-xero-submission-id">Bepis submission ID</label>
                    <input
                        id="support-xero-submission-id"
                        class={classes [("form-control", True), ("is-invalid", isJust maybeError)]}
                        type="text"
                        name="submissionId"
                        value={submissionId}
                        required="required"
                        autocomplete="off"
                    />
                    <div class="form-text">Switch to the affected venue first. This does not write payroll data.</div>
                    {renderXeroDiagnosticError maybeError}
                </div>
                <div class="col-12 col-lg-3 d-flex align-items-end">
                    <button class="btn btn-outline-primary w-100" type="submit">Run diagnostic</button>
                </div>
            </form>
            {maybe mempty renderXeroTimesheetDiagnostic maybeDiagnostic}
        |]

renderXeroDiagnosticError :: Maybe Text -> Html
renderXeroDiagnosticError Nothing = mempty
renderXeroDiagnosticError (Just message) = [hsx|<div class="invalid-feedback">{message}</div>|]

renderXeroTimesheetDiagnostic :: XeroTimesheetDiagnostic -> Html
renderXeroTimesheetDiagnostic diagnostic = [hsx|
    <div class="d-flex flex-column gap-3 mt-4">
        <dl class="row small mb-0">
            <dt class="col-sm-3">Submission ref</dt>
            <dd class="col-sm-9"><code>{diagnostic.diagnosticSubmissionRef}</code></dd>
            <dt class="col-sm-3">Timesheet ref</dt>
            <dd class="col-sm-9"><code>{diagnostic.diagnosticTimesheetRef}</code></dd>
            <dt class="col-sm-3">Employee ref</dt>
            <dd class="col-sm-9"><code>{diagnostic.diagnosticEmployeeRef}</code></dd>
            <dt class="col-sm-3">Period</dt>
            <dd class="col-sm-9">{tshow diagnostic.diagnosticPeriodStart} – {tshow diagnostic.diagnosticPeriodEnd}</dd>
        </dl>
        {forEach diagnostic.diagnosticSnapshots renderXeroDiagnosticSnapshot}
    </div>
|]

renderXeroDiagnosticSnapshot :: XeroTimesheetDiagnosticSnapshot -> Html
renderXeroDiagnosticSnapshot snapshot = [hsx|
    <section class="d-flex flex-column gap-2">
        <div class="d-flex flex-wrap justify-content-between gap-2">
            <h3 class="h6 mb-0">{snapshot.diagnosticSnapshotLabel}</h3>
            <div class="small app-muted">
                Status: {fromMaybe "Not reported" snapshot.diagnosticSnapshotStatus}
                · Updated: {fromMaybe "Not reported" snapshot.diagnosticSnapshotProviderUpdatedAt}
                · Validation errors: {diagnosticValidationErrorsLabel snapshot.diagnosticSnapshotHasValidationErrors}
            </div>
        </div>
        {if null snapshot.diagnosticSnapshotLines then renderEmptyState "No timesheet lines were reported." else renderXeroDiagnosticLines snapshot.diagnosticSnapshotLines}
    </section>
|]

diagnosticValidationErrorsLabel :: Bool -> Text
diagnosticValidationErrorsLabel True  = "yes"
diagnosticValidationErrorsLabel False = "no"

renderXeroDiagnosticLines :: [XeroTimesheetDiagnosticLine] -> Html
renderXeroDiagnosticLines lines = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle mb-0">
            <thead>
                <tr>
                    <th>Line</th>
                    <th>Date</th>
                    <th>Earnings rate ref</th>
                    <th>Units</th>
                    <th>Pay item</th>
                    <th>Rate type</th>
                    <th>Unit type</th>
                    <th>Rate</th>
                    <th>Reference sync</th>
                </tr>
            </thead>
            <tbody>{forEach lines renderXeroDiagnosticLine}</tbody>
        </table>
    </div>
|]

renderXeroDiagnosticLine :: XeroTimesheetDiagnosticLine -> Html
renderXeroDiagnosticLine line = [hsx|
    <tr>
        <td>{tshow line.diagnosticLineOrdinal}</td>
        <td>{tshow line.diagnosticLineDate}</td>
        <td><code>{line.diagnosticLineEarningsRateRef}</code></td>
        <td>{Text.intercalate ", " (map tshow line.diagnosticLineUnits)}</td>
        <td>{renderXeroDiagnosticPayItemStatus line}</td>
        <td>{fromMaybe "Not found" line.diagnosticLineRateType}</td>
        <td>{fromMaybe "Not found" line.diagnosticLineTypeOfUnits}</td>
        <td>{maybe "Not found" tshow line.diagnosticLineRatePerUnit}</td>
        <td>{maybe "Not found" formatTimestamp line.diagnosticLineReferenceSyncedAt}</td>
    </tr>
|]

renderXeroDiagnosticPayItemStatus :: XeroTimesheetDiagnosticLine -> Html
renderXeroDiagnosticPayItemStatus line
    | not line.diagnosticLinePayItemFound = [hsx|<span class="badge text-bg-danger">not found</span>|]
    | line.diagnosticLineActive == Just True && line.diagnosticLineProviderAvailable == Just True = [hsx|<span class="badge text-bg-success">active</span>|]
    | otherwise = [hsx|<span class="badge text-bg-warning">unavailable</span>|]

renderAwardRatesSection :: FwcMapdAdminData -> Maybe AppJob -> Maybe AppJob -> Html
renderAwardRatesSection FwcMapdAdminData { latestSyncRun, currentAwards, currentCoreClassifications, currentCoreAdultPayRates, rateTypeBreakdown } latestRefreshJob activeRefreshJob = [hsx|
    <div id={surfaceFragmentTargetId @Surface.SupportSurface @Surface.SupportAwardRates noSurfaceFields}
         class="d-flex flex-column gap-3">
        <div class="d-flex flex-column flex-lg-row justify-content-between gap-3">
            <div>
                {renderAwardRatesSummary latestSyncRun latestRefreshJob currentAwards currentCoreClassifications currentCoreAdultPayRates rateTypeBreakdown}
            </div>
            <div class="flex-shrink-0">
                {renderAwardRefreshForm activeRefreshJob}
            </div>
        </div>
        {if null currentAwards then renderAwardRatesEmptyState else renderAwardRatesTables currentAwards currentCoreClassifications currentCoreAdultPayRates}
    </div>
|]

renderPublicHolidaysSection :: PublicHolidaySection -> Html
renderPublicHolidaysSection PublicHolidaySection { .. } = [hsx|
    <div id={surfaceFragmentTargetId @Surface.SupportSurface @Surface.SupportPublicHolidays noSurfaceFields}
         class="d-flex flex-column gap-3">
        <div class="small app-muted">
            <div>Automated DataVic imports update the Victorian public holiday calendar used by Bepis.</div>
            <div>{renderPublicHolidayImportJobStatus latestPublicHolidayImportJob}</div>
            <div>{renderAcceptedPublicHolidayImport latestAcceptedPublicHolidayImport}</div>
        </div>
        {renderPublicHolidayCoverageWarning publicHolidayCoverage}
        {renderPublicHolidayCoverageTable publicHolidayCoverage}
    </div>
|]

renderPublicHolidayCoverageWarning :: [PublicHolidayCoverageYear] -> Html
renderPublicHolidayCoverageWarning publicHolidayCoverage
    | publicHolidayCoverageHasWarning publicHolidayCoverage = [hsx|
        <div class="alert alert-warning mb-0">
            Public holiday coverage is missing, stale, or requires override review. Check the import status and calendar coverage before payroll.
        </div>
    |]
    | otherwise = mempty

renderPublicHolidayCoverageTable :: [PublicHolidayCoverageYear] -> Html
renderPublicHolidayCoverageTable publicHolidayCoverage = [hsx|
    <div class="table-responsive">
        <table class="table table-sm align-middle mb-0">
            <thead>
                <tr>
                    <th>Year</th>
                    <th>Cached holidays</th>
                    <th>Latest import</th>
                    <th>Status</th>
                </tr>
            </thead>
            <tbody>
                {forEach publicHolidayCoverage renderPublicHolidayCoverageRow}
            </tbody>
        </table>
    </div>
|]

renderPublicHolidayCoverageRow :: PublicHolidayCoverageYear -> Html
renderPublicHolidayCoverageRow coverage = [hsx|
    <tr>
        <td>{tshow coverage.year}</td>
        <td>{tshow coverage.cachedCount}</td>
        <td>{maybe "Never" formatTimestamp coverage.latestImportedAt}</td>
        <td>{renderPublicHolidayCoverageStatus coverage.status}</td>
    </tr>
|]

renderPublicHolidayCoverageStatus :: PublicHolidayCoverageStatus -> Html
renderPublicHolidayCoverageStatus status =
    case status of
        PublicHolidayCoverageHealthy -> [hsx|<span class="badge text-bg-success">healthy</span>|]
        PublicHolidayCoverageMissing -> [hsx|<span class="badge text-bg-warning">missing</span>|]
        PublicHolidayCoverageStale -> [hsx|<span class="badge text-bg-warning">stale</span>|]
        PublicHolidayCoverageOverride overrideState reviewDueAt ->
            let label = case overrideState of
                    OverrideReady   -> "Verified override" :: Text
                    OverrideExpired -> "Override review overdue"
                    OverrideInvalid -> "Override calendar mismatch"
             in [hsx|
                <span class={if overrideState == OverrideReady then ("badge text-bg-info" :: Text) else "badge text-bg-warning"}>{label}</span>
                <div class="small">DataVic writes blocked. Review by {formatTimestamp reviewDueAt}.</div>
            |]

renderPublicHolidayImportJobStatus :: Maybe AppJob -> Html
renderPublicHolidayImportJobStatus = \case
    Nothing -> [hsx|No automated DataVic import job recorded yet.|]
    Just appJob -> [hsx|
        Latest automated import job: <span class="fw-semibold">{jobStatusLabel appJob.status}</span> (queued {formatTimestamp appJob.createdAt}).
        {if jobStatusHasDiagnostic appJob.status then renderJobError appJob else mempty}
    |]

renderAcceptedPublicHolidayImport :: Maybe PublicHolidayImportBatch -> Html
renderAcceptedPublicHolidayImport = \case
    Nothing -> [hsx|No accepted DataVic import recorded yet.|]
    Just receipt -> [hsx|
        Last accepted DataVic import: <span class="fw-semibold">{formatTimestamp receipt.acceptedAt}</span>
        (years: {Text.intercalate ", " (map tshow receipt.targetYears)}).
    |]

renderAwardRefreshForm :: Maybe AppJob -> Html
renderAwardRefreshForm activeRefreshJob =
    renderFrontendSurfaceActionForm
        (SupportAction.createFwcMapdRefreshJobAction SupportAction.createFwcMapdRefreshJobActionFields)
        (supportActionRoute (pathTo CreateFwcMapdRefreshJobAction))
            { actionRouteExtraAttrs = [("class", "d-grid")]
            }
        [hsx|
            <button class={buttonClass} type="submit" disabled={isJust activeRefreshJob}>
                {buttonLabel}
            </button>
        |]
    where
        buttonClass :: Text
        buttonClass =
            if isJust activeRefreshJob
                then "btn btn-outline-secondary"
                else "btn btn-primary"
        buttonLabel =
            if isJust activeRefreshJob
                then "Refresh queued/running" :: Text
                else "Refresh award rates"

renderAwardRatesSummary :: Maybe FwcMapdSyncRun -> Maybe AppJob -> [FwcMapdAward] -> [FwcMapdClassification] -> [FwcMapdDisplayPayRate] -> [(Text, Int)] -> Html
renderAwardRatesSummary latestSyncRun latestRefreshJob currentAwards currentCoreClassifications currentCoreAdultPayRates rateTypeBreakdown = [hsx|
    <div class="small app-muted">
        <div>{renderSyncStatusText latestSyncRun}</div>
        <div>{renderRefreshJobStatus latestRefreshJob}</div>
        <div>
            Cached current awards: <span class="fw-semibold">{tshow (length currentAwards)}</span>.
            Core hospitality classifications: <span class="fw-semibold">{tshow (length currentCoreClassifications)}</span>.
            Current adult rates shown: <span class="fw-semibold">{tshow (length currentCoreAdultPayRates)}</span>.
            {renderOptionalRateTypeBreakdown rateTypeBreakdown}
        </div>
    </div>
|]

renderSyncStatusText :: Maybe FwcMapdSyncRun -> Html
renderSyncStatusText maybeSyncRun =
    case maybeSyncRun of
        Nothing -> [hsx|No MAPD sync has been run yet.|]
        Just syncRun -> [hsx|
            Last sync <span class="fw-semibold">{syncRun.status}</span> at {formatTimestamp syncRun.startedAt}.
        |]

renderRefreshJobStatus :: Maybe AppJob -> Html
renderRefreshJobStatus maybeJob =
    case maybeJob of
        Nothing -> [hsx|No award refresh job has been queued yet.|]
        Just appJob -> [hsx|
            Latest refresh job <span class="fw-semibold">{jobStatusLabel appJob.status}</span> queued at {formatTimestamp appJob.createdAt}.
            {renderJobError appJob}
        |]

renderJobError :: AppJob -> Html
renderJobError appJob =
    case appJob.lastError of
        Nothing  -> mempty
        Just err -> [hsx|<span> Last error: {err}</span>|]

renderRateTypeBreakdown :: [(Text, Int)] -> Html
renderRateTypeBreakdown breakdown = [hsx|
    <span>{Text.intercalate ", " (map renderEntry breakdown)}</span>
|]
    where
        renderEntry (code, count) = renderRateTypeCode code <> "=" <> tshow count

renderOptionalRateTypeBreakdown :: [(Text, Int)] -> Html
renderOptionalRateTypeBreakdown breakdown
    | null breakdown = mempty
    | otherwise = [hsx|<span> Rate types in cache: {renderRateTypeBreakdown breakdown}.</span>|]

renderAwardRatesEmptyState :: Html
renderAwardRatesEmptyState = [hsx|
    <div class="alert alert-warning mb-0">
        No cached MAPD award data is available yet. Use the refresh button to queue a Fair Work MAPD sync.
    </div>
|]

renderAwardRatesTables :: [FwcMapdAward] -> [FwcMapdClassification] -> [FwcMapdDisplayPayRate] -> Html
renderAwardRatesTables currentAwards currentCoreClassifications currentCoreAdultPayRates = [hsx|
    <div class="d-flex flex-column gap-3">
        <div>
            <div class="small text-uppercase app-muted mb-2">Relevant awards</div>
            {renderAwardTable currentAwards}
        </div>
        <div>
            <div class="small text-uppercase app-muted mb-2">Core classifications</div>
            {renderClassificationTable currentCoreClassifications}
        </div>
        <div>
            <div class="small text-uppercase app-muted mb-2">Current adult pay rates</div>
            {renderAwardRateTable currentCoreAdultPayRates}
        </div>
    </div>
|]

renderAwardTable :: [FwcMapdAward] -> Html
renderAwardTable currentAwards = [hsx|
    <div class="table-responsive">
        <table class="table table-striped align-middle mb-0">
            <thead>
                <tr>
                    <th>Code</th>
                    <th>Name</th>
                    <th>Operative From</th>
                    <th>Version</th>
                </tr>
            </thead>
            <tbody>
                {forEach currentAwards renderAwardRow}
            </tbody>
        </table>
    </div>
|]

renderAwardRow :: FwcMapdAward -> Html
renderAwardRow award = [hsx|
    <tr>
        <td class="fw-semibold">{award.code}</td>
        <td>{award.name}</td>
        <td>{maybe "-" tshow award.awardOperativeFrom}</td>
        <td>{maybe "-" tshow award.versionNumber}</td>
    </tr>
|]

renderClassificationTable :: [FwcMapdClassification] -> Html
renderClassificationTable classifications
    | null classifications = renderEmptyState "No relevant classifications are cached yet."
    | otherwise = [hsx|
        <div class="table-responsive">
            <table class="table table-striped align-middle mb-0">
                <thead>
                    <tr>
                        <th>Classification</th>
                        <th>Parent / Stream</th>
                        <th>Clause</th>
                        <th>Operative From</th>
                    </tr>
                </thead>
                <tbody>
                    {forEach classifications renderClassificationRow}
                </tbody>
            </table>
        </div>
    |]

renderClassificationRow :: FwcMapdClassification -> Html
renderClassificationRow classification = [hsx|
    <tr>
        <td>
            <div class="fw-semibold">{classification.classification}</div>
            <div class="small app-muted">{fromMaybe "-" classification.classificationLevel}</div>
        </td>
        <td>{fromMaybe "-" classification.parentClassificationName}</td>
        <td>{fromMaybe "-" classification.clauseDescription}</td>
        <td>{maybe "-" tshow classification.operativeFrom}</td>
    </tr>
|]

renderAwardRateTable :: [FwcMapdDisplayPayRate] -> Html
renderAwardRateTable payRates
    | null payRates = renderEmptyState "No current adult pay rates are cached for the curated hospitality set."
    | otherwise = [hsx|
        <div class="table-responsive">
            <table class="table table-striped align-middle mb-0">
                <thead>
                    <tr>
                        <th>Award</th>
                        <th>Classification</th>
                        <th>Parent / Stream</th>
                        <th>Rate Type</th>
                        <th>Base</th>
                        <th>Calculated</th>
                        <th>Operative From</th>
                    </tr>
                </thead>
                <tbody>
                    {forEach payRates renderAwardRateRow}
                </tbody>
            </table>
        </div>
    |]

renderAwardRateRow :: FwcMapdDisplayPayRate -> Html
renderAwardRateRow payRate = [hsx|
    <tr>
        <td>
            <div class="fw-semibold">{payRate.awardCode}</div>
            <div class="small app-muted">{payRate.awardName}</div>
        </td>
        <td>
            <div class="fw-semibold">{payRate.classification}</div>
            <div class="small app-muted">{fromMaybe "-" payRate.classificationLevel}</div>
        </td>
        <td>{fromMaybe "-" payRate.parentClassificationName}</td>
        <td>{renderRateTypeCode (fromMaybe "unknown" payRate.employeeRateTypeCode)}</td>
        <td>{renderRateAmount payRate.baseRate payRate.baseRateType}</td>
        <td>{renderRateAmount payRate.calculatedRate payRate.calculatedRateType}</td>
        <td>{maybe "-" tshow payRate.operativeFrom}</td>
    </tr>
|]

renderRateAmount :: Maybe Scientific -> Maybe Text -> Html
renderRateAmount maybeAmount maybeRateType =
    case maybeAmount of
        Nothing -> [hsx|<span class="app-muted">-</span>|]
        Just amount -> [hsx|<span>${tshow amount}</span> <span class="small app-muted">{fromMaybe "" maybeRateType}</span>|]

renderRateTypeCode :: Text -> Text
renderRateTypeCode code =
    case code of
        "AD" -> "Adult"
        "AP" -> "Apprentice"
        "JU" -> "Junior"
        "TR" -> "Trainee"
        _    -> code

renderEmptyState :: Text -> Html
renderEmptyState message = [hsx|<p class="app-muted mb-0">{message}</p>|]

renderOnboardingInvitationError :: VenueOnboardingInvitation -> Text -> Html
renderOnboardingInvitationError invitation fieldName =
    case lookup fieldName invitation.meta.annotations of
        Just (TextViolation messageText) -> [hsx|<div class="invalid-feedback d-block">{messageText}</div>|]
        Just (HtmlViolation messageHtml) -> [hsx|<div class="invalid-feedback d-block">{messageHtml}</div>|]
        Nothing -> mempty

hasOnboardingInvitationErrorFor :: VenueOnboardingInvitation -> Text -> Bool
hasOnboardingInvitationErrorFor invitation fieldName = isJust (lookup fieldName invitation.meta.annotations)

renderVenueOnboardingInvitationList :: UTCTime -> [VenueOnboardingInvitation] -> Html
renderVenueOnboardingInvitationList now invitations =
    case invitations of
        [] -> [hsx|<p class="app-muted small mb-0 mt-4">No venue owner onboarding invites yet.</p>|]
        _ -> [hsx|
            <div class="mt-4">
                <div class="small text-uppercase app-muted mb-2">Recent owner invites</div>
                <div class="table-responsive">
                    <table class="table table-sm align-middle mb-0">
                        <thead>
                            <tr>
                                <th scope="col">Email</th>
                                <th scope="col">Invite</th>
                                <th scope="col">Delivery</th>
                                <th scope="col">Expires</th>
                                <th scope="col">Action</th>
                            </tr>
                        </thead>
                        <tbody>
                            {forEach invitations (renderVenueOnboardingInvitationRow now)}
                        </tbody>
                    </table>
                </div>
            </div>
        |]

renderVenueOnboardingInvitationRow :: UTCTime -> VenueOnboardingInvitation -> Html
renderVenueOnboardingInvitationRow now invitation = [hsx|
    <tr>
        <td>{invitation.email}</td>
        <td>{renderOnboardingInvitationStatusBadge now invitation}</td>
        <td>
            {renderOnboardingInvitationDeliveryBadge invitation}
            {renderOnboardingInvitationDeliveryError invitation}
        </td>
        <td>{renderOnboardingInvitationExpiry invitation.expiresAt}</td>
        <td>{renderOnboardingInvitationRenewalControl invitation}</td>
    </tr>
|]

renderOnboardingInvitationStatusBadge :: UTCTime -> VenueOnboardingInvitation -> Html
renderOnboardingInvitationStatusBadge now invitation
    | invitationStatusAllowsRenewal invitation.status
        && maybe False (<= now) invitation.expiresAt =
            renderAppStatusBadge AppStatusNeutral "Expired"
    | otherwise =
        renderInvitationLifecycleStatusBadge invitation.status

renderOnboardingInvitationRenewalControl :: VenueOnboardingInvitation -> Html
renderOnboardingInvitationRenewalControl invitation
    | invitationStatusAllowsRenewal invitation.status && isNothing invitation.acceptedAt = [hsx|
        <form method="POST" action={RenewSupportVenueOnboardingInvitationAction invitation.id} class="d-flex gap-2">
            <label class="visually-hidden" for={"support-renew-onboarding-email-" <> tshow invitation.id}>Corrected owner email</label>
            <input
                id={"support-renew-onboarding-email-" <> tshow invitation.id}
                class="form-control form-control-sm"
                type="email"
                name="email"
                value={invitation.email}
                required="required"
            />
            <button class="btn btn-sm btn-outline-primary" type="submit">Renew</button>
        </form>
    |]
    | otherwise = [hsx|<span class="app-muted">—</span>|]

renderOnboardingInvitationDeliveryBadge :: VenueOnboardingInvitation -> Html
renderOnboardingInvitationDeliveryBadge invitation =
    renderInvitationDeliveryStatusBadge invitation.deliveryStatus

renderOnboardingInvitationDeliveryError :: VenueOnboardingInvitation -> Html
renderOnboardingInvitationDeliveryError invitation =
    case invitation.deliveryError of
        Just deliveryError | invitation.deliveryStatus == InvitationDeliveryStatusEnumFailed -> [hsx|
            <div class="small app-muted mt-1">{deliveryError}</div>
        |]
        _ -> mempty

renderOnboardingInvitationExpiry :: Maybe UTCTime -> Html
renderOnboardingInvitationExpiry maybeExpiresAt =
    case maybeExpiresAt of
        Nothing        -> [hsx|<span class="app-muted">Never</span>|]
        Just expiresAt -> [hsx|{renderDay expiresAt.utctDay}|]

renderDay :: Day -> Html
renderDay day = [hsx|{tshow day}|]

formatTimestamp :: UTCTime -> Text
formatTimestamp = formatUtcTimestamp

renderXeroLeaveBacklogPanel :: Html
renderXeroLeaveBacklogPanel =
    simpleAppPanel
        "Xero Leave Backlog"
        (Just "Download the annual and personal leave that part-time staff should have accrued on timesheets already submitted to Xero. Nothing is written to Xero or stored; a download can take up to a minute.")
        [hsx|
            <form method="POST" action={DownloadXeroLeaveBacklogAction} class="row g-3">
                <div class="col-12 col-md-4 col-lg-3">
                    <label class="form-label" for="support-leave-backlog-from">From</label>
                    <input id="support-leave-backlog-from" class="form-control" type="date" name="from" />
                </div>
                <div class="col-12 col-md-4 col-lg-3">
                    <label class="form-label" for="support-leave-backlog-to">To</label>
                    <input id="support-leave-backlog-to" class="form-control" type="date" name="to" />
                </div>
                <div class="col-12 col-md-4 col-lg-3 d-flex align-items-end">
                    <button class="btn btn-outline-primary w-100" type="submit">Download CSV</button>
                </div>
                <div class="col-12 form-text">
                    Uses the venue selected for support. Leave both dates blank for everything since the first submission.
                    Only part-time hours that Xero has processed are counted; every other row carries a flag explaining why.
                </div>
            </form>
        |]

-- | ADR 0012 ships dormant. This panel previews, then switches on, leave
-- accrual for the venue selected for support. Preview writes nothing.
renderXeroLeaveAccrualPanel :: LeaveAccrualPanel -> Html
renderXeroLeaveAccrualPanel panel =
    simpleAppPanel
        "Xero Leave Accrual"
        (Just "Switch one venue to ordinary-hours-plus-differences pay lines, which let Xero accrue part-time leave. Venues stay on the previous pay lines until switched on here.")
        [hsx|
            <div class="d-flex flex-column gap-3" data-support-leave-accrual="true">
                {body}
                {maybe mempty renderLeaveAccrualResult panel.leaveAccrualLastResult}
            </div>
        |]
  where
    body = case (panel.leaveAccrualVenue, panel.leaveAccrualActivation) of
        (Nothing, _) -> [hsx|<p class="mb-0 app-muted">Switch to a venue first.</p>|]
        (Just venue, Just activation) -> renderLeaveAccrualActive venue activation
        (Just venue, Nothing) -> renderLeaveAccrualDormant venue (isPreview panel.leaveAccrualLastResult)
    isPreview = \case
        Just (Right report) -> report.reportMode == PreviewLeaveAccrualActivation
        _ -> False

renderLeaveAccrualActive :: Venue -> XeroLeaveAccrualActivation -> Html
renderLeaveAccrualActive venue activation = [hsx|
    <div class="alert alert-success mb-0" role="status">
        <div class="fw-semibold">Leave accrual is on for {venue.name}.</div>
        <div class="small">
            Switched on {formatTimestamp activation.activatedAt}. Converted {tshow activation.convertedEntryCount} approved timesheets from {renderDay activation.conversionFromDate}; {tshow activation.failedEntryCount} could not be converted.
        </div>
    </div>
|]

renderLeaveAccrualDormant :: Venue -> Bool -> Html
renderLeaveAccrualDormant venue previewed = [hsx|
    <div class="d-flex flex-column gap-3">
        <p class="mb-0">
            <span class="fw-semibold">{venue.name}</span> is on the previous pay lines.
            Switching on converts approved timesheets from the start of this roster week, resets any unfinished Xero upload, and asks the owner to reconnect Xero if pay-template access is missing.
        </p>
        <form method="POST" action={PreviewXeroLeaveAccrualActivationAction}>
            <button class="btn btn-outline-primary" type="submit">Preview switch-on</button>
        </form>
        {if previewed then activateForm else mempty}
    </div>
|]
  where
    activateForm = [hsx|
        <form method="POST" action={ActivateXeroLeaveAccrualAction} class="row g-2 align-items-end">
            <div class="col-12 col-lg-8">
                <label class="form-label" for="support-leave-accrual-confirm">Type <span class="fw-semibold">{venue.name}</span> to switch on</label>
                <input id="support-leave-accrual-confirm" class="form-control" type="text" name="confirmVenueName" autocomplete="off" required="required" />
            </div>
            <div class="col-12 col-lg-4">
                <button class="btn btn-danger w-100" type="submit">Switch on leave accrual</button>
            </div>
        </form>
    |]

renderLeaveAccrualResult :: Either LeaveAccrualActivationError LeaveAccrualActivationReport -> Html
renderLeaveAccrualResult = \case
    Left activationError -> [hsx|<div class="alert alert-danger mb-0" role="alert">{leaveAccrualActivationErrorMessage activationError}</div>|]
    Right report -> [hsx|
        <section class="d-flex flex-column gap-2" data-support-leave-accrual-report={modeKey}>
            <div class={alertClass}>
                <div class="fw-semibold">{heading}</div>
                <div class="small">
                    From {renderDay report.reportConversionFromDate}: {tshow (length report.reportConversions)} timesheets {convertVerb}, {tshow (length report.reportFailures)} cannot be converted, {tshow (length changed)} change pay by more than 5 cents.
                    {tshow report.reportCancelledPreparations} unfinished Xero uploads {resetVerb}.
                    {if report.reportReconnectRequired then reconnectNote else ""}
                </div>
            </div>
            {renderChangedTotals changed}
            {renderConversionFailures report.reportFailures}
        </section>
    |]
      where
        preview = report.reportMode == PreviewLeaveAccrualActivation
        modeKey = if preview then "preview" else "applied" :: Text
        heading = if preview then "Preview only. Nothing has changed." else "Leave accrual is now on." :: Text
        alertClass = if preview then "alert alert-info mb-0" else "alert alert-success mb-0" :: Text
        convertVerb = if preview then "would convert" else "converted" :: Text
        resetVerb = if preview then "would be reset" else "were reset" :: Text
        reconnectNote =
            if preview
                then "The owner would need to reconnect Xero."
                else "The owner must reconnect Xero before uploading." :: Text
        changed = filter (\conversion -> abs (conversion.conversionNewTotal - conversion.conversionPriorTotal) > 5 / 100) report.reportConversions

renderChangedTotals :: [LeaveAccrualEntryConversion] -> Html
renderChangedTotals [] = mempty
renderChangedTotals conversions = [hsx|
    <div class="table-responsive">
        <table class="table table-sm mb-0">
            <caption class="caption-top">Pay changes over 5 cents</caption>
            <thead><tr><th>Staff</th><th>Day</th><th class="text-end">Before</th><th class="text-end">After</th></tr></thead>
            <tbody>{forEach conversions renderRow}</tbody>
        </table>
    </div>
|]
  where
    renderRow conversion = [hsx|
        <tr>
            <td>{conversion.conversionStaffName}</td>
            <td>{renderDay conversion.conversionWorkedOn}</td>
            <td class="text-end">{formatDollars conversion.conversionPriorTotal}</td>
            <td class="text-end">{formatDollars conversion.conversionNewTotal}</td>
        </tr>
    |]

renderConversionFailures :: [LeaveAccrualEntryFailure] -> Html
renderConversionFailures [] = mempty
renderConversionFailures failures = [hsx|
    <div class="table-responsive">
        <table class="table table-sm mb-0">
            <caption class="caption-top">Cannot be converted (they keep the previous pay lines; Upload timesheets retries them)</caption>
            <thead><tr><th>Staff</th><th>Day</th><th>Reason</th></tr></thead>
            <tbody>{forEach failures renderRow}</tbody>
        </table>
    </div>
|]
  where
    renderRow failure = [hsx|
        <tr>
            <td>{failure.failureStaffName}</td>
            <td>{renderDay failure.failureWorkedOn}</td>
            <td>{failure.failureReason}</td>
        </tr>
    |]

formatDollars :: Rational -> Text
formatDollars value =
    let cents = round (value * 100) :: Integer
        (dollars, remainder) = abs cents `quotRem` 100
        sign = if cents < 0 then "-" else ""
     in sign <> "$" <> tshow dollars <> "." <> (if remainder < 10 then "0" else "") <> tshow remainder
