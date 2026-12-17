-- | Writes each employee's Xero pay template immediately before their
-- timesheet (ADR 0012). Nothing here blocks submission: a failed or
-- unconfirmed write is reported as a super-admin finding and the timesheet
-- is still submitted.
module Application.Xero.Timesheets.TemplateWrite
    ( TemplateWriteOutcome (..)
    , writeEmployeePayTemplates
    , ordinaryHoursEarningsRateId
    ) where

import Application.Helper.Xero
import Application.Xero.GeneralPayItems (GeneralPayItem (OrdinaryHoursItem),
                                         generalPayItemBucketKey)
import Application.Xero.PayTemplate
import Application.Xero.Timesheets.Preview
import Control.Monad (foldM)
import Data.Functor ((<&>))
import qualified Data.Text as Text
import qualified Data.UUID as UUID
import qualified Data.UUID.V4 as UUIDv4
import Generated.Types
import IHP.ControllerPrelude

data TemplateWriteOutcome = TemplateWriteOutcome
    { templateWritesAttempted   :: !Int
    , templateWritesConfirmed   :: !Int
    , templateWritesUnconfirmed :: !Int
    , templateWriteRateConflicts :: !Int
    }
    deriving (Eq, Show)

-- | The Xero earnings rate of the Ordinary Hours general item, when it has
-- been matched or created for this connection.
ordinaryHoursEarningsRateId :: [XeroPayItemRequirementRecord] -> Maybe Text
ordinaryHoursEarningsRateId requirements = do
    record <- find ((== generalPayItemBucketKey OrdinaryHoursItem) . (.requirementKey)) requirements
    record.xeroEarningsRateId

writeEmployeePayTemplates ::
    XeroPayrollClient ->
    Text ->
    XeroConnection ->
    Maybe Text ->
    [XeroTimesheetPreview] ->
    IO TemplateWriteOutcome
writeEmployeePayTemplates xeroClient accessToken connection maybeOrdinaryRateId previews =
    foldM step (TemplateWriteOutcome 0 0 0 0) (filter (not . null . (.previewTemplateRates)) previews)
  where
    step outcome preview = do
        let rates = employeeTemplateRates preview.previewTemplateRates
            withConflicts = outcome { templateWriteRateConflicts = outcome.templateWriteRateConflicts + length rates.templateRateConflicts }
        confirmed <- case maybeOrdinaryRateId of
            Nothing -> pure False
            Just ordinaryRateId -> writeOne (Text.toLower ordinaryRateId) rates.templateRatesByEarningsRateId preview.previewXeroEmployeeId
        pure
            withConflicts
                { templateWritesAttempted = withConflicts.templateWritesAttempted + 1
                , templateWritesConfirmed = withConflicts.templateWritesConfirmed + (if confirmed then 1 else 0)
                , templateWritesUnconfirmed = withConflicts.templateWritesUnconfirmed + (if confirmed then 0 else 1)
                }

    writeOne ordinaryRateId rates employeeId =
        xeroClient.payrollFetchEmployeePayTemplate accessToken connection.tenantId employeeId >>= \case
            Left _ -> pure False
            Right before -> do
                let plan = planEmployeePayTemplate ordinaryRateId rates before
                if not plan.planNeedsWrite
                    then pure True
                    else do
                        idempotencyKey <- ("bepis-pay-template-" <>) . UUID.toText <$> UUIDv4.nextRandom
                        xeroClient.payrollWriteEmployeePayTemplate accessToken connection.tenantId idempotencyKey employeeId plan.planWrite >>= \case
                            Left _ -> pure False
                            Right () ->
                                xeroClient.payrollFetchEmployeePayTemplate accessToken connection.tenantId employeeId <&> \case
                                    Left _ -> False
                                    Right after -> confirmEmployeePayTemplate rates before plan after == PayTemplateConfirmed
