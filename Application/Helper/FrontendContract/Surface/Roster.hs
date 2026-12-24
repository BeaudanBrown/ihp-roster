{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.Surface.Roster
    ( Roster
    , RosterContent
    , RosterLayout
    , RosterDayColumns
    , RosterDay
    , RosterDayId
    , RosterDayTimeline
    , RosterDayTimelineContent
    , RosterDayRail
    , RosterDaySection
    , RosterGridFrame
    , RosterGridToolbar
    , RosterGroupId
    , RosterEndTimesConfig
    , RosterLayoutConfig
    , RosterRow
    , RosterSlotsGrid
    , RosterStaffPanel
    , RosterSettingsContent
    , RosterSurface
    , RosterPersonalSurface
    , RosterPersonal
    , UserId
    , FitWeekPreference
    , FitPreferenceControl
    , FitActiveRole
    , RosterDayTimelineSurface
    , RosterWeekShell
    , RosterWageRail
    , RosterWeek
    , RosterWeekStructure
    , RosterGroupStaff
    , RosterNotificationStatus
    , RosterTemplateLibrary
    , RosterTemplateLibraryFragment
    , RosterSlotsStructure
    , RosterSlotsContent
    , RosterDayNotes
    , RosterWeekBoundaryConfig
    , TimePickerConfig
    , TemplateId
    , RosterWeekOverview
    , MoveRosterShiftToSlot
    , CopyStartOccurrence
    , CopyEndOccurrence
    , ShiftDragSource
    , StaffDragSource
    , ShiftSlotDropzone
    , StaffCreateDropzone
    , DayColumnDropzone
    , ExistingShiftDropzone
    , DeleteShiftDropzone
    , PreviewRosterTemplateApplication
    , ApplyRosterTemplateApplication
    , OpenRosterTemplateCapture
    , PreviewRosterTemplateCapture
    , CreateRosterTemplateCapture
    , OpenRosterTemplateDelete
    , DeleteRosterTemplate
    , RosterTemplateCaptureAssignmentMode (..)
    , CaptureAssignmentMode
    , StaleShiftTypeIds
    , MappedShiftTypeIds
    , ExpectedSourceRevision
    , WarningsConfirmed
    , ExpectedTargetRevision
    , TemplateName
    , StaffShiftsHighlight
    , StaffHighlightSourceRole
    , StaffHighlightMemberRole
    , StaffHighlightPinRole
    , StaffHighlightDefaultRole
    , StaffHighlightOrderState
    , RosterStaffPanelSort
    , StaffPanelSortRootRole
    , StaffPanelSortRowRole
    , StaffPanelSortControlRole
    , RosterStaffPanelSortRow
    , StaffRowKey
    , StaffName
    , StaffRole
    , AssignedShifts
    , IdealShifts
    , NameSortKey
    , RoleSortKey
    , ShiftsSortKey
    , RosterStaffPanelTabs
    , StaffPanelTabRole
    , StaffTabKey
    , TemplatesTabKey
    , SettingsTabKey
    , RosterSelfServicePanelTabs
    , SelfServicePanelTabRole
    , QuickToolsTabKey
    , RosterSidePanel
    , SidePanelRootRole
    , SidePanelMainRole
    , SidePanelPanelRole
    , SidePanelToggleRole
    , SidePanelLabelRole
    , SidePanelState
    , Collapsed
    , Expanded
    , ColumnEditorRole
    , ColumnEditStartRole
    , ColumnEditDoneRole
    , ColumnEditingState
    , Inactive
    , Active
    , ImageExportTriggerRole
    , ImageExportConfigRole
    , FitViewportRole
    , ImageExportProjectionRole
    , ImageExportRowRole
    , ImageExportCellRole
    , ImageExportFormat
    , Png
    , RosterImageExportStyle (..)
    , RosterImageExportConfig
    , RosterImageExportCell
    , ImageExportFilename
    , ImageExportStyle
    , ImageExportMimeType
    , ImageExportQualityPercent
    , ImageExportPixelRatio
    , ImageExportMinimumWidth
    , ImageExportMaximumWidth
    , ImageExportIdleLabel
    , ImageExportPreparingLabel
    , ImageExportDownloadedLabel
    , ImageExportFailedLabel
    , ImageExportFailureMessage
    , ImageExportMissingProjectionMessage
    , ImageExportCloneFailureMessage
    , ImageExportRenderFailureMessage
    , ImageExportCanvasFailureMessage
    , ImageExportEncodingFailureMessage
    , ImageExportText
    , ImageExportEndEllipsis
    , WeekOverviewPanelRole
    , WeekOverviewDayRole
    , WeekOverviewTodayRole
    , WeekOverviewDetailsRole
    , WeekOverviewSelectedLabelRole
    , WeekOverviewLeaveValueRole
    , WeekOverviewAssignedValueRole
    , WeekOverviewHoursValueRole
    , WeekOverviewSummaryRole
    , WeekOverviewWeekLabelRole
    , WeekOverviewGoLinkRole
    , WeekOverviewAvailability
    , RosterWeekOverviewAvailability (..)
    , WeekOverviewClosure
    , RosterWeekOverviewClosure (..)
    , WeekOverviewCalendarDay
    , Today
    , OtherDay
    , RosterWeekOverviewPanelConfig
    , RosterWeekOverviewDayConfig
    , WeekOverviewCurrentDate
    , WeekOverviewDate
    , WeekOverviewSelectedLabel
    , WeekOverviewLeaveDisplay
    , WeekOverviewAssignedDisplay
    , WeekOverviewHoursDisplay
    , WeekOverviewSummaryText
    , WeekOverviewWeekLabel
    , WeekOverviewNavigationUrl
    , WeekOverviewAvailabilityField
    , WeekOverviewClosureField
    , ShiftGroupHighlight
    , ShiftGroupHighlightSourceRole
    , ShiftGroupHighlightMemberRole
    , MoveRosterTimelineShift
    , TimelineStartOccurrence
    , DuplicateRosterShiftToDay
    , DropRosterStaff
    , NavigateRosterWeek
    , SwitchRosterGroup
    , ToggleRosterWarnings
    , ToggleRosterWageEstimates
    , ToggleRosterManagerMode
    , SetRosterFitWholeWeek
    , FitWholeWeek
    , ToggleRosterOwnLiveShiftHighlight
    , SortRosterWeek
    , ToggleRosterWeekLiveStatus
    , ShowRosterNotificationConfirmation
    , CreateRosterNotificationRun
    , ToggleRosterAssignmentFilters
    , OpenCopyRosterWeekConfirmation
    , CopyRosterWeek
    , CreateRosterWeekSlotDefinition
    , DeleteRosterWeekSlotDefinition
    , ToggleRosterDayClosed
    , ShowRosterDayNote
    , SaveRosterDayNote
    , RemoveRosterDayNote
    , RosterDayDate
    , NoteBody
    , NoteRevision
    , AddRosterRow
    , RemoveRosterRow
    , ToggleRosterStaffScope
    , RosterLayoutMode
    , RowIndex
    , SetRosterLayoutMode
    , VenueId
    , AnchorDate
    , WindowStartDate
    , WindowEndDate
    , RosterCalendarRevision
    , ShowRosterWarnings
    , IsLive
    , RosterPayDisplayMode
    , IncludeSalaries
    , ManagerModeEnabled
    , HighlightOwnLiveShifts
    , HideStaffAtIdealShifts
    , HideStaffUnavailable
    , HideStaffOnApprovedLeave
    , HideStaffAlreadyAssignedToday
    , StaffScope
    , RosterStaffScopeValue (..)
    ) where

import Application.Helper.FrontendContract.Surface.DSL hiding (Enum)
import Application.Helper.FrontendContract.Surface.Interaction
import qualified Application.Helper.FrontendContract.Surface.SelfServiceLeave as SelfServiceLeave
import Generated.Types (RosterLayoutModeEnum)
import qualified Generated.Types as Model
import IHP.ModelSupport (InputValue (..))
import IHP.Prelude

data RosterTemplateCaptureAssignmentMode
    = KeepValidStaffAssignments
    | MakeEveryShiftOpen
    deriving (Eq, Ord, Show, Enum, Bounded)

instance InputValue RosterTemplateCaptureAssignmentMode where
    inputValue KeepValidStaffAssignments = "keep_staff"
    inputValue MakeEveryShiftOpen        = "open"

data RosterStaffScopeValue
    = RosterStaffCurrentGroup
    | RosterStaffAllVenue
    deriving (Eq, Show, Enum, Bounded)

instance InputValue RosterStaffScopeValue where
    inputValue RosterStaffCurrentGroup = "group"
    inputValue RosterStaffAllVenue     = "all"

data Roster
data RosterDayTimeline

-- Separate from the shared week scope: a setting is private to its effective user,
-- but each mounted device supplies its own authorized fragment URLs.
data RosterPersonal
data UserId
data FitWeekPreference
data FitPreferenceControl
data FitActiveRole

type FitWeekPreferenceResource = Resource FitWeekPreference '[ Field UserId 'WireUUID ]
type RosterPersonalSurface = Surface RosterPersonal
    '[ Scope RosterPersonal '[ Field VenueId 'WireUUID, Field UserId 'WireUUID ]
        '[ 'Authorize 'CurrentVenueUser '[ VenueId, UserId ] ]
     , BrowserRole FitActiveRole
     , Fragment FitPreferenceControl '[] '[ 'MountTarget FitPreferenceControl '[], 'Eager, 'Live, 'DependsOn FitWeekPreferenceResource '[ 'FromScope UserId ] ]
     ]

data RosterWeek
data RosterWeekStructure
data RosterGroupStaff
data RosterNotificationStatus
data RosterTemplateLibrary
data TemplateId
data RosterSlotsStructure
data RosterSlotsContent
data RosterDayNotes
data VenueId
data RosterGroupId
data AnchorDate
data WindowStartDate
data WindowEndDate
data RosterCalendarRevision

data RosterLayout
data RosterContent
data RosterWeekShell
data RosterGridToolbar
data RosterGridFrame
data RosterDayColumns
data RosterDayRail
data RosterWageRail
data RosterSlotsGrid
data RosterStaffPanel
data RosterSettingsContent
data RosterDaySection
data RosterRow
data RosterDayTimelineContent

data SetRosterLayoutMode
data MoveRosterShiftToSlot
data CopyStartOccurrence
data CopyEndOccurrence
data MoveRosterTimelineShift
data TimelineStartOccurrence
data DuplicateRosterShiftToDay
data DropRosterStaff

data ShiftDragSource
data StaffDragSource
data ShiftSlotDropzone
data StaffCreateDropzone
data DayColumnDropzone
data ExistingShiftDropzone
data DeleteShiftDropzone

data PreviewRosterTemplateApplication
data ApplyRosterTemplateApplication
data OpenRosterTemplateCapture
data PreviewRosterTemplateCapture
data CreateRosterTemplateCapture
data OpenRosterTemplateDelete
data DeleteRosterTemplate
data CaptureAssignmentMode
data StaleShiftTypeIds
data MappedShiftTypeIds
data ExpectedSourceRevision
data WarningsConfirmed
data ExpectedTargetRevision

data TemplateName

data StaffShiftsHighlight
data StaffHighlightSourceRole
data StaffHighlightMemberRole
data StaffHighlightPinRole
data StaffHighlightDefaultRole
data StaffHighlightOrderState

data RosterStaffPanelSort
data StaffPanelSortRootRole
data StaffPanelSortRowRole
data StaffPanelSortControlRole
data RosterStaffPanelSortRow
data StaffRowKey
data StaffName
data StaffRole
data AssignedShifts
data IdealShifts
data NameSortKey
data RoleSortKey
data ShiftsSortKey

data RosterStaffPanelTabs
data StaffPanelTabRole
data StaffTabKey
data TemplatesTabKey
data SettingsTabKey
data RosterSelfServicePanelTabs
data SelfServicePanelTabRole
data QuickToolsTabKey

data RosterSidePanel
data SidePanelRootRole
data SidePanelMainRole
data SidePanelPanelRole
data SidePanelToggleRole
data SidePanelLabelRole
data SidePanelState
data Collapsed
data Expanded

data ColumnEditorRole
data ColumnEditStartRole
data ColumnEditDoneRole
data ColumnEditingState
data Inactive
data Active

data ImageExportTriggerRole
data ImageExportConfigRole
data FitViewportRole

data ImageExportProjectionRole
data ImageExportRowRole
data ImageExportCellRole
data ImageExportFormat
data Png

data RosterImageExportStyle
    = RosterImageExportColour
    | RosterImageExportPrint
    deriving (Eq, Show, Enum, Bounded)

instance InputValue RosterImageExportStyle where
    inputValue RosterImageExportColour = "colour"
    inputValue RosterImageExportPrint  = "print"

data RosterImageExportConfig
data RosterImageExportCell
data ImageExportFilename
data ImageExportStyle
data ImageExportMimeType
data ImageExportQualityPercent
data ImageExportPixelRatio
data ImageExportMinimumWidth
data ImageExportMaximumWidth
data ImageExportIdleLabel
data ImageExportPreparingLabel
data ImageExportDownloadedLabel
data ImageExportFailedLabel
data ImageExportFailureMessage
data ImageExportMissingProjectionMessage
data ImageExportCloneFailureMessage
data ImageExportRenderFailureMessage
data ImageExportCanvasFailureMessage
data ImageExportEncodingFailureMessage
data ImageExportText
data ImageExportEndEllipsis

data WeekOverviewPanelRole
data WeekOverviewDayRole
data WeekOverviewTodayRole
data WeekOverviewDetailsRole
data WeekOverviewSelectedLabelRole
data WeekOverviewLeaveValueRole
data WeekOverviewAssignedValueRole
data WeekOverviewHoursValueRole
data WeekOverviewSummaryRole
data WeekOverviewWeekLabelRole
data WeekOverviewGoLinkRole
data WeekOverviewAvailability
data WeekOverviewClosure

data RosterWeekOverviewAvailability
    = RosterWeekOverviewLoaded
    | RosterWeekOverviewUnloaded
    deriving (Eq, Show, Enum, Bounded)

instance InputValue RosterWeekOverviewAvailability where
    inputValue RosterWeekOverviewLoaded   = "loaded"
    inputValue RosterWeekOverviewUnloaded = "unloaded"

data RosterWeekOverviewClosure
    = RosterWeekOverviewOpen
    | RosterWeekOverviewClosed
    deriving (Eq, Show, Enum, Bounded)

instance InputValue RosterWeekOverviewClosure where
    inputValue RosterWeekOverviewOpen   = "open"
    inputValue RosterWeekOverviewClosed = "closed"

data WeekOverviewCalendarDay
data Today
data OtherDay
data RosterWeekOverviewPanelConfig
data RosterWeekOverviewDayConfig
data WeekOverviewCurrentDate
data WeekOverviewDate
data WeekOverviewSelectedLabel
data WeekOverviewLeaveDisplay
data WeekOverviewAssignedDisplay
data WeekOverviewHoursDisplay
data WeekOverviewSummaryText
data WeekOverviewWeekLabel
data WeekOverviewNavigationUrl
data WeekOverviewAvailabilityField
data WeekOverviewClosureField

data ShiftGroupHighlight
data ShiftGroupHighlightSourceRole
data ShiftGroupHighlightMemberRole

data NavigateRosterWeek
data SwitchRosterGroup
data ToggleRosterWarnings
data ToggleRosterWageEstimates
data ToggleRosterManagerMode
data SetRosterFitWholeWeek
data FitWholeWeek
data ToggleRosterOwnLiveShiftHighlight
data SortRosterWeek
data ToggleRosterWeekLiveStatus
data ShowRosterNotificationConfirmation
data CreateRosterNotificationRun
data ToggleRosterAssignmentFilters
data OpenCopyRosterWeekConfirmation
data CopyRosterWeek
data CreateRosterWeekSlotDefinition
data DeleteRosterWeekSlotDefinition
data ToggleRosterDayClosed
data ShowRosterDayNote
data SaveRosterDayNote
data RemoveRosterDayNote
data RosterDayDate
data NoteBody
data NoteRevision
data AddRosterRow
data RemoveRosterRow
data ToggleRosterStaffScope
data RosterLayoutMode

data RosterDayId
data RowIndex
data None
data OuterHTML
data ShowRosterWarnings
data HighlightOwnLiveShifts
data IsLive
data RosterPayDisplayMode
data IncludeSalaries
data ManagerModeEnabled
data HideStaffAtIdealShifts
data HideStaffUnavailable
data HideStaffOnApprovedLeave
data HideStaffAlreadyAssignedToday
data StaffScope

data RosterDay
data RosterWeekOverview
data RosterEndTimesConfig
data RosterLayoutConfig
data RosterWeekBoundaryConfig
data TimePickerConfig
data RosterStaffPanelFragment
data RosterWeekOverviewMount
data RosterTemplateLibraryFragment
data RosterTemplateLibraryMount

type RosterWeekResource = Resource RosterWeek '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterWeekStructureResource = Resource RosterWeekStructure '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterGroupStaffResource = Resource RosterGroupStaff '[ Field RosterGroupId 'WireUUID ]
type RosterNotificationStatusResource = Resource RosterNotificationStatus '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterSlotsStructureResource = Resource RosterSlotsStructure '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterSlotsContentResource = Resource RosterSlotsContent '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterTemplateLibraryResource = Resource RosterTemplateLibrary '[ Field RosterGroupId 'WireUUID ]
type RosterDayNotesResource = Resource RosterDayNotes '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ]
type RosterDayResource = Resource RosterDay '[ Field RosterDayId 'WireUUID ]
type RosterEndTimesConfigResource = Resource RosterEndTimesConfig '[ Field VenueId 'WireUUID ]
type RosterLayoutConfigResource = Resource RosterLayoutConfig '[ Field VenueId 'WireUUID ]
type RosterWeekBoundaryConfigResource = Resource RosterWeekBoundaryConfig '[ Field VenueId 'WireUUID ]
type TimePickerConfigResource = Resource TimePickerConfig '[ Field VenueId 'WireUUID ]

