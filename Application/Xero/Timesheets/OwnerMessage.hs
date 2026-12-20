{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | What a venue owner is told about Xero timesheet upload problems.
--
-- Owners see something only when they can act on it, or to learn whose hours
-- were not sent. Every internal reason (pay-ledger state, bucket keys, Xero
-- identifiers, provider errors) collapses into a short, plain message. The
-- raw readiness detail stays in the preparation run, submission run and
-- operational incidents for platform support.
module Application.Xero.Timesheets.OwnerMessage
    ( OwnerIssueAudience (..)
    , ownerIssueMessage
    , ownerIssueHint
    , ownerBlockedMessage
    , ownerSubmissionFailureMessage
    , ownerContactSupport
    ) where

import qualified Data.Text as Text
import IHP.Prelude

-- | Super admins may need the raw text to diagnose a venue in support mode.
data OwnerIssueAudience
    = VenueOwnerAudience
    | PlatformSupportAudience
    deriving (Eq, Show)

ownerContactSupport :: Text
ownerContactSupport = "We've been notified and will follow up."

-- | The message for one readiness issue. The staff name, when known, is the
-- person whose hours are affected.
ownerIssueMessage :: OwnerIssueAudience -> Maybe Text -> Text -> Text -> Text
ownerIssueMessage PlatformSupportAudience _ _ rawMessage = rawMessage
ownerIssueMessage VenueOwnerAudience staffName code rawMessage =
    case code of
        "no_active_xero_connection" -> "Connect Xero to upload timesheets."
        "xero_connection_not_active" -> "Reconnect Xero to upload timesheets."
        "missing_draft_pay_run" -> "Create a draft pay run in Xero for this pay period, then try again."
        "missing_payroll_calendar_selection" -> "Choose a pay period."
        "selected_period_key_mismatch" -> "Choose the pay period again."
        "missing_selected_payroll_calendar" -> "Bepis is still loading this pay calendar from Xero. Try again in a few minutes."
        "missing_reference_sync" -> "Bepis is still loading your details from Xero. Try again in a few minutes."
        "stale_reference_snapshot" -> "Bepis couldn't load your latest details from Xero. " <> ownerContactSupport
        "missing_approved_entries" -> "There are no approved timesheets in this pay period."
        "selection_changed" -> "Some timesheets changed. Review the shifts and try again."
        "entry_not_approved" -> "Unapproved timesheets in this pay period will not be uploaded."
        "staff_mapping_not_verified" -> "Staff who aren't matched to a Xero employee will not be uploaded."
        "imported_pay_item_previous_connection" -> "Some timesheets use a pay item from a previous Xero connection and will not be uploaded."
        "existing_xero_timesheet" ->
            forStaff "already has an approved timesheet in Xero for this pay period, so Bepis left it unchanged."
        "existing_xero_draft_timesheet" -> rawMessage
        -- Pay-ledger, pay-item, wage-source and approval-upgrade problems
        -- are never the owner's to diagnose.
        _ -> couldNotSend
  where
    forStaff detail = maybe ("A staff member " <> detail) (\name -> name <> " " <> detail) staffName
    couldNotSend = maybe "Some hours couldn't be sent to Xero. " (\name -> "We couldn't send " <> name <> "'s hours to Xero. ") staffName <> ownerContactSupport

-- | Owners get no internal hints; the message already says what to do.
ownerIssueHint :: OwnerIssueAudience -> Maybe Text -> Maybe Text
ownerIssueHint PlatformSupportAudience hint = hint
ownerIssueHint VenueOwnerAudience _ = Nothing

-- | A preparation that stopped before any Xero write. Only messages an owner
-- can act on are passed through; everything else is generic.
ownerBlockedMessage :: OwnerIssueAudience -> Text -> Text
ownerBlockedMessage PlatformSupportAudience rawMessage = rawMessage
ownerBlockedMessage VenueOwnerAudience rawMessage
    | rawMessage `elem` ownerActionableMessages = rawMessage
    | "already has a non-editable timesheet" `Text.isInfixOf` rawMessage =
        "A staff member already has an approved timesheet in Xero for this pay period. Remove it from the selection, or change it in Xero."
    | providerUnreachable rawMessage = "Bepis couldn't reach Xero. Try again in a few minutes."
    | otherwise = "Bepis couldn't prepare these timesheets for Xero. " <> ownerContactSupport

-- | Transient provider failures: the owner can simply retry.
providerUnreachable :: Text -> Bool
providerUnreachable rawMessage =
    any (`Text.isInfixOf` rawMessage)
        [ "provider request could not be completed"
        , "provider request returned status"
        , "provider response could not be read"
        , "Xero token refresh failed"
        , "Xero pay-run check failed"
        , "could not load trustworthy payroll state"
        , "state changed during submission"
        ]

-- | A submission that reached Xero and did not fully succeed.
ownerSubmissionFailureMessage :: OwnerIssueAudience -> Maybe Text -> Text
ownerSubmissionFailureMessage PlatformSupportAudience rawMessage =
    fromMaybe "Xero draft-timesheet submission did not complete successfully." rawMessage
ownerSubmissionFailureMessage VenueOwnerAudience rawMessage
    | maybe False providerUnreachable rawMessage = "Bepis couldn't reach Xero. Try again in a few minutes."
    | otherwise = "Some timesheets couldn't be sent to Xero. Check the staff below in Xero. " <> ownerContactSupport

-- | Blocked-preparation messages that tell the owner exactly what to do.
ownerActionableMessages :: [Text]
ownerActionableMessages =
    [ "Connect Xero before preparing draft timesheets."
    , "Reconnect Xero before preparing draft timesheets."
    , "This period no longer has a draft pay run in Xero. Close preparation and choose a current draft pay run."
    , "Choose a Xero pay period before preparing draft timesheets."
    , "Choose shifts and confirm before submitting."
    , "The selected shifts changed. Review the checklist and confirm again."
    , "Resolve staff matches before continuing."
    , "Choose a Xero account code before continuing."
    , "Choose a Xero account code."
    , "Choose a synced Xero account code from the dropdown."
    , "Choose a Xero account code before submitting; the missing managed pay items need one."
    , "Choose a linked active staff member from the current venue."
    , "Choose a synced Xero employee from this venue."
    , "Choose a Xero employee or Not paid through Xero."
    , "Choose a period and at least one shift before continuing."
    , "Preparation changed. Reopen Choose shifts and review again."
    , "Connect Xero before preparing payroll timesheets."
    , "Reconnect Xero before preparing payroll timesheets."
    , "Choose a current draft pay run in Xero before submitting timesheets."
    , "There are no approved timesheet entries in the selected period."
    , "There are no timesheet entries in the selected period."
    , "Xero preparation run was not found for this venue."
    , "That Xero employee is already mapped to another staff member."
    , "Choose a complete Xero pay period before preparing managed pay items."
    , "Choose a complete Xero pay period before submitting draft timesheets."
    ]
