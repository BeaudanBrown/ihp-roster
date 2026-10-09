module Web.Types where

import Generated.Types
import IHP.LoginSupport.Types
import IHP.ModelSupport
import IHP.Prelude

data WebApplication = WebApplication deriving (Eq, Show)

data StaticController
    = WelcomeAction
    | NotFoundRecoveryAction
    | InstallAppAction
    | PublicBillingSupportAction
    | LegalTermsAction
    | LegalPrivacyAction
    | LegalRefundsDisputesAction
    | LegalCancellationAction
    deriving (Eq, Show, Data)

data SessionsController
    = NewSessionAction
    | CreateSessionAction
    | DeleteSessionAction
    | VerifyEmailAction
    | ResendVerificationAction
    deriving (Eq, Show, Data)

data AuthController
    = BeginPasskeyRegistrationAction
    | FinishPasskeyRegistrationAction
    | BeginPasskeyAuthenticationAction
    | FinishPasskeyAuthenticationAction
    | BeginPasskeyStepUpAuthenticationAction
    | FinishPasskeyStepUpAuthenticationAction
    | NewPasskeySetupAction
    | BeginPasskeySetupRegistrationAction
    | FinishPasskeySetupRegistrationAction
    deriving (Eq, Show, Data)

data PasswordResetsController
    = NewPasswordResetRequestAction
    | CreatePasswordResetRequestAction
    | NewPasswordResetAction
    | UpdatePasswordResetAction
    deriving (Eq, Show, Data)

data PasskeysController
    = PasskeyStepUpAction
    | ShowPasskeyStepUpDialogAction
    | PasskeySetupAction
    | DismissMandatoryPasskeySetupAction
    | ShowPasskeySetupDialogAction
    | ShowPasskeyRecoveryCodeDialogAction
    | ShowPasskeyDeleteConfirmationAction { passkeyId :: !(Id Passkey) }
    | UsePasskeyRecoveryCodeAction
    | SendNewDevicePasskeySetupEmailAction
    | DeletePasskeyAction { passkeyId :: !(Id Passkey) }
    deriving (Eq, Show, Data)

data UsersController
    = NewUserAction
    | CreateUserAction
    | NewVenueOnboardingUserAction
    | CreateVenueOnboardingUserAction
    deriving (Eq, Show, Data)

data ProfilesController
    = EditProfileAction
    | ShowprofileContentLiveFragmentAction
    | UpdateProfileAction
    deriving (Eq, Show, Data)

data TimesheetsController
    = TimesheetsAction
    | ShowTimesheetWindowAction { anchorDate :: !Text }
    | ShowTimesheetFiltersAction { anchorDate :: !Text }
    | ShowtimesheetToolbarLiveFragmentAction { anchorDate :: !Text }
    | ShowtimesheetDayColumnsLiveFragmentAction { anchorDate :: !Text }
    | ShowtimesheetSidePanelContentLiveFragmentAction { anchorDate :: !Text }
    | ShowTimesheetStaffContentFragmentAction { anchorDate :: !Text }
    | ShowTimesheetDaySectionFragmentAction { anchorDate :: !Text, operationalDate :: !Text }
    | ToggleTimesheetHideApprovedAction
    | ToggleTimesheetWageEstimatesAction
    | ToggleTimesheetManagerModeAction
    | NewTimesheetEntryAction
    | ChooseBlankTimesheetEntryAction
    | CreateTimesheetEntryAction
    | NewTimesheetEntryFromRosterShiftAction { rosterSlotId :: !(Id RosterSlot) }
    | CreateTimesheetEntryFromRosterShiftAction { rosterSlotId :: !(Id RosterSlot) }
    | EditTimesheetEntryAction { timesheetEntryId :: !(Id TimesheetEntry) }
    | ShowTimesheetEntryDeleteConfirmationAction { timesheetEntryId :: !(Id TimesheetEntry) }
    | UpdateTimesheetEntryAction { timesheetEntryId :: !(Id TimesheetEntry) }
    | DeleteTimesheetEntryAction { timesheetEntryId :: !(Id TimesheetEntry) }
    | ApproveTimesheetEntryAction { timesheetEntryId :: !(Id TimesheetEntry) }
    | UnapproveTimesheetEntryAction { timesheetEntryId :: !(Id TimesheetEntry) }
    deriving (Eq, Show, Data)