type RosterScopeBundle =
    '[ Scope RosterWeek
        '[ Field VenueId 'WireUUID
         , Field RosterGroupId 'WireUUID
         , Field WindowStartDate 'WireDay
         , Field WindowEndDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         ]
        '[ 'Authorize 'CurrentVenueRosterGroup '[ VenueId, RosterGroupId ] ]
     ]

type RosterFragmentBundle =
    '[ Fragment RosterLayout
        '[]
        '[ 'MountTarget RosterLayout '[]
         , 'Eager
         , 'Contains RosterContent
         , 'Contains RosterStaffPanel
         , 'Contains RosterSettingsContent
         , 'Contains RosterTemplateLibraryFragment
         , ContainsSurface SelfServiceLeave.SelfServiceLeave
         ]
     , Fragment RosterContent
        '[]
        '[ 'MountTarget RosterContent '[]
         , 'Eager
         , 'Live
         , 'DependsOn RosterWeekStructureResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ]
         , 'Contains RosterGridToolbar
         , 'Contains RosterGridFrame
         ]
     , Fragment RosterGridToolbar
        '[]
        '[ 'MountTarget RosterGridToolbar '[]
         , 'Eager
         , 'Live
         , 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ]
         , 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterLayoutConfigResource '[ 'FromScope VenueId ]
         ]
     , Fragment RosterGridFrame
        '[]
        '[ 'MountTarget RosterGridFrame '[]
         , 'Eager
         , 'Live
         , 'DependsOn RosterWeekStructureResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ]
         , 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterLayoutConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         , 'Contains RosterDayColumns
         , 'Contains RosterDayRail
         , 'Contains RosterWageRail
         , 'Contains RosterSlotsGrid
         , 'Contains RosterDaySection
         ]
     , Fragment RosterDayColumns '[] '[ 'MountTarget RosterDayColumns '[], 'Eager, 'Live, 'DependsOn RosterDayNotesResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ], 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ] ]
     , Fragment RosterDayRail '[] '[ 'MountTarget RosterDayRail '[], 'Eager, 'Live, 'DependsOn RosterDayNotesResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ], 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ] ]
     , Fragment RosterWageRail '[] '[ 'MountTarget RosterWageRail '[], 'Eager, 'Live, 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ], 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ] ]
     , Fragment RosterSlotsGrid '[] '[ 'MountTarget RosterSlotsGrid '[], 'Eager, 'Live, 'DependsOn RosterSlotsStructureResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterSlotsContentResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterGroupStaffResource '[ 'FromScope RosterGroupId ], 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ], 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ] ]
     , Fragment RosterStaffPanel '[] '[ 'MountTarget RosterStaffPanelFragment '[], 'Eager, 'Live, 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ], 'DependsOn RosterGroupStaffResource '[ 'FromScope RosterGroupId ] ]
     , Fragment RosterSettingsContent '[]
        '[ 'MountTarget RosterSettingsContent '[]
         , 'Eager, 'Live
         , 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ]
         , 'DependsOn RosterNotificationStatusResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ]
         , 'DependsOn RosterGroupStaffResource '[ 'FromScope RosterGroupId ]
         , 'DependsOn RosterLayoutConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         , ContainsSurface RosterPersonal
         ]
     , Fragment RosterWeekOverview '[] '[ 'MountTarget RosterWeekOverviewMount '[ Field RosterGroupId 'WireUUID, Field WindowStartDate 'WireDay, Field WindowEndDate 'WireDay ], 'Lazy '[ 'DependsOnFragment RosterContent ], 'DependsOn RosterWeekResource '[ 'FromScope RosterGroupId, 'FromScope WindowStartDate, 'FromScope WindowEndDate ] ]
     , Fragment RosterTemplateLibraryFragment
        '[]
        '[ 'MountTarget RosterTemplateLibraryMount '[]
         , 'Live
         , 'DependsOn RosterTemplateLibraryResource '[ 'FromScope RosterGroupId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         ]
     , Fragment RosterDaySection
        '[ Field RosterDayId 'WireUUID ]
        '[ 'MountTarget RosterDaySection '[ Field RosterDayId 'WireUUID ]
         , 'Lazy '[ 'DependsOnFragment RosterGridFrame, 'Contains RosterRow ]
         , 'Live
         , 'DependsOn RosterDayResource '[ 'FromFragment RosterDayId ]
         , 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         ]
     , Fragment RosterRow
        '[ Field RosterDayId 'WireUUID
         , Field RowIndex 'WireInt
         ]
        '[ 'MountTarget RosterRow '[ Field RosterDayId 'WireUUID, Field RowIndex 'WireInt ]
         , 'Lazy '[ 'DependsOnFragment RosterDaySection ]
         , 'Live
         , 'DependsOn RosterDayResource '[ 'FromFragment RosterDayId ]
         , 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         ]
     ]

type RosterCopyOccurrenceFields =
    '[ Field RosterCalendarRevision 'WireInt
     , OptionalField CopyStartOccurrence 'WireText
     , OptionalField CopyEndOccurrence 'WireText
     ]

type RosterActionBundle =
    '[ Action NavigateRosterWeek
        '[ Field AnchorDate 'WireDay
         , Field RosterGroupId 'WireUUID
         ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTarget ('HtmxId RosterWeekShell)
         , 'HtmxSwap 'HtmxOuterHTML
         , 'HtmxPushUrl 'HtmxPushUrlTrue
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action SwitchRosterGroup
        '[ Field AnchorDate 'WireDay
         , Field RosterGroupId 'WireUUID
         ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTrigger 'HtmxChange
         , 'HtmxTarget ('HtmxId RosterWeekShell)
         , 'HtmxSwap 'HtmxOuterHTML
         , 'HtmxPushUrl 'HtmxPushUrlTrue
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterWarnings
        '[ Field ShowRosterWarnings 'WireBool ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterWageEstimates
        '[ Field RosterPayDisplayMode ('WireClosed Model.RosterPayDisplayMode)
         , OptionalField IncludeSalaries 'WireBool
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterManagerMode
        '[ Field ManagerModeEnabled 'WireBool ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action SetRosterFitWholeWeek
        '[ Field FitWholeWeek 'WireBool ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterOwnLiveShiftHighlight
        '[ Field HighlightOwnLiveShifts 'WireBool ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action SortRosterWeek
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxId RosterContent)
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterWeekLiveStatus
        '[ Field IsLive 'WireBool
         , Field RosterCalendarRevision 'WireInt
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxId RosterContent)
         , 'HtmxSwap 'HtmxOuterHTML
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ShowRosterNotificationConfirmation
        '[ Field RosterGroupId 'WireUUID
         , Field WindowStartDate 'WireDay
         , Field WindowEndDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action CreateRosterNotificationRun
        '[ Field RosterGroupId 'WireUUID
         , Field WindowStartDate 'WireDay
         , Field WindowEndDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action ToggleRosterAssignmentFilters
        '[ Field HideStaffAtIdealShifts 'WireBool
         , Field HideStaffUnavailable 'WireBool
         , Field HideStaffOnApprovedLeave 'WireBool
         , Field HideStaffAlreadyAssignedToday 'WireBool
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action OpenCopyRosterWeekConfirmation
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         ]
     , Action CopyRosterWeek
        RosterCopyOccurrenceFields
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxId RosterContent)
         , 'HtmxSwap 'HtmxOuterHTML
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action CreateRosterWeekSlotDefinition
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxId RosterContent)
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action DeleteRosterWeekSlotDefinition
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxId RosterContent)
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ToggleRosterDayClosed
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ShowRosterDayNote
        '[ Field RosterGroupId 'WireUUID
         , Field RosterDayDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         ]
     , Action SaveRosterDayNote
        '[ Field RosterGroupId 'WireUUID
         , Field RosterDayDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         , Field NoteRevision 'WireInt
         , Field NoteBody 'WireText
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         ]
     , Action RemoveRosterDayNote
        '[ Field RosterGroupId 'WireUUID
         , Field RosterDayDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         , Field NoteRevision 'WireInt
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         ]
     , Action AddRosterRow
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action RemoveRosterRow
        '[ Field RosterCalendarRevision 'WireInt ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxSwap 'HtmxNoSwap
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         , 'HtmxSync ('HtmxSyncOn ('HtmxId RosterWeekShell) 'HtmxSyncReplace)
         ]
     , Action ApplyRosterTemplateApplication
        '[ Field TemplateId 'WireUUID
         , Field AnchorDate 'WireDay
         , Field ExpectedTargetRevision 'WireText
         , Field RosterCalendarRevision 'WireInt
         , OptionalField StaleShiftTypeIds ('WireList 'WireUUID)
         , OptionalField MappedShiftTypeIds ('WireList 'WireUUID)
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action PreviewRosterTemplateApplication
        '[ Field TemplateId 'WireUUID
         , Field AnchorDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         , OptionalField StaleShiftTypeIds ('WireList 'WireUUID)
         , OptionalField MappedShiftTypeIds ('WireList 'WireUUID)
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action OpenRosterTemplateCapture
        '[]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action PreviewRosterTemplateCapture
        '[ Field TemplateName 'WireText
         , Field CaptureAssignmentMode ('WireClosed RosterTemplateCaptureAssignmentMode)
         , OptionalField StaleShiftTypeIds ('WireList 'WireUUID)
         , OptionalField MappedShiftTypeIds ('WireList 'WireUUID)
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action CreateRosterTemplateCapture
        '[ Field TemplateName 'WireText
         , Field CaptureAssignmentMode ('WireClosed RosterTemplateCaptureAssignmentMode)
         , OptionalField StaleShiftTypeIds ('WireList 'WireUUID)
         , OptionalField MappedShiftTypeIds ('WireList 'WireUUID)
         , Field ExpectedSourceRevision 'WireText
         , Field RosterCalendarRevision 'WireInt
         , Field WarningsConfirmed 'WireBool
         ]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action OpenRosterTemplateDelete
        '[]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action DeleteRosterTemplate
        '[]
        '[ 'HtmxMethod 'HtmxPost
         , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Roster DOM token")
         , 'HtmxSwap 'HtmxInnerHTML
         ]
     , Action ToggleRosterStaffScope
        '[ Field StaffScope ('WireClosed RosterStaffScopeValue) ]
        '[ 'HtmxMethod 'HtmxGet
         , 'HtmxTarget ('HtmxId RosterStaffPanelFragment)
         , 'HtmxSwap 'HtmxOuterHTML
         , 'HtmxPushUrl 'HtmxPushUrlFalse
         ]
     , DomToken RosterContent
     , DomToken RosterWeekShell
     , DomToken RosterDaySection
     ]

