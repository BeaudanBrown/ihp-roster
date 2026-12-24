{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.Surface.Profile
    ( ProfileDetailsSection
    , ProfileLeaveSection
    , ProfilePreferencesSection
    , ProfileSecuritySection
    , StaffLeaveRequests
    , StaffPreferences
    , StaffProfile
    , ProfileScope
    , ProfileSurface
    , StaffDetailsSection
    , StaffPayWarningSection
    , StaffLeaveSection
    , StaffVisibleUnavailabilityBlackouts
    , StaffPreferencesSection
    , StaffScope
    , StaffSurface
    , UpdateProfileDetails
    , UpdateProfileShiftPreferences
    , UpdateStaffProfile
    , UpdateStaffShiftPreferences
    , CreateStaffLeaveRequest
    , OpenStaffLeaveDeleteConfirmation
    , DeleteStaffLeaveRequest
    , StaffId
    , VenueId
    , FirstNameField
    , LastNameField
    , PreferredNameField
    , PhoneField
    , IdealShiftsPerWeekField
    , EmergencyContactNameField
    , EmergencyContactPhoneField
    , SectionField
    , RosterGroupIdField
    , VenueRoleField
    , EmploymentBasisField
    , PayRateSelectionField
    , AnnualSalaryField
    , SalaryStartDateField
    , RosterGroupIdsField
    , ShiftPreferenceKeysField
    , StartDate
    , EndDate
    , Notes
    , StaffProfileFields
    , StaffShiftPreferenceFields
    , StaffProfileSectionValue (..)
    , LeaveStaffOriginValue (..)
    , OriginField
    ) where

import Application.Helper.FrontendContract.Surface.DSL hiding (Enum)
import Application.PayRateSelection (StaffEmploymentSelection,
                                     StaffPayRateSelection)
import qualified Application.Helper.FrontendContract.Surface.SelfServiceLeave as SelfServiceLeave
import Generated.Types (VenueRoleEnum)
import IHP.ModelSupport (InputValue (..))
import IHP.Prelude

data StaffProfileSectionValue
    = StaffProfileDetailsSection
    | StaffProfilePreferencesSection
    deriving (Eq, Show, Enum, Bounded)

instance InputValue StaffProfileSectionValue where
    inputValue StaffProfileDetailsSection     = "profile"
    inputValue StaffProfilePreferencesSection = "preferences"

-- | Where a manager-created unavailable period was submitted from. It selects
-- which authoritative fragments the response refreshes and which dialog a
-- validation failure or venue-limit confirmation returns to.
data LeaveStaffOriginValue
    = LeaveStaffOriginPage
    | LeaveStaffOriginStaffEdit
    deriving (Eq, Show, Enum, Bounded)

instance InputValue LeaveStaffOriginValue where
    inputValue LeaveStaffOriginPage      = "page"
    inputValue LeaveStaffOriginStaffEdit = "staff-edit"

data Profile
data Staff

data ProfileScope
data StaffScope
data VenueId
data StaffId

data ProfileDetailsSection
data ProfilePreferencesSection
data StaffDetailsSection
data StaffPayWarningSection
data StaffProfilePayWarning
data StaffPreferencesSection
data StaffLeaveSection
data StaffVisibleUnavailabilityBlackouts
data ProfileDetails
data ProfilePreferences
data ProfileSecurity
data ProfileLeave
data StaffProfileDetails
data StaffProfilePreferences
data StaffProfileLeave
data ProfileSecuritySection
data ProfileLeaveSection

data StaffProfile
data StaffPreferences
type StaffLeaveRequests = SelfServiceLeave.StaffLeaveRequests

data UpdateProfileDetails
data UpdateProfileShiftPreferences
data UpdateStaffProfile
data UpdateStaffShiftPreferences
data CreateStaffLeaveRequest
data OpenStaffLeaveDeleteConfirmation
data DeleteStaffLeaveRequest

data FirstNameField
data LastNameField
data PreferredNameField
data PhoneField
data IdealShiftsPerWeekField
data EmergencyContactNameField
data EmergencyContactPhoneField
data SectionField
data RosterGroupIdField
data VenueRoleField
data EmploymentBasisField
data PayRateSelectionField
data AnnualSalaryField
data SalaryStartDateField
data RosterGroupIdsField
data ShiftPreferenceKeysField
data StaffProfileSectionHtmxAttrs

data StaffLeaveRequestFormFragment
data StartDate
data EndDate
data Notes
data OriginField
data OuterHTML

type StaffProfileResource = Resource StaffProfile '[ Field StaffId 'WireUUID ]
type StaffPreferencesResource = Resource StaffPreferences '[ Field StaffId 'WireUUID ]
type StaffLeaveRequestsResource = SelfServiceLeave.StaffLeaveRequestsResource

type StaffProfileFields =
    '[ Field FirstNameField 'WireText
     , Field LastNameField 'WireText
     , Field PreferredNameField 'WireText
     , Field PhoneField 'WireText
     , Field IdealShiftsPerWeekField 'WireInt
     , Field EmergencyContactNameField 'WireText
     , Field EmergencyContactPhoneField 'WireText
     , Field SectionField ('WireClosed StaffProfileSectionValue)
     , OptionalField VenueRoleField ('WireClosed VenueRoleEnum)
     , OptionalField EmploymentBasisField ('WireDomain StaffEmploymentSelection)
     , OptionalField PayRateSelectionField ('WireDomain StaffPayRateSelection)
     , OptionalField AnnualSalaryField 'WireText
     , OptionalField SalaryStartDateField 'WireText
     , OptionalField RosterGroupIdsField ('WireList 'WireUUID)
     ]

type StaffShiftPreferenceFields =
    '[ Field SectionField ('WireClosed StaffProfileSectionValue)
     , OptionalField ShiftPreferenceKeysField ('WireList 'WireText)
     ]

type StaffProfileSubmitOptions =
    '[ 'HtmxMethod 'HtmxPost
     , 'HtmxPushUrl 'HtmxPushUrlFalse
     , 'CustomHtmx StaffProfileSectionHtmxAttrs "profile and staff forms provide their concrete section target and swap modifier at the route boundary"
     ]

