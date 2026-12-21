{-# LANGUAGE TypeApplications #-}

module Application.Helper.FrontendContract.HoverPreview.Runtime
    ( HoverPreviewDom (..)
    , canonicalHoverPreviewDom
    , defaultHoverPreviewOpenDelayMs
    , hoverPreviewTriggerAttrs
    , hoverPreviewContentAttrs
    ) where

import Application.Error.Startup (startupInvariantFailure)
import qualified Application.Helper.FrontendContract.HoverPreview as Contract
import Application.Helper.FrontendContract.Values (domAttrValue)
import Application.Helper.FrontendContract.Wire.Carrier
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import qualified Data.Text as Text
import qualified Data.Text.Encoding as TextEncoding
import IHP.Prelude

data HoverPreviewDom = HoverPreviewDom
    { hoverPreviewTriggerAttribute :: !Text
    , hoverPreviewConfigAttribute  :: !Text
    , hoverPreviewContentAttribute :: !Text
    }
    deriving (Eq, Show)

canonicalHoverPreviewDom :: HoverPreviewDom
canonicalHoverPreviewDom = HoverPreviewDom
    { hoverPreviewTriggerAttribute = domAttrValue @Contract.HoverPreviewTrigger
    , hoverPreviewConfigAttribute = domAttrValue @Contract.HoverPreviewConfig
    , hoverPreviewContentAttribute = domAttrValue @Contract.HoverPreviewContent
    }

defaultHoverPreviewOpenDelayMs :: Int
defaultHoverPreviewOpenDelayMs = 250

-- | Attributes for the element that opens a preview. The first argument is the
-- DOM id of the content element rendered with 'hoverPreviewContentAttrs'.
hoverPreviewTriggerAttrs :: Text -> Int -> [(Text, Text)]
hoverPreviewTriggerAttrs contentId openDelayMs
    | Text.null (Text.strip contentId) = startupInvariantFailure "Hover preview content id must not be empty"
    | openDelayMs < 0 = startupInvariantFailure "Hover preview open delay must not be negative"
    | otherwise =
        [ (canonicalHoverPreviewDom.hoverPreviewTriggerAttribute, contentId)
        , (canonicalHoverPreviewDom.hoverPreviewConfigAttribute, configJson openDelayMs)
        , ("aria-describedby", contentId)
        ]

-- | Attributes for the preview element itself. It uses the native manual
-- popover so the browser top layer prevents clipping by scroll containers.
hoverPreviewContentAttrs :: Text -> [(Text, Text)]
hoverPreviewContentAttrs contentId =
    [ ("id", contentId)
    , ("role", "tooltip")
    , ("popover", "manual")
    , (canonicalHoverPreviewDom.hoverPreviewContentAttribute, "true")
    ]

configJson :: Int -> Text
configJson openDelayMs =
    TextEncoding.decodeUtf8 . LBS.toStrict . Aeson.encode $
        recordValue @Contract.HoverPreviewConfig
            (requiredField @Contract.OpenDelayMs openDelayMs &: noFields)