type RosterInteractionBundle =
    Concat
        '[ LayoutModeInteraction SetRosterLayoutMode RosterContent RosterLayoutMode ('WireClosed RosterLayoutModeEnum)
         , '[ DragSessionDefinition
            , SourceRef ShiftDragSource
                '[ 'SessionOption DragSession
                 , 'Submits MoveRosterShiftToSlot
                 , 'SourceField SourceItemKey
                 , 'CompatibleDropzone ShiftSlotDropzone
                 , 'CompatibleDropzone DayColumnDropzone
                 , 'CompatibleDropzone DeleteShiftDropzone
                 , 'ModifierVariant Copy DuplicateRosterShiftToDay '[ CloneShadowCopy DragPreviewLayer, DropzoneHighlight ]
                 ]
            , SourceRef StaffDragSource
                '[ 'SessionOption DragSession
                 , 'Submits DropRosterStaff
                 , 'SourceField SourceItemKey
                 , 'CompatibleDropzone ExistingShiftDropzone
                 , 'CompatibleDropzone ShiftSlotDropzone
                 , 'CompatibleDropzone StaffCreateDropzone
                 ]
            , DropzoneRef ShiftSlotDropzone '[ 'SessionOption DragSession, 'TargetField TargetDropzoneKey ]
            , DropzoneRef StaffCreateDropzone '[ 'SessionOption DragSession, 'TargetField TargetDropzoneKey ]
            , DropzoneRef DayColumnDropzone '[ 'SessionOption DragSession, 'TargetField TargetDropzoneKey ]
            , DropzoneRef ExistingShiftDropzone '[ 'SessionOption DragSession, 'TargetField TargetDropzoneKey ]
            , DropzoneRef DeleteShiftDropzone '[ 'SessionOption DragSession, 'TargetField TargetDropzoneKey ]
            ]
         , DragDropIntentWithExtraFields MoveRosterShiftToSlot RosterContent RosterCopyOccurrenceFields
         , '[ Action DuplicateRosterShiftToDay (Concat '[ DragDropFields, RosterCopyOccurrenceFields ]) '[ 'Target RosterContent ] ]
         , '[ Intent DuplicateRosterShiftToDay (Concat '[ DragDropFields, RosterCopyOccurrenceFields ]) '[ 'SessionOption DragSession, 'BackedBy DuplicateRosterShiftToDay ] ]
         , DragDropIntentWithExtraFields DropRosterStaff RosterContent '[ Field RosterCalendarRevision 'WireInt ]
         ]

