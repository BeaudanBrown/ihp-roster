module Application.Helper.View.HoverPreview
    ( hoverPreviewTriggerAttrs
    , hoverPreviewOpenDelayMs
    , renderHoverPreviewContent
    ) where

import Application.Helper.FrontendContract.HoverPreview.Runtime (defaultHoverPreviewOpenDelayMs,
                                                                 hoverPreviewContentAttrs)
import qualified Application.Helper.FrontendContract.HoverPreview.Runtime as Runtime
import IHP.ViewPrelude

-- | Trigger attributes for the default open delay; spread onto the element that
-- opens the preview. The content id must match 'renderHoverPreviewContent'.
hoverPreviewTriggerAttrs :: Text -> [(Text, Text)]
hoverPreviewTriggerAttrs contentId = Runtime.hoverPreviewTriggerAttrs contentId hoverPreviewOpenDelayMs

hoverPreviewOpenDelayMs :: Int
hoverPreviewOpenDelayMs = defaultHoverPreviewOpenDelayMs

-- | Server-rendered preview content. Text is escaped by HSX; line breaks are
-- preserved and long content is clamped by CSS.
renderHoverPreviewContent :: Text -> Text -> Html
renderHoverPreviewContent contentId body = [hsx|
    <div {...hoverPreviewContentAttrs contentId}>
        <p class="hover-preview-text">{body}</p>
    </div>
|]
