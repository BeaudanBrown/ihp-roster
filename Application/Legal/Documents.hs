module Application.Legal.Documents
    ( LegalDocument (..)
    , LegalDocumentKind (..)
    , LegalPublicConfig (..)
    , allLegalDocumentKinds
    , legalDocumentActionLabel
    , readLegalPublicConfig
    , readLegalDocument
    ) where

import qualified Data.Text as Text
import qualified Data.Text.IO as TextIO
import IHP.Prelude
import System.Environment (lookupEnv)

data LegalDocumentKind
    = TermsDocument
    | PrivacyDocument
    | RefundsDisputesDocument
    | CancellationDocument
    deriving (Eq, Show)

data LegalDocument = LegalDocument
    { legalDocumentKind  :: !LegalDocumentKind
    , legalDocumentTitle :: !Text
    , legalDocumentBody  :: !Text
    }

data LegalPublicConfig = LegalPublicConfig
    { legalBusinessName :: !Text
    , legalSupportEmail :: !Text
    }

allLegalDocumentKinds :: [LegalDocumentKind]
allLegalDocumentKinds =
    [ TermsDocument
    , PrivacyDocument
    , RefundsDisputesDocument
    , CancellationDocument
    ]

legalDocumentActionLabel :: LegalDocumentKind -> Text
legalDocumentActionLabel = \case
    TermsDocument           -> "Customer Terms"
    PrivacyDocument         -> "Privacy Policy"
    RefundsDisputesDocument -> "Refund and Dispute Policy"
    CancellationDocument    -> "Cancellation Policy"

readLegalDocument :: LegalDocumentKind -> IO LegalDocument
readLegalDocument kind = do
    LegalPublicConfig { legalBusinessName = businessName, legalSupportEmail = supportEmail } <- readLegalPublicConfig
    maybeFile <- cleanMaybe <$> lookupEnvText (legalDocumentFileEnv kind)
    body <- case maybeFile of
        Just filePath -> TextIO.readFile (cs filePath)
        Nothing       -> pure (defaultLegalDocumentBody businessName supportEmail kind)
    pure
        LegalDocument
            { legalDocumentKind = kind
            , legalDocumentTitle = legalDocumentActionLabel kind
            , legalDocumentBody = Text.strip body
            }

readLegalPublicConfig :: IO LegalPublicConfig
readLegalPublicConfig = do
    legalBusinessName <- envOrDefault "BEPIS_LEGAL_BUSINESS_NAME" "Bepis PTY LTD"
    legalSupportEmail <- envOrDefault "BEPIS_LEGAL_SUPPORT_EMAIL" "support@bepis.lol"
    pure LegalPublicConfig { .. }

legalDocumentFileEnv :: LegalDocumentKind -> String
legalDocumentFileEnv = \case
    TermsDocument           -> "BEPIS_LEGAL_TERMS_FILE"
    PrivacyDocument         -> "BEPIS_LEGAL_PRIVACY_FILE"
    RefundsDisputesDocument -> "BEPIS_LEGAL_REFUNDS_DISPUTES_FILE"
    CancellationDocument    -> "BEPIS_LEGAL_CANCELLATION_FILE"

envOrDefault :: String -> Text -> IO Text
envOrDefault name fallback =
    fromMaybe fallback . cleanMaybe <$> lookupEnvText name

lookupEnvText :: String -> IO (Maybe Text)
lookupEnvText name = fmap cs <$> lookupEnv name

cleanMaybe :: Maybe Text -> Maybe Text
cleanMaybe value =
    case Text.strip <$> value of
        Just "" -> Nothing
        cleaned -> cleaned