type RosterStaffPanelBrowserBundle =
    '[ BrowserInboundDto RosterStaffPanelSortRow
        '[ Field StaffRowKey 'WireText
         , Field StaffName 'WireText
         , Field StaffRole 'WireText
         , Field AssignedShifts 'WireInt
         , Field IdealShifts 'WireInt
         ]
     , BrowserRole StaffPanelSortRootRole
     , BrowserRole StaffPanelSortRowRole
     , BrowserRole StaffPanelSortControlRole
     , CompleteSetSort RosterStaffPanelSort StaffPanelSortRootRole StaffPanelSortRowRole StaffPanelSortControlRole RosterStaffPanelSortRow
        '[ SortKey NameSortKey
            '[ SortComparator StaffName 'SortText 'FollowSortDirection
             , SortComparator StaffRowKey 'SortOpaque 'AlwaysAscending
             ]
         , SortKey RoleSortKey
            '[ SortComparator StaffRole 'SortText 'FollowSortDirection
             , SortComparator StaffName 'SortText 'AlwaysAscending
             , SortComparator StaffRowKey 'SortOpaque 'AlwaysAscending
             ]
         , SortKey ShiftsSortKey
            '[ SortComparator AssignedShifts 'SortInteger 'FollowSortDirection
             , SortComparator IdealShifts 'SortInteger 'FollowSortDirection
             , SortComparator StaffName 'SortText 'AlwaysAscending
             , SortComparator StaffRowKey 'SortOpaque 'AlwaysAscending
             ]
         ]
        NameSortKey
        'SortAscending
     , BrowserRole StaffPanelTabRole
     , TabSet RosterStaffPanelTabs StaffPanelTabRole '[ StaffTabKey, TemplatesTabKey, SettingsTabKey ] StaffTabKey
     , BrowserRole SelfServicePanelTabRole
     , TabSet RosterSelfServicePanelTabs SelfServicePanelTabRole '[ QuickToolsTabKey, SettingsTabKey ] QuickToolsTabKey
     ]

