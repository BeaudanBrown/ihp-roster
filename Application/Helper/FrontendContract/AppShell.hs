{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.AppShell
    ( AppShellContract
    , AppShell
    , AppNavigationHeader
    , AppPageContent
    , PartialNavigate
    , PartialNavigationHtmxAttrs
    , OpenFeedbackDialog
    , OpenPayrollWorkbookConfigurationDialog
    , ConfirmTimesheetExportDownload
    , ConfirmTimesheetExportSelection
    , OpenTimesheetSelectionDialog
    , OpenXeroShiftSelection
    , RefreshXeroShiftSelection
    , ChangeXeroShiftSelectionGroup
    , SaveXeroShiftSelection
    , SubmitXeroShiftSelection
    , SelectionRunUpdatedAtField
    , RefreshTimesheetSelectionDialog
    , ChangeTimesheetSelectionGroup
    , GenerateSelectedTimesheetExport
    , SendBlockedExportToSupport
    , SelectionRangeStartField
    , SelectionRangeEndField
    , SelectionExportTypeField
    , SelectedTimesheetEntriesField
    , ApproveExportReviewTimesheet
    , ApproveAllExportReviewTimesheets
    , ApproveXeroReviewTimesheet
    , ApproveAllXeroReviewTimesheets
    , ExportReviewFilteredField
    , ReviewTimesheetEntryIdsField
    , OpenPayrollWorkbookConfigurationDeleteDialog
    , DeletePayrollWorkbookConfigurationOverlay
    , ConfirmDisablePayrollReportsField
    , OpenRecipientGroupDialog
    , SaveRecipientGroup
    , OpenRecipientGroupDeleteDialog
    , DeleteRecipientGroup
    , RecipientGroupIdField
    , RecipientGroupNameField
    , RecipientGroupAddressesField
    , RecipientGroupEntryField
    , RecipientGroupAddField
    , RecipientGroupRemoveField
    , RecipientGroupRevisionField
    , RecipientGroupDisableScheduleField
    , OpenPayrollReports
    , OpenPayrollReportEmail
    , SavePayrollReports
    , PreviewPayrollReport
    , SendPayrollReport
    , ReportTemplateField
    , ReportGroupField
    , ReportEnabledField
    , ReportRevisionField
    , ReportWeekField
    , ReportConfigurationRevisionField
    , ReportGroupRevisionField
    , ReportRosterStartField
    , ReportTimezoneField
    , ReportRepeatField
    , ReportConfirmationField
    , CreatePayrollWorkbookConfigurationOverlay
    , UpdatePayrollWorkbookConfigurationOverlay
    , AddPayrollWorkbookConfigurationSheetOverlay
    , RemovePayrollWorkbookConfigurationSheetOverlay
    , MovePayrollWorkbookConfigurationSheetUpOverlay
    , MovePayrollWorkbookConfigurationSheetDownOverlay
    , PayrollWorkbookConfigurationDraftFields
    , ExportAnchorDateField
    , PayrollWorkbookConfigurationNameField
    , PayrollWorkbookSheetFamiliesField
    , PayrollWorkbookConfigurationRevisionField
    , PayrollWorkbookConfigurationIdField
    , PayrollWorkbookConfigurationSheetField
    , SubmitFeedback
    , FeedbackTypeField
    , ContentField
    , FeedbackTitleField
    , OpenTimesheetEntryDialog
    , OpenTimesheetFiltersDialog
    , EditTimesheetEntryDialog
    , CreateTimesheetEntryOverlay
    , UpdateTimesheetEntryOverlay
    , OpenTimesheetDeleteConfirmationDialog
    , DeleteTimesheetEntryOverlay
    , StaffFilterIdField
    , StaffIdField
    , ShiftTypeIdField
    , WorkedOnField
    , StartTimeField
    , EndTimeField
    , HadBreakField
    , BreakStartTimeField
    , BreakEndTimeField
    , StaffCommentField
    , ManagerNoteField
    , OpenPasskeySetupDialog
    , OpenPasskeyRecoveryCodeDialog
    , OpenPasskeyDeleteConfirmationDialog
    , OpenCalendarDisconnectConfirmationDialog
    , DeletePasskeyOverlay
    , SubmitPasskeyProtectedAction
    , OpenXeroStaffMappingsOverlay
    , ApplyXeroStaffMappingOverlay
    , OpenXeroTimesheetPreparationOverlay
    , RunXeroTimesheetPreparationOverlay
    , ContinueXeroTimesheetPreparationStaffOverlay
    , SelectXeroTimesheetPreparationPeriodOverlay
    , ApproveXeroTimesheetPreparationPayItemsOverlay
    , ConfirmXeroTimesheetPreparationSubmissionOverlay
    , RunXeroTimesheetPreparationSubmissionOverlay
    , ApplyXeroTimesheetPreparationStaffDecisionOverlay
    , OpenXeroProblemTimesheetApprovalConfirmationDialog
    , RefreshXeroProblemTimesheetApprovalOverlay
    , RefreshXeroTimesheetPreparationOverlay
    , SubmitXeroTimesheetPreparationOverlay
    , OpenXeroPayItemImportOverlay
    , ImportXeroPayItemsOverlay
    , OpenRosterShiftDialog
    , OpenRosterStaffCreateDialog
    , OpenRosterStaffEditDialog
    , OpenStaffLeaveRequestDialog
    , OpenTrialStaffInvitationDialog
    , OpenStaffRemovalDialog
    , CreateRosterShiftOverlay
    , UpdateRosterShiftOverlay
    , OpenRosterSlotDeleteConfirmationDialog
    , ConfirmDeleteRosterSlotOverlay
    , ConfirmRemoveRosterRowOverlay
    , CreateTrialStaffOverlay
    , UpdateStaffProfileOverlay
    , UpdateStaffShiftPreferencesOverlay
    , CreateTrialStaffInvitationOverlay
    , RemoveStaffOverlay
    , AnchorDateField
    , RosterCalendarRevisionField
    , FirstNameField
    , LastNameField
    , PreferredNameField
    , PhoneField
    , IdealShiftsPerWeekField
    , EmergencyContactNameField
    , EmergencyContactPhoneField
    , SectionField
    , VenueRoleField
    , EmploymentBasisField
    , PayRateSelectionField
    , AnnualSalaryField
    , SalaryStartDateField
    , RosterGroupIdsField
    , RosterGroupIdField
    , ShiftPreferenceKeysField
    , ConfirmDeletePopulatedRowField
    , PeriodKeyField
    , XeroEmployeeSelectionField
    , XeroEarningsRateIdField
    , AccountCodeField
    , ExpectedActiveCalculationIdField
    , ExpectedApprovalTimestampField
    , InvitationEmailField
    ) where

import Application.Helper.Export.Types (ExportJobType)
import Application.Helper.FrontendContract.DSL
import Application.Helper.FrontendContract.Overlay (DialogOverlayMount)
import Application.Helper.FrontendContract.Surface.Profile (StaffProfileSectionValue)
import Application.PayRateSelection (StaffEmploymentSelection,
                                     StaffPayRateSelection)
import Application.Xero.EmployeeId (XeroEmployeeSelection)
import Generated.Types (FeedbackTypeEnum,
                        VenueRoleEnum)

data AppShell
data AppNavigationHeader
data AppPageContent
data PartialNavigate
data PartialNavigationHtmxAttrs

data OpenFeedbackDialog
data OpenPayrollWorkbookConfigurationDialog
data ConfirmTimesheetExportDownload
data ConfirmTimesheetExportSelection
data OpenTimesheetSelectionDialog
data OpenXeroShiftSelection
data RefreshXeroShiftSelection
data ChangeXeroShiftSelectionGroup
data SaveXeroShiftSelection
data SubmitXeroShiftSelection
data SelectionRunUpdatedAtField
data RefreshTimesheetSelectionDialog
data ChangeTimesheetSelectionGroup
data GenerateSelectedTimesheetExport
data SendBlockedExportToSupport
data SelectionRangeStartField
data SelectionRangeEndField
data SelectionExportTypeField
data SelectedTimesheetEntriesField
data ApproveExportReviewTimesheet
data ApproveAllExportReviewTimesheets
data ApproveXeroReviewTimesheet
data ApproveAllXeroReviewTimesheets
data ExportReviewFilteredField
data ReviewTimesheetEntryIdsField
data OpenPayrollWorkbookConfigurationDeleteDialog
data DeletePayrollWorkbookConfigurationOverlay
data ConfirmDisablePayrollReportsField
data OpenRecipientGroupDialog
data SaveRecipientGroup
data OpenRecipientGroupDeleteDialog
data DeleteRecipientGroup
data RecipientGroupIdField
data RecipientGroupNameField
data RecipientGroupAddressesField
data RecipientGroupEntryField
data RecipientGroupAddField
data RecipientGroupRemoveField
data RecipientGroupRevisionField
data RecipientGroupDisableScheduleField
data OpenPayrollReports
data OpenPayrollReportEmail
data SavePayrollReports
data PreviewPayrollReport
data SendPayrollReport
data ReportTemplateField
data ReportGroupField
data ReportEnabledField
data ReportRevisionField
data ReportWeekField
data ReportConfigurationRevisionField
data ReportGroupRevisionField
data ReportRosterStartField
data ReportTimezoneField
data ReportRepeatField
data ReportConfirmationField
data CreatePayrollWorkbookConfigurationOverlay
data UpdatePayrollWorkbookConfigurationOverlay
data AddPayrollWorkbookConfigurationSheetOverlay
data RemovePayrollWorkbookConfigurationSheetOverlay
data MovePayrollWorkbookConfigurationSheetUpOverlay
data MovePayrollWorkbookConfigurationSheetDownOverlay
data ExportAnchorDateField
data PayrollWorkbookConfigurationNameField
data PayrollWorkbookSheetFamiliesField
data PayrollWorkbookConfigurationRevisionField
data PayrollWorkbookConfigurationIdField
data PayrollWorkbookConfigurationSheetField
data SubmitFeedback
data FeedbackTypeField
data ContentField
data FeedbackTitleField

data OpenTimesheetEntryDialog
data OpenTimesheetFiltersDialog
data EditTimesheetEntryDialog
data CreateTimesheetEntryOverlay
data UpdateTimesheetEntryOverlay
data OpenTimesheetDeleteConfirmationDialog
data DeleteTimesheetEntryOverlay
data StaffFilterIdField
data StaffIdField
data ShiftTypeIdField
data WorkedOnField
data StartTimeField
data EndTimeField
data HadBreakField
data BreakStartTimeField
data BreakEndTimeField
data StaffCommentField
data ManagerNoteField

data OpenPasskeySetupDialog
data OpenPasskeyRecoveryCodeDialog
data OpenPasskeyDeleteConfirmationDialog
data OpenCalendarDisconnectConfirmationDialog
data DeletePasskeyOverlay
data SubmitPasskeyProtectedAction
data OpenXeroStaffMappingsOverlay
data ApplyXeroStaffMappingOverlay
data OpenXeroTimesheetPreparationOverlay
data RunXeroTimesheetPreparationOverlay
data ContinueXeroTimesheetPreparationStaffOverlay
data SelectXeroTimesheetPreparationPeriodOverlay
data ApproveXeroTimesheetPreparationPayItemsOverlay
data ConfirmXeroTimesheetPreparationSubmissionOverlay
data RunXeroTimesheetPreparationSubmissionOverlay
data ApplyXeroTimesheetPreparationStaffDecisionOverlay
data OpenXeroProblemTimesheetApprovalConfirmationDialog
data RefreshXeroTimesheetPreparationOverlay
data RefreshXeroProblemTimesheetApprovalOverlay
data SubmitXeroTimesheetPreparationOverlay
data OpenXeroPayItemImportOverlay
data ImportXeroPayItemsOverlay
data OpenRosterShiftDialog
data OpenRosterStaffCreateDialog
data OpenRosterStaffEditDialog
data OpenStaffLeaveRequestDialog
data OpenTrialStaffInvitationDialog
data OpenStaffRemovalDialog
data CreateRosterShiftOverlay
data UpdateRosterShiftOverlay
data OpenRosterSlotDeleteConfirmationDialog
data ConfirmDeleteRosterSlotOverlay
data ConfirmRemoveRosterRowOverlay
data CreateTrialStaffOverlay
data UpdateStaffProfileOverlay
data UpdateStaffShiftPreferencesOverlay
data CreateTrialStaffInvitationOverlay
data RemoveStaffOverlay
data AnchorDateField
data RosterCalendarRevisionField
data FirstNameField
data LastNameField
data PreferredNameField
data PhoneField
data IdealShiftsPerWeekField
data EmergencyContactNameField
data EmergencyContactPhoneField
data SectionField
data VenueRoleField
data EmploymentBasisField
data PayRateSelectionField
data AnnualSalaryField
data SalaryStartDateField
data RosterGroupIdsField
data RosterGroupIdField
data ShiftPreferenceKeysField
data ConfirmDeletePopulatedRowField
data PeriodKeyField
data XeroEmployeeSelectionField
data XeroEarningsRateIdField
data AccountCodeField
data ExpectedActiveCalculationIdField
data ExpectedApprovalTimestampField
data InvitationEmailField

type AppShellContract =
    Global AppShell
        '[ DomAttr AppNavigationHeader
         , DomAttr AppPageContent
         , AppShellAction PartialNavigate
            '[]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellCustomHtmx PartialNavigationHtmxAttrs "partial navigation supplies route-specific target, swap, select, push-url, and sync attrs"
             ]
         , AppShellAction OpenFeedbackDialog
            '[]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenRecipientGroupDialog '[] DialogLauncherOptions
         , AppShellAction OpenRecipientGroupDeleteDialog '[] DialogLauncherOptions
         , AppShellAction SaveRecipientGroup
            '[ Field RecipientGroupNameField 'WireText
             , Field RecipientGroupAddressesField 'WireText
             , OptionalField RecipientGroupIdField 'WireUUID
             , OptionalField RecipientGroupRevisionField 'WireInt
             , OptionalField RecipientGroupEntryField 'WireText
             , OptionalField RecipientGroupAddField 'WireBool
             , OptionalField RecipientGroupRemoveField 'WireText
             ] DialogSubmitOptions
         , AppShellAction DeleteRecipientGroup
            '[ Field RecipientGroupRevisionField 'WireInt
             , OptionalField RecipientGroupDisableScheduleField 'WireBool
             ]
            '[ AppShellHtmxMethod 'AppShellDelete
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenPayrollReports '[ OptionalField ReportWeekField 'WireDay ] DialogLauncherOptions
         , AppShellAction OpenPayrollReportEmail '[ OptionalField ReportGroupField 'WireUUID ] DialogLauncherOptions
         , AppShellAction SavePayrollReports
            '[ OptionalField ReportTemplateField 'WireUUID
             , OptionalField ReportGroupField 'WireUUID
             , OptionalField ReportEnabledField 'WireBool
             , OptionalField ReportRevisionField 'WireInt
             , OptionalField ReportWeekField 'WireDay
             ] DialogSubmitOptions
         , AppShellAction PreviewPayrollReport
            '[ Field ReportWeekField 'WireDay
             , Field ReportTemplateField 'WireUUID
             , OptionalField ReportGroupField 'WireUUID
             ] DialogSubmitOptions
         , AppShellAction SendPayrollReport
            '[ Field ReportWeekField 'WireDay
             , Field ReportTemplateField 'WireUUID
             , Field ReportGroupField 'WireUUID
             , Field ReportConfigurationRevisionField 'WireInt
             , Field ReportGroupRevisionField 'WireInt
             , Field ReportRosterStartField 'WireInt
             , Field ReportTimezoneField 'WireText
             , OptionalField ReportRepeatField 'WireBool
             , Field ReportConfirmationField 'WireUUID
             ] DialogSubmitOptions
         , AppShellAction OpenPayrollWorkbookConfigurationDialog '[] DialogLauncherOptions
         , AppShellAction ConfirmTimesheetExportDownload TimesheetSelectionFields DialogSubmitOptions
         , AppShellAction ConfirmTimesheetExportSelection TimesheetSelectionFields DialogSubmitOptions
         , AppShellAction OpenTimesheetSelectionDialog TimesheetSelectionFields DialogLauncherOptions
         , AppShellAction RefreshTimesheetSelectionDialog TimesheetSelectionFields
             '[ AppShellHtmxMethod 'AppShellPost
              , AppShellHtmxTarget DialogOverlayMount
              , AppShellHtmxSwap "innerHTML"
              , AppShellHtmxTrigger "change"
              , AppShellHtmxSync "#timesheet-selection-form:replace"
              , AppShellHtmxPushUrl 'AppShellPushUrlFalse
              ]
         , AppShellAction ChangeTimesheetSelectionGroup TimesheetSelectionFields TimesheetSelectionSubmitOptions
         , AppShellAction GenerateSelectedTimesheetExport TimesheetSelectionFields TimesheetSelectionSubmitOptions
         , AppShellAction SendBlockedExportToSupport TimesheetSelectionFields BlockedExportSupportSubmitOptions
         , AppShellAction ApproveExportReviewTimesheet ExportReviewContinuationFields ReviewApprovalSubmitOptions
         , AppShellAction ApproveAllExportReviewTimesheets
            '[ Field SelectionRangeStartField 'WireDay
             , Field SelectionRangeEndField 'WireDay
             , Field SelectionExportTypeField ('WireClosed ExportJobType)
             , OptionalField PayrollWorkbookConfigurationIdField 'WireUUID
             , Field ExportReviewFilteredField 'WireBool
             , Field ReviewTimesheetEntryIdsField ('WireList 'WireUUID)
             ]
            ReviewApprovalSubmitOptions
         , AppShellAction ApproveXeroReviewTimesheet '[] ReviewApprovalSubmitOptions
         , AppShellAction ApproveAllXeroReviewTimesheets
            '[ Field ReviewTimesheetEntryIdsField ('WireList 'WireUUID)
             ]
            ReviewApprovalSubmitOptions
         , AppShellAction OpenXeroShiftSelection '[] DialogLauncherOptions
         , AppShellAction RefreshXeroShiftSelection XeroShiftSelectionFields
             '[ AppShellHtmxMethod 'AppShellPost
              , AppShellHtmxTarget DialogOverlayMount
              , AppShellHtmxSwap "innerHTML"
              , AppShellHtmxTrigger "change"
              , AppShellHtmxSync "#timesheet-selection-form:replace"
              , AppShellHtmxPushUrl 'AppShellPushUrlFalse
              ]
         , AppShellAction ChangeXeroShiftSelectionGroup XeroShiftSelectionFields TimesheetSelectionSubmitOptions
         , AppShellAction SaveXeroShiftSelection XeroShiftSelectionFields TimesheetSelectionSubmitOptions
         , AppShellAction SubmitXeroShiftSelection XeroShiftSelectionFields XeroShiftSelectionSubmitOptions
         , AppShellAction OpenPayrollWorkbookConfigurationDeleteDialog '[] DialogLauncherOptions
         , AppShellAction DeletePayrollWorkbookConfigurationOverlay
            '[ OptionalField ConfirmDisablePayrollReportsField 'WireBool ]
            '[ AppShellHtmxMethod 'AppShellDelete
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction CreatePayrollWorkbookConfigurationOverlay
            '[ Field ExportAnchorDateField 'WireDay
             , Field PayrollWorkbookConfigurationNameField 'WireText
             , Field PayrollWorkbookSheetFamiliesField ('WireList 'WireText)
             ]
            DialogSubmitOptions
         , AppShellAction UpdatePayrollWorkbookConfigurationOverlay
            '[ Field ExportAnchorDateField 'WireDay
             , Field PayrollWorkbookConfigurationNameField 'WireText
             , Field PayrollWorkbookSheetFamiliesField ('WireList 'WireText)
             , Field PayrollWorkbookConfigurationRevisionField 'WireInt
             ]
            DialogSubmitOptions
         , AppShellAction AddPayrollWorkbookConfigurationSheetOverlay PayrollWorkbookConfigurationDraftFields PayrollWorkbookConfigurationDraftOptions
         , AppShellAction RemovePayrollWorkbookConfigurationSheetOverlay PayrollWorkbookConfigurationDraftFields PayrollWorkbookConfigurationDraftOptions
         , AppShellAction MovePayrollWorkbookConfigurationSheetUpOverlay PayrollWorkbookConfigurationDraftFields PayrollWorkbookConfigurationDraftOptions
         , AppShellAction MovePayrollWorkbookConfigurationSheetDownOverlay PayrollWorkbookConfigurationDraftFields PayrollWorkbookConfigurationDraftOptions
         , AppShellAction SubmitFeedback
            '[ Field FeedbackTypeField ('WireClosed FeedbackTypeEnum)
             , Field ContentField 'WireText
             , Field FeedbackTitleField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenTimesheetFiltersDialog
            '[]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenTimesheetEntryDialog
            '[]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction EditTimesheetEntryDialog
            '[]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction CreateTimesheetEntryOverlay TimesheetEntryFields TimesheetEntrySubmitOptions
         , AppShellAction UpdateTimesheetEntryOverlay TimesheetEntryFields TimesheetEntrySubmitOptions
         , AppShellAction OpenTimesheetDeleteConfirmationDialog
            '[ Field AnchorDateField 'WireText
             , Field RosterCalendarRevisionField 'WireText
             , OptionalField StaffFilterIdField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction DeleteTimesheetEntryOverlay
            '[ Field AnchorDateField 'WireText
             , Field RosterCalendarRevisionField 'WireText
             , Field StaffFilterIdField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellDelete
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenPasskeySetupDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenPasskeyRecoveryCodeDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenPasskeyDeleteConfirmationDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenCalendarDisconnectConfirmationDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction DeletePasskeyOverlay
            '[]
            '[ AppShellHtmxMethod 'AppShellDelete
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction SubmitPasskeyProtectedAction
            '[]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenXeroStaffMappingsOverlay '[] DialogSubmitOptions
         , AppShellAction ApplyXeroStaffMappingOverlay
            '[ Field StaffIdField 'WireUUID
             , Field XeroEmployeeSelectionField ('WireDomain XeroEmployeeSelection)
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             , AppShellHtmxTrigger "change, submit"
             , AppShellHtmxSync "#xero-staff-mappings:queue all"
             ]
         , AppShellAction OpenXeroTimesheetPreparationOverlay '[] DialogSubmitOptions
         , AppShellAction RunXeroTimesheetPreparationOverlay
            '[]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             , AppShellHtmxTrigger "load"
             -- Progress invalidations may replace the ready form while its POST
             -- is in flight. Synchronize on the stable mount, not that form.
             , AppShellHtmxSync "#dialog-overlay-mount:drop"
             , AppShellHtmxIndicator "#xero-timesheet-preparation-modal-loading-indicator"
             ]
         , AppShellAction ContinueXeroTimesheetPreparationStaffOverlay '[] DialogSubmitOptions
         , AppShellAction SelectXeroTimesheetPreparationPeriodOverlay
            '[ Field PeriodKeyField 'WireText
             ]
            DialogSubmitOptions
         , AppShellAction ApproveXeroTimesheetPreparationPayItemsOverlay
            '[ OptionalField AccountCodeField 'WireText
             ]
            DialogSubmitOptions
         , AppShellAction ConfirmXeroTimesheetPreparationSubmissionOverlay '[] DialogSubmitOptions
         , AppShellAction RunXeroTimesheetPreparationSubmissionOverlay '[] DialogSubmitOptions
         , AppShellAction ApplyXeroTimesheetPreparationStaffDecisionOverlay
            '[ Field StaffIdField 'WireUUID
             , Field XeroEmployeeSelectionField ('WireDomain XeroEmployeeSelection)
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             , AppShellHtmxTrigger "change, submit"
             , AppShellHtmxSync "#xero-preparation-staff-mappings:queue all"
             ]
         , AppShellAction RefreshXeroTimesheetPreparationOverlay '[] DialogSubmitOptions
         , AppShellAction OpenXeroProblemTimesheetApprovalConfirmationDialog
            '[ Field ExpectedActiveCalculationIdField 'WireUUID
             , Field ExpectedApprovalTimestampField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellGet
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction RefreshXeroProblemTimesheetApprovalOverlay
            '[ Field ExpectedActiveCalculationIdField 'WireUUID
             , Field ExpectedApprovalTimestampField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction SubmitXeroTimesheetPreparationOverlay
            '[ OptionalField AccountCodeField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction OpenXeroPayItemImportOverlay DialogLauncherFields DialogLauncherOptions
         , AppShellAction ImportXeroPayItemsOverlay
            '[ Field XeroEarningsRateIdField 'WireText
             ]
            DialogSubmitOptions
         , AppShellAction OpenRosterShiftDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenRosterStaffCreateDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenRosterStaffEditDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenStaffLeaveRequestDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenTrialStaffInvitationDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction OpenStaffRemovalDialog DialogLauncherFields DialogLauncherOptions
         , AppShellAction CreateRosterShiftOverlay RosterShiftFields DialogSubmitOptions
         , AppShellAction UpdateRosterShiftOverlay RosterShiftFields DialogSubmitOptions
         , AppShellAction OpenRosterSlotDeleteConfirmationDialog
            '[ Field AnchorDateField 'WireDay
             , Field RosterCalendarRevisionField 'WireInt
             ]
            DialogLauncherOptions
         , AppShellAction ConfirmDeleteRosterSlotOverlay
            '[ Field AnchorDateField 'WireDay
             , Field RosterCalendarRevisionField 'WireInt
             ]
            '[ AppShellHtmxMethod 'AppShellDelete
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         , AppShellAction ConfirmRemoveRosterRowOverlay
            '[ Field ConfirmDeletePopulatedRowField 'WireText
             , Field AnchorDateField 'WireText
             , Field RosterCalendarRevisionField 'WireText
             ]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             , AppShellHtmxSync "#roster-week-shell:replace"
             ]
         , AppShellAction CreateTrialStaffOverlay StaffProfileFields DialogSubmitOptions
         , AppShellAction UpdateStaffProfileOverlay StaffProfileFields DialogSubmitOptions
         , AppShellAction UpdateStaffShiftPreferencesOverlay StaffShiftPreferenceFields DialogSubmitOptions
         , AppShellAction CreateTrialStaffInvitationOverlay
            '[ Field InvitationEmailField 'WireText
             ]
            DialogSubmitOptions
         , AppShellAction RemoveStaffOverlay
            '[]
            '[ AppShellHtmxMethod 'AppShellPost
             , AppShellHtmxTarget DialogOverlayMount
             , AppShellHtmxSwap "innerHTML"
             , AppShellHtmxPushUrl 'AppShellPushUrlFalse
             ]
         ]

