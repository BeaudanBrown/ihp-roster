{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.Surface.Registry
    ( RegisteredFrontendSurfaces
    ) where

import Application.Helper.FrontendContract.Surface.Admin (AdminExportsSurface,
                                                          AdminRecipientGroupsSurface,
                                                          AdminInvitesSurface,
                                                          AdminPageSurface,
                                                          AdminRosterGroupsSurface,
                                                          AdminShiftTypesSurface,
                                                          AdminVenueSettingsSurface,
                                                          AdminXeroPageSurface,
                                                          AdminXeroSurface)
import Application.Helper.FrontendContract.Surface.Billing (BillingSurface)
import Application.Helper.FrontendContract.Surface.Daysheet (DaysheetSurface)
import Application.Helper.FrontendContract.Surface.DaysheetDesigner (DaysheetDesignerSurface)
import Application.Helper.FrontendContract.Surface.Feedback (FeedbackSurface, FeedbackModerationSurface)
import Application.Helper.FrontendContract.Surface.LeaveRequests (LeaveRequestsSurface)
import Application.Helper.FrontendContract.Surface.Profile (ProfileSurface,
                                                            StaffSurface)
import Application.Helper.FrontendContract.Surface.Roster (RosterDayTimelineSurface, RosterPersonalSurface,
                                                           RosterSurface)
import Application.Helper.FrontendContract.Surface.SelfServiceLeave (SelfServiceLeaveSurface)
import Application.Helper.FrontendContract.Surface.Support (SupportSurface)
import Application.Helper.FrontendContract.Surface.Timesheets (TimesheetsSurface)

type RegisteredFrontendSurfaces =
    '[ TimesheetsSurface
     , RosterSurface
     , RosterPersonalSurface
     , RosterDayTimelineSurface
     , LeaveRequestsSurface
     , SelfServiceLeaveSurface
     , BillingSurface
     , DaysheetSurface
     , DaysheetDesignerSurface
     , SupportSurface
     , FeedbackSurface
     , FeedbackModerationSurface
     , ProfileSurface
     , StaffSurface
     , AdminPageSurface
     , AdminXeroPageSurface
     , AdminVenueSettingsSurface
     , AdminInvitesSurface
     , AdminExportsSurface
     , AdminRecipientGroupsSurface
     , AdminShiftTypesSurface
     , AdminRosterGroupsSurface
     , AdminXeroSurface
     ]
