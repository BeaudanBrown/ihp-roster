module Web.Controller.Profiles where

import Application.CalendarSync.Connection (CalendarConnectionState,
                                            fetchCalendarConnectionState)
import Application.Helper.FrontendContract.Surface.Profile (StaffProfileSectionValue (..))
import Application.Helper.FrontendContract.Surface.Request (attachSurfaceRequestFieldErrors,
                                                            surfaceRequestFieldErrorsMessage)
import Application.Helper.FrontendContract.Surface.Runtime (frontendSurfaceFormSavedHeader)
import Application.Helper.LiveUpdate (setActorLiveResourcesRefresh)
import Application.Helper.ProfileLeave (buildDefaultLeaveRequest,
                                        fetchCurrentUserLeaveRequests)
import Application.Helper.Profiling (profileActionSpan)
import Application.Helper.RosterGroups (fetchCurrentVenueRosterGroups,
                                        fetchStaffRosterGroupIds)
import Application.Helper.StaffShiftPreferences
import Application.Helper.SurfaceResource (LiveMutationResult (..))
import Application.Helper.View (ToastOverlayPosition (ToastBottomCenter),
                                renderToastOob, successToast)
import Application.PayRateSelection (StaffPayRateSelection (StaffPayRateDefault))
import Application.StaffSalary (StaffSalaryChange (KeepStaffSalary))
import Web.Controller.Admin.Support (SubmittedPayRateSelection (..),
                                     fetchActiveImportedXeroPayItems,
                                     parseSubmittedStaffPayRateSelectionValue)
import Web.Controller.Prelude
import Web.Controller.Staff (buildStaffFromSurfaceSubmission,
                             emptyStaffPayRateSelection,
                             fetchAwardLevelBaseRatesForStaffForm,
                             fetchAwardLevelsForStaffForm,
                             validateSubmittedRosterGroupIds)
import Web.Profiles.FrontendSurface (ProfileScopeValue (..),
                                     profileCandidateMountedFragments,
                                     profileSurfaceScope)
import Web.Profiles.Mutations
import Web.Staff.Mutations (updateStaffMember, updateStaffShiftPreferences)
import Web.Staff.ProfileSurfaceRequest (StaffProfileDetailsSubmission (..),
                                        StaffProfileSurfaceSubmission (..),
                                        StaffShiftPreferencesSubmission (..),
                                        parseProfileSurfaceSubmission)
import Web.Staff.SalaryForm
import Web.View.Profiles.Edit
import Web.View.StaffProfileForm (StaffManagementFieldData (..))

