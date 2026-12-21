{-# LANGUAGE LambdaCase #-}

module Application.Helper.View.PageHelp
    ( PageHelpAudience (..)
    , PageHelpContext (..)
    , PageHelpItem (..)
    , PageHelpSection (..)
    , PageHelpTopic (..)
    , PageHelpTopicId (..)
    , allPageHelpTopicIds
    , defaultPageHelpContext
    , filterPageHelpTopic
    , lookupPageHelpTopic
    , renderPageHelpBody
    ) where

import IHP.ViewPrelude

newtype PageHelpTopicId = PageHelpTopicId { pageHelpTopicIdToText :: Text }
    deriving (Eq, Ord, Show)

data PageHelpAudience
    = HelpEveryone
    | HelpStaffOnly
    | HelpManagerPlus
    | HelpAdminPlus
    | HelpOwnerPlus
    | HelpOwnerOnly
    | HelpSupportOnly
    | HelpUnimpersonatedOnly
    | HelpFounderOnly
    deriving (Bounded, Enum, Eq, Show)

data PageHelpContext = PageHelpContext
    { pageHelpCanManage       :: !Bool
    , pageHelpCanAdmin        :: !Bool
    , pageHelpCanOwn          :: !Bool
    , pageHelpIsSupport       :: !Bool
    , pageHelpIsImpersonating :: !Bool
    , pageHelpIsFounder       :: !Bool
    }
    deriving (Eq, Show)

defaultPageHelpContext :: PageHelpContext
defaultPageHelpContext = PageHelpContext False False False False False False

data PageHelpExampleButton = PageHelpExampleButton
    { pageHelpExampleButtonClass     :: !Text
    , pageHelpExampleButtonIconClass :: !(Maybe Text)
    , pageHelpExampleButtonLabel     :: !Text
    }
    deriving (Eq, Show)

data PageHelpItem = PageHelpItem
    { pageHelpItemAudience      :: !PageHelpAudience
    , pageHelpItemIconClass     :: !(Maybe Text)
    , pageHelpItemIconLabel     :: !(Maybe Text)
    , pageHelpItemTitle         :: !Text
    , pageHelpItemBody          :: !Text
    , pageHelpItemExampleButton :: !(Maybe PageHelpExampleButton)
    }
    deriving (Eq, Show)

data PageHelpSection = PageHelpSection
    { pageHelpSectionAudience :: !PageHelpAudience
    , pageHelpSectionTitle    :: !Text
    , pageHelpSectionItems    :: ![PageHelpItem]
    }
    deriving (Eq, Show)

data PageHelpTopic = PageHelpTopic
    { pageHelpTopicId       :: !PageHelpTopicId
    , pageHelpTopicTitle    :: !Text
    , pageHelpTopicSections :: ![PageHelpSection]
    }
    deriving (Eq, Show)

allPageHelpTopicIds :: [PageHelpTopicId]
allPageHelpTopicIds = map pageHelpTopicId pageHelpTopics

lookupPageHelpTopic :: PageHelpTopicId -> Maybe PageHelpTopic
lookupPageHelpTopic topicId = find ((== topicId) . pageHelpTopicId) pageHelpTopics

filterPageHelpTopic :: PageHelpContext -> PageHelpTopic -> PageHelpTopic
filterPageHelpTopic context topic =
    topic
        { pageHelpTopicSections =
            (founderSupportHelpSection : topic.pageHelpTopicSections)
                |> mapMaybe (filterSection context)
        }

filterSection :: PageHelpContext -> PageHelpSection -> Maybe PageHelpSection
filterSection context section
    | not (audienceVisible context section.pageHelpSectionAudience) = Nothing
    | null visibleItems = Nothing
    | otherwise = Just section { pageHelpSectionItems = visibleItems }
  where
    visibleItems = filter (audienceVisible context . pageHelpItemAudience) section.pageHelpSectionItems

audienceVisible :: PageHelpContext -> PageHelpAudience -> Bool
audienceVisible context = \case
    HelpEveryone    -> True
    HelpStaffOnly   -> not context.pageHelpCanManage && not context.pageHelpCanAdmin && not context.pageHelpCanOwn && not context.pageHelpIsSupport
    HelpManagerPlus -> context.pageHelpCanManage || context.pageHelpCanAdmin || context.pageHelpCanOwn || context.pageHelpIsSupport
    HelpAdminPlus   -> context.pageHelpCanAdmin || context.pageHelpCanOwn || context.pageHelpIsSupport
    HelpOwnerPlus   -> context.pageHelpCanOwn || context.pageHelpIsSupport
    HelpOwnerOnly          -> context.pageHelpCanOwn && not context.pageHelpIsSupport
    HelpSupportOnly        -> context.pageHelpIsSupport
    HelpUnimpersonatedOnly -> not context.pageHelpIsImpersonating
    HelpFounderOnly        -> context.pageHelpIsFounder

renderPageHelpBody :: PageHelpTopic -> Html
renderPageHelpBody topic = [hsx|
    <div class="app-page-help">
        {if null topic.pageHelpTopicSections then renderEmptyHelp else forEach topic.pageHelpTopicSections renderPageHelpSection}
    </div>
|]

renderEmptyHelp :: Html
renderEmptyHelp = [hsx|
    <p class="text-muted mb-0">No help is available for your current access level.</p>
|]

renderPageHelpSection :: PageHelpSection -> Html
renderPageHelpSection section = [hsx|
    <section class="app-page-help-section">
        <h6 class="app-page-help-section-title">{section.pageHelpSectionTitle}</h6>
        <div class="app-page-help-grid">
            {forEach section.pageHelpSectionItems renderPageHelpItem}
        </div>
    </section>
|]

renderPageHelpItem :: PageHelpItem -> Html
renderPageHelpItem item = [hsx|
    <article class="app-page-help-card">
        <div class="app-page-help-card-heading">
            {renderPageHelpItemIcon item}
            <h6 class="app-page-help-card-title">{item.pageHelpItemTitle}</h6>
        </div>
        <p class="app-page-help-card-body">{item.pageHelpItemBody}</p>
        {forEach item.pageHelpItemExampleButton renderPageHelpExampleButton}
    </article>
|]

renderPageHelpItemIcon :: PageHelpItem -> Html
renderPageHelpItemIcon PageHelpItem { pageHelpItemIconClass = Just iconClass, pageHelpItemIconLabel = Just iconLabel } = [hsx|
    <span class="app-page-help-card-icon" title={iconLabel} aria-label={iconLabel}>
        <i class={"bi " <> iconClass} aria-hidden="true"></i>
    </span>
|]
renderPageHelpItemIcon _ = mempty

renderPageHelpExampleButton :: PageHelpExampleButton -> Html
renderPageHelpExampleButton PageHelpExampleButton { pageHelpExampleButtonClass, pageHelpExampleButtonIconClass, pageHelpExampleButtonLabel } = [hsx|
    <div class="app-page-help-example">
        <button type="button" class={pageHelpExampleButtonClass <> " app-page-help-example-button"} disabled>
            {forEach pageHelpExampleButtonIconClass renderPageHelpExampleButtonIcon}
            <span>{pageHelpExampleButtonLabel}</span>
        </button>
    </div>
|]

renderPageHelpExampleButtonIcon :: Text -> Html
renderPageHelpExampleButtonIcon iconClass = [hsx|<i class={"bi " <> iconClass} aria-hidden="true"></i>|]

founderSupportHelpSection :: PageHelpSection
founderSupportHelpSection =
    section HelpFounderOnly "Founder support"
        [ iconItem HelpFounderOnly "bi-person-badge" "Effective access" "Viewing as a venue user" "Selecting a venue user in View as applies access from that user, including profile, Staff identity, and private preferences. Audit history still records the authenticated founder."
        , iconItem HelpFounderOnly "bi-box-arrow-left" "Exit" "Return to Super admin" "Choose Super admin from View as to exit immediately. Changing support venue also exits before opening the new venue."
        , iconItem HelpFounderOnly "bi-shield-lock" "Account security" "Exit before security changes" "Account security changes are blocked while viewing as a venue user, including passkeys, recovery, verification, and session replacement."
        ]

pageHelpTopics :: [PageHelpTopic]
pageHelpTopics =
    [ topic "roster" "Roster"
        [ section HelpEveryone "Viewing"
            [ iconItem HelpEveryone "bi-chevron-left" "Week controls" "View the right roster" "Use the arrow controls to change dates. Use the roster group selector to switch teams or areas."
            , iconItem HelpEveryone "bi-sliders" "Side panel tabs" "Choose a section" "On smaller screens, tap Roster tools at the bottom to open the shelf beneath navigation; tap its top bar again to close it. Select a section's icon to open it. The selected tab expands to show its name; the other tabs keep their icons."
            , iconItem HelpEveryone "bi-arrows-fullscreen" "Fit whole week" "See all seven day rows" "Open Settings, then turn on Fit whole week under Display to see the entire roster. It is available for the day-row layout and follows you across devices; each device keeps its own week and viewing position."
            , iconItem HelpEveryone "bi-eye" "Own-shift highlight" "Find your Published shifts" "Published rosters highlight your own assigned shifts by default. Turn this off in Settings if preferred. A manager hovering or pinning another staff member temporarily takes precedence; leaving or unpinning restores your own highlight. Draft rosters do not apply a default highlight."
            , iconItem HelpManagerPlus "bi-sticky" "Day notes" "Leave a private note on a day" "Click the note icon beside a day name to add or edit a note of up to 1000 characters. Hover or focus the icon to preview it. Notes are visible to managers only, are not copied to other weeks or templates, and can be edited even after the roster is Published. Saving an empty note deletes it."
            , iconItem HelpManagerPlus "bi-person-workspace" "Manager mode" "Switch between planning and self-service" "Use the switch at the top of Settings. Off keeps Published rosters and the Staff list visible, hides Draft detail and planning controls, and blocks roster management actions while keeping your own Timesheet and unavailability tools. The same saved mode applies on Timesheets."
            ]
        , section HelpManagerPlus "Planning"
            [ iconItem HelpManagerPlus "bi-plus-lg" "Add shift" "Create or edit shifts" "In a draft roster, click an empty cell to add a shift or click a shift to edit it. Choose Open shift when nobody is assigned yet. Staff and shift types need valid pay configuration before a staffed shift can be saved, moved, copied, or published."
            , iconItem HelpManagerPlus "bi-person-plus" "Open shift" "Fill an Open Published shift" "Open shifts can be Published. On a Published roster, click an OPEN shift and choose an eligible staff member; its day, time, column, and role stay locked. Filled Published shifts become normal read-only shifts."
            , iconItem HelpManagerPlus "bi-keyboard" "Keyboard entry" "Complete shift dialogs quickly" "Start is focused first. Use Tab through fields, either arrow-key pair to change time by 15 minutes, or type a 24-hour whole hour. Enter saves and Escape cancels."
            , iconItem HelpManagerPlus "bi-clock-history" "Clock change" "Choose a repeated time" "When an autumn clock time occurs twice, choose First for daylight time or Second for standard time. Times skipped by the spring clock change cannot be saved."
            , iconItem HelpManagerPlus "bi-shield-check" "Shift limits" "Keep supported shifts within Award limits" "Part-time shifts must project from 3 to 11.5 working hours and casual shifts up to 12. Bepis uses elapsed Melbourne time and deducts the planned unpaid meal break when it applies."
            , buttonItem HelpManagerPlus "bi-broadcast" "Published switch" "Publish or return to Draft" "Publish when the roster is ready for staff and all assigned pay configuration warnings are resolved. Return it to Draft to remove its shifts from Timesheet prefill choosers." "btn btn-outline-success" Nothing "Published"
            , buttonItem HelpManagerPlus "bi-envelope" "Email roster" "Email the Published roster" "Open Settings, then Share roster. Confirm the venue, roster group, week, recipient count, skipped count, and latest attempt before queueing delivery. Each person receives only their shifts plus every Open shift from that snapshot. Queued mail still sends if the roster returns to draft. Email roster is unavailable for draft rosters, when nobody is eligible, or while delivery is still in progress." "btn btn-outline-primary" (Just "bi-envelope") "Email roster"
            , buttonItem HelpManagerPlus "bi-fullscreen" "Side panel" "Expand the roster workspace" "On desktop, use the SidePanel button at the top right to hide the Staff/Settings panel temporarily. Use it again or press Escape while working in the expanded roster to restore the panel. On smaller screens, tap Roster tools to open or close the full-height tools shelf. Pinning a staff eye highlight closes the shelf to reveal the roster." "btn btn-outline-secondary" (Just "bi-fullscreen") ""
            , iconItem HelpManagerPlus "bi-arrows-move" "Drag" "Move or copy shifts" "Drag a shift to a green-highlighted target to move it. Hold Ctrl, Option, or Alt while dragging to copy it."
            , iconItem HelpManagerPlus "bi-clock" "Timeline drag" "Keep exact shift duration" "Timeline moves resolve the target start, then derive the end from the shift's exact elapsed duration, including seconds. A repeated target start asks for First or Second; dropping back on the same lane, day, and start time leaves the shift unchanged."
            , iconItem HelpManagerPlus "bi-person-plus" "Staff drag" "Assign staff from the list" "Drag a staff member to a green-highlighted empty slot to create a shift, or onto an existing shift to assign them. Staff showing a pay configuration warning remain editable in the list, but assignments are blocked with an error until their pay setup is corrected."
            , buttonItem HelpManagerPlus "bi-sliders" "Settings tab" "Change the venue roster layout" "Open Settings in the staff panel, then choose the layout used by everyone at this venue." "btn btn-outline-secondary" (Just "bi-sliders") ""
            , buttonItem HelpManagerPlus "bi-sliders" "Settings tab" "Show warnings or wage estimates" "Open Settings in the staff panel, then use the Display controls. Choose Hidden, Total only, or Daily + total under `Expected pay` (personal) or `Expected wages` (management). Total only keeps the weekly estimate and calculation warnings without daily amounts; Daily + total shows both. Personal day totals say `Expected pay`; Manager-mode day totals say `Wages`. Estimates stay within the selected roster group and use the same calculation as draft Timesheets. Roster-only shifts are omitted; calculation errors for Timesheet-producing shifts appear beside the week total. Source-maintenance warnings are visible only to platform super admins. Staff eye controls highlight shifts only and never change pay totals." "btn btn-outline-secondary" (Just "bi-sliders") ""
            , buttonItem HelpManagerPlus "bi-sliders" "Settings tab" "Prepare a draft faster" "Open Settings in the staff panel for sort and copy actions." "btn btn-outline-secondary" (Just "bi-sliders") ""
            , buttonItem HelpManagerPlus "bi-calendar-week" "Templates tab" "Reuse a complete roster window" "Open Templates to save the viewed seven-day roster as a shared Week snapshot, apply a saved snapshot to a complete viewed window, or delete one. Saving keeps weekday structure, shifts, and Staff/Open assignments but not Draft or Published status. Applying replaces the full viewed window and leaves every day Draft. If any day is Published, confirmation explicitly warns that applying will unpublish the entire week." "btn btn-outline-secondary" (Just "bi-calendar-week") "Templates"
            , iconItem HelpAdminPlus "bi-person-x" "Remove staff" "Remove someone from venue operations" "Open a non-owner staff profile and use Remove staff member. Bepis keeps past rosters, Timesheets, and payroll history, while removing current/future assignments and pending unavailability. You cannot remove yourself or a venue owner."
            ]
        , section HelpStaffOnly "Staff"
            [ iconItem HelpStaffOnly "bi-chevron-left" "Week controls" "Check your roster" "Use the arrow controls to find the week you need, then review your listed shifts."
            , iconItem HelpStaffOnly "bi-person-plus" "OPEN shifts" "Recognize unfilled shifts" "OPEN means the Published shift has not been assigned yet. It is visible to everyone on the roster but does not belong to you unless a roster editor assigns it to you."
            , iconItem HelpStaffOnly "bi-lightning" "Quick tools" "Record work or unavailability" "Use Quick tools for today's Timesheet entry and unavailable time. Use Settings > Display to control your own-shift highlight and choose Hidden, Total only, or Daily + total under Expected pay for your own shifts."
            , iconItem HelpStaffOnly "bi-calendar-x" "Missing shifts" "Find missing shifts" "If a future roster is not ready yet, it may not show all shifts. Check again later or ask a manager."
            , iconItem HelpStaffOnly "bi-chat-left-text" "Ask manager" "Ask for changes" "Contact a manager if something looks wrong or you need a roster change."
            ]
        ]
    , topic "profile" "Profile"
        [ section HelpEveryone "Profile tasks"
            [ iconItem HelpEveryone "bi-pencil" "Edit" "Keep your details current" "Use edit fields to update contact and emergency contact details when they change."
            , iconItem HelpEveryone "bi-calendar-heart" "Availability" "Set availability and preferences" "Use the availability and preference sections to tell managers when you prefer to work."
            , iconItem HelpUnimpersonatedOnly "bi-shield-lock" "Security" "Manage account security" "Use passkey and recovery options to keep access secure."
            , iconItem HelpEveryone "bi-upload" "Upload" "Upload required documents" "Use document upload controls for items such as RSA evidence when they are shown."
            ]
        , section HelpManagerPlus "Manager tasks"
            [ iconItem HelpManagerPlus "bi-pencil-square" "Edit staff" "Update staff details" "Use staff edit controls to change profile details and role-visible settings where permitted."
            ]
        ]
    , topic "timesheets" "Timesheets"
        [ section HelpEveryone "Timesheet tasks"
            [ iconItem HelpEveryone "bi-chevron-left" "Week controls" "Choose the right Operational window" "Use the arrow controls before adding or reviewing entries. Each card stays on its explicit Operational day, including after-midnight work. Select This week to return to the venue's current window."
            , buttonItem HelpEveryone "bi-calendar-check" "Roster-prefill chooser" "Use a Published roster shift" "Click a day's + bar to choose an eligible Published roster shift or a blank Timesheet. Roster cards use the standard Timesheet shape and open a form for review before saving." "btn btn-sm btn-outline-success" Nothing "Use this shift"
            , iconItem HelpEveryone "bi-people" "Authorized choices" "See the complete safe set" "Your shifts appear first. In Manager mode, authorized shifts for other Staff appear separately. Staff, shift-type, and roster-group filters never hide choices in this chooser."
            , buttonItem HelpEveryone "bi-plus-lg" "Day add control" "Choose a source before editing" "Click the + bar to open the chooser. A sole blank choice opens directly; even one roster shift keeps the chooser visible so source linkage stays explicit. If no eligible Staff can create Timesheets, a toast explains why creation is unavailable." "timesheet-day-add-bar" Nothing "+ Mon 1 Jan"
            , buttonItem HelpEveryone "bi-fullscreen" "Side panel" "Expand the Timesheets workspace" "On desktop, use the SidePanel button at the top right to hide the panel temporarily. Use it again or press Escape while working in the expanded main card to restore the panel. On smaller screens, tap Timesheet tools at the bottom to open the tools shelf; tap its top bar or press Escape to close it." "btn btn-outline-secondary" (Just "bi-fullscreen") ""
            , iconItem HelpEveryone "bi-sliders" "Settings panel" "Choose what appears" "Use the Settings side panel to choose Show approved and your estimated-pay display mode. Pay starts Hidden; choose Filtered timesheets, All timesheets in the week, or both. These choices are saved to your account and remain active after navigation or reload."
            , iconItem HelpManagerPlus "bi-person-workspace" "Manager mode" "Work on only your own time" "Use the switch at the top of Settings. Off clears staff and roster-group filters, shows only your own entries and eligible roster-prefill choices, and removes reassignment, manager notes, and approval actions. The same saved mode applies on Roster; turn it on again to start from All staff and All roster groups."
            , iconItem HelpEveryone "bi-cash-coin" "Estimated gross wage" "Review filtered shift estimates" "The week header and each day can show filtered Timesheets, all authorized Timesheets in that period, or both. Roster-prefill choices never contribute. Filtered totals follow Staff, shift-type, roster-group, and Show approved filters; all totals ignore those presentation filters. Unavailable calculations are excluded and reported beside the partial amount."
            , iconItem HelpEveryone "bi-funnel" "Filters" "Choose a subset of timesheets" "Open Filters in the right-hand Settings panel, expand an accordion section, and tick one or more options, then Apply. Nothing selected means All. Staff and roster groups are available in Manager mode. Choices include active items and historical items used that week; historical selections disappear silently when absent from another week. Clear within a section is staged until Apply; Clear filters in Settings applies immediately. Closing the modal discards unapplied changes."
            , iconItem HelpEveryone "bi-pencil" "Edit entry" "Edit an existing entry" "Click the entry card itself to fix times, notes, or break details before approval. The form has no separate origin banner; roster-derived entries still keep their Operational date and roster link, and only managers can reassign staff."
            , iconItem HelpEveryone "bi-cup-hot" "Breaks" "Record breaks correctly" "Add break details when a break was taken, including break start and end where required."
            , iconItem HelpEveryone "bi-keyboard" "Keyboard entry" "Complete entry dialogs quickly" "Shift Start is focused first. Use Tab through fields, either arrow-key pair to change time by 15 minutes, or type a 24-hour whole hour. Enter saves outside notes and Escape cancels. Untouched blank forms close silently; changed values require confirmation. A form opened from a roster shift always confirms dismissal because choosing a shift has not saved a timesheet."
            , iconItem HelpEveryone "bi-clock-history" "Clock change" "Choose a repeated time" "Within a selected Operational day, clocks from midnight through 05:59 are on the following calendar date. When an autumn clock time occurs twice, choose First for daylight time or Second for standard time. Times skipped by the spring clock change cannot be saved."
            , iconItem HelpEveryone "bi-chat-left-text" "Manager help" "Fix an approved entry" "If an approved entry needs changes, ask a manager to reopen or correct it."
            ]
        , section HelpManagerPlus "Review tasks"
            [ iconItem HelpManagerPlus "bi-people" "Staff side panel" "Review and locate staff entries" "The Staff panel always lists every active Timesheet-eligible staff member with total entries and approved entries in parentheses. Shift-type and roster-group filters narrow those counts; Staff and Show approved do not. Transient roster-prefill candidates remain excluded. Hover or focus a row to highlight matching cards, or use the eye to pin the highlight. Highlighting never filters the week; use Filters in Settings to narrow the current URL by staff, shift types, or roster groups. Turn Manager mode off instead of using a personal filter when you want worker-equivalent self-service. Historical ungrouped entries appear only under All roster groups."
            , buttonItem HelpManagerPlus "bi-check-lg" "Approve" "Approve staff entries" "Use the green Approve button on an existing unapproved entry. Approval stops without creating or changing the entry when its pay calculation or authoritative wage sources are not ready." "btn btn-sm btn-outline-success timesheet-approval-toggle" Nothing "Approve"
            , iconItem HelpManagerPlus "bi-people" "Staff assignment" "Correct roster-derived staff" "Open a created roster-derived entry and choose another active staff member when the worked shift needs reassignment. Its Operational date and roster source remain fixed."
            , buttonItem HelpManagerPlus "bi-arrow-counterclockwise" "Unapprove" "Correct approved entries" "Click the green Approved button to unapprove an entry before editing it, then approve it again after correction." "btn btn-sm btn-success timesheet-approval-toggle" Nothing "Approved"
            ]
        ]
    , topic "leave" "Unavailability"
        [ section HelpEveryone "Request tasks"
            [ iconItem HelpEveryone "bi-plus-circle" "Add unavailable time" "Submit from Profile or roster" "Use the Unavailability form in Profile or the roster quick tool. Choose the first day away and the day you return, add optional notes, then submit."
            , iconItem HelpEveryone "bi-table" "Request list" "Review unavailable periods" "Use this page to check each unavailable period's dates, staff member, status, and notes. On smaller screens, tap Unavailability tools to open the Staff and Settings shelf; tap its top bar again to close it."
            , iconItem HelpEveryone "bi-calendar2-range" "Date range" "Read the date range" "Unavailable From is the first day away. Available Again is the day the staff member returns. Dates display as day/month/year."
            , iconItem HelpEveryone "bi-slash-circle" "Submission blackouts" "Check blocked dates" "Blackouts include both dates. A blackout or a daily maximum can block the entire request. Your draft is retained so you can edit the dates."
            , iconItem HelpEveryone "bi-hourglass-split" "Status" "Track approval status" "Check the Status column to see whether each request is pending, approved, or denied."
            , buttonItem HelpEveryone "bi-trash" "Delete a request" "Remove current or upcoming time away" "In Profile, use Delete beside any current or upcoming unavailable period, even if it was approved or denied. Deleting an approved period removes its availability block without changing assigned shifts." "btn btn-sm btn-outline-danger" Nothing "Delete"
            ]
        , section HelpManagerPlus "Manager tasks"
            [ iconItem HelpManagerPlus "bi-plus-lg" "Add for a staff member" "Add unavailable time for anyone" "Use the green plus at the left of the tabs, choose the staff member, then set the dates and optional notes. A period added by a manager is approved straight away and appears in the Approved tab; the staff member is not notified. The same approved path applies when you add time from Staff Edit."
            , buttonItem HelpManagerPlus "bi-fullscreen" "Side panel" "Expand the Unavailability workspace" "On desktop, use the SidePanel button at the top right to hide the panel temporarily. Use it again or press Escape while working in the expanded main card to restore the panel. On phones the panel stays stacked below the requests." "btn btn-outline-secondary" (Just "bi-fullscreen") ""
            , iconItem HelpManagerPlus "bi-exclamation-circle" "Confirm exceptions" "Review affected dates" "When a request exceeds venue limits, managers review a table of affected dates with blackout reasons and projected unavailable-staff counts, then go back to edit or choose Add anyway, for themselves or another staff member. Approving a denied request over the daily maximum offers Approve anyway."
            , iconItem HelpManagerPlus "bi-hourglass-split" "Request tabs" "Browse by status" "Use Pending, Approved, Denied, and Archive in the main-card header. Each tab shows a count; the selected tab also shows its name. Pending opens by default. Only the manager Unavailability page shows past requests, in its read-only Archive."
            , iconItem HelpManagerPlus "bi-people" "Staff panel" "Locate a staff member's unavailable periods" "Use the Staff tab to review every active venue staff member, including trial profiles. Sort by name, role, or current/future period count. Hover or focus a row to highlight matching periods, use the eye to pin the highlight, or open the row to edit the profile."
            , buttonItem HelpManagerPlus "bi-check-lg" "Approve" "Approve a request" "Open a pending request, review the dates and reason, then click Approve." "btn btn-sm btn-outline-success me-1" Nothing "Approve"
            , buttonItem HelpManagerPlus "bi-x-lg" "Deny" "Deny a request" "Click Deny when the time away cannot be accepted, then add any needed follow-up outside the request." "btn btn-sm btn-outline-danger me-1" Nothing "Deny"
            , buttonItem HelpManagerPlus "bi-trash" "Delete a staff request" "Remove current or upcoming time away" "Use Delete on the manager Unavailability page or in Staff Edit. The Archive is read-only." "btn btn-sm btn-outline-danger" Nothing "Delete"
            , iconItem HelpManagerPlus "bi-exclamation-triangle" "Staffing warning" "Review busy unavailable dates" "When the venue threshold is enabled, warnings cover today onward in the venue's timezone and group consecutive dates with the same unavailable-staff count. Expand a warning to see affected active staff and pending or approved statuses. Warnings never block submissions."
            , iconItem HelpManagerPlus "bi-calendar-week" "Roster" "Check roster impact" "After approving time away, review affected roster weeks for conflicts."
            ]
        , section HelpAdminPlus "Admin tasks"
            [ iconItem HelpAdminPlus "bi-calendar-x" "Submission blackouts" "Manage blocked periods" "Open Settings on the Unavailability page to add, edit, or remove venue-wide blackout periods. Dates are inclusive and the 3–160 character reason is visible to staff. Existing requests remain valid and appear as pre-existing exceptions."
            ]
        ]
    , topic "admin" "Admin"
        [ section HelpAdminPlus "Admin tasks"
            [ iconItem HelpAdminPlus "bi-envelope-plus" "Invites" "Invite staff" "Open Invites, enter an email address, then click Send."
            , buttonItem HelpAdminPlus "bi-send" "Send invite" "Send an invite" "Use this button in the Invites section after entering the staff member's email address." "btn btn-outline-primary" Nothing "Send"
            , iconItem HelpAdminPlus "bi-sliders" "Venue Settings" "Set venue defaults" "Open Venue Settings to control roster and Timesheet windows and default new shift times. Changing the roster window start day immediately returns affected mixed Published days to Draft without rewriting saved work."
            , iconItem HelpAdminPlus "bi-people" "Roster Groups" "Keep teams and areas tidy" "Open Roster Groups when teams or areas need cleanup."
            , iconItem HelpAdminPlus "bi-tags" "Shift Types" "Keep shift labels tidy" "Open Shift Types when shift labels, colours, pay-item mappings, or menu order need cleanup. The first Timesheet-compatible Shift Type is the default for new ad-hoc Timesheets."
            , iconItem HelpAdminPlus "bi-check2-square" "Unapproved timesheets" "Approve before exporting" "When an export period has unapproved Timesheets, Bepis lists them before downloading. Approve an entry or use Approve all without leaving the dialog; an entry that cannot be approved stays listed with the reason. Once none remain, the download or shift checklist continues automatically; otherwise choose Continue anyway to export approved entries only."
            , iconItem HelpAdminPlus "bi-life-preserver" "Blocked exports" "Send blocked payroll exports to support" "If timesheet data blocks a payroll export, choose Send to support in the dialog. Bepis support privately receives the details needed to look into it; the dialog then closes and a confirmation message appears, so you don't need to describe the problem or change recorded times."
            ]
        , section HelpOwnerPlus "Owner tasks"
            [ iconItem HelpOwnerPlus "bi-plug" "Integrations" "Manage integrations and billing" "Use the visible Xero and Billing navigation links for owner-only setup when those areas are enabled."
            ]
        ]
    , topic "xero" "Xero"
        [ section HelpOwnerPlus "Xero tasks"
            [ iconItem HelpOwnerPlus "bi-link-45deg" "Connect" "Connect Xero first" "Use the connection section before syncing payroll data or preparing timesheets."
            , iconItem HelpOwnerPlus "bi-arrow-repeat" "Sync" "Wait for trusted payroll reference data" "Bepis refreshes after connection and around six days after each successful snapshot. Import and preparation use fresh local data immediately, or show honest background phase and earnings-rate page progress before resuming automatically through live updates without repeated workflow requests. A trusted snapshot remains available for staff mapping while a provider-requested retry waits in the background. A successful snapshot satisfies missing-staff refresh demand so preparation can continue to mapping decisions without requesting the same sync again. Interrupted attempts close safely before a retry continues, rather than remaining active in history. If a refresh stops, opening Upload timesheets or Import pay items again requests one shared retry without founder support; retries respect a short cooldown and any Xero retry timing. Items removed or made inactive in Xero remain in payroll history but must be replaced before new use. Founder support can inspect sanitized sync status that updates with background progress and request a coalescing refresh."
            , iconItem HelpOwnerPlus "bi-people" "Staff mappings" "Match Bepis staff to Xero employees" "Opening Staff mappings refreshes only current Xero staff, then shows every linked active Bepis staff member. Choose one available Xero employee or Not paid through Xero; each change saves immediately. Trials, inactive or archived staff, and staff without linked accounts are excluded."
            , iconItem HelpOwnerPlus "bi-list-check" "Choose shifts" "Review exactly what is uploaded" "After choosing a period, Bepis warns you and lists affected entries when unapproved Timesheets will be excluded. Approve a listed entry or use Approve all without leaving the dialog; newly approved entries are selected in the shift checklist, and an entry that cannot be approved stays listed with the reason. Once none remain, preparation continues automatically; otherwise choose Continue anyway to upload approved entries only. After any required pay-item account, the shift checklist opens automatically. Select the approved work and choose Confirm and submit; there is no additional confirmation after the checklist. If preparation repairs an approval, review the updated checklist and confirm again. A new period resets the selection. Pay-item setup, preview and upload use only these shifts; changed approvals require fresh review. Confirming replaces selected employees' editable drafts in full, removing any unselected draft contents for those employees. Employees with no selected shifts remain untouched. A current draft pay run is required, but does not grant permission to edit a processed provider timesheet: processed timesheets cannot be replaced, even with a separate draft pay run. Use a custom workbook with the Xero pay-items sheet for manual entry instead; Bepis does not calculate payroll adjustments, tax, super or net pay."
            , iconItem HelpOwnerPlus "bi-calendar-heart" "Leave" "How leave accrues in Xero" "Bepis pays every Award hour on its Ordinary Hours pay item, with weekend, public-holiday and higher-duties amounts on separate pay items. Before each draft timesheet, Bepis sets the employee's Ordinary Earnings Rate to Ordinary Hours and writes this period's rates to the employee's Xero pay template, so Xero accrues leave on ordinary hours. Other pay-template lines are kept. Bepis creates its pay items in Xero once, using your saved pay-item account; you are asked for an account only if none is saved. Existing connections need to reconnect once to allow pay-template updates."
            , iconItem HelpOwnerPlus "bi-cloud-download" "Import" "Import optional pay items" "Use Import pay items to search by name or account code, then select supported hourly earnings rates to bring into Bepis. If trusted reference data is not ready, the dialog updates from the background sync without periodic requests and shows candidates automatically when ready."
            , iconItem HelpOwnerPlus "bi-send-check" "Prepare" "Submit draft timesheets" "Upload timesheets opens the guided workflow for staff decisions, pay-period selection, any required new-pay-item account choice, and draft submission. Choose from current draft pay runs in Xero; the newest period is selected by default and duplicate calendar/periods appear once. Continue is unavailable without a selectable draft period. Create a draft pay run in Xero first if the list is empty, or reconnect if prompted, then reopen Upload timesheets. Period dates come from the run, even when no approved shifts exist yet. Bepis rechecks that a matching draft run remains available before submission. Bepis automatically attempts approval repair for selected shifts as preparation advances, using current pay facts and Xero mappings while preserving prior ledger history and the saved selection. Stale approvals and active provider writes are protected; incomplete repairs roll back. Remaining wage-source, calculation, approved-ledger, and mapping problems still block unsafe submission, without per-Timesheet repair buttons. Bepis selects approved entries by Operational day and keeps every overnight entry whole in that provider-period position while actual worked times determine each pay item and quantity. Review submitted drafts in Xero. Export and Xero history never locks an entry: correct it, reapprove it, then start a fresh preparation to update the matching Xero draft. Bepis does not remove an obsolete Xero draft when no approved local entries remain. If an entry was approved before its Xero pay item was available, preparation safely binds its sealed wage facts once the mapping is ready; no reapproval is needed. An approved entry already pinned or bound to a Xero rate that is no longer available must be corrected and reapproved; Bepis never silently remaps it."
            ]
        , section HelpSupportOnly "Founder support"
            [ iconItem HelpSupportOnly "bi-clipboard-data" "Timesheet diagnostic" "Compare a submitted draft safely" "Switch to the affected venue, copy the Bepis submission ID from the submission record, then run the Xero Timesheet Diagnostic on Support after fresh passkey verification. It compares the persisted request and response with the current Xero draft using redacted references and does not write payroll data."
            ]
        ]
    , topic "feedback" "Feedback"
        [ section HelpEveryone "Feedback"
            [ iconItem HelpEveryone "bi-chat-left-text" "Review" "Private submission" "New feedback is private until reviewed. Public cards never identify the submitter or venue. Moderation does not send submitter notifications."
            , iconItem HelpEveryone "bi-hand-thumbs-up" "Votes" "One account, one vote" "Votes are shared across venues and reversible. Cards update automatically and rank by vote count, then publication time. Publishing includes the submitter's vote."
            ]
        , section HelpSupportOnly "Moderation"
            [ iconItem HelpSupportOnly "bi-shield-lock" "Authority" "Platform review" "Only an unimpersonated platform super admin can inspect private submissions and retained details. Venue roles do not grant moderation access."
            , iconItem HelpSupportOnly "bi-archive" "Lifecycle" "Archive and restore" "Archiving removes every vote. Restore returns an item to Private; publishing again starts with only the submitter's automatic vote. Feedback review lives here, not on Support."
            ]
        ]
    , topic "billing" "Billing"
        [ section HelpOwnerOnly "Billing tasks"
            [ iconItem HelpOwnerOnly "bi-receipt" "Status" "Understand your subscription" "Review whether this venue has a live subscription, the AUD 100 monthly plan, current billing period, and any cancellation notice. If it is not live, Bepis asks you to support development by subscribing. Status viewing does not require a fresh passkey check."
            , buttonItem HelpOwnerOnly "bi-credit-card" "Payment" "Subscribe" "Click Subscribe when shown. Repeated requests safely resume the same available Stripe Checkout. Payment actions require fresh passkey verification." "btn btn-primary" Nothing "Subscribe"
            , buttonItem HelpOwnerOnly "bi-credit-card" "Payment" "Manage billing" "Use Manage Billing to open Stripe for payment details, receipts, payment recovery, or cancellation. Payment actions require fresh passkey verification." "btn btn-outline-primary" Nothing "Manage Billing"
            , iconItem HelpOwnerOnly "bi-arrow-clockwise" "Refresh" "Wait for secure confirmation" "After Checkout returns, Bepis shows pending, confirmed, or failed progress for that exact attempt and updates the live status automatically."
            ]
        , section HelpSupportOnly "Founder support"
            [ iconItem HelpSupportOnly "bi-eye" "Inspect" "Inspect billing diagnostics" "Founder support can view bounded provider identifiers, recent Checkout and event summaries, last synchronization, and sanitized failures. Payer Checkout and Customer Portal actions are not available."
            , buttonItem HelpSupportOnly "bi-arrow-repeat" "Synchronize" "Refresh known Stripe state" "After fresh passkey verification, use Synchronize with Stripe to queue a read-only refresh of the venue's known provider state." "btn btn-outline-primary" Nothing "Synchronize with Stripe"
            ]
        ]
    ]

section :: PageHelpAudience -> Text -> [PageHelpItem] -> PageHelpSection
section pageHelpSectionAudience pageHelpSectionTitle pageHelpSectionItems = PageHelpSection { .. }


iconItem :: PageHelpAudience -> Text -> Text -> Text -> Text -> PageHelpItem
iconItem pageHelpItemAudience iconClass iconLabel pageHelpItemTitle pageHelpItemBody =
    PageHelpItem
        { pageHelpItemIconClass = Just iconClass
        , pageHelpItemIconLabel = Just iconLabel
        , pageHelpItemExampleButton = Nothing
        , ..
        }

buttonItem :: PageHelpAudience -> Text -> Text -> Text -> Text -> Text -> Maybe Text -> Text -> PageHelpItem
buttonItem pageHelpItemAudience iconClass iconLabel pageHelpItemTitle pageHelpItemBody buttonClass buttonIconClass buttonLabel =
    PageHelpItem
        { pageHelpItemIconClass = Just iconClass
        , pageHelpItemIconLabel = Just iconLabel
        , pageHelpItemExampleButton = Just PageHelpExampleButton
            { pageHelpExampleButtonClass = buttonClass
            , pageHelpExampleButtonIconClass = buttonIconClass
            , pageHelpExampleButtonLabel = buttonLabel
            }
        , ..
        }

topic :: Text -> Text -> [PageHelpSection] -> PageHelpTopic
topic topicIdText pageHelpTopicTitle pageHelpTopicSections =
    PageHelpTopic
        { pageHelpTopicId = PageHelpTopicId topicIdText
        , pageHelpTopicTitle
        , pageHelpTopicSections
        }