type XeroShiftSelectionFields =
    '[ Field SelectionRunUpdatedAtField 'WireText
     , Field SelectedTimesheetEntriesField ('WireList 'WireText)
     ]

type TimesheetSelectionFields =
    '[ Field SelectionRangeStartField 'WireDay
     , Field SelectionRangeEndField 'WireDay
     , Field SelectionExportTypeField ('WireClosed ExportJobType)
     , OptionalField PayrollWorkbookConfigurationIdField 'WireUUID
     , Field SelectedTimesheetEntriesField ('WireList 'WireText)
     ]

type TimesheetSelectionSubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxInclude "#timesheet-selection-form"
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxSync "#timesheet-selection-form:replace"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

-- Confirmation can write to Xero: never cancel and replace an in-flight submit.
type XeroShiftSelectionSubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxInclude "#timesheet-selection-form"
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxSync "#timesheet-selection-form:drop"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

-- Export review approvals carry the continuation they redraw, never a selection.
type ExportReviewContinuationFields =
    '[ Field SelectionRangeStartField 'WireDay
     , Field SelectionRangeEndField 'WireDay
     , Field SelectionExportTypeField ('WireClosed ExportJobType)
     , OptionalField PayrollWorkbookConfigurationIdField 'WireUUID
     , Field ExportReviewFilteredField 'WireBool
     ]

