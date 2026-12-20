module Web.Controller.Support where

import Application.Async.Queue (EnqueueAppJobResult (..),
                                fetchActiveAppJobByDedupeKey,
                                fetchLatestAppJobByKind)
import Application.EmailDelivery.Resend (requestOperationalEmailResend)
import Application.EmailDelivery.Support (fetchNotificationHealth)
import Application.FwcMapd.Job (enqueueFwcMapdRefreshJob,
                                fwcMapdRefreshJobDedupeKey,
                                fwcMapdRefreshJobKind)
import Application.Helper.FrontendContract.Surface.Support.Resource
import Application.Helper.FwcMapd (FwcMapdAdminData, fetchFwcMapdAdminData)
import Application.Helper.Htmx (requestAuditSourceChannel)
import Application.Helper.SurfaceResource (LiveMutationResult (liveMutationValue),
                                           liveMutationResult)
import Application.Helper.VenueInvitation (accountInvitationConflictMessage,
                                           activeVenueInvitationsForEmail,
                                           registeredInvitationAccountExists)
import Application.Helper.VenueOnboardingInvitation (venueOnboardingInvitationLifetime)
import Application.Helper.View (PageHelpTopicId (..), lookupPageHelpTopic)
import Application.InvitationDelivery.Enqueue (enqueueVenueOnboardingInvitationEmail)
import Application.LeaveAccrual.Backlog (BacklogReport (..), renderBacklogCsv)
import Application.LeaveAccrual.BacklogRun (backlogRunErrorMessage,
                                            runLeaveBacklogForVenue)
import Application.LeaveAccrual.BacklogSource (BacklogScope (..))
import Application.PublicHolidays.ActiveJob (activePublicHolidayJobKind)
import Application.PublicHolidays.Coverage (fetchPublicHolidayCoverage)
import qualified Application.PublicHolidays.Policy as PublicHolidayPolicy
import Application.VenueInvitation.Mutations (withVenueInvitationEmailLockInCurrentTransaction)
import Application.VenueOnboardingInvitation.Mutations (withVenueOnboardingInvitationRenewalLock)
import Application.Xero.LeaveAccrualActivation (LeaveAccrualActivationError,
                                                LeaveAccrualActivationMode (..),
                                                LeaveAccrualActivationReport,
                                                runLeaveAccrualActivation)
import Application.Xero.LeaveAccrualActivation.Status (fetchVenueLeaveAccrualActivation)
import Application.Xero.Timesheets.Diagnostic (XeroTimesheetDiagnosticError (..),
                                               fetchXeroTimesheetDiagnostic)
import Control.Monad (guard, void)
import Data.Char (isControl)
import Data.Coerce (coerce)
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import qualified Data.UUID as UUID
import Network.HTTP.Types.Header (hContentDisposition, hContentType)
import Network.HTTP.Types.Status (status200, status400)
import qualified Network.HTTP.Types.URI as URI
import Network.Wai (responseLBS)
import Text.Read (readMaybe)
import Web.Controller.Prelude
import Web.RosterWeeks.Paths (supportVenueSwitchReturnPath)
import Web.SurfaceInvalidation (withDurableLiveMutation)
import Web.View.Support.Index

data OnboardingRenewalResult
    = OnboardingRenewed VenueOnboardingInvitation
    | OnboardingRenewalUnavailable
    | OnboardingRenewalEmailConflict

