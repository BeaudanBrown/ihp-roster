{-# LANGUAGE DataKinds #-}

-- | Registered app-owned finite scalar schemas. Persisted domains reuse their
-- generated PostgreSQL enum types; browser reachability stays explicit here.
module Application.Helper.FrontendContract.ClosedScalars
    ( ClosedScalarContract
    ) where

import Application.Daysheet.Designer.Controls (FieldKind, ListKind, BlockKind, ReportTargets, DesignerMoveKind, CalculationGroup)
import Application.Daysheet.Designer (ExpressionSlot)
import Application.Helper.Export.Types (ExportJobType)
import Application.Helper.FrontendContract.DSL hiding (Enum)
import Application.Helper.FrontendContract.Surface.LeaveRequests (LeaveSectionValue)
import Application.Helper.FrontendContract.Surface.Profile (StaffProfileSectionValue)
import Application.Helper.FrontendContract.Surface.Roster (RosterImageExportStyle,
                                                           RosterStaffScopeValue,
                                                           RosterTemplateCaptureAssignmentMode,
                                                           RosterWeekOverviewAvailability,
                                                           RosterWeekOverviewClosure)
import Generated.Types (FeedbackTypeEnum, RosterLayoutModeEnum, RosterPayDisplayMode,
                        ShiftTypeColourKeyEnum, StaffEmploymentBasisEnum,
                        VenueRoleEnum, WageDisplayModeEnum)

data AppClosedScalars

type ClosedScalarContract =
    Global AppClosedScalars
        '[ ServerSchema (ClosedScalar FieldKind)
         , ServerSchema (ClosedScalar ListKind)
         , BrowserInboundSchema (ClosedScalar BlockKind)
         , ServerSchema (ClosedScalar ReportTargets)
         , ServerSchema (ClosedScalar DesignerMoveKind)
         , BrowserInboundSchema (ClosedScalar CalculationGroup)
         , BrowserInboundSchema (ClosedScalar ExpressionSlot)
         , ServerSchema (ClosedScalar RosterLayoutModeEnum)
         , ServerSchema (ClosedScalar RosterPayDisplayMode)
         , BrowserInboundSchema (ClosedScalar WageDisplayModeEnum)
         , BrowserInboundSchema (ClosedScalar RosterImageExportStyle)
         , BrowserInboundSchema (ClosedScalar RosterWeekOverviewAvailability)
         , BrowserInboundSchema (ClosedScalar RosterWeekOverviewClosure)
         , ServerSchema (ClosedScalar FeedbackTypeEnum)
         , ServerSchema (ClosedScalar StaffProfileSectionValue)
         , ServerSchema (ClosedScalar RosterStaffScopeValue)
         , ServerSchema (ClosedScalar RosterTemplateCaptureAssignmentMode)
         , BrowserInboundSchema (ClosedScalar LeaveSectionValue)
         , ServerSchema (ClosedScalar ShiftTypeColourKeyEnum)
         , ServerSchema (ClosedScalar VenueRoleEnum)
         , ServerSchema (ClosedScalar StaffEmploymentBasisEnum)
         , ServerSchema (ClosedScalar ExportJobType)
         ]
