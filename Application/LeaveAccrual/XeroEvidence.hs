-- | Compare what Bepis sent to Xero with what Xero holds today.
--
-- This module is pure over provider data that the caller has already fetched
-- (one timesheet list, the employee list and, only where totals disagree, a
-- timesheet's lines), so every judgement is testable with plain values and the
-- caller controls how many provider requests are made.
--
-- Bepis's hours win: Xero evidence only decides whether a submission is
-- /processed/ (counted) and raises review flags; it never changes the hours.
module Application.LeaveAccrual.XeroEvidence
    ( XeroTimesheetStatusClass (..)
    , classifyXeroTimesheetStatus
    , XeroEvidence (..)
    , XeroEvidenceInput (..)
    , assessXeroEvidence
    , sentTotalHours
    , sentEarningsRateIds
    , xeroEmployeeIsTerminated
    , hoursTolerance
    ) where

import Application.Helper.Xero (decodePersistedXeroTimesheetDraft)
import Application.Helper.Xero.Types (XeroEmployeeRef (..),
                                      XeroTimesheetDraft (..),
                                      XeroTimesheetDraftLine (..),
                                      XeroTimesheetLineRef (..),
                                      XeroTimesheetRef (..))
import Application.LeaveAccrual.Types
import qualified Data.Aeson as Aeson
import qualified Data.Set as Set
import qualified Data.Text as Text
import IHP.Prelude

-- | Xero reports a posted-pay-run timesheet as @Completed@ through the v2 API
-- (confirmed live) and as @PROCESSED@ through v1; both mean processed.
data XeroTimesheetStatusClass
    = XeroProcessed
    | XeroNotProcessed
    | XeroUnknownStatus
    deriving (Eq, Show)

classifyXeroTimesheetStatus :: Maybe Text -> XeroTimesheetStatusClass
classifyXeroTimesheetStatus Nothing = XeroUnknownStatus
classifyXeroTimesheetStatus (Just status) =
    case Text.toCaseFold (Text.strip status) of
        "completed" -> XeroProcessed
        "processed" -> XeroProcessed
        "draft"     -> XeroNotProcessed
        "approved"  -> XeroNotProcessed
        "requested" -> XeroNotProcessed
        "rejected"  -> XeroNotProcessed
        _           -> XeroUnknownStatus

data XeroEvidenceInput = XeroEvidenceInput
    { evidenceSentRequest      :: !Aeson.Value
      -- ^ The persisted request body Bepis sent for this submission.
    , evidenceRemoteTimesheets :: ![XeroTimesheetRef]
      -- ^ Every Xero timesheet already matched to this employee and period.
    , evidenceRemoteLines      :: !(Maybe [XeroTimesheetLineRef])
      -- ^ Lines of the matched timesheet, present only when they were fetched.
    , evidenceBepisRateIds     :: !(Set.Set Text)
      -- ^ Xero earnings-rate ids that Bepis owns (mapped or managed pay items).
    }

data XeroEvidence = XeroEvidence
    { evidenceProcessed      :: !Bool
    , evidenceNeedsLines     :: !Bool
      -- ^ Totals disagree, so a caller wanting the reason should fetch lines.
    , evidenceFlags          :: !(Set.Set LeaveAccrualFlag)
    }
    deriving (Eq, Show)

-- | A tolerance of a hundredth of an hour absorbs Xero's own rounding of totals.
hoursTolerance :: Rational
hoursTolerance = 0.01

assessXeroEvidence :: XeroEvidenceInput -> XeroEvidence
assessXeroEvidence input =
    case input.evidenceRemoteTimesheets of
        [] -> notProcessed (Set.singleton NotProcessed)
        remotes@(_ : _ : _) | length (distinctIds remotes) > 1 -> notProcessed (Set.singleton NotProcessed)
        remote : _ ->
            case classifyXeroTimesheetStatus remote.xeroTimesheetStatus of
                XeroNotProcessed -> notProcessed (Set.singleton NotProcessed)
                XeroUnknownStatus -> notProcessed (Set.singleton UnknownXeroStatus)
                XeroProcessed -> processed remote
  where
    notProcessed flags = XeroEvidence {evidenceProcessed = False, evidenceNeedsLines = False, evidenceFlags = flags}
    distinctIds remotes = Set.toList (Set.fromList [remote.xeroTimesheetId | remote <- remotes])

    processed remote =
        let sentTotal = sentTotalHours input.evidenceSentRequest
            totalsDiffer =
                case (remote.xeroTimesheetHours, sentTotal) of
                    (Just remoteHours, Just sent) -> abs (toRational remoteHours - sent) > hoursTolerance
                    _                             -> False
            totalUnknown = isNothing remote.xeroTimesheetHours || isNothing sentTotal
            lineFlags =
                case input.evidenceRemoteLines of
                    Nothing -> Set.empty
                    Just remoteLines ->
                        let remoteIds = Set.fromList (map (.xeroTimesheetLineEarningsRateId) remoteLines)
                            foreign' = Set.difference remoteIds input.evidenceBepisRateIds
                         in if Set.null foreign' then Set.empty else Set.singleton NonBepisLines
            remoteLineTotal = fmap (sum . map (toRational . (.xeroTimesheetLineQuantity))) input.evidenceRemoteLines
            linesDiffer =
                case (remoteLineTotal, sentTotal) of
                    (Just remoteTotal, Just sent) -> abs (remoteTotal - sent) > hoursTolerance
                    _                             -> False
            differs = totalsDiffer || linesDiffer
         in XeroEvidence
                { evidenceProcessed = True
                , evidenceNeedsLines = (differs || totalUnknown) && isNothing input.evidenceRemoteLines
                , evidenceFlags = Set.fromList [XeroHoursDiffer | differs] <> lineFlags
                }

-- | Total units across every line of the persisted request.
sentTotalHours :: Aeson.Value -> Maybe Rational
sentTotalHours request =
    case decodePersistedXeroTimesheetDraft request of
        Right draft -> Just (sum [toRational quantity | line <- draft.xeroTimesheetDraftLines, quantity <- line.xeroTimesheetDraftLineQuantities])
        Left _      -> Nothing

sentEarningsRateIds :: Aeson.Value -> Set.Set Text
sentEarningsRateIds request =
    case decodePersistedXeroTimesheetDraft request of
        Right draft -> Set.fromList (map (.xeroTimesheetDraftLineEarningsRateId) draft.xeroTimesheetDraftLines)
        Left _      -> Set.empty

-- | Xero reports leavers as @TERMINATED@ (an employee with a termination date).
xeroEmployeeIsTerminated :: XeroEmployeeRef -> Bool
xeroEmployeeIsTerminated employee =
    case fmap (Text.toCaseFold . Text.strip) employee.xeroEmployeeStatus of
        Just "terminated" -> True
        _                 -> False