instance Controller ProfilesController where
    beforeAction = bepisBeforeAction BepisAuthenticatedVenueController do
        annotateTelemetryAction
        ensureIsUser
        ensureCurrentVenue
        ensureStaffSelfServiceAccess

    action currentAction@EditProfileAction = runBepis currentAction BepisFormAction $
        profileActionSpan "profile.page.render" do
            maybeExistingStaff <- profileActionSpan "profile.page.fetch_staff" fetchCurrentUserStaff
            let staff = fromMaybe (buildNewCurrentUserStaff effectiveCurrentUser) maybeExistingStaff
            let currentUserEmail = effectiveCurrentUser.email
            let openSection = normalizeProfileOpenSection (paramOrDefault @Text "" "section")
            (preferenceWeekdays, selectedShiftPreferences) <- profileActionSpan "profile.page.fetch_preferences" (profilePreferenceViewData maybeExistingStaff)
            passkeys <- profileActionSpan "profile.page.fetch_passkeys" fetchCurrentUserPasskeys
            leaveRequests <- profileActionSpan "profile.page.fetch_leave_requests" fetchCurrentUserLeaveRequests
            leaveRequestForm <- profileActionSpan "profile.page.build_leave_form" buildDefaultLeaveRequest
            staffManagementFields <- profileActionSpan "profile.page.fetch_management_fields" (fetchProfileStaffManagementFields maybeExistingStaff Nothing)
            calendarState <- profileActionSpan "profile.page.fetch_calendar" fetchProfileCalendarState
            now <- getCurrentTime
            profileActionSpan "profile.page.render_response" (render EditView { .. })

    action currentAction@ShowprofileContentLiveFragmentAction = runBepis currentAction BepisFragmentAction $
        profileActionSpan "profile.content_fragment.respond" do
            let openSection = normalizeProfileOpenSection (paramOrDefault @Text "" "section")
            profileActionSpan "profile.content_fragment.fetch_staff" fetchCurrentUserStaff >>= \case
                Nothing -> renderAccessDenied
                Just staff -> do
                    let currentUserEmail = effectiveCurrentUser.email
                    (preferenceWeekdays, selectedShiftPreferences) <- profileActionSpan "profile.content_fragment.fetch_preferences" (profilePreferenceViewData (Just staff))
                    passkeys <- profileActionSpan "profile.content_fragment.fetch_passkeys" fetchCurrentUserPasskeys
                    leaveRequests <- profileActionSpan "profile.content_fragment.fetch_leave_requests" fetchCurrentUserLeaveRequests
                    leaveRequestForm <- profileActionSpan "profile.content_fragment.build_leave_form" buildDefaultLeaveRequest
                    staffManagementFields <- profileActionSpan "profile.content_fragment.fetch_management_fields" (fetchProfileStaffManagementFields (Just staff) Nothing)
                    now <- getCurrentTime
                    profileActionSpan "profile.content_fragment.render_response" (respondHtml (renderProfileSectionFragmentWithManagement staff currentUserEmail preferenceWeekdays selectedShiftPreferences passkeys leaveRequests leaveRequestForm staffManagementFields now openSection))

    action currentAction@UpdateProfileAction = runBepis currentAction BepisMutationAction do
        maybeExistingStaff <- fetchCurrentUserStaff
        let submissionResult = parseProfileSurfaceSubmission
        let staff = fromMaybe (buildNewCurrentUserStaff effectiveCurrentUser) maybeExistingStaff
        let currentUserEmail = effectiveCurrentUser.email
        let openSection =
                case submissionResult of
                    Right (SubmittedStaffShiftPreferences _) -> "preferences"
                    Right (SubmittedStaffProfileDetails submitted) -> normalizeProfileOpenSection (inputValue submitted.submittedProfileSection)
                    Left _ -> "profile"
        passkeys <- fetchCurrentUserPasskeys
        let submittedRosterGroupIds =
                case submissionResult of
                    Right (SubmittedStaffProfileDetails submitted) -> map Id (fromMaybe [] submitted.submittedRosterGroupIds)
                    _ -> []
        staffManagementFields <- fetchProfileStaffManagementFields maybeExistingStaff (case submissionResult of Right SubmittedStaffProfileDetails {} -> Just submittedRosterGroupIds; _ -> Nothing)
        calendarState <- fetchProfileCalendarState
        now <- getCurrentTime
        (preferenceWeekdays, selectedShiftPreferences) <-
            case submissionResult of
                Right (SubmittedStaffShiftPreferences submitted) -> profilePreferenceViewDataWithSubmitted maybeExistingStaff submitted.submittedShiftPreferenceKeys
                _ -> profilePreferenceViewData maybeExistingStaff
        leaveRequests <- fetchCurrentUserLeaveRequests
        leaveRequestForm <- buildDefaultLeaveRequest
        let renderProfileResponse renderedStaff renderedPreferences =
                if isHtmxRequest
                    then respondHtml (renderProfileSectionFragmentWithManagement renderedStaff currentUserEmail preferenceWeekdays renderedPreferences passkeys leaveRequests leaveRequestForm staffManagementFields now openSection)
                    else do
                        let staff = renderedStaff
                        let selectedShiftPreferences = renderedPreferences
                        render EditView { .. }
        let finishCurrentUserUpdate section validStaff successMessage =
                updateCurrentUserProfile section validStaff >>= \case
                    Nothing -> do
                        setErrorMessage "Your staff access for this venue is no longer active."
                        renderProfileResponse validStaff selectedShiftPreferences
                    Just mutationResult -> do
                        let profileUpdate = mutationResult.liveMutationValue
                        let updatedStaff = profileUpdate.profileUpdatedStaff
                        if section /= "preferences" && not profileUpdate.profileWasCompletedBefore && profileUpdate.profileIsCompletedNow
                            then redirectTo RosterWeeksAction
                            else if isHtmxRequest
                                then respondWithProfileActorInvalidation updatedStaff mutationResult successMessage
                                else do
                                    setSuccessMessage successMessage
                                    redirectTo EditProfileAction
        case submissionResult of
            Left errors -> do
                setErrorMessage (surfaceRequestFieldErrorsMessage errors)
                renderProfileResponse (attachSurfaceRequestFieldErrors errors staff) selectedShiftPreferences
            Right (SubmittedStaffShiftPreferences submitted) ->
                if isNothing maybeExistingStaff
                    then do
                        setErrorMessage "Save your profile details before setting shift preferences."
                        renderProfileResponse staff selectedShiftPreferences
                    else case parseShiftPreferenceSelections preferenceWeekdays submitted.submittedShiftPreferenceKeys of
                        Left preferenceError -> do
                            setErrorMessage preferenceError
                            renderProfileResponse staff selectedShiftPreferences
                        Right submittedSelections ->
                            updateStaffShiftPreferences staff submittedSelections >>= \case
                                Nothing -> do
                                    setErrorMessage "Your staff access for this venue is no longer active."
                                    renderProfileResponse staff selectedShiftPreferences
                                Just mutationResult ->
                                    if isHtmxRequest
                                        then respondWithProfileActorInvalidation staff mutationResult "Shift preferences updated"
                                        else do
                                            setSuccessMessage "Shift preferences updated"
                                            redirectTo EditProfileAction
            Right (SubmittedStaffProfileDetails submitted)
                | submitted.submittedProfileSection /= StaffProfileDetailsSection -> do
                    setErrorMessage "Choose a valid profile section."
                    renderProfileResponse staff selectedShiftPreferences
                | otherwise -> do
                    let canManageProfileStaff = hasRole VenueAdmin && isJust maybeExistingStaff
                    salarySubmission <- if canManageProfileStaff
                        then fetchStaffSalaryForm staff >>= \salaryForm -> resolveSalarySubmission salaryForm staff submitted
                        else pure (SalaryAccepted KeepStaffSalary False)
                    case salarySubmission of
                      SalaryRejected _ _ message -> do
                        setErrorMessage message
                        renderProfileResponse staff selectedShiftPreferences
                      SalaryAccepted salaryChange savesHourlyPay -> do
                        maybeSelectedRosterGroupIds <- if canManageProfileStaff then validateSubmittedRosterGroupIds staff submitted.submittedRosterGroupIds else pure Nothing
                        maybeSubmittedPayRateSelection <- if savesHourlyPay then parseSubmittedStaffPayRateSelectionValue (fromMaybe StaffPayRateDefault submitted.submittedPayRateSelection) else pure (Just emptyStaffPayRateSelection)
                        let maybeSubmittedDefaultAwardLevelId = submittedAwardLevelId <$> maybeSubmittedPayRateSelection
                        let maybeSubmittedImportedXeroPayItemId = submittedImportedXeroPayItemId <$> maybeSubmittedPayRateSelection
                        staff
                            |> buildStaffFromSurfaceSubmission savesHourlyPay maybeSubmittedDefaultAwardLevelId maybeSubmittedImportedXeroPayItemId submitted
                            |> ifValid \case
                                Left invalidStaff -> renderProfileResponse invalidStaff selectedShiftPreferences
                                Right validStaff ->
                                    if canManageProfileStaff
                                        then case (maybeExistingStaff, maybeSelectedRosterGroupIds, maybeSubmittedDefaultAwardLevelId, maybeSubmittedImportedXeroPayItemId) of
                                            (Just originalStaff, Just selectedRosterGroupIds, Just _, Just _) -> do
                                                updateStaffMember originalStaff validStaff salaryChange selectedRosterGroupIds Nothing Nothing >>= \case
                                                    Nothing -> do
                                                        setErrorMessage "This staff member is no longer active."
                                                        renderProfileResponse originalStaff selectedShiftPreferences
                                                    Just mutationResult -> do
                                                        let updatedStaff = mutationResult.liveMutationValue
                                                        if isHtmxRequest
                                                            then respondWithProfileActorInvalidation updatedStaff mutationResult "Profile updated"
                                                            else do
                                                                setSuccessMessage "Profile updated"
                                                                redirectTo EditProfileAction
                                            _ -> renderProfileResponse validStaff selectedShiftPreferences
                                        else finishCurrentUserUpdate "profile" validStaff "Profile updated"

