module Web.View.Admin.ExportFailure
    ( BlockedExportRequest (..)
    , ExportFailureView (..)
    , ExportSupportSentView (..)
    , exportFailureDialog
    , exportSupportSentDialog
    ) where

import Application.Helper.Export.Types (ExportJobType)
import qualified Application.Helper.FrontendContract.AppShell as Shell
import Application.Helper.FrontendContract.AppShell.Request
import Application.Helper.FrontendContract.AppShell.Runtime
import Application.Helper.FrontendContract.Surface.Values
import Application.Helper.View.Overlay
import qualified Data.Aeson as Aeson
import qualified Data.ByteString.Lazy as LBS
import Data.Text.Encoding (decodeUtf8)
import Web.View.Prelude

-- | The export request a blocked dialog can resend to support. These are the
-- same request parameters the export accepted; the support action recomputes
-- every detail server-side and never receives timesheet or failure IDs.
data BlockedExportRequest = BlockedExportRequest
    { blockedExportRangeStart      :: !Day
    , blockedExportRangeEnd        :: !Day
    , blockedExportType            :: !ExportJobType
    , blockedExportConfigurationId :: !(Maybe UUID)
    , blockedExportSelection       :: ![Text]
    }

newtype ExportFailureView = ExportFailureView
    { request :: BlockedExportRequest
    }

data ExportSupportSentView = ExportSupportSentView

instance View ExportFailureView where
    html view = renderPageDialogModal (pathTo AdminAction) (exportFailureDialog view.request)

instance View ExportSupportSentView where
    html ExportSupportSentView = renderPageDialogModal (pathTo AdminAction) exportSupportSentDialog

blockedExportSupportFormId :: Text
blockedExportSupportFormId = "blocked-export-support-form"

-- | Managers see only the outcome. Diagnostic details go privately to support.
exportFailureDialog :: BlockedExportRequest -> DialogOverlayConfig
exportFailureDialog request =
    defaultDialogOverlayConfig "Payroll export blocked" body
        [ dialogOverlayCloseButton "Close"
        , OverlayButton
            { overlayButtonLabel = "Send to support"
            , overlayButtonClass = "btn btn-primary"
            , overlayButtonAction = OverlaySubmitFormLoadingAction blockedExportSupportFormId "Sending…" True []
            }
        ]
  where
    body = [hsx|
        <p class="mb-0">We couldn't create this payroll file. Something in the timesheet data needs our attention. Send the details to Bepis support and we'll look into it.</p>
        {supportForm}
    |]
    supportForm = renderAppShellActionForm (appShellActionFor fields)
        ((defaultAppShellActionRoute (pathTo SendBlockedExportToSupportAction))
            { appShellActionRouteExtraAttrs = [("id", blockedExportSupportFormId)] })
        [hsx|
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeStartField fields} value={tshow request.blockedExportRangeStart} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionRangeEndField fields} value={tshow request.blockedExportRangeEnd} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectionExportTypeField fields} value={inputValue request.blockedExportType} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.PayrollWorkbookConfigurationIdField fields} value={maybe "" tshow request.blockedExportConfigurationId} />
            <input type="hidden" name={surfaceFieldNameFrom @Shell.SelectedTimesheetEntriesField fields} value={selectionValue} />
        |]
    -- One JSON list value keeps opaque selection tokens intact and empty
    -- selections distinguishable as the all-eligible export.
    selectionValue = decodeUtf8 (LBS.toStrict (Aeson.encode request.blockedExportSelection))
    fields = appShellActionFields @Shell.SendBlockedExportToSupport
        (surfaceField @Shell.SelectionRangeStartField request.blockedExportRangeStart)
        (surfaceField @Shell.SelectionRangeEndField request.blockedExportRangeEnd
            &: surfaceField @Shell.SelectionExportTypeField request.blockedExportType
            &: surfaceOptionalField @Shell.PayrollWorkbookConfigurationIdField request.blockedExportConfigurationId
            &: surfaceField @Shell.SelectedTimesheetEntriesField request.blockedExportSelection
            &: noSurfaceFields)

exportSupportSentDialog :: DialogOverlayConfig
exportSupportSentDialog =
    defaultDialogOverlayConfig "Payroll export blocked"
        [hsx|<p class="mb-0">Sent to Bepis support. We'll look into it.</p>|]
        [dialogOverlayCloseButton "Close"]