type RosterChromeBrowserBundle =
    '[ BrowserRole SidePanelRootRole
     , BrowserRole SidePanelMainRole
     , BrowserRole SidePanelPanelRole
     , BrowserRole SidePanelToggleRole
     , BrowserRole SidePanelLabelRole
     , BrowserClosedState SidePanelState '[ Collapsed, Expanded ]
     , SidePanel RosterSidePanel SidePanelRootRole SidePanelMainRole SidePanelPanelRole SidePanelToggleRole SidePanelLabelRole SidePanelState Collapsed Expanded
     , BrowserRole ColumnEditorRole
     , BrowserRole ColumnEditStartRole
     , BrowserRole ColumnEditDoneRole
     , BrowserClosedState ColumnEditingState '[ Inactive, Active ]
     ]

type RosterImageExportBrowserBundle =
    '[ BrowserRole ImageExportTriggerRole
     , BrowserRole ImageExportConfigRole
     , BrowserRole FitViewportRole
     , BrowserRole ImageExportProjectionRole
     , BrowserRole ImageExportRowRole
     , BrowserRole ImageExportCellRole
     , BrowserClosedState ImageExportFormat '[ Png ]
     , BrowserInboundDto RosterImageExportConfig
        '[ Field ImageExportFilename 'WireText
         , Field ImageExportStyle ('WireClosed RosterImageExportStyle)
         , Field ImageExportMimeType 'WireText
         , Field ImageExportQualityPercent 'WireInt
         , Field ImageExportPixelRatio 'WireInt
         , Field ImageExportMinimumWidth 'WireInt
         , Field ImageExportMaximumWidth 'WireInt
         , Field ImageExportIdleLabel 'WireText
         , Field ImageExportPreparingLabel 'WireText
         , Field ImageExportDownloadedLabel 'WireText
         , Field ImageExportFailedLabel 'WireText
         , Field ImageExportFailureMessage 'WireText
         , Field ImageExportMissingProjectionMessage 'WireText
         , Field ImageExportCloneFailureMessage 'WireText
         , Field ImageExportRenderFailureMessage 'WireText
         , Field ImageExportCanvasFailureMessage 'WireText
         , Field ImageExportEncodingFailureMessage 'WireText
         ]
     , BrowserInboundDto RosterImageExportCell
        '[ Field ImageExportText 'WireText
         , Field ImageExportEndEllipsis 'WireBool
         ]
     ]

