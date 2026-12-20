module Web.Controller.Admin where

import Data.Either (fromRight)
import Application.Helper.Audit
import Application.Helper.Export
import qualified Application.Helper.FrontendContract.Surface.Admin as Surface
import qualified Application.Helper.FrontendContract.Surface.Admin.Action as AdminAction
import Application.Helper.FrontendContract.Surface.Admin.Live (adminExportsLiveScope,
                                                               adminShiftTypesLiveScope)
import Application.Helper.FrontendContract.Surface.Admin.Resource (adminInvitesResource,
                                                                   xeroConnectionResource)
import Application.Helper.FrontendContract.Surface.Billing.Resource (billingResource)
import Application.Helper.FrontendContract.Surface.LeaveRequests.Resource (pendingLeaveRequestsResource)
import Application.Helper.FrontendContract.Surface.Request (SurfaceRequestFieldError,
                                                            surfaceRequestFieldErrorsMessage)
import Application.Helper.FrontendContract.Surface.Roster.Resource (rosterWeekResource)
import Application.Helper.FrontendContract.Surface.Timesheets.Resource (timesheetWeekResource)
import Application.Helper.FrontendContract.Surface.Values
import Application.Helper.InvitationStatus (invitationStatusAllowsRenewal)
import Application.Helper.LiveUpdate (setActorLiveResourcesRefresh)
import Application.Helper.PasskeySetupTokens
import Application.Helper.PasswordResetTokens
import Application.Helper.Profiling
import Application.Helper.RosterGroups
import Application.Helper.SurfaceResource
import Application.Helper.Url (appendQueryParams)
import Application.StaffDefaults (staffAwardRateIsAvailable)
import qualified Application.RecipientGroups as RecipientGroups
import Control.Monad (void)
import qualified Data.Aeson as Aeson
import qualified Data.Text as Text
import qualified Web.Admin.FrontendSurface as AdminSurface
import Web.Admin.Mutations
import Web.Controller.Admin.Support
import qualified Web.Controller.Admin.Xero.Selection as XeroSelection
import Web.Controller.Admin.Xero
import Web.Controller.Admin.Xero.Responses
import Application.PayrollReports.Selection (isCompletedPayrollReportWeek)
import Application.PayrollReports.Settings (fetchEnabledPayrollReportSettings)
import Web.Controller.Prelude
import Web.Staff.Mutations (renewTrialStaffInvitationMutation)
import Web.SurfaceInvalidation (withDurableLiveMutation)
import Web.View.Admin.Exports
import Web.View.Admin.Index
import Web.View.Admin.Invites
import Web.View.Admin.RosterGroups
import Web.View.Admin.ShiftTypes
import Web.View.Admin.VenueSettings
import Web.View.Admin.Xero

respondToProfileLiveInvalidation ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    Text ->
    [SurfaceResourceValue] ->
    IO ResponseReceived
respondToProfileLiveInvalidation label resources = do
    profilingEnabled <- liftIO isRequestProfilingEnabled
    redirectPermissionDeniedUnless profilingEnabled "Live profiling endpoints are only available while profiling is enabled."
    _ <- withDurableLiveMutation ("profile.live." <> label) $
        pure (liveMutationResult () resources)
    respondHtml "ok"

respondToVenueSettingsMutation ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    IO ResponseReceived
respondToVenueSettingsMutation =
    if isHtmxRequest
        then do
            setHeader ("HX-Reswap", "none")
            venueConfig <- fetchVenueConfig
            awardLevels <- fetchActiveAwardLevels
            awardLevelBaseRates <- fetchCurrentAwardLevelBaseRates
            respondHtml (renderVenueSettingsSectionFragmentWithSwap (Just "outerHTML") venueConfig awardLevels awardLevelBaseRates)
        else redirectToAdminFor (paramOrNothing "rosterGroupId")

respondToRosterWindowStartDayMutation ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    IO ResponseReceived
respondToRosterWindowStartDayMutation =
    if isHtmxRequest
        then fetchVenueConfig >>= respondHtml . renderRosterWindowStartDaySettingFragment
        else redirectToAdminFor (paramOrNothing "rosterGroupId")

reportSurfaceRequestErrors ::
    (?context :: ControllerContext, ?request :: Request) =>
    [SurfaceRequestFieldError] ->
    IO ()
reportSurfaceRequestErrors errors =
    setErrorMessage ("Check the submitted fields: " <> surfaceRequestFieldErrorsMessage errors)

respondToShiftTypesSectionMutationWithXeroRefresh ::
    (?respond :: Respond, ?context :: ControllerContext, ?request :: Request) =>
    LiveMutationResult value ->
    IO ResponseReceived
respondToShiftTypesSectionMutationWithXeroRefresh mutationResult =
    if isHtmxRequest
        then do
            setHeader ("HX-Reswap", "none")
            setActorLiveResourcesRefresh (adminShiftTypesLiveScope (unpackId currentVenueId)) mutationResult.liveMutationTouchedResources [AdminSurface.adminShiftTypesFragment]
            respondHtml mempty
        else redirectToAdminFor (paramOrNothing "rosterGroupId")

sendStaffPasskeySetupLink ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    Id Staff ->
    PasskeySetupTokenPurpose ->
    Text ->
    IO ResponseReceived