type StaffShiftPreferenceSubmitOptions =
    '[ 'HtmxMethod 'HtmxPost
     , 'HtmxTrigger 'HtmxChange
     , 'HtmxSync ('HtmxSyncOn 'HtmxThis 'HtmxSyncQueueLast)
     , 'HtmxPushUrl 'HtmxPushUrlFalse
     , 'CustomHtmx StaffProfileSectionHtmxAttrs "profile and staff forms provide their concrete section target and swap modifier at the route boundary"
     ]

type ProfileSurface =
    Surface Profile
        '[ Scope ProfileScope
            '[ Field VenueId 'WireUUID
             , Field StaffId 'WireUUID
             ]
            '[ 'Authorize 'CurrentVenueStaff '[ VenueId, StaffId ] ]
         , Fragment ProfileDetailsSection
            '[]
            '[ 'MountTarget ProfileDetails '[]
             , 'Eager
             , 'Live
             , 'DependsOn StaffProfileResource '[ 'FromScope StaffId ]
             ]
         , Fragment ProfilePreferencesSection '[] '[ 'MountTarget ProfilePreferences '[], 'Eager, 'Live, 'DependsOn StaffPreferencesResource '[ 'FromScope StaffId ] ]
         , Action UpdateProfileDetails StaffProfileFields StaffProfileSubmitOptions
         , Action UpdateProfileShiftPreferences StaffShiftPreferenceFields StaffShiftPreferenceSubmitOptions
         , Fragment ProfileSecuritySection '[] '[ 'MountTarget ProfileSecurity '[], 'Eager, 'Live, 'ResyncOnly ]
         , Fragment ProfileLeaveSection
            '[]
            '[ 'MountTarget ProfileLeave '[]
             , 'Eager
             , 'Live
             , 'ResyncOnly
             , ContainsSurface SelfServiceLeave.SelfServiceLeave
             ]
         ]

type StaffSurface =
    Surface Staff
        '[ Scope StaffScope
            '[ Field VenueId 'WireUUID
             , Field StaffId 'WireUUID
             ]
            '[ 'Authorize 'CurrentVenueManager '[ VenueId ] ]
         , Fragment StaffDetailsSection
            '[]
            '[ 'MountTarget StaffProfileDetails '[]
             , 'Eager
             , 'Live
             , 'DependsOn StaffProfileResource '[ 'FromScope StaffId ]
             ]
         , Fragment StaffPayWarningSection '[] '[ 'MountTarget StaffProfilePayWarning '[], 'Eager, 'Live, 'DependsOn StaffProfileResource '[ 'FromScope StaffId ] ]
         , Fragment StaffPreferencesSection '[] '[ 'MountTarget StaffProfilePreferences '[], 'Eager, 'Live, 'DependsOn StaffPreferencesResource '[ 'FromScope StaffId ] ]
         , Fragment StaffVisibleUnavailabilityBlackouts
            '[]
            '[ 'MountTarget StaffVisibleUnavailabilityBlackouts '[]
             , 'Eager
             , 'Live
             , 'DependsOn SelfServiceLeave.UnavailabilityBlackoutsResource '[ 'FromScope VenueId ]
             ]
         , Fragment StaffLeaveSection '[] '[ 'MountTarget StaffProfileLeave '[], 'Eager, 'Live, 'DependsOn StaffLeaveRequestsResource '[ 'FromScope StaffId ] ]
         , Action UpdateStaffProfile StaffProfileFields StaffProfileSubmitOptions
         , Action UpdateStaffShiftPreferences StaffShiftPreferenceFields StaffShiftPreferenceSubmitOptions
         , Action CreateStaffLeaveRequest
            '[ Field StaffId 'WireUUID
             , Field StartDate 'WireDay
             , Field EndDate 'WireDay
             , Field Notes 'WireText
             , Field OriginField ('WireClosed LeaveStaffOriginValue)
             ]
            '[ 'HtmxMethod 'HtmxPost
             , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Staff DOM token")
             , 'HtmxSwap 'HtmxNoSwap
             , 'HtmxPushUrl 'HtmxPushUrlFalse
             ]
         , Action OpenStaffLeaveDeleteConfirmation
            '[]
            '[ 'HtmxMethod 'HtmxGet
             , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Staff DOM token")
             , 'HtmxSwap 'HtmxInnerHTML
             , 'HtmxPushUrl 'HtmxPushUrlFalse
             ]
         , Action DeleteStaffLeaveRequest
            '[]
            '[ 'HtmxMethod 'HtmxDelete
             , 'HtmxTarget ('HtmxRawSelector "#dialog-overlay-mount" "the generated global Overlay dialog lane is not a Staff DOM token")
             , 'HtmxSwap 'HtmxNoSwap
             , 'HtmxPushUrl 'HtmxPushUrlFalse
             ]
         , DomToken StaffLeaveRequestFormFragment
         ]
