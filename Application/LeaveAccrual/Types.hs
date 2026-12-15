-- | Diagnostic flags shared by the leave-accrual calculation, its data loader and
-- the CSV renderer. Flags describe why hours were left out or need review; they
-- never change the calculation.
module Application.LeaveAccrual.Types
    ( LeaveAccrualFlag (..)
    , leaveAccrualFlagCode
    ) where

import IHP.Prelude

data LeaveAccrualFlag
    = DailyCapApplied
    | WeeklyCapApplied
    | TopUpExcluded
    | UnsupportedConditionExcluded
    | XeroHoursDiffer
    | NotProcessed
    | UncertainSubmission
    | NonBepisLines
    | Terminated
    | ConnectionChanged
    | SentCalculationMissing
    | UnknownXeroStatus
    deriving (Eq, Ord, Show)

leaveAccrualFlagCode :: LeaveAccrualFlag -> Text
leaveAccrualFlagCode = \case
    DailyCapApplied              -> "daily_cap"
    WeeklyCapApplied             -> "weekly_cap"
    TopUpExcluded                -> "top_up_excluded"
    UnsupportedConditionExcluded -> "unsupported_condition_excluded"
    XeroHoursDiffer              -> "xero_hours_differ"
    NotProcessed                 -> "not_processed"
    UncertainSubmission          -> "uncertain_submission"
    NonBepisLines                -> "non_bepis_lines"
    Terminated                   -> "terminated"
    ConnectionChanged            -> "connection_changed"
    SentCalculationMissing       -> "sent_calculation_missing"
    UnknownXeroStatus            -> "unknown_xero_status"