type RosterWeekOverviewBrowserBundle =
    '[ BrowserRole WeekOverviewPanelRole
     , BrowserRole WeekOverviewDayRole
     , BrowserRole WeekOverviewTodayRole
     , BrowserRole WeekOverviewDetailsRole
     , BrowserRole WeekOverviewSelectedLabelRole
     , BrowserRole WeekOverviewLeaveValueRole
     , BrowserRole WeekOverviewAssignedValueRole
     , BrowserRole WeekOverviewHoursValueRole
     , BrowserRole WeekOverviewSummaryRole
     , BrowserRole WeekOverviewWeekLabelRole
     , BrowserRole WeekOverviewGoLinkRole
     , BrowserState WeekOverviewAvailability
     , BrowserState WeekOverviewClosure
     , BrowserClosedState WeekOverviewCalendarDay '[ Today, OtherDay ]
     , BrowserInboundDto RosterWeekOverviewPanelConfig
        '[ Field WeekOverviewCurrentDate 'WireDay ]
     , BrowserInboundDto RosterWeekOverviewDayConfig
        '[ Field WeekOverviewDate 'WireDay
         , Field WeekOverviewSelectedLabel 'WireText
         , Field WeekOverviewLeaveDisplay 'WireText
         , Field WeekOverviewAssignedDisplay 'WireText
         , Field WeekOverviewHoursDisplay 'WireText
         , Field WeekOverviewSummaryText 'WireText
         , Field WeekOverviewWeekLabel 'WireText
         , Field WeekOverviewNavigationUrl 'WireText
         , Field WeekOverviewAvailabilityField ('WireClosed RosterWeekOverviewAvailability)
         , Field WeekOverviewClosureField ('WireClosed RosterWeekOverviewClosure)
         ]
     ]