respondWithProfileActorInvalidation :: (?context :: ControllerContext, ?request :: Request, ?respond :: Respond) => Staff -> LiveMutationResult value -> Text -> IO ResponseReceived
respondWithProfileActorInvalidation staff mutationResult successMessage = do
    setHeader (fromString (cs frontendSurfaceFormSavedHeader), "true")
    let scope = ProfileScopeValue (unpackId currentVenueId) (unpackId staff.id)
    setHeader ("HX-Reswap", "none")
    setActorLiveResourcesRefresh (profileSurfaceScope scope) mutationResult.liveMutationTouchedResources (profileCandidateMountedFragments scope)
    respondHtml (renderToastOob ToastBottomCenter (successToast successMessage))

buildNewCurrentUserStaff :: (?context :: ControllerContext) => User -> Staff
buildNewCurrentUserStaff user =
    newRecord @Staff
        |> set #venueId (unpackId currentVenueId)
        |> set #userId (Just (unpackId (get #id user)))

fetchProfileStaffManagementFields :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Maybe Staff -> Maybe [Id RosterGroup] -> IO (Maybe StaffManagementFieldData)
fetchProfileStaffManagementFields Nothing _ = pure Nothing
fetchProfileStaffManagementFields (Just staff) maybeSubmittedRosterGroupIds
    | not (hasRole VenueAdmin) = pure Nothing
    | otherwise = do
        rosterGroups <- fetchCurrentVenueRosterGroups
        awardLevels <- fetchAwardLevelsForStaffForm
        awardLevelBaseRates <- fetchAwardLevelBaseRatesForStaffForm
        importedPayItems <- fetchActiveImportedXeroPayItems
        salaryForm <- fetchStaffSalaryForm staff
        selectedRosterGroupIds <- maybe (fetchStaffRosterGroupIds staff) pure maybeSubmittedRosterGroupIds
        pure $
            Just
                StaffManagementFieldData
                    { managementStaff = staff
                    , managementRosterGroups = rosterGroups
                    , managementAwardLevels = awardLevels
                    , managementAwardLevelBaseRates = awardLevelBaseRates
                    , managementImportedPayItems = importedPayItems
                    , managementSalaryForm = Just salaryForm
                    , managementSelectedRosterGroupIds = selectedRosterGroupIds
                    , managementVenueMembership = Nothing
                    , managementAnchorDate = Nothing
                    , managementRosterGroupId = Nothing
                    }

