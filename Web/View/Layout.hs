{-# LANGUAGE TypeApplications #-}

module Web.View.Layout (defaultLayout, developmentLiveReloadWebsocketUrlForHost, renderFeedbackDesktopCount, renderFeedbackMobileCount, Html) where

import Application.Feedback.LiveUpdates (feedbackDesktopCountSurface,
                                         feedbackMobileCountSurface)
import Application.Helper.Controller (EffectiveUser (..),
                                      ImpersonationRequestContext (..),
                                      SupportImpersonationOption (..),
                                      currentImpersonationOrNothing,
                                      currentSupportImpersonationOptions,
                                      currentSupportVenueOptions,
                                      currentUserIsImpersonating,
                                      currentVenueMembershipOrNothing,
                                      currentVenueOrNothing)
import Application.Helper.ControllerContext (BillingNavigationContext (..),
                                             RequestVenueState (..),
                                             currentUserIsUnimpersonatedSuperAdmin,
                                             requestVenueState)
import Application.Helper.FrontendContract.AppShell (AppNavigationHeader,
                                                     AppPageContent,
                                                     SubmitPasskeyProtectedAction)
import Application.Helper.FrontendContract.AppShell.Runtime (AppShellActionRoute (..),
                                                             appShellActionByMarker,
                                                             defaultAppShellActionRoute,
                                                             renderAppShellActionForm)
import Application.Helper.FrontendContract.PwaInstall.Runtime (pwaInstallLinkAttrs)
import qualified Application.Helper.FrontendContract.Surface.Feedback as FeedbackSurface
import Application.Helper.FrontendContract.Surface.Runtime (renderFrontendSurfaceMount)
import Application.Helper.FrontendContract.Surface.Values (noSurfaceFields,
                                                           surfaceFragmentTargetId)
import Application.Helper.FrontendContract.Values (domAttrValue)
import Application.Helper.View
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import Generated.Types
import IHP.ControllerSupport (ControllerContext, getRequestPathAndQuery)
import IHP.ViewPrelude
import qualified Network.Wai as Wai
import Web.Routes ()
import Web.Types

defaultLayout :: Html -> Html
defaultLayout inner = [hsx|
<!DOCTYPE html>
<html lang="en" data-bs-theme="dark">
    <head>
        {metaTags}
        {appInstallMetadata}

        {stylesheets}
        {scripts}

        <title>{pageTitleOrDefault "Bepis"}</title>
    </head>
    <body class="theme-dark">
        <div class="app-shell">
            {renderAppHeader}
            <main class="app-content container py-4" {...[(domAttrValue @AppPageContent, "true" :: Text)]}>
                {inner}
            </main>
        </div>
        <div id={dialogOverlayMountId}></div>
        <div id={pickerOverlayMountId}></div>
        {renderFlashOverlayToasts}
        {renderQuarterHourTimePickerModal}
    </body>
</html>
|]

renderAppHeader :: (?context :: ControllerContext, ?request :: Request) => Html
renderAppHeader =
    case currentUserOrNothing of
        Just _ -> [hsx|
            <header class="app-header border-bottom" {...[(domAttrValue @AppNavigationHeader, "true" :: Text)]}>
                <nav class="navbar container py-2 app-header-navbar">
                    <a class="navbar-brand fw-semibold" href={RosterWeeksAction}>Bepis</a>
                    <div class="app-header-desktop-actions d-none d-xl-flex align-items-center gap-2 ms-auto">
                        {renderWhenAudience SupportAudience (renderSupportVenueSwitcher "support-venue-switch" "support-venue-switch-form")}
                        {renderWhenAudience SupportAudience (renderSupportImpersonationSwitcher "support-impersonation-user" "support-impersonation-switch-form")}
                        {renderDesktopFeedbackButton}
                        <div class="navbar-nav app-header-nav d-flex flex-row gap-1 align-items-center">
                            {renderDesktopNavLinks}
                        </div>
                    </div>
                    <button class="navbar-toggler app-mobile-menu-toggle d-xl-none ms-auto"
                            type="button"
                            data-bs-toggle="offcanvas"
                            data-bs-target="#app-mobile-nav"
                            aria-controls="app-mobile-nav"
                            aria-label="Open navigation menu">
                        <span class="navbar-toggler-icon"></span>
                    </button>
                </nav>
            </header>
            <div class="offcanvas offcanvas-start app-mobile-nav d-xl-none" tabindex="-1" id="app-mobile-nav" aria-labelledby="app-mobile-nav-title">
                <div class="offcanvas-header app-mobile-nav-header">
                    <a id="app-mobile-nav-title" class="navbar-brand fw-semibold mb-0" href={RosterWeeksAction}>Bepis</a>
                    <button type="button" class="btn-close btn-close-white app-mobile-nav-close" data-bs-dismiss="offcanvas" aria-label="Close navigation menu"></button>
                </div>
                <div class="offcanvas-body app-mobile-nav-body">
                    <div class="app-mobile-nav-support-controls">
                        {renderWhenAudience SupportAudience (renderSupportVenueSwitcher "support-venue-switch-mobile" "support-venue-switch-form")}
                        {renderWhenAudience SupportAudience (renderSupportImpersonationSwitcher "support-impersonation-user-mobile" "support-impersonation-switch-form")}
                    </div>
                    <nav class="app-mobile-nav-list" aria-label="Primary navigation">
                        {renderMobileNavLinks}
                    </nav>
                    <nav class="app-mobile-nav-list" aria-label="Application installation">
                        <a class={mobileNavLinkClass ["/InstallApp"]} href={InstallAppAction} {...pwaInstallLinkAttrs}>
                            <i class="bi bi-phone app-mobile-nav-icon" aria-hidden="true"></i>
                            <span>Install Bepis</span>
                        </a>
                    </nav>
                    {renderMobileFeedbackButton}
                    {renderMobileLogoutForm}
                </div>
            </div>
        |]
        Nothing -> mempty

renderDesktopFeedbackButton :: (?context :: ControllerContext, ?request :: Request) => Html
renderDesktopFeedbackButton = [hsx|
    <a class={desktopNavLinkClass ["/Feedback", "/NewFeedback"]} href={pathTo FeedbackAction} aria-current={navAriaCurrent ["/Feedback", "/NewFeedback"]}>
        <i class="bi bi-chat-dots" aria-hidden="true"></i>
        <span>feedback</span>
        {when currentUserIsUnimpersonatedSuperAdmin (renderFrontendSurfaceMount feedbackDesktopCountSurface (renderFeedbackDesktopCount privateFeedbackCount))}
    </a>
|]

renderMobileFeedbackButton :: (?context :: ControllerContext, ?request :: Request) => Html
renderMobileFeedbackButton = [hsx|
    <a class={mobileNavLinkClass ["/Feedback", "/NewFeedback"]} href={pathTo FeedbackAction} aria-current={navAriaCurrent ["/Feedback", "/NewFeedback"]}>
        <i class="bi bi-chat-dots app-mobile-nav-icon" aria-hidden="true"></i>
        <span>Feedback</span>
        {when currentUserIsUnimpersonatedSuperAdmin (renderFrontendSurfaceMount feedbackMobileCountSurface (renderFeedbackMobileCount privateFeedbackCount))}
    </a>
|]

privateFeedbackCount :: (?context :: ControllerContext) => Int
privateFeedbackCount = requestVenueState.privateFeedback

renderFeedbackDesktopCount :: Int -> Html
renderFeedbackDesktopCount count = [hsx|
    <span id={surfaceFragmentTargetId @FeedbackSurface.FeedbackModerationSurface @FeedbackSurface.FeedbackDesktopCount noSurfaceFields}>{renderPrivateFeedbackBadge count}</span>
|]

renderFeedbackMobileCount :: Int -> Html
renderFeedbackMobileCount count = [hsx|
    <span id={surfaceFragmentTargetId @FeedbackSurface.FeedbackModerationSurface @FeedbackSurface.FeedbackMobileCount noSurfaceFields}>{renderPrivateFeedbackBadge count}</span>
|]

renderPrivateFeedbackBadge :: Int -> Html
renderPrivateFeedbackBadge count = when (count > 0) [hsx|
    <span class="badge text-bg-danger" aria-label="Private feedback awaiting review">{count}</span>
|]

renderDesktopNavLinks :: (?context :: ControllerContext, ?request :: Request) => Html
renderDesktopNavLinks = [hsx|
    {renderDesktopNavLink "roster" "bi-calendar-week" (pathTo RosterWeeksAction) ["/RosterWeeks", "/ShowRosterWindow", "/ShowRosterWeek"] mempty}
    {renderWhenAudience StaffProfileAudience (renderDesktopNavLink "profile" "bi-person" profileNavigationUrl ["/EditProfile"] renderCalendarReconnectionBadge)}
    {renderDesktopNavLink "timesheets" "bi-clock-history" (pathTo TimesheetsAction) ["/Timesheets", "/ShowTimesheetWindow", "/ShowTimesheetWeek"] mempty}
    {renderWhenAudience ManagerAudience (renderDesktopNavLink "unavailability" "bi-calendar-check" (pathTo LeaveRequestsAction) ["/LeaveRequests"] mempty)}
    {renderWhenAudience XeroAudience (renderDesktopNavLink "xero" "bi-receipt" (pathTo XeroAction) ["/Xero"] mempty)}
    {renderOwnerBillingDesktopNavLink}
    {renderWhenAudience AdminAudience (renderDesktopNavLink "admin" "bi-sliders" (pathTo AdminAction) ["/Admin"] mempty)}
    {renderWhenAudience SupportAudience (renderDesktopNavLink "support" "bi-life-preserver" (pathTo SupportAction) ["/Support"] mempty)}
    {renderDesktopLogoutForm}
|]

renderMobileNavLinks :: (?context :: ControllerContext, ?request :: Request) => Html
renderMobileNavLinks = [hsx|
    {renderMobileNavLink "Roster" "bi-calendar-week" (pathTo RosterWeeksAction) ["/RosterWeeks", "/ShowRosterWindow", "/ShowRosterWeek"] mempty}
    {renderWhenAudience StaffProfileAudience (renderMobileNavLink "Profile" "bi-person" profileNavigationUrl ["/EditProfile"] renderCalendarReconnectionBadge)}
    {renderMobileNavLink "Timesheets" "bi-clock-history" (pathTo TimesheetsAction) ["/Timesheets", "/ShowTimesheetWindow", "/ShowTimesheetWeek"] mempty}
    {renderWhenAudience ManagerAudience (renderMobileNavLink "Unavailability" "bi-calendar-check" (pathTo LeaveRequestsAction) ["/LeaveRequests"] mempty)}
    {renderWhenAudience XeroAudience (renderMobileNavLink "Xero" "bi-receipt" (pathTo XeroAction) ["/Xero"] mempty)}
    {renderOwnerBillingMobileNavLink}
    {renderWhenAudience AdminAudience (renderMobileNavLink "Admin" "bi-sliders" (pathTo AdminAction) ["/Admin"] mempty)}
    {renderWhenAudience SupportAudience (renderMobileNavLink "Support" "bi-life-preserver" (pathTo SupportAction) ["/Support"] mempty)}
|]

-- | Opens the calendar section while it is what needs attention.
profileNavigationUrl :: (?context :: ControllerContext) => Text
profileNavigationUrl
    | requestVenueState.calendarReconnectionNeeded = appendQueryParams (pathTo EditProfileAction) [("section", "calendar")]
    | otherwise = pathTo EditProfileAction

renderCalendarReconnectionBadge :: (?context :: ControllerContext) => Html
renderCalendarReconnectionBadge = when requestVenueState.calendarReconnectionNeeded [hsx|
    <span class="badge text-bg-warning" role="img" aria-label="Google Calendar needs reconnecting">!</span>
|]

renderOwnerBillingDesktopNavLink :: (?context :: ControllerContext, ?request :: Request) => Html
renderOwnerBillingDesktopNavLink =
    when ownerBillingNavigationIsVisible [hsx|
        <a
            class={ownerBillingDesktopNavLinkClass}
            href={pathTo BillingAction}
            aria-current={navAriaCurrent ["/Billing"]}
            aria-label={ownerBillingNavigationLabel}
        >
            <i class="bi bi-credit-card" aria-hidden="true"></i>
            <span>billing</span>
        </a>
    |]

renderOwnerBillingMobileNavLink :: (?context :: ControllerContext, ?request :: Request) => Html
renderOwnerBillingMobileNavLink =
    when ownerBillingNavigationIsVisible [hsx|
        <a
            class={ownerBillingMobileNavLinkClass}
            href={pathTo BillingAction}
            aria-current={navAriaCurrent ["/Billing"]}
            aria-label={ownerBillingNavigationLabel}
        >
            <i class="bi bi-credit-card app-mobile-nav-icon" aria-hidden="true"></i>
            <span>Billing</span>
        </a>
    |]

ownerBillingDesktopNavLinkClass :: (?context :: ControllerContext, ?request :: Request) => Text
ownerBillingDesktopNavLinkClass =
    classes
        [ ("btn btn-outline-secondary btn-sm app-header-nav-item", billingSubscriptionIsLive)
        , ("btn btn-warning btn-sm app-header-nav-item app-header-nav-item-warning", not billingSubscriptionIsLive)
        , ("is-active", navItemIsActive ["/Billing"])
        ]

ownerBillingMobileNavLinkClass :: (?context :: ControllerContext, ?request :: Request) => Text
ownerBillingMobileNavLinkClass =
    classes
        [ ("app-mobile-nav-link", True)
        , ("app-mobile-nav-link-warning", not billingSubscriptionIsLive)
        , ("is-active", navItemIsActive ["/Billing"])
        ]

ownerBillingNavigationLabel :: (?context :: ControllerContext) => Text
ownerBillingNavigationLabel
    | billingSubscriptionIsLive = "Billing"
    | otherwise = "Billing — subscription inactive"

billingSubscriptionIsLive :: (?context :: ControllerContext) => Bool
billingSubscriptionIsLive =
    requestVenueState.billingNavigation.ownerBillingSubscriptionIsLive

ownerBillingNavigationIsVisible :: (?context :: ControllerContext) => Bool
ownerBillingNavigationIsVisible =
    (not currentUserIsSupportAdmin || currentUserIsImpersonating)
        && currentUserIsVenueOwner
        && requestVenueState.billingNavigation.ownerBillingNavigationVisible

renderDesktopNavLink :: (?context :: ControllerContext, ?request :: Request) => Text -> Text -> Text -> [Text] -> Html -> Html
renderDesktopNavLink label iconClass url activePrefixes badge = [hsx|
    <a class={desktopNavLinkClass activePrefixes} href={url} aria-current={navAriaCurrent activePrefixes}>
        <i class={"bi " <> iconClass} aria-hidden="true"></i>
        <span>{label}</span>
        {badge}
    </a>
|]

renderMobileNavLink :: (?context :: ControllerContext, ?request :: Request) => Text -> Text -> Text -> [Text] -> Html -> Html
renderMobileNavLink label iconClass url activePrefixes badge = [hsx|
    <a class={mobileNavLinkClass activePrefixes} href={url} aria-current={navAriaCurrent activePrefixes}>
        <i class={"bi " <> iconClass <> " app-mobile-nav-icon"} aria-hidden="true"></i>
        <span>{label}</span>
        {badge}
    </a>
|]

renderDesktopLogoutForm :: Html
renderDesktopLogoutForm = [hsx|
    <form method="POST" action={DeleteSessionAction} class="d-inline app-header-logout-form">
        <input type="hidden" name="_method" value="DELETE"/>
        <button class="btn btn-outline-danger btn-sm app-header-nav-item" type="submit">
            <i class="bi bi-box-arrow-right" aria-hidden="true"></i>
            <span>logout</span>
        </button>
    </form>
|]

renderMobileLogoutForm :: Html
renderMobileLogoutForm = [hsx|
    <form method="POST" action={DeleteSessionAction} class="app-mobile-nav-logout">
        <input type="hidden" name="_method" value="DELETE"/>
        <button class="app-mobile-nav-link app-mobile-nav-link-danger" type="submit">
            <i class="bi bi-box-arrow-right app-mobile-nav-icon" aria-hidden="true"></i>
            <span>Logout</span>
        </button>
    </form>
|]

renderSupportVenueSwitcher :: (?context :: ControllerContext, ?request :: Request) => Text -> Text -> Html
renderSupportVenueSwitcher switchId formClass = [hsx|
    <form class={formClass} method="POST" action={SwitchSupportVenueAction}>
        <input type="hidden" name="next" value={TextEncoding.decodeUtf8 getRequestPathAndQuery}/>
        <div class="input-group input-group-sm">
            <label class="input-group-text" for={switchId}>{supportVenueSwitcherLabel}</label>
            <select id={switchId} class="form-select" name="venueId" onchange="this.form.submit()">
                {forEach currentSupportVenueOptions renderSupportVenueOption}
            </select>
        </div>
    </form>
|]

supportVenueSwitcherLabel :: (?context :: ControllerContext) => Text
supportVenueSwitcherLabel
    | isNothing currentVenueMembershipOrNothing = "Support mode"
    | otherwise = "Support venue"

renderSupportVenueOption :: Venue -> Html
renderSupportVenueOption venue = [hsx|
    <option value={venue.id} selected={Just venue.id == fmap (.id) currentVenueOrNothing}>
        {venue.name}
    </option>
|]

renderSupportImpersonationSwitcher :: (?context :: ControllerContext, ?request :: Request) => Text -> Text -> Html
renderSupportImpersonationSwitcher switchId formClass =
    renderAppShellActionForm
        (appShellActionByMarker @SubmitPasskeyProtectedAction)
        ((defaultAppShellActionRoute (pathTo SwitchSupportImpersonationAction))
            { appShellActionRouteStandardUrl = Just (pathTo SwitchSupportImpersonationAction)
            , appShellActionRouteExtraAttrs = [("class", formClass)]
            })
        [hsx|
            <input type="hidden" name="next" value={TextEncoding.decodeUtf8 getRequestPathAndQuery}/>
            <div class="input-group input-group-sm">
                <label class="input-group-text" for={switchId}>View as</label>
                <select id={switchId} class="form-select" name="userId" onchange="this.form.requestSubmit(); this.form.reset()">
                    <option value="" selected={isNothing currentImpersonationOrNothing}>Super admin</option>
                    {forEach currentSupportImpersonationOptions renderSupportImpersonationOption}
                </select>
            </div>
        |]

renderSupportImpersonationOption :: (?context :: ControllerContext) => SupportImpersonationOption -> Html
renderSupportImpersonationOption userOption = [hsx|
    <option
        value={userOption.supportImpersonationUserId}
        selected={Just userOption.supportImpersonationUserId == fmap (get #id . effectiveUserRecord . impersonationEffectiveUser) currentImpersonationOrNothing}
    >
        {userOption.supportImpersonationLabel}
    </option>
|]

desktopNavLinkClass :: (?context :: ControllerContext, ?request :: Request) => [Text] -> Text
desktopNavLinkClass activePrefixes =
    classes
        [ ("btn btn-outline-secondary btn-sm app-header-nav-item", True)
        , ("is-active", navItemIsActive activePrefixes)
        ]

mobileNavLinkClass :: (?context :: ControllerContext, ?request :: Request) => [Text] -> Text
mobileNavLinkClass activePrefixes =
    classes
        [ ("app-mobile-nav-link", True)
        , ("is-active", navItemIsActive activePrefixes)
        ]

navAriaCurrent :: (?context :: ControllerContext, ?request :: Request) => [Text] -> Text
navAriaCurrent activePrefixes =
    if navItemIsActive activePrefixes then "page" else "false"

navItemIsActive :: (?context :: ControllerContext, ?request :: Request) => [Text] -> Bool
navItemIsActive =
    any (`Text.isPrefixOf` currentRequestPath)

currentRequestPath :: (?context :: ControllerContext, ?request :: Request) => Text
currentRequestPath =
    Text.takeWhile (/= '?') (TextEncoding.decodeUtf8 getRequestPathAndQuery)

-- The 'assetPath' function used below appends a `?v=SOME_VERSION` to the static assets in production
-- This is useful to avoid users having old CSS and JS files in their browser cache once a new version is deployed
-- See https://ihp.digitallyinduced.com/Guide/assets.html for more details

stylesheets :: Html
stylesheets = [hsx|
        <link rel="stylesheet" href={assetPath "/vendor/bootstrap-5.3.8/bootstrap.min.css"}/>
        <link rel="stylesheet" href={assetPath "/vendor/bootstrap-icons-1.11.3/bootstrap-icons.min.css"}/>
        <link rel="stylesheet" href={assetPath "/vendor/flatpickr.min.css"}/>
        <link rel="stylesheet" href={assetPath "/css/tokens.css"}/>
        <link rel="stylesheet" href={assetPath "/css/palette.css"}/>
        <link rel="stylesheet" href={assetPath "/css/bootstrap-bridge.css"}/>
        <link rel="stylesheet" href={assetPath "/css/layout.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/surfaces.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/lazy-surface.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/region-transitions.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/horizontal.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/week-nav.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/status.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/public.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/panels.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/side-panel.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/forms.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/buttons.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/bootstrap-overrides.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/accordions.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/toggles.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/hover-preview.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/admin.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/week-toolbar.css"}/>
        <link rel="stylesheet" href={assetPath "/css/components/admin-responsive.css"}/>
        <link rel="stylesheet" href={assetPath "/css/overlays.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/leave.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/preferences.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/toolbar.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/week-overview.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/timeline.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/templates.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/staff-panel.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/grid-frame.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/day-actions.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/grid-cells.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/day-columns.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/shift-card.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/responsive.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/grid-controls.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/states.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/staff-highlight.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/roster/export-print.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/timesheets.css"}/>
        <link rel="stylesheet" href={assetPath "/css/features/xero.css"}/>
    |]

scripts :: Html
scripts = [hsx|
        {when (isDevelopment && not isPublicLegalPage) devScripts}
        <script src={assetPath "/vendor/htmx-1.9.12/htmx.min.js"}></script>
        <script src={assetPath "/vendor/bootstrap-5.3.8/bootstrap.bundle.min.js"}></script>
        <script src={assetPath "/vendor/flatpickr.js"}></script>
        <script src={assetPath "/app.js"}></script>
    |]

devScripts :: Html
devScripts = [hsx|
        <script id="livereload-script" src={assetPath "/dev-live-reload.js"} data-ws={developmentLiveReloadWebsocketUrl}></script>
    |]

developmentLiveReloadWebsocketUrl :: (?request :: Request) => Text
developmentLiveReloadWebsocketUrl =
    developmentLiveReloadWebsocketUrlForHost liveReloadWebsocketUrl (Wai.requestHeaderHost ?request)

developmentLiveReloadWebsocketUrlForHost :: Text -> Maybe ByteString -> Text
developmentLiveReloadWebsocketUrlForHost fallbackUrl requestHost =
    case normalizedRequestHost of
        Just "dev.bepis.lol" -> "wss://dev.bepis.lol/__ihp-livereload"
        _                    -> fallbackUrl
  where
    normalizedRequestHost =
        requestHost
            |> fmap (Text.takeWhile (/= ':') . Text.toCaseFold . TextEncoding.decodeUtf8)

isPublicLegalPage :: (?context :: ControllerContext, ?request :: Request) => Bool
isPublicLegalPage =
    currentRequestPath
        `elem`
            [ "/PublicBillingSupport"
            , "/LegalTerms"
            , "/LegalPrivacy"
            , "/LegalRefundsDisputes"
            , "/LegalCancellation"
            ]

appInstallMetadata :: Html
appInstallMetadata = [hsx|
    <meta name="theme-color" content="#0d1119"/>
    <meta name="mobile-web-app-capable" content="yes"/>
    <meta name="apple-mobile-web-app-capable" content="yes"/>
    <meta name="apple-mobile-web-app-title" content="Bepis"/>
    <link rel="manifest" href={assetPath "/manifest.json"}/>
    <link rel="apple-touch-icon" sizes="180x180" href={assetPath "/pwa/apple-touch-icon-180.png"}/>
    <link rel="icon" href={assetPath "/favicon.ico"} sizes="any"/>
|]

metaTags :: Html
metaTags = [hsx|
    <meta charset="utf-8"/>
    <meta name="viewport" content="width=device-width, initial-scale=1, shrink-to-fit=no, viewport-fit=cover"/>
    <meta property="og:title" content="Bepis"/>
    <meta property="og:type" content="website"/>
    <meta property="og:url" content="TODO"/>
    <meta property="og:description" content="Bepis scheduling and venue operations."/>
|]
