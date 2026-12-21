{-# LANGUAGE TypeApplications #-}

module Web.RosterWeeks.Dom
    ( closedRosterDayRows
    , minimumOpenRosterRows
    , rosterContentFragmentId
    , rosterEmailButtonId
    , rosterNotificationLatestRunHeadingId
    , rosterNotificationSendFormId
    , rosterDayNoteBodyInputId
    , rosterDayNoteDeleteFormId
    , rosterDayNoteFormId
    , rosterDayNoteButtonId
    , rosterDayNotePreviewId
    , rosterLayoutFragmentId
    , rosterDayTimelineContentFragmentId
    , rosterGridFrameFragmentId
    , rosterGridToolbarFragmentId
    , rosterDayColumnsFragmentId
    , rosterDayRailFragmentId
    , rosterSlotsGridFragmentId
    , rosterWageRailFragmentId
    , rosterDaySectionDomId
    , rosterRowDomIdText
    , rosterStaffPanelFragmentClasses
    , rosterStaffPanelFragmentId
    , rosterTemplateCaptureFormId
    , rosterTemplateCaptureLauncherFormId
    , rosterTemplateCaptureNameInputId
    , rosterTemplateCaptureWarningConfirmationId
    , rosterTemplateCardId
    , rosterTemplateApplicationPreviewFormId
    , rosterTemplateDeleteFormId
    , rosterTemplateDeletePreviewFormId
    , rosterTemplateLibraryFragmentId
    , rosterStaffPanelStaffPaneId
    , rosterStaffPanelStaffTabId
    , rosterStaffPanelTemplatesPaneId
    , rosterStaffPanelTemplatesTabId
    , rosterStaffPanelSettingsPaneId
    , rosterStaffPanelSettingsTabId
    , rosterSelfServiceQuickToolsPaneId
    , rosterSelfServiceQuickToolsTabId
    , rosterSelfServiceSettingsPaneId
    , rosterSelfServiceSettingsTabId
    , rosterWeekShellId
    ) where

import qualified Application.Helper.FrontendContract.Surface.Roster as Surface
import Application.Helper.FrontendContract.Surface.Values
import Data.Time.Calendar (Day)
import Generated.Types
import IHP.ModelSupport (unpackId)
import IHP.Prelude

minimumOpenRosterRows :: Int
minimumOpenRosterRows = 2

closedRosterDayRows :: Int
closedRosterDayRows = 2

rosterEmailButtonId, rosterNotificationLatestRunHeadingId, rosterNotificationSendFormId :: Text
rosterEmailButtonId = "roster-email-button"
rosterNotificationLatestRunHeadingId = "roster-notification-latest-run-heading"
rosterNotificationSendFormId = "roster-notification-send-form"

rosterWeekShellId :: Text
rosterWeekShellId = surfaceDomTokenValue @Surface.RosterSurface @Surface.RosterWeekShell

rosterLayoutFragmentId :: Text
rosterLayoutFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterLayout noSurfaceFields

rosterContentFragmentId :: Text
rosterContentFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterContent noSurfaceFields

rosterDayTimelineContentFragmentId :: Id RosterDay -> Text
rosterDayTimelineContentFragmentId rosterDayId =
    surfaceFragmentTargetId @Surface.RosterDayTimelineSurface @Surface.RosterDayTimelineContent
        (surfaceField @Surface.RosterDayId (unpackId rosterDayId) &: noSurfaceFields)

rosterGridToolbarFragmentId :: Text
rosterGridToolbarFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterGridToolbar noSurfaceFields

rosterGridFrameFragmentId :: Text
rosterGridFrameFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterGridFrame noSurfaceFields

rosterDayColumnsFragmentId :: Text
rosterDayColumnsFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterDayColumns noSurfaceFields

rosterDayRailFragmentId :: Text
rosterDayRailFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterDayRail noSurfaceFields

rosterWageRailFragmentId :: Text
rosterWageRailFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterWageRail noSurfaceFields

rosterSlotsGridFragmentId :: Text
rosterSlotsGridFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterSlotsGrid noSurfaceFields

rosterStaffPanelFragmentId :: Text
rosterStaffPanelFragmentId = surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterStaffPanel noSurfaceFields

rosterTemplateCaptureFormId, rosterTemplateCaptureLauncherFormId, rosterTemplateCaptureNameInputId, rosterTemplateCaptureWarningConfirmationId, rosterTemplateDeleteFormId :: Text
rosterTemplateCaptureFormId = "roster-template-capture-form"
rosterTemplateCaptureLauncherFormId = "roster-template-capture-launcher-form"
rosterTemplateCaptureNameInputId = "roster-template-capture-name"
rosterTemplateCaptureWarningConfirmationId = "roster-template-capture-warning-confirmation"
rosterTemplateDeleteFormId = "roster-template-delete-form"

rosterTemplateCardId :: Id RosterTemplate -> Text
rosterTemplateCardId templateId = "roster-template-card-" <> tshow templateId

rosterTemplateApplicationPreviewFormId :: Id RosterTemplate -> Text
rosterTemplateApplicationPreviewFormId templateId = "roster-template-application-preview-" <> tshow templateId

rosterTemplateDeletePreviewFormId :: Id RosterTemplate -> Text
rosterTemplateDeletePreviewFormId templateId = "roster-template-delete-preview-" <> tshow templateId

rosterTemplateLibraryFragmentId :: Text
rosterTemplateLibraryFragmentId =
    surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterTemplateLibraryFragment noSurfaceFields

rosterStaffPanelFragmentClasses :: [Text]
rosterStaffPanelFragmentClasses = ["col-12", "col-xl-4", "col-xxl-3", "roster-layout-side"]

rosterStaffPanelStaffTabId, rosterStaffPanelTemplatesTabId, rosterStaffPanelSettingsTabId, rosterStaffPanelStaffPaneId, rosterStaffPanelTemplatesPaneId, rosterStaffPanelSettingsPaneId :: Text
rosterStaffPanelStaffTabId = "roster-staff-panel-staff-tab"
rosterStaffPanelTemplatesTabId = "roster-staff-panel-templates-tab"
rosterStaffPanelSettingsTabId = "roster-staff-panel-settings-tab"
rosterStaffPanelStaffPaneId = "roster-staff-panel-staff-pane"
rosterStaffPanelTemplatesPaneId = "roster-staff-panel-templates-pane"
rosterStaffPanelSettingsPaneId = "roster-staff-panel-settings-pane"

rosterSelfServiceQuickToolsTabId, rosterSelfServiceSettingsTabId, rosterSelfServiceQuickToolsPaneId, rosterSelfServiceSettingsPaneId :: Text
rosterSelfServiceQuickToolsTabId = "roster-self-service-quick-tools-tab"
rosterSelfServiceSettingsTabId = "roster-self-service-settings-tab"
rosterSelfServiceQuickToolsPaneId = "roster-self-service-quick-tools-pane"
rosterSelfServiceSettingsPaneId = "roster-self-service-settings-pane"

rosterDaySectionDomId :: Id RosterDay -> Text
rosterDaySectionDomId rosterDayId =
    surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterDaySection
        (surfaceField @Surface.RosterDayId (unpackId rosterDayId) &: noSurfaceFields)

rosterRowDomIdText :: Id RosterDay -> Int -> Text
rosterRowDomIdText rosterDayId rowIndex =
    surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterRow
        ( surfaceField @Surface.RosterDayId (unpackId rosterDayId)
            &: surfaceField @Surface.RowIndex rowIndex
            &: noSurfaceFields
        )

rosterDayNoteBodyInputId, rosterDayNoteDeleteFormId, rosterDayNoteFormId :: Text
rosterDayNoteBodyInputId = "roster-day-note-body"
rosterDayNoteDeleteFormId = "roster-day-note-delete-form"
rosterDayNoteFormId = "roster-day-note-form"

rosterDayNoteButtonId, rosterDayNotePreviewId :: Day -> Text
rosterDayNoteButtonId date = "roster-day-note-button-" <> tshow date
rosterDayNotePreviewId date = "roster-day-note-preview-" <> tshow date