type RosterLinkedHighlightBundle =
    '[ BrowserRole StaffHighlightSourceRole
     , BrowserRole StaffHighlightMemberRole
     , BrowserRole StaffHighlightPinRole
     , BrowserRole StaffHighlightDefaultRole
     , BrowserState StaffHighlightOrderState
     , LinkedHighlight StaffShiftsHighlight StaffHighlightSourceRole StaffHighlightMemberRole
        '[ 'ActivateOnHover
         , 'ActivateOnFocus
         , 'ActivateOnKeyboard
         , 'ActivateWithPin StaffHighlightPinRole
         , 'ActivateWithDefault StaffHighlightDefaultRole
         ]
        '[ 'HighlightMatchingSource
         , 'HighlightMatchingMember
         , 'HighlightOrderedMemberBounds StaffHighlightOrderState
         ]
     , BrowserRole ShiftGroupHighlightSourceRole
     , BrowserRole ShiftGroupHighlightMemberRole
     , LinkedHighlight ShiftGroupHighlight ShiftGroupHighlightSourceRole ShiftGroupHighlightMemberRole
        '[ 'ActivateOnHover
         , 'ActivateOnFocus
         , 'ActivateOnKeyboard
         ]
        '[ 'HighlightMatchingMember ]
     ]

type RosterSurface =
    Surface Roster (Concat '[ RosterScopeBundle, RosterFragmentBundle, RosterActionBundle, RosterInteractionBundle, RosterStaffPanelBrowserBundle, RosterChromeBrowserBundle, RosterImageExportBrowserBundle, RosterWeekOverviewBrowserBundle, RosterLinkedHighlightBundle ])

type RosterDayTimelineScopeBundle =
    '[ Scope RosterDayTimeline
        '[ Field VenueId 'WireUUID
         , Field RosterGroupId 'WireUUID
         , Field WindowStartDate 'WireDay
         , Field WindowEndDate 'WireDay
         , Field RosterCalendarRevision 'WireInt
         , Field RosterDayId 'WireUUID
         ]
        '[ 'Authorize 'CurrentVenueRosterGroup '[ VenueId, RosterGroupId ] ]
     ]