instance Controller SupportController where
    beforeAction = bepisBeforeAction BepisSupportController do
        annotateTelemetryAction
        ensureIsUser
        ensureSupportAccess

    action currentAction@SupportAction = runBepis currentAction BepisPageAction do
        onboardingInvitations <- fetchVenueOnboardingInvitations
        passkeys <- fetchCurrentUserPasskeys
        canAddPasskey <- supportCanAddPasskey passkeys
        now <- getCurrentTime
        (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
        publicHolidaySection <- fetchPublicHolidaySectionData
        notificationHealth <- fetchNotificationHealth
        let onboardingInvitation = buildSupportVenueOnboardingInvitationForm
        let xeroDiagnosticSubmissionId = ""
        let xeroTimesheetDiagnostic = Nothing
        let xeroTimesheetDiagnosticError = Nothing
        leaveAccrualPanel <- fetchLeaveAccrualPanel Nothing
        render IndexView { .. }

    -- ADR 0012 activation. Preview and activation run the same transaction;
    -- preview rolls it back. Both are scoped to the venue selected for
    -- support and need a fresh passkey.
    action currentAction@PreviewXeroLeaveAccrualActivationAction = runBepis currentAction BepisMutationAction do
        ensureCurrentVenue
        ensureFreshPasskeyReady
        result <- runLeaveAccrualActivation PreviewLeaveAccrualActivation currentUser.id currentVenue.id requestAuditSourceChannel
        renderSupportIndexWithLeaveAccrual (Just result)

    action currentAction@ActivateXeroLeaveAccrualAction = runBepis currentAction BepisMutationAction do
        ensureCurrentVenue
        ensureFreshPasskeyReady
        if paramOrDefault @Text "" "confirmVenueName" /= currentVenue.name
            then do
                setErrorMessage "Type the venue name exactly to switch on leave accrual."
                redirectTo SupportAction
            else do
                result <- runLeaveAccrualActivation ApplyLeaveAccrualActivation currentUser.id currentVenue.id requestAuditSourceChannel
                renderSupportIndexWithLeaveAccrual (Just result)

    action currentAction@RunXeroTimesheetDiagnosticAction = runBepis currentAction BepisMutationAction do
        ensureCurrentVenue
        ensureFreshPasskeyReady
        onboardingInvitations <- fetchVenueOnboardingInvitations
        passkeys <- fetchCurrentUserPasskeys
        canAddPasskey <- supportCanAddPasskey passkeys
        now <- getCurrentTime
        (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
        publicHolidaySection <- fetchPublicHolidaySectionData
        notificationHealth <- fetchNotificationHealth
        let onboardingInvitation = buildSupportVenueOnboardingInvitationForm
        let xeroDiagnosticSubmissionId = Text.strip (paramOrDefault @Text "" "submissionId")
        let maybeSubmissionUuid
                | Text.null xeroDiagnosticSubmissionId || Text.length xeroDiagnosticSubmissionId > 64 = Nothing
                | otherwise = parseUUIDText xeroDiagnosticSubmissionId
        (xeroTimesheetDiagnostic, xeroTimesheetDiagnosticError) <-
            case maybeSubmissionUuid of
                Nothing -> pure (Nothing, Just "Enter a valid Bepis Xero submission ID.")
                Just submissionUuid -> do
                    maybeSubmission <-
                        query @XeroTimesheetSubmission
                            |> filterWhere (#id, Id submissionUuid)
                            |> filterWhere (#venueId, unpackId currentVenue.id)
                            |> fetchOneOrNothing
                    case maybeSubmission of
                        Nothing -> pure (Nothing, Just "No Xero submission was found for the current support venue.")
                        Just submission -> do
                            maybeConnection <-
                                query @XeroConnection
                                    |> filterWhere (#id, Id submission.xeroConnectionId)
                                    |> filterWhere (#venueId, unpackId currentVenue.id)
                                    |> fetchOneOrNothing
                            case maybeConnection of
                                Nothing -> pure (Nothing, Just "The submission's Xero connection is unavailable for this venue.")
                                Just connection ->
                                    fetchXeroTimesheetDiagnostic submission connection >>= \case
                                        Left diagnosticError -> pure (Nothing, Just (xeroTimesheetDiagnosticErrorMessage diagnosticError))
                                        Right diagnostic -> pure (Just diagnostic, Nothing)
        leaveAccrualPanel <- fetchLeaveAccrualPanel Nothing
        render IndexView { .. }

    -- Read-only diagnostic: leave that part-time staff should have accrued on
    -- timesheets already submitted to Xero. Generated and streamed, never stored.
    action currentAction@DownloadXeroLeaveBacklogAction = runBepis currentAction BepisExportAction do
        ensureCurrentVenue
        ensureFreshPasskeyReady
        let fromText = Text.strip (paramOrDefault @Text "" "from")
            toText = Text.strip (paramOrDefault @Text "" "to")
            staffText = Text.strip (paramOrDefault @Text "" "staffId")
            parseOptionalDay value
                | Text.null value = Right Nothing
                | otherwise = maybe (Left ()) (Right . Just) (parseTimeM True defaultTimeLocale "%F" (Text.unpack value) :: Maybe Day)
            parseOptionalStaff value
                | Text.null value = Right Nothing
                | Text.length value > 64 = Left ()
                | otherwise = maybe (Left ()) (Right . Just . Id) (parseUUIDText value)
        case (parseOptionalDay fromText, parseOptionalDay toText, parseOptionalStaff staffText) of
            (Right fromDay, Right toDay, Right staffId) -> do
                let scope =
                        BacklogScope
                            { scopeVenueId = currentVenue.id
                            , scopeStaffId = staffId
                            , scopeFromDate = fromDay
                            , scopeToDate = toDay
                            }
                runLeaveBacklogForVenue scope >>= \case
                    Left runError -> respondAndExit $ responseLBS status200 [(hContentType, "text/plain; charset=utf-8")] (cs (backlogRunErrorMessage runError))
                    Right report -> do
                        today <- utctDay <$> getCurrentTime
                        let fileName = "xero-leave-backlog-" <> tshow today <> ".csv"
                        respondAndExit $
                            responseLBS
                                status200
                                [ (hContentType, "text/csv; charset=utf-8")
                                , (hContentDisposition, cs ("attachment; filename=\"" <> fileName <> "\""))
                                , ("Cache-Control", "no-store")
                                ]
                                (cs (renderBacklogCsv (reportRows report)))
            _ -> respondAndExit $ responseLBS status400 [(hContentType, "text/plain; charset=utf-8")] "Dates must be YYYY-MM-DD and the staff ID a valid ID."

    action currentAction@ShowFwcMapdAwardRatesSectionAction = runBepis currentAction BepisPageAction do
        (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
        respondHtml (renderAwardRatesSection fwcMapdAdminData latestFwcMapdRefreshJob activeFwcMapdRefreshJob)

    action currentAction@ShowPublicHolidaysSectionAction = runBepis currentAction BepisPageAction do
        publicHolidaySection <- fetchPublicHolidaySectionData
        respondHtml (renderPublicHolidaysSection publicHolidaySection)

    action currentAction@CreateSupportVenueOnboardingInvitationAction = runBepis currentAction BepisMutationAction do
        onboardingInvitations <- fetchVenueOnboardingInvitations
        passkeys <- fetchCurrentUserPasskeys
        canAddPasskey <- supportCanAddPasskey passkeys
        (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
        publicHolidaySection <- fetchPublicHolidaySectionData
        notificationHealth <- fetchNotificationHealth
        now <- getCurrentTime
        let xeroDiagnosticSubmissionId = ""
        let xeroTimesheetDiagnostic = Nothing
        let xeroTimesheetDiagnosticError = Nothing
        leaveAccrualPanel <- fetchLeaveAccrualPanel Nothing
        let onboardingInvitation = buildSupportVenueOnboardingInvitationForm |> fill @'["email"] |> normalizeTextField #email |> modify #email Text.toLower
        onboardingInvitation
            |> validateField #email nonEmpty
            |> validateField #email isEmail
            |> ifValid \case
                Left onboardingInvitation -> render IndexView { .. }
                Right onboardingInvitation -> do
                    creation <- withTransaction $
                        withVenueInvitationEmailLockInCurrentTransaction onboardingInvitation.email do
                            createdAt <- getCurrentTime
                            accountExists <- registeredInvitationAccountExists onboardingInvitation.email
                            activeVenueInvitations <- activeVenueInvitationsForEmail createdAt onboardingInvitation.email
                            if accountExists || not (null activeVenueInvitations)
                                then pure (Left accountInvitationConflictMessage)
                                else do
                                    revokePendingVenueOnboardingInvitations onboardingInvitation.email Nothing createdAt
                                    createdInvitation <- onboardingInvitation
                                        |> set #invitedByUserId (Just (unpackId currentUser.id))
                                        |> set #status (InvitationStatusEnumPending)
                                        |> set #deliveryStatus (Queued)
                                        |> set #expiresAt (Just (addUTCTime venueOnboardingInvitationLifetime createdAt))
                                        |> createRecord
                                    void (enqueueVenueOnboardingInvitationEmail (Just currentUser.id) createdInvitation)
                                    pure (Right createdInvitation)
                    case creation of
                        Left conflictMessage -> do
                            let onboardingInvitationWithConflict = onboardingInvitation
                                    |> validateField #email (const (Failure conflictMessage))
                            render IndexView { onboardingInvitation = onboardingInvitationWithConflict, .. }
                        Right invitation -> do
                            setSuccessMessage ("Venue owner invitation queued for " <> invitation.email <> " and should arrive shortly")
                            redirectTo SupportAction

    action currentAction@RenewSupportVenueOnboardingInvitationAction { onboardingInvitationId } = runBepis currentAction BepisMutationAction do
        invitationForDefaultEmail <- query @VenueOnboardingInvitation
            |> filterWhere (#id, onboardingInvitationId)
            |> fetchOneOrNothing
        let submittedEmail = paramOrNothing @Text "email"
        let replacementForm =
                buildSupportVenueOnboardingInvitationForm
                    |> set #email (fromMaybe (maybe "" (.email) invitationForDefaultEmail) submittedEmail)
                    |> normalizeTextField #email
                    |> modify #email Text.toLower
                    |> validateField #email nonEmpty
                    |> validateField #email (boundedText 254)
                    |> validateField #email isEmail
        case replacementForm.meta.annotations of
            [] -> do
                maybeRenewalResult <- withVenueOnboardingInvitationRenewalLock (unpackId onboardingInvitationId) replacementForm.email do
                    invitationOrNothing <- query @VenueOnboardingInvitation
                        |> filterWhere (#id, onboardingInvitationId)
                        |> filterWhere (#status, InvitationStatusEnumPending)
                        |> filterWhere (#acceptedAt, Nothing)
                        |> fetchOneOrNothing
                    case invitationOrNothing of
                        Nothing -> pure OnboardingRenewalUnavailable
                        Just invitationToReplace -> do
                            renewedAt <- getCurrentTime
                            accountExists <- registeredInvitationAccountExists replacementForm.email
                            activeVenueInvitations <- activeVenueInvitationsForEmail renewedAt replacementForm.email
                            if accountExists || not (null activeVenueInvitations)
                                then pure OnboardingRenewalEmailConflict
                                else do
                                    revokePendingVenueOnboardingInvitations replacementForm.email (Just invitationToReplace.id) renewedAt
                                    void $
                                        invitationToReplace
                                            |> set #status (Revoked)
                                            |> set #updatedAt renewedAt
                                            |> updateRecord
                                    replacement <- replacementForm
                                        |> set #invitedByUserId (Just (unpackId currentUser.id))
                                        |> set #expiresAt (Just (addUTCTime venueOnboardingInvitationLifetime renewedAt))
                                        |> createRecord
                                    void (enqueueVenueOnboardingInvitationEmail (Just currentUser.id) replacement)
                                    pure (OnboardingRenewed replacement)
                case fromMaybe OnboardingRenewalUnavailable maybeRenewalResult of
                    OnboardingRenewed replacement ->
                        setSuccessMessage ("Renewed venue owner invitation queued for " <> replacement.email <> " and should arrive shortly")
                    OnboardingRenewalUnavailable ->
                        setErrorMessage "Only pending, unaccepted owner invitations can be renewed."
                    OnboardingRenewalEmailConflict ->
                        setErrorMessage accountInvitationConflictMessage
            _ ->
                setErrorMessage "Enter a valid owner email address."
        redirectTo SupportAction

    action currentAction@CreateFwcMapdRefreshJobAction = runBepis currentAction BepisMutationAction do
        enqueueResult <- liveMutationValue <$> withDurableLiveMutation "support.award_rates.enqueue" do
            result <- enqueueFwcMapdRefreshJob (Just (unpackId currentUser.id))
            pure (liveMutationResult result [supportAwardRatesResource])
        case enqueueResult of
            EnqueuedAppJob _ ->
                setSuccessMessage "Award rate refresh queued."
            ExistingActiveAppJob _ ->
                setSuccessMessage "Award rate refresh is already queued or running."
        respondToAwardRatesRefresh

    action currentAction@CreateSupportEmailResendAction { emailDeliveryJobId } = runBepis currentAction BepisMutationAction do
        ensureFreshPasskeyReady
        let reason = Text.strip (paramOrDefault @Text "" "reason")
        original <-
            query @AppJob
                |> filterWhere (#id, emailDeliveryJobId)
                |> filterWhere (#jobKind, "email_delivery" :: Text)
                |> fetchOneOrNothing
        result <- case original of
            Nothing -> pure Nothing
            Just appJob -> requestOperationalEmailResend currentUser appJob reason
        case result of
            Just _ -> setSuccessMessage "Operational notification resend queued with audit provenance."
            Nothing -> setErrorMessage "This notification is not eligible for an explicit resend."
        redirectTo SupportAction

    action currentAction@StartSupportImpersonationAction = runBepis currentAction BepisMutationAction do
        ensureCurrentVenue
        let nextPath = paramOrNothing @Text "next"
        ensureFreshPasskeyReadyFor (safeSupportReturnPathOrRoster nextPath)
        case paramOrNothing @Text "userId" >>= parseUUIDText of
            Nothing -> renderAccessDenied
            Just userId ->
                enterCurrentVenueImpersonation (Id userId) >>= \case
                    Nothing -> renderAccessDenied
                    Just impersonationContext -> do
                        setSuccessMessage "Support impersonation started."
                        destination <- authorizedSupportReturnPath impersonationContext nextPath
                        redirectAfterImpersonationTransition destination

    action currentAction@ExitSupportImpersonationAction = runBepis currentAction BepisMutationAction do
        let nextPath = paramOrNothing @Text "next"
        void (exitCurrentImpersonation "manual_exit")
        setSuccessMessage "Returned to Super admin mode."
        destination <- founderSupportReturnPath nextPath
        redirectAfterImpersonationTransition destination

    action currentAction@SwitchSupportImpersonationAction = runBepis currentAction BepisMutationAction do
        let selectedUserId = Text.strip (paramOrDefault @Text "" "userId")
        let nextPath = paramOrNothing @Text "next"
        if Text.null selectedUserId
            then do
                void (exitCurrentImpersonation "selector_exit")
                setSuccessMessage "Returned to Super admin mode."
                destination <- founderSupportReturnPath nextPath
                redirectAfterImpersonationTransition destination
            else do
                ensureCurrentVenue
                ensureFreshPasskeyReadyFor (safeSupportReturnPathOrRoster nextPath)
                case parseUUIDText selectedUserId of
                    Nothing -> renderAccessDenied
                    Just userId ->
                        enterCurrentVenueImpersonation (Id userId) >>= \case
                            Nothing -> renderAccessDenied
                            Just impersonationContext -> do
                                setSuccessMessage "Support impersonation started."
                                destination <- authorizedSupportReturnPath impersonationContext nextPath
                                redirectAfterImpersonationTransition destination

    action currentAction@SwitchSupportVenueAction = runBepis currentAction BepisPageAction do
        void (exitCurrentImpersonation "venue_switch")
        let venueId = (coerce (param @UUID "venueId") :: Id Venue)
        let nextPath = fromMaybe (pathTo SupportAction) (paramOrNothing @Text "next")
        venue <- query @Venue
            |> filterWhere (#id, venueId)
            |> filterWhere (#status, Active)
            |> fetchOneOrNothing

        case venue of
            Nothing -> do
                setErrorMessage "Choose an active venue."
                redirectTo SupportAction
            Just currentVenue -> do
                setSession currentVenueSessionKey currentVenue.id
                setSuccessMessage ("Support venue switched to " <> currentVenue.name)
                if isSafeSupportVenueReturnPath nextPath
                    then redirectToPath (supportVenueSwitchReturnPath nextPath)
                    else redirectTo SupportAction

xeroTimesheetDiagnosticErrorMessage :: XeroTimesheetDiagnosticError -> Text
xeroTimesheetDiagnosticErrorMessage = \case
    DiagnosticMissingTimesheetReference -> "The selected submission has no stored Xero timesheet reference."
    DiagnosticXeroConfigurationUnavailable -> "Xero configuration is unavailable."
    DiagnosticXeroConnectionUnavailable -> "The Xero connection could not be refreshed. Reconnect Xero and try again."
    DiagnosticXeroTimesheetUnavailable -> "Xero could not return the selected timesheet."
    DiagnosticXeroTimesheetScopeMismatch -> "Xero returned a timesheet outside the selected submission scope."

buildSupportVenueOnboardingInvitationForm :: VenueOnboardingInvitation
buildSupportVenueOnboardingInvitationForm =
    newRecord @VenueOnboardingInvitation
        |> set #status (InvitationStatusEnumPending)
        |> set #deliveryStatus (Queued)

fetchVenueOnboardingInvitations :: (?modelContext :: ModelContext) => IO [VenueOnboardingInvitation]
fetchVenueOnboardingInvitations =
    query @VenueOnboardingInvitation
        |> orderByDesc #createdAt
        |> fetch

revokePendingVenueOnboardingInvitations ::
    (?modelContext :: ModelContext) =>
    Text ->
    Maybe (Id VenueOnboardingInvitation) ->
    UTCTime ->
    IO ()
revokePendingVenueOnboardingInvitations email excludedInvitationId revokedAt = do
    pendingInvitations <- query @VenueOnboardingInvitation
        |> filterWhereCaseInsensitive (#email, email)
        |> filterWhere (#status, InvitationStatusEnumPending)
        |> filterWhere (#acceptedAt, Nothing)
        |> fetch
    forM_ pendingInvitations \invitation ->
        when (Just invitation.id /= excludedInvitationId) do
            invitation
                |> set #status (Revoked)
                |> set #updatedAt revokedAt
                |> updateRecordDiscardResult

fetchFwcMapdAwardRatesSectionData ::
    (?modelContext :: ModelContext) =>
    IO (FwcMapdAdminData, Maybe AppJob, Maybe AppJob)
fetchFwcMapdAwardRatesSectionData = do
    fwcMapdAdminData <- fetchFwcMapdAdminData
    latestFwcMapdRefreshJob <- fetchLatestAppJobByKind fwcMapdRefreshJobKind
    activeFwcMapdRefreshJob <- fetchActiveAppJobByDedupeKey fwcMapdRefreshJobDedupeKey
    pure (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob)

fetchPublicHolidaySectionData :: (?modelContext :: ModelContext) => IO PublicHolidaySection
fetchPublicHolidaySectionData = do
    publicHolidayCoverage <- fetchPublicHolidayCoverage
    latestPublicHolidayImportJob <- fetchLatestAppJobByKind activePublicHolidayJobKind
    latestAcceptedPublicHolidayImport <-
        query @PublicHolidayImportBatch
            |> filterWhere (#jurisdiction, PublicHolidayPolicy.publicHolidayJurisdiction)
            |> filterWhere (#source, "datavic_v2" :: Text)
            |> orderByDesc #acceptedAt
            |> fetchOneOrNothing
    pure PublicHolidaySection { .. }

-- | The leave accrual panel needs a venue selected for support; without one
-- it explains how to choose a venue.
fetchLeaveAccrualPanel ::
    (?context :: ControllerContext, ?modelContext :: ModelContext) =>
    Maybe (Either LeaveAccrualActivationError LeaveAccrualActivationReport) ->
    IO LeaveAccrualPanel
fetchLeaveAccrualPanel lastResult =
    case currentVenueOrNothing of
        Nothing -> pure LeaveAccrualPanel { leaveAccrualVenue = Nothing, leaveAccrualActivation = Nothing, leaveAccrualLastResult = Nothing }
        Just venue -> do
            activation <- fetchVenueLeaveAccrualActivation (unpackId venue.id)
            pure LeaveAccrualPanel { leaveAccrualVenue = Just venue, leaveAccrualActivation = activation, leaveAccrualLastResult = lastResult }

renderSupportIndexWithLeaveAccrual ::
    (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) =>
    Maybe (Either LeaveAccrualActivationError LeaveAccrualActivationReport) ->
    IO ResponseReceived
renderSupportIndexWithLeaveAccrual lastResult = do
    onboardingInvitations <- fetchVenueOnboardingInvitations
    passkeys <- fetchCurrentUserPasskeys
    canAddPasskey <- supportCanAddPasskey passkeys
    now <- getCurrentTime
    (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
    publicHolidaySection <- fetchPublicHolidaySectionData
    notificationHealth <- fetchNotificationHealth
    leaveAccrualPanel <- fetchLeaveAccrualPanel lastResult
    let onboardingInvitation = buildSupportVenueOnboardingInvitationForm
        xeroDiagnosticSubmissionId = ""
        xeroTimesheetDiagnostic = Nothing
        xeroTimesheetDiagnosticError = Nothing
    render IndexView { .. }

supportCanAddPasskey :: (?context :: ControllerContext) => [Passkey] -> IO Bool
supportCanAddPasskey passkeys
    | currentUserIsImpersonating = pure False
    | otherwise = do
        maySkip <- currentUserMaySkipPasskeyVerification
        recoveryVerified <- isCurrentUserPasskeyRecoveryVerified
        pure (maySkip || null passkeys || recoveryVerified)

respondToAwardRatesRefresh :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request, ?respond :: Respond) => IO ResponseReceived
respondToAwardRatesRefresh =
    if isHtmxRequest
        then do
            (fwcMapdAdminData, latestFwcMapdRefreshJob, activeFwcMapdRefreshJob) <- fetchFwcMapdAwardRatesSectionData
            respondHtml (renderAwardRatesSection fwcMapdAdminData latestFwcMapdRefreshJob activeFwcMapdRefreshJob)
        else redirectTo SupportAction

isSafeSupportVenueReturnPath :: Text -> Bool
isSafeSupportVenueReturnPath candidate =
    Text.isPrefixOf "/" candidate
    && not (Text.isPrefixOf "//" candidate)
    && not (Text.isInfixOf "://" candidate)
    && Text.all (\character -> not (isControl character) && character /= '\\') candidate

safeSupportReturnPathOrRoster :: Maybe Text -> Text
safeSupportReturnPathOrRoster candidate =
    fromMaybe (pathTo RosterWeeksAction) do
        safePath <- candidate >>= safePasskeyReturnPath
        guard (isJust (supportReturnAuthority safePath))
        pure safePath

founderSupportReturnPath :: (?context :: ControllerContext, ?request :: Request) => Maybe Text -> IO Text
founderSupportReturnPath candidate =
    case candidate >>= safePasskeyReturnPath of
        Just safePath | isJust (supportReturnAuthority safePath) -> do
            clearImpersonationReturnFallback
            pure safePath
        _ -> do
            when (isJust candidate) markImpersonationReturnFallback
            pure (pathTo RosterWeeksAction)

authorizedSupportReturnPath :: (?context :: ControllerContext, ?request :: Request) => ImpersonationRequestContext -> Maybe Text -> IO Text
authorizedSupportReturnPath impersonationContext candidate =
    case candidate >>= safePasskeyReturnPath of
        Just safePath | effectiveUserCanReturnTo impersonationContext safePath -> do
            clearImpersonationReturnFallback
            pure safePath
        _ -> do
            when (isJust candidate) markImpersonationReturnFallback
            pure (pathTo RosterWeeksAction)

data SupportReturnAuthority
    = SupportReturnProfile
    | SupportReturnVenueUser
    | SupportReturnStaff
    | SupportReturnManager
    | SupportReturnAdmin
    | SupportReturnOwner
    | SupportReturnFounder

effectiveUserCanReturnTo :: ImpersonationRequestContext -> Text -> Bool
effectiveUserCanReturnTo impersonationContext candidate =
    case supportReturnAuthority candidate of
        Just SupportReturnProfile -> True
        Just SupportReturnVenueUser -> profileCompleted
        Just SupportReturnStaff -> profileCompleted
        Just SupportReturnManager -> profileCompleted && hasRequiredRole Manager
        Just SupportReturnAdmin -> profileCompleted && hasRequiredRole VenueAdmin
        Just SupportReturnOwner -> profileCompleted && hasRequiredRole VenueOwner
        Just SupportReturnFounder -> False
        Nothing -> False
  where
    profileCompleted = maybe False requiredProfileFieldsCompleted impersonationContext.impersonationStaff
    hasRequiredRole = hasVenueRole impersonationContext.impersonationVenueRole

supportReturnAuthority :: Text -> Maybe SupportReturnAuthority
supportReturnAuthority candidate
    | returnPathIs "/Support" && queryAllows ["section"] = Just SupportReturnFounder
    | returnPathIs "/Billing"
        && queryAllows ["checkout", "attempt_id", "session_id"]
        && returnQueryOptionalValueIsValid candidate "checkout" (== "success")
        && returnQueryOptionalValueIsValid candidate "attempt_id" (isJust . UUID.fromText)
        && returnQueryOptionalValueIsValid candidate "session_id" (not . Text.null) = Just SupportReturnOwner
    | returnPathIs "/BillingSuccess"
        && queryAllows ["attempt_id", "session_id"]
        && returnQueryHasUUID "attempt_id"
        && returnQueryHasNonEmpty "session_id" = Just SupportReturnOwner
    | returnPathIs "/BillingCancel"
        && queryAllows ["attempt_id"]
        && returnQueryHasUUID "attempt_id" = Just SupportReturnOwner
    | returnPathIs "/Xero" && queryAllows [] = Just SupportReturnOwner
    | returnPathIs "/Admin"
        && queryAllows ["anchorDate", "rosterGroupId", "showExports"]
        && returnQueryOptionalDayIsValid candidate "anchorDate"
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupId" = Just SupportReturnAdmin
    | returnPathIs "/ExportJobs" && queryAllows [] = Just SupportReturnAdmin
    | returnPathIs "/NewStaff"
        && queryAllows ["anchorDate", "rosterGroupId"]
        && returnQueryOptionalDayIsValid candidate "anchorDate"
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupId" = Just SupportReturnManager
    | returnPathIs "/EditStaff"
        && queryAllows ["staffId", "anchorDate", "rosterGroupId", "section"]
        && returnQueryHasUUID "staffId"
        && returnQueryOptionalDayIsValid candidate "anchorDate"
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupId" = Just SupportReturnManager
    | returnPathIs "/EditProfile" && queryAllows ["section"] && returnQueryHas "section" "security" = Just SupportReturnFounder
    | returnPathIs "/EditProfile" && queryAllows ["section"] = Just SupportReturnProfile
    | returnPathIs "/Feedback" && queryAllows [] = Just SupportReturnProfile
    | returnPathIs "/NewFeedback" && queryAllows [] = Just SupportReturnProfile
    | returnPathIs "/ShowPageHelp"
        && queryAllows ["topic"]
        && maybe False (isJust . lookupPageHelpTopic . PageHelpTopicId) (returnQueryValue candidate "topic") = Just SupportReturnProfile
    | returnPathIs "/Timesheets" && queryAllows [] = Just SupportReturnStaff
    | returnPathIs "/ShowTimesheetWindow"
        && queryAllows ["anchorDate", "staffFilterId", "rosterGroupFilterId"]
        && returnQueryHasDay "anchorDate"
        && returnQueryOptionalUUIDIsValid candidate "staffFilterId"
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupFilterId" = Just SupportReturnStaff
    | returnPathIs "/LeaveRequests"
        && queryAllows ["archivePage", "openSection", "section", "weekOffset"]
        && returnQueryOptionalValueIsValid candidate "archivePage" validPositiveInt
        && returnQueryOptionalValueIsValid candidate "weekOffset" validInt
        && returnQueryOptionalValueIsValid candidate "openSection" (== "archive")
        && returnQueryOptionalValueIsValid candidate "section" (`elem` ["pending", "approved", "denied", "archive"]) = Just SupportReturnManager
    | returnPathIs "/NewLeaveRequest" && queryAllows [] = Just SupportReturnStaff
    | returnPathIs "/RosterWeeks"
        && queryAllows ["rosterGroupId", "rosterView", "dayDate"]
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupId"
        && validRosterViewQuery candidate = Just SupportReturnVenueUser
    | returnPathIs "/ShowRosterWindow"
        && queryAllows ["anchorDate", "rosterGroupId", "rosterView", "dayDate"]
        && returnQueryHasDay "anchorDate"
        && returnQueryOptionalUUIDIsValid candidate "rosterGroupId"
        && returnQueryOptionalDayIsValid candidate "dayDate"
        && validRosterViewQuery candidate = Just SupportReturnVenueUser
    | otherwise = Nothing
  where
    candidatePath = Text.takeWhile (/= '?') candidate
    returnPathIs expected = candidatePath == expected
    queryAllows = returnQueryAllows candidate
    returnQueryHas name value = returnQueryValue candidate name == Just value
    returnQueryHasUUID name = maybe False (isJust . UUID.fromText) (returnQueryValue candidate name)
    returnQueryHasNonEmpty name = maybe False (not . Text.null) (returnQueryValue candidate name)
    returnQueryHasDay name = maybe False validIsoDay (returnQueryValue candidate name)

returnQueryValue :: Text -> Text -> Maybe Text
returnQueryValue candidate name =
    join (lookup name (returnQuery candidate))

returnQueryAllows :: Text -> [Text] -> Bool
returnQueryAllows candidate allowedNames =
    all (`elem` allowedNames) names
        && all (isJust . snd) parsedQuery
        && length names == length (nub names)
  where
    parsedQuery = returnQuery candidate
    names = map fst parsedQuery

returnQueryOptionalUUIDIsValid :: Text -> Text -> Bool
returnQueryOptionalUUIDIsValid candidate name =
    returnQueryOptionalValueIsValid candidate name (isJust . UUID.fromText)

returnQueryOptionalDayIsValid :: Text -> Text -> Bool
returnQueryOptionalDayIsValid candidate name =
    returnQueryOptionalValueIsValid candidate name validIsoDay

returnQueryOptionalValueIsValid :: Text -> Text -> (Text -> Bool) -> Bool
returnQueryOptionalValueIsValid candidate name validValue =
    case lookup name (returnQuery candidate) of
        Nothing           -> True
        Just (Just value) -> validValue value
        Just Nothing      -> False

returnQuery :: Text -> URI.QueryText
returnQuery candidate =
    URI.parseQueryText (TextEncoding.encodeUtf8 queryText)
  where
    queryText = Text.takeWhile (/= '#') (Text.drop 1 (snd (Text.breakOn "?" candidate)))

validIsoDay :: Text -> Bool
validIsoDay value =
    isJust (parseTimeM True defaultTimeLocale "%F" (Text.unpack value) :: Maybe Day)

validRosterViewQuery :: Text -> Bool
validRosterViewQuery candidate =
    case returnQueryValue candidate "rosterView" of
        Nothing -> isNothing (returnQueryValue candidate "dayDate")
        Just "timeline" -> maybe False validIsoDay (returnQueryValue candidate "dayDate")
        Just _ -> False

validPositiveInt :: Text -> Bool
validPositiveInt value =
    maybe False (> (0 :: Int)) (readMaybe (Text.unpack value))

validInt :: Text -> Bool
validInt value =
    isJust (readMaybe (Text.unpack value) :: Maybe Int)

redirectAfterImpersonationTransition :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => Text -> IO ResponseReceived
redirectAfterImpersonationTransition destination
    | isHtmxRequest = do
        setHeader ("HX-Redirect", cs destination)
        renderPlain ""
    | otherwise = redirectToPath destination