data LeaveRequestsController
    = LeaveRequestsAction
    | ShowleaveRequestsContentLiveFragmentAction
    | ShowSelfServiceLeaveFragmentAction
    | ShowVisibleUnavailabilityBlackoutsFragmentAction
    | NewLeaveRequestAction
    | CreateLeaveRequestAction
    | ShowSelfServiceLeaveDeleteConfirmationAction { leaveRequestId :: !(Id LeaveRequest) }
    | DeleteSelfServiceLeaveRequestAction { leaveRequestId :: !(Id LeaveRequest) }
    | ShowStaffLeaveDeleteConfirmationAction { leaveRequestId :: !(Id LeaveRequest) }
    | DeleteStaffLeaveRequestAction { leaveRequestId :: !(Id LeaveRequest) }
    | ApproveLeaveRequestAction { leaveRequestId :: !(Id LeaveRequest) }
    | DenyLeaveRequestAction { leaveRequestId :: !(Id LeaveRequest) }
    | CreateUnavailabilityBlackoutAction
    | UpdateUnavailabilityBlackoutAction { unavailabilityBlackoutId :: !(Id UnavailabilityBlackout) }
    | DeleteUnavailabilityBlackoutAction { unavailabilityBlackoutId :: !(Id UnavailabilityBlackout) }
    deriving (Eq, Show, Data)

data RecipientGroupsController
    = NewRecipientGroupAction
    | EditRecipientGroupAction { recipientGroupId :: !(Id RecipientGroup) }
    | SaveRecipientGroupAction
    | ConfirmDeleteRecipientGroupAction { recipientGroupId :: !(Id RecipientGroup) }
    | DeleteRecipientGroupAction { recipientGroupId :: !(Id RecipientGroup) }
    | ShowadminRecipientGroupsFragmentAction
    deriving (Eq, Show, Data)

data ExportsController
    = ExportJobsAction
    | PayrollReportsAction
    | EmailPayrollReportAction { payrollWorkbookConfigurationId :: !(Id PayrollWorkbookConfiguration), anchorDate :: !Text }
    | SavePayrollReportsAction
    | PreviewPayrollReportAction
    | SendPayrollReportAction
    | CreateExportJobAction
    | ConfirmTimesheetExportDownloadAction
    | ConfirmTimesheetExportSelectionAction
    | OpenTimesheetExportSelectionAction
    | RefreshTimesheetExportSelectionAction
    | SelectTimesheetExportGroupAction { selectionDay :: Maybe Text }
    | ClearTimesheetExportGroupAction { selectionDay :: Maybe Text }
    | GenerateSelectedTimesheetExportAction
    | NewPayrollWorkbookConfigurationAction { anchorDate :: !Text }
    | EditPayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId :: !(Id PayrollWorkbookConfiguration), anchorDate :: !Text }
    | CreatePayrollWorkbookConfigurationAction
    | UpdatePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId :: !(Id PayrollWorkbookConfiguration) }
    | AddPayrollWorkbookConfigurationSheetDraftAction
    | RemovePayrollWorkbookConfigurationSheetDraftAction
    | MovePayrollWorkbookConfigurationSheetUpDraftAction
    | MovePayrollWorkbookConfigurationSheetDownDraftAction
    | ConfirmDeletePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId :: !(Id PayrollWorkbookConfiguration), anchorDate :: !Text }
    | DeletePayrollWorkbookConfigurationAction { payrollWorkbookConfigurationId :: !(Id PayrollWorkbookConfiguration), anchorDate :: !Text }
    | DownloadExportJobAction { exportJobId :: !(Id ExportJob) }
    deriving (Eq, Show, Data)

data StaffDocumentsController
    = ScanStaffDocumentAction
    | CreateStaffDocumentAction
    | DownloadStaffDocumentAction { staffDocumentId :: !(Id StaffDocument) }
    | ReviewStaffDocumentAction { staffDocumentId :: !(Id StaffDocument) }
    deriving (Eq, Show, Data)

