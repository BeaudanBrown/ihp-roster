module Application.PayRateSelection
    ( StaffEmploymentSelection (..)
    , StaffPayRateSelection (..)
    , ShiftTypePayRateSelection (..)
    ) where

import Application.Helper.Controller.Input (parseUUIDText)
import Application.Helper.NominalText
import qualified Data.Text as Text
import Generated.Types
import IHP.ModelSupport.Types (Id' (Id))
import IHP.Prelude

-- | The Employment Basis choice. Full-time staff are paid a dated salary, so
-- choosing it leaves the staff row's hourly basis unchanged.
data StaffEmploymentSelection
    = StaffEmploymentFullTime
    | StaffEmploymentHourly !StaffEmploymentBasisEnum
    deriving (Eq, Show)

instance NominalText StaffEmploymentSelection where
    renderNominalText StaffEmploymentFullTime           = "full-time"
    renderNominalText (StaffEmploymentHourly Permanent) = "permanent"
    renderNominalText (StaffEmploymentHourly Casual)    = "casual"
    parseNominalText = \case
        "full-time" -> Right StaffEmploymentFullTime
        "permanent" -> Right (StaffEmploymentHourly Permanent)
        "casual"    -> Right (StaffEmploymentHourly Casual)
        _           -> Left "Choose an employment basis from the list."

-- These intentionally distinct values prevent staff defaults and shift-type
-- overrides from crossing request boundaries while retaining the legacy wire.
data StaffPayRateSelection
    = StaffPayRateDefault
    | StaffPayRateRosterOnly
    | StaffPayRateLegacyUnresolved
    | StaffPayRateAward !(Id AwardLevel)
    | StaffPayRateXero !(Id XeroImportedPayItem)
    deriving (Eq, Show)

data ShiftTypePayRateSelection
    = ShiftTypePayRateDefault
    | ShiftTypePayRateRosterOnly
    | ShiftTypePayRateAward !(Id AwardLevel)
    | ShiftTypePayRateXero !(Id XeroImportedPayItem)
    deriving (Eq, Show)

instance NominalText StaffPayRateSelection where
    renderNominalText StaffPayRateDefault = ""
    renderNominalText StaffPayRateRosterOnly = ""
    renderNominalText StaffPayRateLegacyUnresolved = "legacy-unresolved"
    renderNominalText (StaffPayRateAward value) = "award:" <> tshow value
    renderNominalText (StaffPayRateXero value) = "xero:" <> tshow value
    parseNominalText "legacy-unresolved" = Right StaffPayRateLegacyUnresolved
    parseNominalText value = parsePayRate StaffPayRateRosterOnly StaffPayRateRosterOnly StaffPayRateAward StaffPayRateXero value

instance NominalText ShiftTypePayRateSelection where
    renderNominalText ShiftTypePayRateDefault = ""
    renderNominalText ShiftTypePayRateRosterOnly = "roster-only"
    renderNominalText (ShiftTypePayRateAward value) = "award:" <> tshow value
    renderNominalText (ShiftTypePayRateXero value) = "xero:" <> tshow value
    parseNominalText = parsePayRate ShiftTypePayRateDefault ShiftTypePayRateRosterOnly ShiftTypePayRateAward ShiftTypePayRateXero

parsePayRate :: value -> value -> (Id AwardLevel -> value) -> (Id XeroImportedPayItem -> value) -> Text -> Either Text value
parsePayRate defaultValue rosterOnlyValue awardValue xeroValue value
    | value == "" = Right defaultValue
    | value == "roster-only" = Right rosterOnlyValue
    | Just raw <- Text.stripPrefix "award:" value = maybe invalid (Right . awardValue . Id) (parseUUIDText raw)
    | Just raw <- Text.stripPrefix "xero:" value = maybe invalid (Right . xeroValue . Id) (parseUUIDText raw)
    | otherwise = invalid
  where
    invalid = Left "Choose a pay rate from the list, or leave the default selected."