-- In-dialog approvals redraw the dialog; ignore clicks while one is in flight.
type ReviewApprovalSubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxSync "#dialog-overlay-mount:drop"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

-- One click files a support report: never cancel or repeat an in-flight send.
type BlockedExportSupportSubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxSync "#blocked-export-support-form:drop"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

type DialogLauncherFields = '[]

type DialogLauncherOptions =
    '[ AppShellHtmxMethod 'AppShellGet
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

type DialogSubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]

type PayrollWorkbookConfigurationDraftFields =
    '[ Field ExportAnchorDateField 'WireDay
     , Field PayrollWorkbookConfigurationNameField 'WireText
     , Field PayrollWorkbookSheetFamiliesField ('WireList 'WireText)
     , Field PayrollWorkbookConfigurationRevisionField 'WireInt
     , OptionalField PayrollWorkbookConfigurationIdField 'WireUUID
     , Field PayrollWorkbookConfigurationSheetField 'WireText
     ]

type PayrollWorkbookConfigurationDraftOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxInclude "#payroll-workbook-configuration-editor-form"
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     , AppShellHtmxSync "#payroll-workbook-configuration-editor-form:replace"
     ]

type RosterShiftFields =
    '[ Field StaffIdField 'WireText
     , Field ShiftTypeIdField 'WireText
     , Field StartTimeField 'WireText
     , Field EndTimeField 'WireText
     , Field AnchorDateField 'WireText
     , Field RosterCalendarRevisionField 'WireText
     ]

