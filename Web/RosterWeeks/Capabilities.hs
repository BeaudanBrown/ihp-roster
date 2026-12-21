module Web.RosterWeeks.Capabilities
    ( buildRosterViewCapabilities
    , canViewRosterDayNotes
    ) where

import Application.Helper.ControllerContext (hasManagementMode)
import Application.Helper.View (ViewAudience (ManagerAudience),
                                currentUserMatchesAudience)
import IHP.ControllerSupport (ControllerContext)
import IHP.Prelude
import Web.RosterWeeks.Types
import Web.RosterWeeks.WageEstimates (rosterPayAudienceForCurrentUser)

buildRosterViewCapabilities :: (?context :: ControllerContext) => Maybe RosterWindowState -> RosterViewCapabilities
buildRosterViewCapabilities maybeRosterWeek =
    let managerAudience = hasManagementMode && currentUserMatchesAudience ManagerAudience
        draftWeek = maybe False (not . (.windowIsPublished)) maybeRosterWeek
     in RosterViewCapabilities
            { canToggleRosterLive = managerAudience && isJust maybeRosterWeek
            , canCopyRosterWeek = managerAudience && draftWeek
            , canExportRosterImage = managerAudience
            , canManageAssignmentFilter = managerAudience
            , canManageRosterColumns = managerAudience && draftWeek
            , canViewLeaveMetrics = managerAudience
            , canViewWageEstimates = isJust rosterPayAudienceForCurrentUser
            , canManageRosterWarnings = managerAudience
            }

-- | Day notes are visible to Manager audiences (Manager, Venue Admin, Owner and
-- founder support) with Manager mode on; every other audience sees nothing.
canViewRosterDayNotes :: (?context :: ControllerContext) => Bool
canViewRosterDayNotes = hasManagementMode && currentUserMatchesAudience ManagerAudience
