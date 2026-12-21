{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.Overlay
    ( OverlayContract
    , Overlay
    , DialogSubmitConfig
    , DialogDismissalGuardConfig
    , FormId
    , GuardImmediately
    , ConfirmationTitle
    , KeepEditingLabel
    , DiscardLabel
    , LoadingLabel
    , NavigationLoadingConfig
    , LoadingTitle
    , LoadingMessage
    , ToastConfig
    , AutoHideMs
    , DialogOverlayMount
    , ToastOverlayMount
    , PickerOverlayMount
    , DialogMount
    , DialogConfirmation
    , DialogBackdrop
    , DialogClose
    , DialogDismissed
    , DialogSubmit
    , DialogEnterSubmit
    , DialogDismissalGuard
    , DialogBlocking
    , DialogKeyboard
    , DialogFocusRegion
    , DialogPointerDismissBlur
    , NavigationLoading
    , ToastMount
    , ToastClose
    ) where

import Application.Helper.FrontendContract.DSL

-- | Shared workflow-dialog, anchored-picker, and toast lane vocabulary. Request actions remain
-- owned by AppShell or a mounted Surface; this contract owns only the generic
-- overlay adapter's browser boundary.
data Overlay

data DialogSubmitConfig
data DialogDismissalGuardConfig
data FormId
data GuardImmediately
data ConfirmationTitle
data KeepEditingLabel
data DiscardLabel
data LoadingLabel

data NavigationLoadingConfig
data LoadingTitle
data LoadingMessage

data ToastConfig
data AutoHideMs

data DialogOverlayMount
data ToastOverlayMount
-- | Host for anchored popups (calendars, menus) that vendors attach outside
-- the triggering control. Page isolation never makes this lane inert.
data PickerOverlayMount

data DialogMount
data DialogConfirmation
data DialogBackdrop
data DialogClose
data DialogDismissed
data DialogSubmit
data DialogEnterSubmit
data DialogDismissalGuard
data DialogBlocking
data DialogKeyboard
data DialogFocusRegion
data DialogPointerDismissBlur
data NavigationLoading
data ToastMount
data ToastClose

type OverlayContract =
    Global Overlay
        '[ BrowserInboundSchema (Record DialogSubmitConfig
            '[ Field LoadingLabel 'WireText
             ])
         , BrowserInboundSchema (Record DialogDismissalGuardConfig
            '[ Field FormId 'WireText
             , Field GuardImmediately 'WireBool
             , Field ConfirmationTitle 'WireText
             , Field KeepEditingLabel 'WireText
             , Field DiscardLabel 'WireText
             ])
         , BrowserInboundSchema (Record NavigationLoadingConfig
            '[ Field LoadingTitle 'WireText
             , Field LoadingMessage 'WireText
             ])
         , BrowserInboundSchema (Record ToastConfig
            '[ Field AutoHideMs 'WireInt
             ])
         , DomId DialogOverlayMount
         , DomId ToastOverlayMount
         , DomId PickerOverlayMount
         , Event DialogDismissed '[]
         , DomAttr DialogMount
         , DomAttr DialogConfirmation
         , DomAttr DialogBackdrop
         , DomAttr DialogClose
         , DomAttr DialogSubmit
         , DomAttr DialogEnterSubmit
         , DomAttr DialogSubmitConfig
         , DomAttr DialogDismissalGuard
         , DomAttr DialogDismissalGuardConfig
         , DomAttr DialogBlocking
         , DomAttr DialogKeyboard
         , DomAttr DialogFocusRegion
         , DomAttr DialogPointerDismissBlur
         , DomAttr NavigationLoading
         , DomAttr NavigationLoadingConfig
         , DomAttr ToastMount
         , DomAttr ToastClose
         , DomAttr ToastConfig
         ]