data BillingController
    = BillingAction
    | ShowbillingStatusLiveFragmentAction
    | CreateBillingCheckoutSessionAction
    | CreateBillingPortalSessionAction
    | BillingSuccessAction
    | BillingCancelAction
    | ReconcileVenueBillingAction
    | UpdateVenueBillingControlAction
    deriving (Eq, Show, Data)

data StripeWebhooksController
    = StripeWebhookAction
    deriving (Eq, Show, Data)

data ResendWebhooksController
    = ResendWebhookAction
    deriving (Eq, Show, Data)

data E2ETestController
    = MarkE2EPasskeyVerifiedAction
    deriving (Eq, Show, Data)

data AdminController
    = AdminAction
    | XeroAction
    | StartXeroConnectionAction
    | XeroOAuthCallbackAction
    | DisconnectXeroConnectionAction
    | SyncXeroPayrollReferenceDataAction
    | OpenXeroPayItemImportAction
    | ImportXeroPayItemsAction
    | OpenXeroStaffMappingsAction
    | ApplyXeroStaffMappingAction
    | OpenXeroTimesheetPreparationAction
    | RunXeroTimesheetPreparationAction
    | RefreshXeroTimesheetPreparationAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ShowXeroProblemTimesheetApprovalRefreshConfirmationAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun), timesheetEntryId :: !(Id TimesheetEntry) }
    | RefreshXeroProblemTimesheetApprovalAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun), timesheetEntryId :: !(Id TimesheetEntry) }
    | ShowXeroTimesheetPreparationStaffMappingsFragmentAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ApplyXeroTimesheetPreparationStaffDecisionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ContinueXeroTimesheetPreparationStaffStepAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | SelectXeroTimesheetPreparationPeriodAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | OpenXeroShiftSelectionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | RefreshXeroShiftSelectionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | SelectXeroShiftGroupAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun), selectionDay :: Maybe Text }
    | ClearXeroShiftGroupAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun), selectionDay :: Maybe Text }
    | SaveXeroShiftSelectionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | SubmitXeroShiftSelectionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ApproveXeroTimesheetPreparationPayItemsAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ShowXeroTimesheetPreparationSummaryAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | ConfirmXeroTimesheetPreparationSubmissionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | RunXeroTimesheetPreparationSubmissionAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | SubmitXeroTimesheetPreparationAction { xeroTimesheetPreparationRunId :: !(Id XeroTimesheetPreparationRun) }
    | UpdateRosterEndTimesEnabledAction
    | UpdateDefaultStaffPayRateAction
    | UpdateMinutePrecisionShiftTimesEnabledAction
    | UpdateUnavailableStaffWarningThresholdAction
    | UpdateRosterTimePickerWindowAction
    | UpdateRosterWeekStartsOnAction
    | ShowAdminVenueSettingsFragmentAction
    | ShowadminInvitesLiveFragmentAction
    | ShowadminShiftTypesLiveFragmentAction
    | ShowadminRosterGroupsLiveFragmentAction
    | ShowadminExportsLiveFragmentAction
    | ShowadminXeroShellLiveFragmentAction
    | ShowadminXeroReferenceSyncLiveFragmentAction
    | ShowadminXeroTimesheetPreparationWaitLiveFragmentAction
    | ShowadminXeroPayItemImportWaitLiveFragmentAction
    | ShowadminXeroStaffMappingsWaitLiveFragmentAction { xeroReferenceSyncJobId :: !(Id AppJob) }
    | CreateVenueInvitationAction
    | RevokeVenueInvitationAction { venueInvitationId :: !(Id VenueInvitation) }
    | RenewVenueInvitationAction { venueInvitationId :: !(Id VenueInvitation) }
    | SendStaffPasskeySetupEmailAction { staffId :: !(Id Staff) }
    | SendStaffPasskeyRecoveryEmailAction { staffId :: !(Id Staff) }
    | SendStaffPasswordResetEmailAction { staffId :: !(Id Staff) }
    | CreateRosterGroupAction
    | UpdateRosterGroupAction { rosterGroupId :: !(Id RosterGroup) }
    | MoveRosterGroupUpAction { rosterGroupId :: !(Id RosterGroup) }
    | MoveRosterGroupDownAction { rosterGroupId :: !(Id RosterGroup) }
    | CreateShiftTypeAction
    | UpdateShiftTypeAction { shiftTypeId :: !(Id ShiftType) }
    | MoveShiftTypeUpAction { shiftTypeId :: !(Id ShiftType) }
    | MoveShiftTypeDownAction { shiftTypeId :: !(Id ShiftType) }
    | ProfileLiveInvalidateBillingAction
    | ProfileLiveInvalidateAdminInvitesAction
    | ProfileLiveInvalidateXeroAction
    | ProfileLiveInvalidateTimesheetWindowAction { anchorDate :: !Text }
    | ProfileLiveInvalidateRosterWindowAction { rosterGroupId :: !(Id RosterGroup), anchorDate :: !Text }
    | ProfileLiveInvalidateLeaveRequestsAction
    deriving (Eq, Show, Data)