defaultLegalDocumentBody :: Text -> Text -> LegalDocumentKind -> Text
defaultLegalDocumentBody businessName supportEmail = \case
    TermsDocument ->
        Text.unlines
            [ businessName <> " customer terms"
            , "Last updated: 8 May 2026"
            , ""
            , businessName <> " (ACN 697 629 208) is a company registered in Australia. These terms are governed by the laws of Victoria, Australia."
            , ""
            , businessName <> " provides venue operations software and related support services for hospitality operators, including rostering, timesheets, leave and unavailability workflows, payroll-ready exports, and operational reference data."
            , ""
            , "Subscriptions are billed per venue. Launch subscription pricing is AUD 100 per venue per month unless a written order states otherwise."
            , ""
            , "Payments are processed through Stripe-hosted Checkout and Stripe-hosted Customer Portal pages. " <> businessName <> " does not collect or store card details, bank account details, ABNs, tax IDs, or billing addresses in the app."
            , ""
            , businessName <> " is not GST registered at launch. Amounts are not GST inclusive, and Stripe invoices should not be treated as tax invoices unless " <> businessName <> " later confirms GST registration and updated invoicing terms in writing."
            , ""
            , "Subscriptions may be cancelled through the Stripe Customer Portal where available, or by contacting " <> supportEmail <> ". Cancellation stops future renewal, and access ordinarily continues until the end of the current paid billing period unless otherwise agreed."
            , ""
            , "Customers may export available records from the service while they have access. After cancellation, customers may contact " <> supportEmail <> " to request reasonable export or deletion assistance, subject to lawful retention, backup, security, audit, and dispute-handling requirements."
            , ""
            , "Customers are responsible for authorised users, the lawfulness and accuracy of information entered into the service, and reviewing rosters, timesheets, approvals, and exports before relying on them for payroll, compliance, or accounting purposes."
            , ""
            , "The service may use public or licensed reference data, including Fair Work Commission Modern Awards Pay Database material and Victorian public holiday information, to support wage-rate and public-holiday features. Customers remain responsible for checking applicability before using outputs for payroll, compliance, or accounting purposes."
            , ""
            , "Support is available at " <> supportEmail <> "."
            , ""
            , "No promotions are currently offered unless stated in a written order or public offer."
            ]
    PrivacyDocument ->
        Text.unlines
            [ businessName <> " privacy policy"
            , "Last updated: 24 December 2026"
            , ""
            , businessName <> " (ACN 697 629 208) collects and handles personal information to provide rostering, timesheet, leave, unavailability, export, onboarding, billing, security, and support services."
            , ""
            , "The kinds of information handled by the service may include account details, venue records, worker profile information, roster information, leave and availability records, timesheet information, support records, export and audit records, technical logs, and minimal Stripe billing metadata."
            , ""
            , "Payment method details are handled by Stripe-hosted billing pages. " <> businessName <> " does not collect or store card or bank account details in the app."
            , ""
            , businessName <> " may disclose information to the relevant customer business and its authorised users, service providers that help operate the platform, Stripe for hosted payment and subscription billing services, Xero when a customer enables Xero integrations, professional advisers, and where required or authorised by law."
            , ""
            , "If you choose to connect Google Calendar, " <> businessName <> " creates a separate \"Bepis shifts\" calendar in your Google account and sends Google your shift type, venue, roster group, shift times and a link to Bepis. Google may process this information outside Australia. We store an encrypted access credential and the identifiers of the calendar and events we create. We cannot see your other calendars or events, and we use this access only to keep your shifts up to date. Disconnecting in your Bepis profile deletes the calendar where Google allows it, and removes the credential from our live systems. Backup copies expire on our normal schedule."
            , ""
            , "The service may import public or licensed reference data such as Fair Work Commission Modern Awards Pay Database material and Victorian public holiday information. These reference-data imports are used to support service features and are not used as customer-data processors unless a future integration sends personal information to them."
            , ""
            , businessName <> " keeps personal information while needed to provide the service, support customers, maintain security and audit records, resolve disputes, meet legal obligations, and operate backups. When personal information is no longer needed for those purposes, " <> businessName <> " will take reasonable steps to destroy, de-identify, or put it beyond use where lawful and practical."
            , ""
            , "After cancellation, customers may request export or deletion assistance by contacting " <> supportEmail <> ". Some information may be retained where required or permitted for legal, security, backup, audit, or dispute-handling reasons."
            , ""
            , "Privacy questions, access requests, correction requests, and complaints can be sent to " <> supportEmail <> "."
            ]
    RefundsDisputesDocument ->
        Text.unlines
            [ businessName <> " refund and dispute policy"
            , "Last updated: 8 May 2026"
            , ""
            , "Refund or billing dispute requests should be sent to " <> supportEmail <> "."
            , ""
            , businessName <> " aims to respond to refund and billing dispute requests within 5 business days."
            , ""
            , businessName <> " will review the venue subscription record, Stripe payment status, service access, customer agreement, and any relevant support history before deciding whether a refund or credit applies."
            , ""
            , "Subscription fees are generally charged for access to the service for the relevant billing period. Refunds are not automatic for change of mind, unused time, or a decision to stop using the service during a paid period."
            , ""
            , "Billing errors, duplicate charges, service-impact issues, or other exceptional circumstances may be assessed case by case."
            , ""
            , businessName <> " sells software subscriptions and related support services, not physical goods, so physical return processes do not apply."
            , ""
            , "No promotions are currently offered unless stated in a written order or public offer."
            , ""
            , "If a payment is disputed through a bank, card network, or Stripe process, " <> businessName <> " may provide relevant subscription, payment, and service-access records through that process."
            ]
    CancellationDocument ->
        Text.unlines
            [ businessName <> " cancellation policy"
            , "Last updated: 8 May 2026"
            , ""
            , "Venue subscriptions may be cancelled through the Stripe Customer Portal where available, or by contacting " <> supportEmail <> "."
            , ""
            , "Cancellation stops future renewal according to the Stripe subscription state and the customer agreement. Access ordinarily continues until the end of the current paid subscription period unless otherwise agreed."
            , ""
            , "Cancellation does not automatically create a refund for unused time in the current paid period. Refund requests are handled under the refund and dispute policy."
            , ""
            , "If a subscription is unpaid or payment fails, " <> businessName <> " may restrict billing-related functionality, request updated payment details, or suspend access according to the customer agreement and operational circumstances."
            , ""
            , "Customers should export any records they need before access ends. Customers may contact " <> supportEmail <> " to request reasonable export or deletion assistance. Some records may be retained after cancellation where required or permitted for legal, audit, backup, dispute, security, or operational reasons."
            , ""
            , "Ordinary Australian use of the service has no product-specific export restriction. Customers must not use the service in a way that breaches applicable law."
            ]