type StaffProfileFields =
    '[ Field FirstNameField 'WireText
     , Field LastNameField 'WireText
     , Field PreferredNameField 'WireText
     , Field PhoneField 'WireText
     , Field IdealShiftsPerWeekField 'WireText
     , Field EmergencyContactNameField 'WireText
     , Field EmergencyContactPhoneField 'WireText
     , Field SectionField ('WireClosed StaffProfileSectionValue)
     , Field AnchorDateField 'WireText
     , Field RosterGroupIdField 'WireText
     , Field VenueRoleField ('WireClosed VenueRoleEnum)
     , Field EmploymentBasisField ('WireDomain StaffEmploymentSelection)
     , Field PayRateSelectionField ('WireDomain StaffPayRateSelection)
     , Field AnnualSalaryField 'WireText
     , Field SalaryStartDateField 'WireText
     , Field RosterGroupIdsField 'WireText
     ]

type StaffShiftPreferenceFields =
    '[ Field SectionField ('WireClosed StaffProfileSectionValue)
     , Field AnchorDateField 'WireText
     , Field RosterGroupIdField 'WireText
     , Field ShiftPreferenceKeysField 'WireText
     ]

type TimesheetEntryFields =
    '[ Field AnchorDateField 'WireText
     , Field RosterCalendarRevisionField 'WireText
     , Field StaffFilterIdField 'WireText
     , Field StaffIdField 'WireText
     , Field ShiftTypeIdField 'WireText
     , Field WorkedOnField 'WireText
     , Field StartTimeField 'WireText
     , Field EndTimeField 'WireText
     , Field HadBreakField 'WireText
     , Field BreakStartTimeField 'WireText
     , Field BreakEndTimeField 'WireText
     , Field StaffCommentField 'WireText
     , Field ManagerNoteField 'WireText
     ]

type TimesheetEntrySubmitOptions =
    '[ AppShellHtmxMethod 'AppShellPost
     , AppShellHtmxTarget DialogOverlayMount
     , AppShellHtmxSwap "innerHTML"
     , AppShellHtmxPushUrl 'AppShellPushUrlFalse
     ]