data DaysheetDesignerController
    = DaysheetDesignerAction
    | ShowDesignerIndexBodyAction
    | ShowDesignerFieldAction { definitionFieldId :: Maybe Text, containerId :: Maybe Text }
    | ShowDesignerFieldBodyAction { definitionFieldId :: Maybe Text, containerId :: Maybe Text }
    | ShowDesignerListAction { definitionListId :: Maybe Text }
    | ShowDesignerListBodyAction { definitionListId :: Maybe Text }
    | ShowDesignerReferenceRetirementAction { referenceSourceId :: UUID, referenceRecordId :: UUID }
    | ShowDesignerReferenceRetirementBodyAction { referenceSourceId :: UUID, referenceRecordId :: UUID }
    | ShowDesignerReferenceAction { referenceSourceId :: UUID, referenceRecordId :: UUID, referenceFieldId :: UUID }
    | ShowDesignerReferenceBodyAction { referenceSourceId :: UUID, referenceRecordId :: UUID, referenceFieldId :: UUID }
    | AddDesignerReferenceAction
    | SaveDesignerReferenceValueAction
    | RetireDesignerReferenceAction
    | ShowDesignerReportAction { layoutReportId :: Maybe Text }
    | ShowDesignerReportBodyAction { layoutReportId :: Maybe Text }
    | ShowDesignerSectionAction { layoutReportId :: Maybe Text, layoutSectionId :: Maybe Text }
    | ShowDesignerSectionBodyAction { layoutReportId :: Maybe Text, layoutSectionId :: Maybe Text }
    | ShowDesignerBlockAction { layoutReportId :: Maybe Text, blockSectionId :: UUID, layoutBlockIndex :: Maybe Text, layoutContentKind :: Text, layoutSourceId :: Maybe Text }
    | ShowDesignerBlockBodyAction { layoutReportId :: Maybe Text, blockSectionId :: UUID, layoutBlockIndex :: Maybe Text, layoutContentKind :: Text, layoutSourceId :: Maybe Text }
    | ShowDesignerChoiceAction { choiceFieldId :: UUID, definitionChoiceId :: Maybe Text }
    | ShowDesignerChoiceBodyAction { choiceFieldId :: UUID, definitionChoiceId :: Maybe Text }
    | SaveDesignerChoiceAction
    | RemoveDesignerChoiceAction
    | MoveDesignerChoiceAction
    | ShowDesignerCalculationAction { calculationFieldId :: UUID, calculationLocation :: Maybe Text, calculationGroup :: Text, calculationReferencePath :: Maybe Text }
    | ShowDesignerCalculationBodyAction { calculationFieldId :: UUID, calculationLocation :: Maybe Text, calculationGroup :: Text, calculationReferencePath :: Maybe Text }
    | ShowDesignerConstantAction { calculationFieldId :: UUID, calculationLocation :: Maybe Text }
    | ShowDesignerConstantBodyAction { calculationFieldId :: UUID, calculationLocation :: Maybe Text }
    | UseDesignerCalculationPartAction
    | SaveDesignerConstantAction
    | MakeDesignerFieldEnteredAction
    | MoveDesignerItemAction
    | SaveDesignerReportAction
    | SaveDesignerSectionAction
    | SaveDesignerBlockAction
    | RemoveDesignerReportAction
    | RemoveDesignerSectionAction
    | RemoveDesignerBlockAction
    | SaveDesignerFieldAction
    | SaveDesignerListAction
    | RemoveDesignerFieldAction
    | RemoveDesignerListAction
    | StageDesignerStarterAction
    | PublishDesignerDraftAction
    deriving (Eq, Show, Data)