type RosterDayTimelineFragmentBundle =
    '[ Fragment RosterDayTimelineContent
        '[ Field RosterDayId 'WireUUID ]
        '[ 'MountTarget RosterDayTimelineContent '[ Field RosterDayId 'WireUUID ]
         , 'Eager
         , 'Live
         , 'DependsOn RosterDayResource '[ 'FromFragment RosterDayId ]
         , 'DependsOn RosterEndTimesConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn RosterWeekBoundaryConfigResource '[ 'FromScope VenueId ]
         , 'DependsOn TimePickerConfigResource '[ 'FromScope VenueId ]
         ]
     ]

type RosterDayTimelineActionBundle =
    '[ DomToken RosterDayTimelineContent
     ]

type RosterDayTimelineInteractionBundle =
    DragDropInteractionWithExtraFields
        MoveRosterTimelineShift
        RosterDayTimelineContent
        '[ Field RosterCalendarRevision 'WireInt
         , OptionalField TimelineStartOccurrence 'WireText
         ]

type RosterDayTimelineLinkedHighlightBundle =
    '[ BrowserRole ShiftGroupHighlightSourceRole
     , BrowserRole ShiftGroupHighlightMemberRole
     , LinkedHighlight ShiftGroupHighlight ShiftGroupHighlightSourceRole ShiftGroupHighlightMemberRole
        '[ 'ActivateOnHover
         , 'ActivateOnFocus
         , 'ActivateOnKeyboard
         ]
        '[ 'HighlightMatchingMember ]
     ]

type RosterDayTimelineSurface =
    Surface RosterDayTimeline (Concat '[ RosterDayTimelineScopeBundle, RosterDayTimelineFragmentBundle, RosterDayTimelineActionBundle, RosterDayTimelineInteractionBundle, RosterDayTimelineLinkedHighlightBundle ])