profilePreferenceViewData :: (?context :: ControllerContext, ?modelContext :: ModelContext) => Maybe Staff -> IO ([PreferenceWeekday], [ShiftPreferenceSelection])
profilePreferenceViewData maybeStaff = do
    venueConfig <- fetchVenueConfig
    let preferenceWeekdays = allPreferenceWeekdays venueConfig
    selectedShiftPreferences <-
        case maybeStaff of
            Nothing    -> pure []
            Just staff -> fetchStaffShiftPreferenceSelections staff
    pure (preferenceWeekdays, selectedShiftPreferences)

profilePreferenceViewDataWithSubmitted :: (?context :: ControllerContext, ?modelContext :: ModelContext, ?request :: Request) => Maybe Staff -> [Text] -> IO ([PreferenceWeekday], [ShiftPreferenceSelection])
profilePreferenceViewDataWithSubmitted _maybeStaff submittedShiftPreferenceKeys = do
    venueConfig <- fetchVenueConfig
    let preferenceWeekdays = allPreferenceWeekdays venueConfig
    let selectedShiftPreferences =
            case parseShiftPreferenceSelections preferenceWeekdays submittedShiftPreferenceKeys of
                Right selections -> selections
                Left _           -> []
    pure (preferenceWeekdays, selectedShiftPreferences)

normalizeProfileOpenSection :: (?context :: ControllerContext) => Text -> Text
normalizeProfileOpenSection section
    | section `elem` ["security", "calendar"] && currentUserIsImpersonating = "profile"
    | section `elem` ["profile", "preferences", "security", "calendar", "leave"] = section
    | otherwise = ""

-- | 'Nothing' hides the section: support staff must not see or change whether
-- someone has connected a personal calendar.
fetchProfileCalendarState :: (?context :: ControllerContext, ?modelContext :: ModelContext) => IO (Maybe CalendarConnectionState)
fetchProfileCalendarState
    | currentUserIsImpersonating = pure Nothing
    | otherwise = fetchCalendarConnectionState GoogleCalendar effectiveCurrentUser.id