data DaysheetsController
    = DaysheetsAction
    | CreateDaysheetAction
    | ShowDaysheetBodyAction { daysheetId :: Id Daysheet }
    | ShowDaysheetReportAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | ShowDaysheetSendAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | AddDaysheetRecipientAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | RemoveDaysheetRecipientAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | SendDaysheetReportAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | ShowDaysheetHistoryAction { daysheetId :: Id Daysheet, frozenReportId :: Maybe UUID }
    | ShowDaysheetHistoryBodyAction { daysheetId :: Id Daysheet, frozenReportId :: Maybe UUID }
    | DownloadDaysheetWorkbookAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    | ShowDaysheetReportBodyAction { daysheetId :: Id Daysheet, configuredReportId :: UUID }
    -- IHP AutoRoute supports Maybe Text, not Maybe UUID. The controller
    -- validates this raw route token before resolving the typed cell scope.
    | ShowDaysheetCellAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetTextAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetNumberAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetBooleanAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetSelectionAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetDateAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | SaveDaysheetClockAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | KeepSavedDaysheetCellAction { daysheetId :: Id Daysheet, occurrence :: Int, rowId :: Maybe Text }
    | AddDaysheetRowAction { daysheetId :: Id Daysheet, listId :: UUID }
    | SubmitDaysheetAction { daysheetId :: Id Daysheet }
    | ShowDaysheetRowDeletionAction { daysheetId :: Id Daysheet, listId :: UUID, recordId :: UUID }
    | DeleteDaysheetRowAction { daysheetId :: Id Daysheet, listId :: UUID, recordId :: UUID }
    deriving (Eq, Show, Data)

data FeedbackController
    = FeedbackAction
    | NewFeedbackAction
    | CreateFeedbackAction
    | ShowFeedbackBoardAction
    | VoteFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | UnvoteFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | ShowFeedbackReviewAction
    | ShowFeedbackDesktopCountAction
    | ShowFeedbackMobileCountAction
    | EditFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | UpdateFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | PublishFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | ShowFeedbackArchiveConfirmationAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | ArchiveFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    | RestoreFeedbackAction { feedbackItemId :: !(Id UserFeedbackItem) }
    deriving (Eq, Show, Data)

data HelpController
    = ShowPageHelpAction { topic :: !Text }
    deriving (Eq, Show, Data)

data SupportController
    = SupportAction
    | ShowFwcMapdAwardRatesSectionAction
    | ShowPublicHolidaysSectionAction
    | RunXeroTimesheetDiagnosticAction
    | CreateSupportVenueOnboardingInvitationAction
    | RenewSupportVenueOnboardingInvitationAction { onboardingInvitationId :: !(Id VenueOnboardingInvitation) }
    | CreateFwcMapdRefreshJobAction
    | CreateSupportEmailResendAction { emailDeliveryJobId :: !(Id AppJob) }
    | StartSupportImpersonationAction
    | ExitSupportImpersonationAction
    | SwitchSupportImpersonationAction
    | SwitchSupportVenueAction
    deriving (Eq, Show, Data)

data StaffController
    = NewStaffAction
    | CreateStaffAction
    | EditStaffAction { staffId :: !(Id Staff) }
    | ShowStaffContentLiveFragmentAction { staffId :: !(Id Staff) }
    | UpdateStaffAction { staffId :: !(Id Staff) }
    | NewRemoveStaffAction { staffId :: !(Id Staff) }
    | RemoveStaffAction { staffId :: !(Id Staff) }
    | NewTrialStaffInvitationAction { staffId :: !(Id Staff) }
    | CreateTrialStaffInvitationAction { staffId :: !(Id Staff) }
    | RenewTrialStaffInvitationAction { venueInvitationId :: !(Id VenueInvitation) }
    deriving (Eq, Show, Data)

newtype LiveUpdatesWSApp
    = LiveUpdatesWSApp
        { subscriptionIds :: [(UUID, Text)]
        }
    deriving (Eq, Show, Data)