sendStaffPasskeySetupLink staffId purpose successMessage = do
    ensureCanSendStaffCredentialLink
    maybeTarget <- fetchCurrentVenueStaffUser staffId
    case maybeTarget of
        Nothing -> rejectStaffCredentialTarget
        Just targetUser -> do
            void (issueStaffPasskeySetupLinkMutation staffId purpose targetUser)
            setSuccessMessage successMessage
            redirectToPath staffPasskeyReturnPath

sendStaffPasswordResetLink ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    Id Staff ->
    IO ResponseReceived
sendStaffPasswordResetLink staffId = do
    ensureCanSendStaffCredentialLink
    fetchCurrentVenueStaffUser staffId >>= \case
        Nothing -> rejectStaffCredentialTarget
        Just targetUser -> do
            void $ issuePasswordResetTokenWith targetUser currentUser.id currentVenueId \_ ->
                void $
                    recordCurrentUserAuditEvent
                        StaffPasswordResetRequestedAudit
                        "users"
                        (unpackId targetUser.id)
                        (Aeson.object ["staffId" Aeson..= staffId])
            setSuccessMessage "Password reset email queued and should arrive shortly."
            redirectToPath staffPasskeyReturnPath

ensureCanSendStaffCredentialLink ::
    (?respond :: Respond, ?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    IO ()
ensureCanSendStaffCredentialLink = do
    redirectPermissionDeniedUnless
        currentUserCanSendStaffCredentialLink
        "Only a venue admin, venue owner, or super admin can send account recovery links."
    ensureFreshPasskeyReadyFor staffPasskeyReturnPath

rejectStaffCredentialTarget :: (?respond :: Respond, ?context :: ControllerContext, ?request :: Request) => IO a
rejectStaffCredentialTarget =
    terminateAfterIhpResponseControl do
        setErrorMessage "Choose an active linked staff login from this venue."
        redirectTo AdminAction

staffPasskeyReturnPath :: (?request :: Request) => Text
staffPasskeyReturnPath =
    case paramOrDefault @Text "admin" "returnTo" of
        "staff" ->
            appendQueryParams
                rosterPath
                (maybe [] (\rosterGroupId -> [("rosterGroupId", tshow (rosterGroupId :: Id RosterGroup))]) (paramOrNothing "rosterGroupId"))
        _ -> pathTo AdminAction
  where
    rosterPath =
        case paramOrNothing @Text "anchorDate" of
            Just anchorDate -> pathTo (ShowRosterWindowAction anchorDate)
            Nothing         -> pathTo RosterWeeksAction

fetchCurrentVenueStaffUser :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Id Staff -> IO (Maybe User)
fetchCurrentVenueStaffUser staffId = do
    maybeStaff <-
        query @Staff
            |> filterWhere (#id, staffId)
            |> filterWhere (#venueId, unpackId currentVenueId)
            |> filterWhere (#isActive, True)
            |> filterWhere (#archivedAt, Nothing)
            |> fetchOneOrNothing
    case maybeStaff >>= (.userId) of
        Nothing -> pure Nothing
        Just userId -> do
            activeMembershipExists <- query @VenueMembership
                |> filterWhere (#venueId, unpackId currentVenueId)
                |> filterWhere (#userId, userId)
                |> filterWhere (#isActive, True)
                |> filterWhere (#archivedAt, Nothing)
                |> fetchExists
            if not activeMembershipExists
                then pure Nothing
                else
                    query @User
                        |> filterWhere (#id, Id userId)
                        |> filterWhere (#deactivatedAt, Nothing)
                        |> fetchOneOrNothing

parseAdminShiftTypesVisibility :: (?request :: Request) => Either [SurfaceRequestFieldError] Bool
parseAdminShiftTypesVisibility
    | not (AdminAction.toggleInactiveShiftTypesActionParamsPresent) = Right False
    | otherwise = surfaceFieldValue @Surface.ShowInactiveShiftTypes <$> AdminAction.parseToggleInactiveShiftTypesActionParams

parseAdminRosterGroupsVisibility :: (?request :: Request) => Either [SurfaceRequestFieldError] Bool
parseAdminRosterGroupsVisibility
    | not (AdminAction.toggleInactiveRosterGroupsActionParamsPresent) = Right False
    | otherwise = surfaceFieldValue @Surface.ShowInactiveRosterGroups <$> AdminAction.parseToggleInactiveRosterGroupsActionParams

fetchSavedPayrollWorkbookConfigurationsForAdmin ::
    (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) =>
    IO [SavedPayrollWorkbookConfiguration]
fetchSavedPayrollWorkbookConfigurationsForAdmin =
    listSavedPayrollWorkbookConfigurations >>= \case
        Right configurations -> pure configurations
        Left _ -> do
            setErrorMessage "Payroll Workbook export configurations are temporarily unavailable."
            pure []

instance Controller AdminController where
    beforeAction = bepisBeforeAction BepisAdminVenueController do
        annotateTelemetryAction
        ensureIsUser
        ensureCurrentVenueOrSupportRedirect
        ensureProfileCompleted
        case ?theAction of
            SendStaffPasskeySetupEmailAction {}    -> ensureAdminRoleAccess
            SendStaffPasskeyRecoveryEmailAction {} -> ensureAdminRoleAccess
            SendStaffPasswordResetEmailAction {}   -> ensureAdminRoleAccess
            _                                      -> ensureAdminRole

    action currentAction@AdminAction = runBepis currentAction BepisPageAction $
        profileActionSpan "admin.page.render" do
            _ <- profileActionSpan "admin.page.normalize_roster_groups" ensureAdminRosterGroupsNormalizedMutation
            rosterGroups <- profileActionSpan "admin.page.fetch_roster_groups" fetchCurrentVenueRosterGroups
            currentRosterGroup <- profileActionSpan "admin.page.resolve_current_group" (fetchCurrentVenueRosterGroupOrDefault (paramOrNothing "rosterGroupId"))
            shiftTypes <- profileActionSpan "admin.page.fetch_shift_types" fetchCurrentVenueShiftTypes
            venueConfig <- profileActionSpan "admin.page.fetch_venue_config" fetchVenueConfig
            awardLevels <- profileActionSpan "admin.page.fetch_award_levels" fetchActiveAwardLevels
            awardLevelBaseRates <- profileActionSpan "admin.page.fetch_award_rates" fetchCurrentAwardLevelBaseRates
            importedPayItems <- profileActionSpan "admin.page.fetch_imported_pay_items" fetchActiveImportedXeroPayItems
            showInactiveRosterGroups <- case parseAdminRosterGroupsVisibility of
                Left errors -> reportSurfaceRequestErrors errors >> pure False
                Right value -> pure value
            showInactiveShiftTypes <- case parseAdminShiftTypesVisibility of
                Left errors -> reportSurfaceRequestErrors errors >> pure False
                Right value -> pure value
            invitations <- profileActionSpan "admin.page.fetch_invitations" fetchCurrentVenueInvitations
            let maybeExportAnchorDate = paramOrNothing @Day "anchorDate"
            exportWeekSelection <- profileActionSpan "admin.page.export_week_selection" $
                maybe currentExportWeekSelection exportWeekSelectionForAnchor maybeExportAnchorDate
            savedPayrollWorkbookConfigurations <- profileActionSpan "admin.page.fetch_payroll_workbook_configurations" fetchSavedPayrollWorkbookConfigurationsForAdmin
            let exportSectionOpen = paramOrDefault False "showExports" || isJust maybeExportAnchorDate
            recipientGroups <- fromRight [] <$> RecipientGroups.listRecipientGroups
            let recipientGroupsSectionOpen = paramOrDefault False "showRecipientGroups"
            nextAutomaticReport <- fetchEnabledPayrollReportSettings
            currentTime <- getCurrentTime
            today <- currentOperationalDayForVenue venueConfig
            profileActionSpan "admin.page.render_response" (render IndexView { .. })

    action currentAction@XeroAction = runBepis currentAction BepisPageAction $
        profileActionSpan "admin.xero.page.render" do
            redirectPermissionDeniedUnless currentUserCanManageXeroIntegration "Only the venue owner or a super admin can manage Xero for this venue."
            xeroSectionData <- profileActionSpan "admin.xero.page.fetch_section_data" fetchCurrentVenueXeroAdminSectionData
            profileActionSpan "admin.xero.page.render_response" (render XeroView { .. })

    action currentAction@ProfileLiveInvalidateBillingAction = runBepis currentAction BepisPageAction $
        respondToProfileLiveInvalidation "billing" [billingResource (unpackId currentVenueId)]

    action currentAction@ProfileLiveInvalidateAdminInvitesAction = runBepis currentAction BepisPageAction $
        respondToProfileLiveInvalidation "admin_invites" [adminInvitesResource (unpackId currentVenueId)]

    action currentAction@ProfileLiveInvalidateXeroAction = runBepis currentAction BepisPageAction $
        respondToProfileLiveInvalidation "xero" [xeroConnectionResource (unpackId currentVenueId)]

    action currentAction@ProfileLiveInvalidateTimesheetWindowAction { anchorDate = anchorDateParam } = runBepis currentAction BepisPageAction do
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        venueConfig <- fetchVenueConfig
        let windowStart = startOfWeekFor venueConfig.rosterWeekStartsOn anchorDate
        respondToProfileLiveInvalidation "timesheet_window" [timesheetWeekResource (unpackId currentVenueId) windowStart (addDays 7 windowStart)]

    action currentAction@ProfileLiveInvalidateRosterWindowAction { rosterGroupId, anchorDate = anchorDateParam } = runBepis currentAction BepisPageAction do
        anchorDate <- parseIsoDayRouteParam anchorDateParam
        venueConfig <- fetchVenueConfig
        let windowStart = startOfWeekFor venueConfig.rosterWeekStartsOn anchorDate
        respondToProfileLiveInvalidation "roster_window" [rosterWeekResource (unpackId rosterGroupId) windowStart (addDays 7 windowStart)]

    action currentAction@ProfileLiveInvalidateLeaveRequestsAction = runBepis currentAction BepisPageAction $
        respondToProfileLiveInvalidation "leave_requests" [pendingLeaveRequestsResource (unpackId currentVenueId)]

    action currentAction@SendStaffPasskeySetupEmailAction { staffId } = runBepis currentAction BepisMutationAction do
        sendStaffPasskeySetupLink staffId StaffNewDevicePasskeySetup "Passkey setup email queued and should arrive shortly."

    action currentAction@SendStaffPasskeyRecoveryEmailAction { staffId } = runBepis currentAction BepisMutationAction do
        sendStaffPasskeySetupLink staffId StaffPasskeyRecovery "Passkey recovery email queued and should arrive shortly."

    action currentAction@SendStaffPasswordResetEmailAction { staffId } = runBepis currentAction BepisMutationAction do
        sendStaffPasswordResetLink staffId

    action currentAction@StartXeroConnectionAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        startXeroConnectionAction

    action currentAction@XeroOAuthCallbackAction = runBepis currentAction BepisIntegrationAction $
        xeroOAuthCallbackAction

    action currentAction@DisconnectXeroConnectionAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        disconnectXeroConnectionAction

    action currentAction@SyncXeroPayrollReferenceDataAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero syncXeroPayrollReferenceDataAction

    action currentAction@OpenXeroPayItemImportAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero openXeroPayItemImportAction

    action currentAction@ImportXeroPayItemsAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero importXeroPayItemsAction

    action currentAction@OpenXeroStaffMappingsAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero openXeroStaffMappingsAction

    action currentAction@ApplyXeroStaffMappingAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero applyXeroStaffMappingAction

    action currentAction@OpenXeroTimesheetPreparationAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero openXeroTimesheetPreparationAction

    action currentAction@RunXeroTimesheetPreparationAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero runXeroTimesheetPreparationAction

    action currentAction@RefreshXeroTimesheetPreparationAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisPageAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (refreshXeroTimesheetPreparationAction xeroTimesheetPreparationRunId)

    action currentAction@ShowXeroProblemTimesheetApprovalRefreshConfirmationAction { xeroTimesheetPreparationRunId, timesheetEntryId } = runBepis currentAction BepisFormAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (showXeroProblemTimesheetApprovalRefreshConfirmationAction xeroTimesheetPreparationRunId timesheetEntryId)

    action currentAction@RefreshXeroProblemTimesheetApprovalAction { xeroTimesheetPreparationRunId, timesheetEntryId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (refreshXeroProblemTimesheetApprovalAction xeroTimesheetPreparationRunId timesheetEntryId)

    action currentAction@ShowXeroTimesheetPreparationStaffMappingsFragmentAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisFragmentAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (showXeroTimesheetPreparationStaffMappingsFragmentAction xeroTimesheetPreparationRunId)

    action currentAction@ApplyXeroTimesheetPreparationStaffDecisionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (applyXeroTimesheetPreparationStaffDecisionAction xeroTimesheetPreparationRunId)

    action currentAction@ContinueXeroTimesheetPreparationStaffStepAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (continueXeroTimesheetPreparationStaffStepAction xeroTimesheetPreparationRunId)

    action currentAction@OpenXeroShiftSelectionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisFormAction do
        requireCurrentVenueOwnerForXero (XeroSelection.openXeroShiftSelectionAction xeroTimesheetPreparationRunId)

    action currentAction@RefreshXeroShiftSelectionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisFormAction do
        requireCurrentVenueOwnerForXero (XeroSelection.refreshXeroShiftSelectionAction xeroTimesheetPreparationRunId)

    action currentAction@SelectXeroShiftGroupAction { xeroTimesheetPreparationRunId, selectionDay } = runBepis currentAction BepisFormAction do
        requireCurrentVenueOwnerForXero do
            day <- mapM parseIsoDayRouteParam selectionDay
            XeroSelection.changeXeroShiftSelectionGroupAction xeroTimesheetPreparationRunId day True

    action currentAction@ClearXeroShiftGroupAction { xeroTimesheetPreparationRunId, selectionDay } = runBepis currentAction BepisFormAction do
        requireCurrentVenueOwnerForXero do
            day <- mapM parseIsoDayRouteParam selectionDay
            XeroSelection.changeXeroShiftSelectionGroupAction xeroTimesheetPreparationRunId day False

    action currentAction@SaveXeroShiftSelectionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (XeroSelection.saveXeroShiftSelectionAction xeroTimesheetPreparationRunId)

    action currentAction@SubmitXeroShiftSelectionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (XeroSelection.submitXeroShiftSelectionAction xeroTimesheetPreparationRunId)

    action currentAction@SelectXeroTimesheetPreparationPeriodAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (selectXeroTimesheetPreparationPeriodAction xeroTimesheetPreparationRunId)

    action currentAction@ApproveXeroTimesheetPreparationPayItemsAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (approveXeroTimesheetPreparationPayItemsAction xeroTimesheetPreparationRunId)

    action currentAction@ShowXeroTimesheetPreparationSummaryAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisPageAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (showXeroTimesheetPreparationSummaryAction xeroTimesheetPreparationRunId)

    action currentAction@ConfirmXeroTimesheetPreparationSubmissionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (confirmXeroTimesheetPreparationSubmissionAction xeroTimesheetPreparationRunId)

    action currentAction@RunXeroTimesheetPreparationSubmissionAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (runXeroTimesheetPreparationSubmissionAction xeroTimesheetPreparationRunId)

    action currentAction@SubmitXeroTimesheetPreparationAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (submitXeroTimesheetPreparationAction xeroTimesheetPreparationRunId)

    action currentAction@ApproveXeroReviewTimesheetAction { xeroTimesheetPreparationRunId, timesheetEntryId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (approveXeroReviewTimesheetAction xeroTimesheetPreparationRunId timesheetEntryId)

    action currentAction@ApproveAllXeroReviewTimesheetsAction { xeroTimesheetPreparationRunId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        requireCurrentVenueOwnerForXero (approveAllXeroReviewTimesheetsAction xeroTimesheetPreparationRunId)

    action currentAction@UpdateRosterEndTimesEnabledAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venueConfig <- fetchVenueConfig
        case AdminAction.parseUpdateRosterEndTimesEnabledActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields -> do
                let enabled = surfaceFieldValue @Surface.RosterEndTimesEnabled fields
                _ <- setRosterEndTimesEnabledMutation venueConfig enabled
                setSuccessMessage $
                    if enabled
                        then "Roster end times shown in the roster."
                        else "Roster end times hidden from the roster."
        respondToVenueSettingsMutation

    action currentAction@UpdateDefaultStaffPayRateAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venueConfig <- fetchVenueConfig
        case AdminAction.parseUpdateDefaultStaffPayRateActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields ->
                case Id <$> surfaceFieldValue @Surface.DefaultStaffAwardLevelId fields of
                    Nothing -> do
                        _ <- setDefaultStaffPayRateMutation venueConfig RosterOnly Nothing
                        setSuccessMessage "New staff will default to No Timesheets."
                    Just awardLevelId -> do
                        activeAwardLevels <- fetchActiveAwardLevels
                        currentBaseRates <- fetchCurrentAwardLevelBaseRates
                        let awardIsAvailable = staffAwardRateIsAvailable activeAwardLevels currentBaseRates Casual awardLevelId
                        if awardIsAvailable
                            then do
                                _ <- setDefaultStaffPayRateMutation venueConfig AwardRate (Just awardLevelId)
                                setSuccessMessage "Default staff award rate updated."
                            else setErrorMessage "Choose an active award level with a current rate."
        respondToVenueSettingsMutation

    action currentAction@UpdateMinutePrecisionShiftTimesEnabledAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venueConfig <- fetchVenueConfig
        case AdminAction.parseUpdateMinutePrecisionShiftTimesEnabledActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields -> do
                let enabled = surfaceFieldValue @Surface.MinutePrecisionShiftTimesEnabled fields
                _ <- setMinutePrecisionShiftTimesEnabledMutation venueConfig enabled
                setSuccessMessage $
                    if enabled
                        then "Minute-precision shift and timesheet entry enabled."
                        else "15-minute shift and timesheet entry enabled."
        respondToVenueSettingsMutation

    action currentAction@UpdateUnavailableStaffWarningThresholdAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        case AdminAction.parseUpdateUnavailableStaffWarningThresholdActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields -> do
                let threshold = surfaceFieldValue @Surface.UnavailableStaffWarningThreshold fields
                let dailyMaximum = surfaceFieldValue @Surface.UnavailableStaffDailyMaximum fields
                let inRange = maybe True (\value -> value >= 1 && value <= 100)
                if not (inRange threshold && inRange dailyMaximum)
                    then setErrorMessage "Enter a whole number from 1 to 100 for each setting, or leave it blank."
                    else case (threshold, dailyMaximum) of
                        (Just warning, Just limit) | warning > limit ->
                            setErrorMessage "Warn at cannot be higher than Maximum per day."
                        _ -> do
                            _ <- setUnavailableStaffWarningThresholdMutation threshold dailyMaximum
                            setSuccessMessage "Unavailability settings saved."
        respondToVenueSettingsMutation

    action currentAction@UpdateRosterTimePickerWindowAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venueConfig <- fetchVenueConfig
        case AdminAction.parseUpdateRosterTimePickerWindowActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields -> do
                let maybeStartMinute = parseQuarterHourMinuteOfDay (surfaceFieldValue @Surface.TimePickerStart fields)
                let maybeFinalSelectableMinute = parseQuarterHourMinuteOfDay (surfaceFieldValue @Surface.TimePickerEnd fields)
                case (maybeStartMinute, maybeFinalSelectableMinute) of
                    (Just startMinute, Just finalSelectableMinute) | startMinute /= finalSelectableMinute -> do
                        _ <- setRosterTimePickerWindowMutation venueConfig startMinute finalSelectableMinute
                        setSuccessMessage "Valid shift window updated."
                    _ -> setErrorMessage "Choose different start and end times on 15-minute increments."
        respondToVenueSettingsMutation

    action currentAction@UpdateRosterWeekStartsOnAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venueConfig <- fetchVenueConfig
        case AdminAction.parseUpdateRosterWeekStartsOnActionParams of
            Left errors -> reportSurfaceRequestErrors errors
            Right fields -> do
                requestedStartDay <- validateRosterWeekStartsOn (surfaceFieldValue @Surface.RosterWeekStartsOn fields)
                case requestedStartDay of
                    Nothing -> pure ()
                    Just startDay ->
                        updateRosterWindowStartDayMutation
                            (venueConfig |> set #rosterCalendarRevision (surfaceFieldValue @Surface.RosterCalendarRevision fields))
                            startDay
                            >>= \case
                                Left message -> setErrorMessage message
                                Right mutationResult -> do
                                    when isHtmxRequest do
                                        today <- currentOperationalDayForVenue venueConfig
                                        setActorLiveResourcesRefresh
                                            (adminExportsLiveScope (unpackId currentVenueId))
                                            mutationResult.liveMutationTouchedResources
                                            [AdminSurface.adminExportsFragmentForWindow today]
                                    setSuccessMessage ("Roster window will start on " <> weekdayIndexLabel startDay <> ".")
        respondToRosterWindowStartDayMutation

    action currentAction@ShowAdminVenueSettingsFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.venue_settings_fragment.respond" do
            venueConfig <- profileActionSpan "admin.venue_settings_fragment.fetch_venue_config" fetchVenueConfig
            awardLevels <- profileActionSpan "admin.venue_settings_fragment.fetch_award_levels" fetchActiveAwardLevels
            awardLevelBaseRates <- profileActionSpan "admin.venue_settings_fragment.fetch_award_rates" fetchCurrentAwardLevelBaseRates
            profileActionSpan "admin.venue_settings_fragment.render_response" (respondFragmentHtml (renderVenueSettingsSectionFragment venueConfig awardLevels awardLevelBaseRates))

    action currentAction@ShowadminInvitesLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.invites_fragment.respond" do
            currentRosterGroup <- profileActionSpan "admin.invites_fragment.resolve_current_group" (fetchCurrentVenueRosterGroupOrDefault (paramOrNothing "rosterGroupId"))
            invitations <- profileActionSpan "admin.invites_fragment.fetch_invitations" fetchCurrentVenueInvitations
            currentTime <- getCurrentTime
            profileActionSpan "admin.invites_fragment.render_response" (respondFragmentHtml (renderInvitesSectionFragment currentTime invitations currentRosterGroup.id))

    action currentAction@ShowadminShiftTypesLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.shift_types_fragment.respond" do
            shiftTypes <- profileActionSpan "admin.shift_types_fragment.fetch_shift_types" fetchCurrentVenueShiftTypes
            awardLevels <- profileActionSpan "admin.shift_types_fragment.fetch_award_levels" fetchActiveAwardLevels
            awardLevelBaseRates <- profileActionSpan "admin.shift_types_fragment.fetch_award_rates" fetchCurrentAwardLevelBaseRates
            importedPayItems <- profileActionSpan "admin.shift_types_fragment.fetch_imported_pay_items" fetchActiveImportedXeroPayItems
            showInactiveShiftTypes <- case parseAdminShiftTypesVisibility of
                Left errors -> reportSurfaceRequestErrors errors >> pure False
                Right value -> pure value
            profileActionSpan "admin.shift_types_fragment.render_response" (respondFragmentHtml (renderShiftTypesSectionFragment shiftTypes showInactiveShiftTypes awardLevels awardLevelBaseRates importedPayItems))

    action currentAction@ShowadminRosterGroupsLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.roster_groups_fragment.respond" do
            _ <- profileActionSpan "admin.roster_groups_fragment.normalize_roster_groups" ensureAdminRosterGroupsNormalizedMutation
            rosterGroups <- profileActionSpan "admin.roster_groups_fragment.fetch_roster_groups" fetchCurrentVenueRosterGroups
            showInactiveRosterGroups <- case parseAdminRosterGroupsVisibility of
                Left errors -> reportSurfaceRequestErrors errors >> pure False
                Right value -> pure value
            profileActionSpan "admin.roster_groups_fragment.render_response" (respondFragmentHtml (renderRosterGroupsSectionFragment rosterGroups showInactiveRosterGroups))

    action currentAction@ShowadminExportsLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.exports_fragment.respond" do
            let maybeAnchorDate = paramOrNothing @Day "anchorDate"
            exportWeekSelection <- profileActionSpan "admin.exports_fragment.week_selection" $
                maybe currentExportWeekSelection exportWeekSelectionForAnchor maybeAnchorDate
            savedConfigurations <- profileActionSpan "admin.exports_fragment.fetch_payroll_workbook_configurations" fetchSavedPayrollWorkbookConfigurationsForAdmin
            config <- query @VenueConfig |> filterWhere (#venueId, unpackId currentVenueId) |> fetchOne
            now <- getCurrentTime
            nextAutomaticReport <- fetchEnabledPayrollReportSettings
            profileActionSpan "admin.exports_fragment.render_response" (respondFragmentHtml (renderExportsSectionFragment nextAutomaticReport (isCompletedPayrollReportWeek config now exportWeekSelection.weekStart) exportWeekSelection savedConfigurations))

    action currentAction@ShowadminXeroShellLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.xero_fragment.respond" do
            requireCurrentVenueOwnerForXero respondWithXeroSectionFragment

    action currentAction@ShowadminXeroReferenceSyncLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.xero_reference_sync_fragment.respond" do
            requireCurrentVenueOwnerForXero respondWithXeroReferenceSyncFragment

    action currentAction@ShowadminXeroTimesheetPreparationWaitLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.xero_timesheet_preparation_wait_fragment.respond" do
            requireCurrentVenueOwnerForXero showXeroTimesheetPreparationWaitFragmentAction

    action currentAction@ShowadminXeroPayItemImportWaitLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.xero_pay_item_import_wait_fragment.respond" do
            requireCurrentVenueOwnerForXero showXeroPayItemImportWaitFragmentAction

    action currentAction@ShowadminXeroStaffMappingsWaitLiveFragmentAction { xeroReferenceSyncJobId } = runBepis currentAction BepisFragmentAction $
        profileActionSpan "admin.xero_staff_mappings_wait_fragment.respond" do
            requireCurrentVenueOwnerForXero (showXeroStaffMappingsWaitFragmentAction xeroReferenceSyncJobId)

    action currentAction@CreateVenueInvitationAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        currentRosterGroup <- fetchCurrentVenueRosterGroupOrDefault (paramOrNothing "rosterGroupId")
        case AdminAction.parseCreateVenueInvitationActionParams of
            Left errors -> do
                reportSurfaceRequestErrors errors
                respondToInvitesSectionMutation "" currentRosterGroup.id
            Right fields -> do
                maybeEmail <- validateRequiredEmail (surfaceFieldValue @Surface.Email fields) "Invite email is required."
                case maybeEmail of
                    Just email ->
                        createVenueInvitationMutation email >>= \case
                            Right _ -> respondToInvitesSectionMutation ("Invitation queued for " <> email <> " and should arrive shortly") currentRosterGroup.id
                            Left message -> respondToInvitesSectionError message currentRosterGroup.id
                    Nothing -> respondToInvitesSectionMutation "" currentRosterGroup.id

    action currentAction@RenewVenueInvitationAction { venueInvitationId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        currentRosterGroup <- fetchCurrentVenueRosterGroupOrDefault (paramOrNothing "rosterGroupId")
        invitation <- fetch venueInvitationId
        ensureRecordInCurrentVenue invitation.venueId
        case AdminAction.parseRenewVenueInvitationActionParams of
            Left errors -> do
                reportSurfaceRequestErrors errors
                respondToInvitesSectionMutation "" currentRosterGroup.id
            Right fields -> do
                let rawSubmittedEmail = paramOrDefault @Text "" "email"
                let submittedEmail = fromMaybe invitation.email (surfaceFieldValue @Surface.Email fields)
                if hasParam "email" && Text.null (Text.strip rawSubmittedEmail)
                    then do
                        setErrorMessage "Invite email cannot be blank."
                        respondToInvitesSectionMutation "" currentRosterGroup.id
                    else validateRequiredEmail submittedEmail "Invite email is required." >>= \case
                        Nothing -> respondToInvitesSectionMutation "" currentRosterGroup.id
                        Just correctedEmail -> do
                            result <- case invitation.staffId of
                                Nothing -> renewVenueInvitationMutation invitation correctedEmail
                                Just staffId -> do
                                    staff <- fetch staffId
                                    ensureRecordInCurrentVenue staff.venueId
                                    renewTrialStaffInvitationMutation staff invitation correctedEmail
                            case result of
                                Left message -> respondToInvitesSectionError message currentRosterGroup.id
                                Right _ -> respondToInvitesSectionMutation ("Renewed invitation queued for " <> correctedEmail <> " and should arrive shortly") currentRosterGroup.id

    action currentAction@RevokeVenueInvitationAction { venueInvitationId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        currentRosterGroup <- fetchCurrentVenueRosterGroupOrDefault (paramOrNothing "rosterGroupId")
        invitation <- fetch venueInvitationId
        ensureRecordInCurrentVenue invitation.venueId
        if not (invitationStatusAllowsRenewal invitation.status)
            then respondToInvitesSectionMutation "Only pending invitations can be revoked." currentRosterGroup.id
            else do
                _ <- revokeVenueInvitationMutation invitation
                respondToInvitesSectionMutation "Invitation revoked." currentRosterGroup.id

    action currentAction@CreateRosterGroupAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venue <- fetch currentVenueId
        case AdminAction.parseCreateRosterGroupActionParams of
            Left errors -> do
                reportSurfaceRequestErrors errors
                respondToRosterGroupsSectionMutation Nothing
            Right fields -> do
                maybeName <- validateRequiredName (surfaceFieldValue @Surface.Name fields) "Roster group name is required."
                case maybeName of
                    Nothing -> respondToRosterGroupsSectionMutation Nothing
                    Just name -> do
                        mutationResult <- createRosterGroupMutation venue name (surfaceFieldValue @Surface.IsActive fields)
                        let rosterGroup = mutationResult.liveMutationValue
                        setSuccessMessage "Roster group added"
                        respondToRosterGroupsResourceMutation mutationResult (Just rosterGroup.id)

    action currentAction@UpdateRosterGroupAction { rosterGroupId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        venue <- fetch currentVenueId
        rosterGroup <- fetch rosterGroupId
        ensureRecordInCurrentVenue rosterGroup.venueId
        case AdminAction.parseUpdateRosterGroupActionParams of
            Left errors -> do
                reportSurfaceRequestErrors errors
                respondToRosterGroupsSectionMutation (Just rosterGroup.id)
            Right fields -> do
                maybeName <- validateRequiredName (surfaceFieldValue @Surface.Name fields) "Roster group name is required."
                case maybeName of
                    Nothing -> respondToRosterGroupsSectionMutation (Just rosterGroup.id)
                    Just name -> do
                        let isActive = surfaceFieldValue @Surface.IsActive fields
                        rosterGroups <- fetchCurrentVenueRosterGroups
                        let otherActiveGroups = filter (\group -> group.id /= rosterGroup.id && group.isActive) rosterGroups
                        if not isActive && null otherActiveGroups
                            then do
                                setErrorMessage "Each venue needs at least one active roster group."
                                respondToRosterGroupsSectionMutation (Just rosterGroup.id)
                            else do
                                mutationResult <- updateRosterGroupMutation venue rosterGroup name isActive
                                let updatedRosterGroup = mutationResult.liveMutationValue
                                setSuccessMessage "Roster group updated"
                                respondToRosterGroupsResourceMutation mutationResult (Just updatedRosterGroup.id)

    action currentAction@MoveRosterGroupUpAction { rosterGroupId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        rosterGroup <- fetch rosterGroupId
        ensureRecordInCurrentVenue rosterGroup.venueId
        case AdminAction.parseMoveRosterGroupUpActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToRosterGroupsSectionMutation (Just rosterGroup.id)
            Right _ -> do
                mutationResult <- moveRosterGroupMutation rosterGroup (-1)
                setSuccessMessage "Roster group order updated"
                respondToRosterGroupsResourceMutation mutationResult (Just rosterGroup.id)

    action currentAction@MoveRosterGroupDownAction { rosterGroupId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        rosterGroup <- fetch rosterGroupId
        ensureRecordInCurrentVenue rosterGroup.venueId
        case AdminAction.parseMoveRosterGroupDownActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToRosterGroupsSectionMutation (Just rosterGroup.id)
            Right _ -> do
                mutationResult <- moveRosterGroupMutation rosterGroup 1
                setSuccessMessage "Roster group order updated"
                respondToRosterGroupsResourceMutation mutationResult (Just rosterGroup.id)

    action currentAction@CreateShiftTypeAction = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        case AdminAction.parseCreateShiftTypeActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToShiftTypesSectionMutation False
            Right fields -> do
                maybeName <- validateRequiredName (surfaceFieldValue @Surface.Name fields) "Shift type name is required."
                case maybeName of
                    Nothing -> respondToShiftTypesSectionMutation (surfaceFieldValue @Surface.ShowInactiveShiftTypes fields)
                    Just name -> do
                        maybePayRateSelection <- parseSubmittedShiftTypePayRateSelectionValue (surfaceFieldValue @Surface.PayRateSelection fields)
                        case maybePayRateSelection of
                            Just payRateSelection -> do
                                mutationResult <- createShiftTypeMutation name (surfaceFieldValue @Surface.IsActive fields) payRateSelection.submittedAwardLevelId payRateSelection.submittedImportedXeroPayItemId payRateSelection.submittedRosterOnly (surfaceFieldValue @Surface.ColourKey fields)
                                setSuccessMessage "Shift type added"
                                respondToShiftTypesSectionMutationWithXeroRefresh mutationResult
                            Nothing -> respondToShiftTypesSectionMutation (surfaceFieldValue @Surface.ShowInactiveShiftTypes fields)

    action currentAction@UpdateShiftTypeAction { shiftTypeId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        shiftType <- fetch shiftTypeId
        ensureRecordInCurrentVenue shiftType.venueId
        case AdminAction.parseUpdateShiftTypeActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToShiftTypesSectionMutation False
            Right fields -> do
                maybeName <- validateRequiredName (surfaceFieldValue @Surface.Name fields) "Shift type name is required."
                case maybeName of
                    Nothing -> respondToShiftTypesSectionMutation (surfaceFieldValue @Surface.ShowInactiveShiftTypes fields)
                    Just name -> do
                        maybePayRateSelection <- parseSubmittedShiftTypePayRateSelectionValue (surfaceFieldValue @Surface.PayRateSelection fields)
                        case maybePayRateSelection of
                            Just payRateSelection -> do
                                mutationResult <- updateShiftTypeMutation shiftType name (surfaceFieldValue @Surface.IsActive fields) payRateSelection.submittedAwardLevelId payRateSelection.submittedImportedXeroPayItemId payRateSelection.submittedRosterOnly (surfaceFieldValue @Surface.ColourKey fields)
                                unless isHtmxRequest do
                                    setSuccessMessage "Shift type updated"
                                respondToShiftTypesSectionMutationWithXeroRefresh mutationResult
                            Nothing -> respondToShiftTypesSectionMutation (surfaceFieldValue @Surface.ShowInactiveShiftTypes fields)

    action currentAction@MoveShiftTypeUpAction { shiftTypeId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        shiftType <- fetch shiftTypeId
        ensureRecordInCurrentVenue shiftType.venueId
        case AdminAction.parseMoveShiftTypeUpActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToShiftTypesSectionMutation False
            Right _ -> do
                mutationResult <- moveShiftTypeMutation shiftType (-1)
                setSuccessMessage "Shift type order updated"
                respondToShiftTypesSectionMutationWithXeroRefresh mutationResult

    action currentAction@MoveShiftTypeDownAction { shiftTypeId } = runBepis currentAction BepisMutationAction do
        ensureVenueWritable
        shiftType <- fetch shiftTypeId
        ensureRecordInCurrentVenue shiftType.venueId
        case AdminAction.parseMoveShiftTypeDownActionParams of
            Left errors -> reportSurfaceRequestErrors errors >> respondToShiftTypesSectionMutation False
            Right _ -> do
                mutationResult <- moveShiftTypeMutation shiftType 1
                setSuccessMessage "Shift type order updated"
                respondToShiftTypesSectionMutationWithXeroRefresh mutationResult
