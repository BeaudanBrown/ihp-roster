{-# LANGUAGE DataKinds     #-}
{-# LANGUAGE TypeOperators #-}

module Application.Helper.FrontendContract.HoverPreview
    ( HoverPreviewContract
    , HoverPreview
    , HoverPreviewConfig
    , OpenDelayMs
    , HoverPreviewTrigger
    , HoverPreviewContent
    ) where

import Application.Helper.FrontendContract.DSL

-- | Reusable hover/focus preview vocabulary. Haskell renders the trigger, the
-- already-authorised preview content, and the open delay; the browser adapter
-- only positions and shows that server-rendered content for pointer hover and
-- keyboard focus. It never fetches or interprets the content.
data HoverPreview

data HoverPreviewConfig
data OpenDelayMs

data HoverPreviewTrigger
data HoverPreviewContent

type HoverPreviewContract =
    Global HoverPreview
        '[ BrowserInboundSchema (Record HoverPreviewConfig
            '[ Field OpenDelayMs 'WireInt
             ])
         , DomAttr HoverPreviewTrigger
         , DomAttr HoverPreviewConfig
         , DomAttr HoverPreviewContent
         ]