data RosterTemplatesController
    = DeleteRosterTemplateAction { rosterTemplateId :: !(Id RosterTemplate) }
    | PreviewRosterTemplateApplicationAction { rosterGroupId :: !(Id RosterGroup) }
    | ApplyRosterTemplateAction { rosterTemplateId :: !(Id RosterTemplate), rosterGroupId :: !(Id RosterGroup) }
    | ConfirmDeleteRosterTemplateAction { rosterTemplateId :: !(Id RosterTemplate), rosterGroupId :: !(Id RosterGroup) }
    | ShowRosterTemplateLibraryFragmentAction { rosterGroupId :: !(Id RosterGroup) }
    | PreviewRosterTemplateCaptureAction { rosterGroupId :: !(Id RosterGroup) }
    | CreateRosterTemplateCaptureAction { rosterGroupId :: !(Id RosterGroup) }
    deriving (Eq, Show, Data)

data RosterWeeksController
    = RosterWeeksAction
    | ShowRosterWindowAction { anchorDate :: !Text }
    | ShowRosterDayTimelineContentFragmentAction { anchorDate :: !Text, rosterDayId :: !(Id RosterDay) }
    | ShowRosterWeekOverviewFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekContentFragmentAction { anchorDate :: !Text }
    | ShowRosterFitPreferenceAction { anchorDate :: !Text }
    | ShowRosterWeekGridToolbarFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekGridFrameFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekDayColumnsFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekDayRailFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekWageRailFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekSlotsGridFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekStaffPanelFragmentAction { anchorDate :: !Text }
    | ShowRosterSettingsFragmentAction { anchorDate :: !Text }
    | ShowRosterWeekDaySectionFragmentAction { anchorDate :: !Text, rosterDayId :: !(Id RosterDay) }
    | ShowRosterWeekRowFragmentAction { anchorDate :: !Text, rosterDayId :: !(Id RosterDay), rowIndex :: !Int }
    | UpdateRosterAssignmentFiltersAction
    | CreateRosterWeekAction
    | ShowCopyRosterWeekConfirmationAction
    | CopyRosterWeekAction
    | ToggleRosterWeekLiveStatusAction
    | ShowRosterNotificationConfirmationAction
    | CreateRosterNotificationRunAction
    | CreateRosterWeekSlotDefinitionAction
    | RemoveRosterWeekSlotDefinitionAction { rosterWeekSlotDefinitionId :: !(Id RosterLane) }
    | SortRosterWeekAction
    | ToggleRosterDayClosedAction { rosterDayId :: !(Id RosterDay) }
    | AddRosterRowAction { rosterDayId :: !(Id RosterDay) }
    | RemoveRosterRowAction { rosterDayId :: !(Id RosterDay) }
    | UpdateRosterLayoutPreferenceAction
    | MoveRosterShiftToSlotAction
    | MoveRosterTimelineShiftAction
    | DuplicateRosterShiftToDayAction
    | DropRosterStaffAction
    | UpdateRosterWarningPreferenceAction
    | UpdateRosterWageEstimatePreferenceAction
    | ToggleRosterManagerModeAction
    | UpdateRosterFitWholeWeekAction
    | UpdateRosterOwnLiveShiftHighlightPreferenceAction
    | NewRosterSlotDialogAction { rosterDayId :: !(Id RosterDay), rosterWeekSlotDefinitionId :: !(Id RosterLane), rowIndex :: !Int }
    | EditRosterSlotDialogAction { rosterSlotId :: !(Id RosterSlot) }
    | CreateRosterSlotAction { rosterDayId :: !(Id RosterDay), rosterWeekSlotDefinitionId :: !(Id RosterLane), rowIndex :: !Int }
    | UpdateRosterSlotAction { rosterSlotId :: !(Id RosterSlot) }
    | ShowRosterSlotDeleteConfirmationAction { rosterSlotId :: !(Id RosterSlot) }
    | DeleteRosterSlotAction { rosterSlotId :: !(Id RosterSlot) }
    deriving (Eq, Show, Data)

-- Auth support: where to redirect unauthenticated users
instance HasNewSessionUrl User where
    newSessionUrl _ = "/NewSession"

-- Tell IHP which record type represents the logged-in user
type instance CurrentUserRecord = User
