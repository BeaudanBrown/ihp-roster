{-# LANGUAGE DataKinds        #-}
{-# LANGUAGE TypeApplications #-}

module Web.View.RosterWeeks.SettingsPanel
    ( renderFitWholeWeekFragment
    , renderRosterGroupSwitcher
    , renderRosterManagerModePreferenceForm
    , renderRosterManagerModePreferenceFormWithoutGroup
    , renderRosterOwnLiveShiftHighlightPreferenceForm
    , renderRosterSettingsPanel
    , rosterSettingsFromStaffPanel
    ) where

import Application.Helper.Controller (hasManagementMode,
                                      managerModePreferenceEnabled,
                                      managerModeToggleEnabled,
                                      managerModeToggleVisible)
import Application.Helper.ControllerContext (effectiveCurrentUser)
import Application.Helper.FrontendContract.Surface.Attributes (roleAttrs)
import Application.Helper.FrontendContract.Surface.DSL (WireType (WireDay))
import qualified Application.Helper.FrontendContract.Surface.Interaction as SurfaceInteraction
import Application.Helper.FrontendContract.Surface.Roster (RosterImageExportStyle (..))
import qualified Application.Helper.FrontendContract.Surface.Roster as Surface
import qualified Application.Helper.FrontendContract.Surface.Roster.Action as RosterAction
import Application.Helper.FrontendContract.Surface.Roster.ImageExport (rosterImageExportFilename,
                                                                       rosterPngImageExportTriggerAttrs)
import qualified Application.Helper.FrontendContract.Surface.Roster.Intent as RosterIntent
import Application.Helper.FrontendContract.Surface.Runtime (FrontendSurfaceActionRoute (..),
                                                            defaultFrontendSurfaceActionRoute,
                                                            renderFrontendSurfaceActionForm,
                                                            renderFrontendSurfaceActionLink,
                                                            renderFrontendSurfaceMount)
import Application.Helper.FrontendContract.Surface.Values
import Application.Helper.UserPreferences (rosterLayoutModeIsDayColumns,
                                           rosterLayoutModeLabel,
                                           rosterLayoutModeValue,
                                           rosterLayoutModes)
import Application.RosterNotification (RosterNotificationPanelData (..))
import Web.RosterWeeks.Dom (rosterEmailButtonId)
import Web.RosterWeeks.FrontendSurface (rosterLayoutModeActivationRef,
                                        rosterPersonalImpl)
import Web.RosterWeeks.Paths (rosterAssignmentFiltersUrl,
                              rosterCopyWeekConfirmationUrl,
                              rosterFitWholeWeekUrl,
                              rosterManagerModePreferenceUrl,
                              rosterOwnLiveShiftHighlightPreferenceUrl,
                              rosterWageEstimatePreferenceUrl,
                              rosterWarningPreferenceUrl, rosterWindowBaseUrl,
                              rosterWindowUrl)
import Web.RosterWeeks.Types (RosterAssignmentFilters (..),
                              RosterGridViewMode (..),
                              RosterManagementSettings (..),
                              RosterSettingsRenderModel (..),
                              RosterStaffPanelRenderModel (..),
                              RosterViewCapabilities (..),
                              RosterWindowState (..))
import Web.RosterWeeks.WageEstimates (RosterPayAudience (..),
                                      rosterPayAudienceForCurrentUser)
import Web.View.Prelude

rosterWeekShellSyncRoute :: Text -> FrontendSurfaceActionRoute
rosterWeekShellSyncRoute actionUrl =
    (defaultFrontendSurfaceActionRoute (actionUrl))

rosterSettingsFromStaffPanel :: (?context :: ControllerContext) => RosterStaffPanelRenderModel -> RosterSettingsRenderModel
rosterSettingsFromStaffPanel panel = RosterSettingsRenderModel
    { settingsWeekStartDate = panel.staffPanelWeekStartDate
    , settingsRosterGroups = panel.staffPanelRosterGroups
    , settingsCurrentRosterGroup = panel.staffPanelCurrentRosterGroup
    , settingsViewCapabilities = panel.staffPanelViewCapabilities
    , settingsRosterPayDisplayMode = panel.staffPanelRosterPayDisplayMode
    , settingsIncludeSalaries = panel.staffPanelIncludeSalaries
    , settingsShowRosterWarnings = panel.staffPanelShowRosterWarnings
    , settingsHighlightOwnLiveShifts = panel.staffPanelHighlightOwnLiveShifts
    , settingsFitPreference = panel.staffPanelFitPreference
    , settingsManagement = if not hasManagementMode then Nothing else Just RosterManagementSettings
        { settingsRosterWeek = panel.staffPanelRosterWeek
        , settingsCalendarRevision = panel.staffPanelCalendarRevision
        , settingsAssignmentFilters = panel.staffPanelAssignmentFilters
        , settingsRosterLayoutMode = panel.staffPanelRosterLayoutMode
        , settingsViewMode = panel.staffPanelViewMode
        , settingsNotificationPanelData = panel.staffPanelNotificationPanelData
        }
    }

renderRosterSettingsPanel :: (?context :: ControllerContext) => RosterSettingsRenderModel -> Html
renderRosterSettingsPanel settings@RosterSettingsRenderModel { settingsWeekStartDate, settingsRosterGroups, settingsCurrentRosterGroup, settingsViewCapabilities, settingsRosterPayDisplayMode, settingsIncludeSalaries, settingsShowRosterWarnings, settingsHighlightOwnLiveShifts, settingsFitPreference, settingsManagement } = [hsx|
    <div id={surfaceFragmentTargetId @Surface.RosterSurface @Surface.RosterSettingsContent noSurfaceFields} class="roster-settings-panel roster-settings-stack">
        {when managerModeToggleVisible (renderRosterManagerModePreferenceForm settingsWeekStartDate settingsCurrentRosterGroup.id)}
        {when (length settingsRosterGroups > 1) $ renderRosterSettingsSection "bi-people" "Roster group" (renderRosterGroupSwitcher settingsWeekStartDate settingsRosterGroups settingsCurrentRosterGroup)}
        {forEach settingsManagement (\management -> renderRosterSettingsSection "bi-layout-split" "Roster layout" (renderRosterLayoutSection settingsWeekStartDate settingsCurrentRosterGroup.id management.settingsRosterLayoutMode management.settingsViewMode))}
        {renderRosterSettingsSection "bi-eye" "Display" (renderRosterDisplayPreferencesSection settingsWeekStartDate settingsCurrentRosterGroup settingsViewCapabilities settingsRosterPayDisplayMode settingsIncludeSalaries settingsShowRosterWarnings settingsHighlightOwnLiveShifts settingsFitPreference)}
        {forEach settingsManagement (renderRosterManagementSettings settings)}
    </div>
|]

renderRosterManagementSettings :: (?context :: ControllerContext) => RosterSettingsRenderModel -> RosterManagementSettings -> Html
renderRosterManagementSettings RosterSettingsRenderModel { settingsWeekStartDate, settingsCurrentRosterGroup, settingsViewCapabilities } RosterManagementSettings { settingsRosterWeek, settingsCalendarRevision, settingsAssignmentFilters, settingsRosterLayoutMode, settingsViewMode, settingsNotificationPanelData } = [hsx|
    {when settingsViewCapabilities.canManageAssignmentFilter $
        renderRosterSettingsSection "bi-shield-check" "Prevent assignment" (renderRosterAssignmentFiltersSection settingsWeekStartDate settingsCurrentRosterGroup.id settingsAssignmentFilters)}
    {when (settingsViewCapabilities.canCopyRosterWeek || shouldShowRosterSortForm settingsRosterWeek settingsViewCapabilities) $
        renderRosterSettingsSection "bi-lightning-charge" "Week actions" (renderRosterWeekActions settingsRosterWeek settingsWeekStartDate settingsCalendarRevision settingsCurrentRosterGroup.id settingsViewCapabilities)}
    {when (isJust settingsNotificationPanelData || shouldShowRosterExport settingsRosterWeek settingsViewCapabilities settingsRosterLayoutMode settingsViewMode) $
        renderRosterSettingsSection "bi-share" "Share roster" (renderRosterShareSection settingsRosterWeek settingsCurrentRosterGroup settingsWeekStartDate settingsCalendarRevision settingsNotificationPanelData settingsViewCapabilities settingsRosterLayoutMode settingsViewMode)}
|]

renderRosterManagerModePreferenceForm :: (?context :: ControllerContext) => Day -> Id RosterGroup -> Html
renderRosterManagerModePreferenceForm anchorDate rosterGroupId =
    renderRosterManagerModePreferenceFormWithUrl anchorDate (rosterManagerModePreferenceUrl anchorDate rosterGroupId)

renderRosterManagerModePreferenceFormWithoutGroup :: (?context :: ControllerContext) => Day -> Html
renderRosterManagerModePreferenceFormWithoutGroup anchorDate =
    renderRosterManagerModePreferenceFormWithUrl anchorDate (appendQueryParams (pathTo ToggleRosterManagerModeAction) [("anchorDate", tshow anchorDate)])

renderRosterManagerModePreferenceFormWithUrl :: (?context :: ControllerContext) => Day -> Text -> Html
renderRosterManagerModePreferenceFormWithUrl _anchorDate actionUrl = [hsx|
    <div>
        <fieldset disabled={not managerModeToggleEnabled} class="mb-0">
            {managerModeForm}
        </fieldset>
        {managerModeExplanation}
    </div>
|]
  where
    fields = RosterAction.toggleRosterManagerModeActionFields managerModePreferenceEnabled
    managerModeRoute =
        (rosterWeekShellSyncRoute actionUrl)
            { actionRouteStandardUrl = Just actionUrl }
    managerModeForm =
        renderFrontendSurfaceActionForm
            (RosterAction.toggleRosterManagerModeAction fields)
            managerModeRoute
            [hsx|{renderRosterManagerModeToggle fields managerModePreferenceEnabled}|]
    managerModeExplanation
        | managerModeToggleEnabled = mempty
        | otherwise = [hsx|<p class="small app-muted mt-2 mb-0">Manager mode stays on because your account has no active linked Staff profile at this venue.</p>|]

renderRosterManagerModeToggle :: ActionFields RosterAction.ToggleRosterManagerModeActionOperation -> Bool -> Html
renderRosterManagerModeToggle fields enabled =
    renderAppToggleButton $
        ( defaultAppToggleButtonConfig
            "roster-manager-mode-toggle"
            (surfaceToggleScalarField @Surface.ManagerModeEnabled fields True False)
            enabled
            [hsx|<span class="small">Manager mode</span>|]
        )
            { appToggleButtonClass = "btn-sm w-100 justify-content-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }

renderRosterSettingsSection :: Text -> Text -> Html -> Html
renderRosterSettingsSection iconClass title body = [hsx|
    <section class="roster-settings-section">
        <h3 class="roster-settings-section-title">
            <i class={"bi " <> iconClass} aria-hidden="true"></i>
            <span>{title}</span>
        </h3>
        <div class="roster-settings-section-body">{body}</div>
    </section>
|]

renderRosterGroupSwitcher :: Day -> [RosterGroup] -> RosterGroup -> Html
renderRosterGroupSwitcher anchorDate rosterGroups currentRosterGroup =
    renderFrontendSurfaceActionForm
        (RosterAction.switchRosterGroupAction fields)
        ((defaultFrontendSurfaceActionRoute (rosterWindowBaseUrl anchorDate))
            { actionRouteStandardUrl = Just (rosterWindowBaseUrl anchorDate)
            , actionRouteExtraAttrs = [("class", "mb-0")]
            })
        [hsx|
            <label class="visually-hidden" for="roster-group-switch">Roster group</label>
            <input type="hidden" name={surfaceFieldNameFrom @Surface.AnchorDate fields} value={surfaceWireText @'WireDay anchorDate}/>
            <select id="roster-group-switch"
                    class="form-select form-select-sm"
                    name={surfaceFieldNameFrom @Surface.RosterGroupId fields}>
                {forEach rosterGroups (renderRosterGroupSwitchOption currentRosterGroup.id)}
            </select>
        |]
  where
    fields = RosterAction.switchRosterGroupActionFields anchorDate (unpackId currentRosterGroup.id)

renderRosterGroupSwitchOption :: Id RosterGroup -> RosterGroup -> Html
renderRosterGroupSwitchOption selectedRosterGroupId rosterGroup = [hsx|
    <option value={tshow rosterGroup.id} selected={rosterGroup.id == selectedRosterGroupId}>
        {rosterGroup.name}
    </option>
|]

renderRosterLayoutSection :: (?context :: ControllerContext) => Day -> Id RosterGroup -> RosterLayoutModeEnum -> RosterGridViewMode -> Html
renderRosterLayoutSection anchorDate rosterGroupId _selectedLayoutMode (RosterDayTimelineGridView _) = [hsx|
    <a class="btn btn-outline-secondary btn-sm w-100" href={rosterWindowUrl anchorDate rosterGroupId} data-turbolinks="false">Week grid</a>
|]
renderRosterLayoutSection _anchorDate _rosterGroupId selectedLayoutMode RosterWeekGridView = [hsx|
    <div class="btn-group w-100 roster-layout-mode-group" role="group" aria-label="Roster layout">
        {forEach rosterLayoutModes (renderRosterLayoutModeOption selectedLayoutMode)}
    </div>
|]

renderRosterLayoutModeOption :: RosterLayoutModeEnum -> RosterLayoutModeEnum -> Html
renderRosterLayoutModeOption selectedLayoutMode layoutMode =
    let inputId = "roster-layout-mode-" <> rosterLayoutModeValue layoutMode
        layoutValue = rosterLayoutModeValue layoutMode
        fields :: IntentFields RosterIntent.SetRosterLayoutModeIntentOperation
        fields = RosterIntent.setRosterLayoutModeIntentFields layoutMode
        inputHtml = [hsx|
            <input {...(SurfaceInteraction.frontendSurfaceActivationRefAttrs rosterLayoutModeActivationRef)} type="radio"
                   class="btn-check"
                   name={surfaceFieldNameFrom @Surface.RosterLayoutMode fields}
                   id={inputId}
                   value={layoutValue}
                   checked={selectedLayoutMode == layoutMode} />
        |]
     in [hsx|
        {inputHtml}
        <label class="btn btn-outline-secondary btn-sm" for={inputId}>{rosterLayoutModeLabel layoutMode}</label>
    |]

renderRosterDisplayPreferencesSection :: (?context :: ControllerContext) => Day -> RosterGroup -> RosterViewCapabilities -> RosterPayDisplayMode -> Maybe Bool -> Bool -> Bool -> Maybe Bool -> Html
renderRosterDisplayPreferencesSection anchorDate rosterGroup viewCapabilities rosterPayDisplayMode includeSalaries showRosterWarnings highlightOwnLiveShifts fitPreference = [hsx|
    <div class="roster-settings-toggle-grid">
        {forEach fitPreference (renderRosterFitWholeWeekPreference anchorDate rosterGroup)}
        {when viewCapabilities.canManageRosterWarnings (renderRosterWarningPreferenceForm anchorDate rosterGroupId showRosterWarnings)}
        {renderRosterWageEstimatePreferenceForm anchorDate rosterGroupId viewCapabilities rosterPayDisplayMode includeSalaries}
        {renderRosterOwnLiveShiftHighlightPreferenceForm anchorDate rosterGroupId highlightOwnLiveShifts}
    </div>
|]
  where
    rosterGroupId = rosterGroup.id

-- | The private preference keeps its own personal Surface mount so that only
-- the effective user's devices receive its live refresh.
renderRosterFitWholeWeekPreference :: (?context :: ControllerContext) => Day -> RosterGroup -> Bool -> Html
renderRosterFitWholeWeekPreference anchorDate rosterGroup =
    renderFrontendSurfaceMount
        (rosterPersonalImpl rosterGroup.venueId (unpackId effectiveCurrentUser.id) anchorDate rosterGroup.id)
        . renderFitWholeWeekFragment anchorDate rosterGroup.id

renderFitWholeWeekFragment :: Day -> Id RosterGroup -> Bool -> Html
renderFitWholeWeekFragment anchor groupId checked = [hsx|
    <div id={targetId} {...activeAttrs}>{form}</div>
    |]
  where
    targetId = surfaceFragmentTargetId @Surface.RosterPersonalSurface @Surface.FitPreferenceControl noSurfaceFields
    activeAttrs = if checked then roleAttrs (surfaceBrowserRoleValue @Surface.RosterPersonalSurface @Surface.FitActiveRole) else []
    form = renderFrontendSurfaceActionForm (RosterAction.setRosterFitWholeWeekAction fields)
        ((rosterWeekShellSyncRoute url) { actionRouteStandardUrl = Just url, actionRouteExtraAttrs = [("class", "mb-0")] })
        [hsx|<div class="roster-display-toggle">{toggle}</div>|]
    toggle = renderAppToggleButton $
        ( defaultAppToggleButtonConfig
            "roster-fit-whole-week"
            (surfaceToggleScalarField @Surface.FitWholeWeek fields True False)
            checked
            [hsx|<span class="small">Fit whole week</span>|]
        )
            { appToggleButtonClass = "btn-sm w-100 justify-content-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }
    url = rosterFitWholeWeekUrl anchor groupId
    fields = RosterAction.setRosterFitWholeWeekActionFields checked

renderRosterOwnLiveShiftHighlightPreferenceForm :: (?context :: ControllerContext) => Day -> Id RosterGroup -> Bool -> Html
renderRosterOwnLiveShiftHighlightPreferenceForm anchorDate rosterGroupId highlightOwnLiveShifts =
    renderFrontendSurfaceActionForm
        (RosterAction.toggleRosterOwnLiveShiftHighlightAction fields)
        (rosterWeekShellSyncRoute (rosterOwnLiveShiftHighlightPreferenceUrl anchorDate rosterGroupId))
            { actionRouteStandardUrl = Just (rosterOwnLiveShiftHighlightPreferenceUrl anchorDate rosterGroupId)
            , actionRouteExtraAttrs = [("class", "mb-0")]
            }
        [hsx|<div class="roster-display-toggle">{renderRosterOwnLiveShiftHighlightToggle fields highlightOwnLiveShifts}</div>|]
  where
    fields = RosterAction.toggleRosterOwnLiveShiftHighlightActionFields highlightOwnLiveShifts

renderRosterWarningPreferenceForm :: (?context :: ControllerContext) => Day -> Id RosterGroup -> Bool -> Html
renderRosterWarningPreferenceForm anchorDate rosterGroupId showRosterWarnings =
    renderFrontendSurfaceActionForm
        (RosterAction.toggleRosterWarningsAction fields)
        (rosterWeekShellSyncRoute (rosterWarningPreferenceUrl anchorDate rosterGroupId))
            { actionRouteStandardUrl = Just (rosterWarningPreferenceUrl anchorDate rosterGroupId)
            , actionRouteExtraAttrs = [("class", "mb-0")]
            }
        [hsx|<div class="roster-display-toggle">{renderRosterWarningToggle fields showRosterWarnings}</div>|]
  where
    fields = RosterAction.toggleRosterWarningsActionFields showRosterWarnings

renderRosterWageEstimatePreferenceForm :: (?context :: ControllerContext) => Day -> Id RosterGroup -> RosterViewCapabilities -> RosterPayDisplayMode -> Maybe Bool -> Html
renderRosterWageEstimatePreferenceForm anchorDate rosterGroupId viewCapabilities rosterPayDisplayMode includeSalaries
    | not viewCapabilities.canViewWageEstimates = mempty
    | otherwise =
        renderFrontendSurfaceActionForm
            (RosterAction.toggleRosterWageEstimatesAction fields)
            (rosterWeekShellSyncRoute (rosterWageEstimatePreferenceUrl anchorDate rosterGroupId))
                { actionRouteStandardUrl = Just (rosterWageEstimatePreferenceUrl anchorDate rosterGroupId)
                , actionRouteExtraAttrs = [("class", "mb-0")]
                }
            [hsx|<div class="roster-display-toggle">{renderRosterWageEstimateToggle fields rosterPayDisplayMode}</div>{forEach includeSalaries (renderRosterIncludeSalariesToggle fields)}|]
  where
    fields = RosterAction.toggleRosterWageEstimatesActionFields rosterPayDisplayMode includeSalaries

renderRosterOwnLiveShiftHighlightToggle :: ActionFields RosterAction.ToggleRosterOwnLiveShiftHighlightActionOperation -> Bool -> Html
renderRosterOwnLiveShiftHighlightToggle fields highlightOwnLiveShifts =
    renderAppToggleButton $
        ( defaultAppToggleButtonConfig
            "highlight-own-live-shifts"
            (surfaceToggleScalarField @Surface.HighlightOwnLiveShifts fields True False)
            highlightOwnLiveShifts
            [hsx|<span class="small">Highlight my shifts</span>|]
        )
            { appToggleButtonClass = "btn-sm w-100 justify-content-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }

renderRosterWarningToggle :: ActionFields RosterAction.ToggleRosterWarningsActionOperation -> Bool -> Html
renderRosterWarningToggle fields showRosterWarnings =
    renderAppToggleButton $
        ( defaultAppToggleButtonConfig
            "show-roster-warnings"
            (surfaceToggleScalarField @Surface.ShowRosterWarnings fields True False)
            showRosterWarnings
            [hsx|<span class="small">Show roster warnings</span>|]
        )
            { appToggleButtonClass = "btn-sm w-100 justify-content-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }

renderRosterIncludeSalariesToggle :: ActionFields RosterAction.ToggleRosterWageEstimatesActionOperation -> Bool -> Html
renderRosterIncludeSalariesToggle fields includeSalaries = [hsx|<div class="roster-display-toggle mt-2">{toggle}</div>|]
  where
    toggle = renderAppToggleButton $
        ( defaultAppToggleButtonConfig
            "roster-include-salaries"
            (surfaceToggleScalarField @Surface.IncludeSalaries fields True False)
            includeSalaries
            [hsx|<span class="small">Include salaries</span>|]
        )
            { appToggleButtonClass = "btn-sm w-100 justify-content-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }

renderRosterWageEstimateToggle :: (?context :: ControllerContext) => ActionFields RosterAction.ToggleRosterWageEstimatesActionOperation -> RosterPayDisplayMode -> Html
renderRosterWageEstimateToggle fields displayMode = [hsx|
    <label class="form-label small" for="roster-pay-display-mode">{label}</label>
    <select id="roster-pay-display-mode" class="form-select form-select-sm" name={surfaceFieldNameFrom @Surface.RosterPayDisplayMode fields} onchange="this.form.requestSubmit();">
        {forEach [RosterPayHidden, RosterPayTotal, RosterPayDaily] renderOption}
    </select>
|]
  where
    label :: Text
    label = case fst <$> rosterPayAudienceForCurrentUser of
        Just ManagementRosterPayAudience -> "Expected wages"
        _                                -> "Expected pay"
    renderOption mode = [hsx|<option value={inputValue mode} selected={mode == displayMode}>{modeLabel mode}</option>|]
    modeLabel RosterPayHidden = "Hidden" :: Text
    modeLabel RosterPayTotal  = "Total only"
    modeLabel RosterPayDaily  = "Daily + total"

renderRosterAssignmentFiltersSection :: (?context :: ControllerContext) => Day -> Id RosterGroup -> RosterAssignmentFilters -> Html
renderRosterAssignmentFiltersSection anchorDate rosterGroupId filters =
    renderFrontendSurfaceActionForm
        (RosterAction.toggleRosterAssignmentFiltersAction fields)
        (rosterWeekShellSyncRoute (rosterAssignmentFiltersUrl anchorDate rosterGroupId))
            { actionRouteStandardUrl = Just (rosterAssignmentFiltersUrl anchorDate rosterGroupId)
            , actionRouteExtraAttrs =
                [ ("class", "mb-0")
                , ("data-roster-filter-form", "true")
                ]
            }
        [hsx|
            <div class="roster-assignment-filter-grid">
                {renderRosterAssignmentFilterToggle "hide-staff-at-ideal" (surfaceToggleScalarField @Surface.HideStaffAtIdealShifts fields True False) filters.hideStaffAtIdealShifts "Too many shifts"}
                {renderRosterAssignmentFilterToggle "hide-staff-unavailable" (surfaceToggleScalarField @Surface.HideStaffUnavailable fields True False) filters.hideStaffUnavailable "Regular day off"}
                {renderRosterAssignmentFilterToggle "hide-staff-on-leave" (surfaceToggleScalarField @Surface.HideStaffOnApprovedLeave fields True False) filters.hideStaffOnApprovedLeave "Unavailable"}
                {renderRosterAssignmentFilterToggle "hide-staff-assigned-today" (surfaceToggleScalarField @Surface.HideStaffAlreadyAssignedToday fields True False) filters.hideStaffAlreadyAssignedToday "Double shifts"}
            </div>
        |]
  where
    fields =
        RosterAction.toggleRosterAssignmentFiltersActionFields
            filters.hideStaffAtIdealShifts
            filters.hideStaffUnavailable
            filters.hideStaffOnApprovedLeave
            filters.hideStaffAlreadyAssignedToday

renderRosterAssignmentFilterToggle :: Text -> ToggleFieldBinding -> Bool -> Text -> Html
renderRosterAssignmentFilterToggle inputId binding isChecked label = [hsx|
    <div>
        {renderRosterAssignmentFilterToggleButton inputId binding isChecked label}
    </div>
|]

renderRosterAssignmentFilterToggleButton :: Text -> ToggleFieldBinding -> Bool -> Text -> Html
renderRosterAssignmentFilterToggleButton inputId binding isChecked label =
    renderAppToggleButton $
        (defaultAppToggleButtonConfig inputId binding isChecked [hsx|<span class="small">{label}</span>|])
            { appToggleButtonClass = "btn-sm w-100 justify-content-start text-start"
            , appToggleSubmitPolicy = ToggleSubmitImmediate
            }

renderRosterWeekActions :: (?context :: ControllerContext) => Maybe RosterWindowState -> Day -> Int -> Id RosterGroup -> RosterViewCapabilities -> Html
renderRosterWeekActions maybeRosterWeek anchorDate calendarRevision rosterGroupId viewCapabilities = [hsx|
    <div class="roster-week-action-grid">
        {renderRosterSortForm maybeRosterWeek anchorDate calendarRevision rosterGroupId viewCapabilities}
        {when viewCapabilities.canCopyRosterWeek (renderCopyPreviousWeekForm anchorDate calendarRevision rosterGroupId)}
    </div>
|]

shouldShowRosterSortForm :: Maybe RosterWindowState -> RosterViewCapabilities -> Bool
shouldShowRosterSortForm (Just rosterWeek) viewCapabilities = viewCapabilities.canManageRosterColumns && not rosterWeek.windowIsPublished
shouldShowRosterSortForm Nothing _ = False

renderRosterSortForm :: (?context :: ControllerContext) => Maybe RosterWindowState -> Day -> Int -> Id RosterGroup -> RosterViewCapabilities -> Html
renderRosterSortForm (Just rosterWeek) anchorDate calendarRevision rosterGroupId viewCapabilities
    | shouldShowRosterSortForm (Just rosterWeek) viewCapabilities =
        renderFrontendSurfaceActionForm
            (RosterAction.sortRosterWeekAction (RosterAction.sortRosterWeekActionFields calendarRevision))
            (rosterWeekShellSyncRoute sortUrl)
                { actionRouteStandardUrl = Just sortUrl
                , actionRouteExtraAttrs = [("class", "mb-0 roster-week-action-form")]
                }
            [hsx|
                <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterCalendarRevision (RosterAction.sortRosterWeekActionFields calendarRevision)} value={tshow calendarRevision} />
                <button type="submit" class="btn btn-outline-secondary btn-sm w-100 h-100 text-center roster-week-action-button">
                    <i class="bi bi-sort-down me-1" aria-hidden="true"></i>
                    Sort shifts
                </button>
            |]
  where
    sortUrl = appendQueryParams (pathTo SortRosterWeekAction) [("anchorDate", tshow anchorDate), ("rosterGroupId", tshow rosterGroupId)]
renderRosterSortForm _ _ _ _ _ = mempty

renderCopyPreviousWeekForm :: (?context :: ControllerContext) => Day -> Int -> Id RosterGroup -> Html
renderCopyPreviousWeekForm anchorDate calendarRevision rosterGroupId =
    renderFrontendSurfaceActionForm
        (RosterAction.openCopyRosterWeekConfirmationAction fields)
        ((defaultFrontendSurfaceActionRoute confirmationUrl)
            { actionRouteExtraAttrs = [("class", "mb-0 roster-week-action-form")]
            })
        [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @Surface.RosterCalendarRevision fields} value={tshow calendarRevision} />
            <button type="submit" class="btn btn-outline-primary btn-sm w-100 h-100 text-center roster-week-action-button">
                <i class="bi bi-copy me-1" aria-hidden="true"></i>
                Copy Previous Week
            </button>
        |]
  where
    fields = RosterAction.openCopyRosterWeekConfirmationActionFields calendarRevision
    confirmationUrl = rosterCopyWeekConfirmationUrl (addDays (-7) anchorDate) anchorDate rosterGroupId

shouldShowRosterExport :: Maybe RosterWindowState -> RosterViewCapabilities -> RosterLayoutModeEnum -> RosterGridViewMode -> Bool
shouldShowRosterExport maybeRosterWeek viewCapabilities rosterLayoutMode viewMode =
    viewCapabilities.canExportRosterImage
        && maybe False (.windowIsPublished) maybeRosterWeek
        && viewMode == RosterWeekGridView
        && not (rosterLayoutModeIsDayColumns rosterLayoutMode)

renderRosterShareSection :: (?context :: ControllerContext) => Maybe RosterWindowState -> RosterGroup -> Day -> Int -> Maybe RosterNotificationPanelData -> RosterViewCapabilities -> RosterLayoutModeEnum -> RosterGridViewMode -> Html
renderRosterShareSection maybeRosterWeek rosterGroup weekStartDate calendarRevision notificationPanelData viewCapabilities rosterLayoutMode viewMode = [hsx|
    <div class="d-grid gap-2">
        {renderRosterEmailAction rosterGroup.id weekStartDate calendarRevision notificationPanelData}
        {when (shouldShowRosterExport maybeRosterWeek viewCapabilities rosterLayoutMode viewMode) (renderRosterExportSection rosterGroup.name weekStartDate)}
    </div>
|]

renderRosterEmailAction :: (?context :: ControllerContext) => Id RosterGroup -> Day -> Int -> Maybe RosterNotificationPanelData -> Html
renderRosterEmailAction _ _ _ (Just RosterNotificationInProgress) = [hsx|
        <button id={rosterEmailButtonId} type="button" class="btn btn-outline-primary btn-sm w-100" disabled="disabled" title="Roster email delivery is in progress">
            <i class="bi bi-envelope me-1" aria-hidden="true"></i>
            Email roster
        </button>
        <p class="small app-muted mb-0">Roster email delivery is in progress.</p>
    |]
renderRosterEmailAction _ _ _ (Just RosterNotificationNoEligibleRecipients) = [hsx|
        <button id={rosterEmailButtonId} type="button" class="btn btn-outline-primary btn-sm w-100" disabled="disabled" title="No eligible recipients">
            <i class="bi bi-envelope me-1" aria-hidden="true"></i>
            Email roster
        </button>
        <p class="small app-muted mb-0">No eligible recipients are assigned to this roster group.</p>
    |]
renderRosterEmailAction rosterGroupId windowStart calendarRevision (Just (RosterNotificationReady _eligibleRecipientCount)) =
    renderFrontendSurfaceActionLink
        (RosterAction.showRosterNotificationConfirmationAction (RosterAction.showRosterNotificationConfirmationActionFields (unpackId rosterGroupId) windowStart windowEnd calendarRevision))
        (rosterWeekShellSyncRoute actionUrl)
            { actionRouteStandardUrl = Just actionUrl
            , actionRouteExtraAttrs =
                [ ("id", rosterEmailButtonId)
                , ("class", "btn btn-outline-primary btn-sm w-100")
                ]
            }
        [hsx|
            <i class="bi bi-envelope me-1" aria-hidden="true"></i>
            Email roster
        |]
  where
    actionUrl = pathTo ShowRosterNotificationConfirmationAction
    windowEnd = addDays 7 windowStart
renderRosterEmailAction _ _ _ _ = mempty

renderRosterExportSection :: Text -> Day -> Html
renderRosterExportSection rosterGroupName weekStartDate = [hsx|
    <div class="d-flex gap-2">
        {renderRosterExportButton RosterImageExportColour "Export colour PNG"}
        {renderRosterExportButton RosterImageExportPrint "Export print PNG"}
    </div>
|]
  where
    renderRosterExportButton :: RosterImageExportStyle -> Text -> Html
    renderRosterExportButton exportStyle label = [hsx|
        <button type="button"
                class="btn btn-outline-secondary btn-sm flex-fill roster-export-button"
                {...rosterPngImageExportTriggerAttrs exportStyle (rosterImageExportFilename exportStyle rosterGroupName weekStartDate)}>
            <i class="bi bi-download me-1" aria-hidden="true"></i>
            {label}
        </button>
    |]
