-- | Rebuilds the demo company's test data after a reset. Reads, compares and
-- writes only what differs, so running it again changes nothing.
module Test.XeroLive.Seed
    ( SeedPerson (..)
    , Seeded (..)
    , objects
    , personName
    , seedDemoCompany
    , seedPeople
    ) where

import qualified Application.Script.XeroPayItemProbe as Probe
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import Data.Scientific (Scientific)
import qualified Data.Text as Text
import IHP.ControllerPrelude
import Test.XeroLive.Provider

data SeedPerson = SeedPerson
    { seedFirstName  :: !Text
    , seedBasis      :: !Text
    , seedCalendar   :: !Text
    , seedSalary     :: !(Maybe Scientific)
    -- | Left without super on purpose, to prove Bepis notices.
    , seedIncomplete :: !Bool
    }

seedPeople :: [SeedPerson]
seedPeople =
    [ SeedPerson "Parttime" "PARTTIME" "WEEKLY" Nothing False
    , SeedPerson "Leveltwo" "PARTTIME" "WEEKLY" Nothing False
    , SeedPerson "Casual" "CASUAL" "WEEKLY" Nothing False
    , SeedPerson "Salaried" "FULLTIME" "WEEKLY" (Just 70000) False
    , SeedPerson "Fortnightly" "FULLTIME" "FORTNIGHTLY" (Just 72000) False
    , SeedPerson "Incomplete" "PARTTIME" "WEEKLY" Nothing True
    ]

lastName :: Text
lastName = "Livesuite"

personName :: SeedPerson -> Text
personName person = person.seedFirstName <> " " <> lastName

data Seeded = Seeded
    { seededCalendars :: ![(Text, Text)]
    , seededEmployees :: ![(Text, Text)]
    , seededChanges   :: ![Text]
    }

seedDemoCompany :: Live -> Bool -> IO Seeded
seedDemoCompany live writes = do
    allowanceChanges <- seedAllowanceTypes live writes
    today <- utctDay <$> getCurrentTime
    calendars <- forM ["WEEKLY", "FORTNIGHTLY"] (seedCalendarOf live writes today)
    items <- payItems live
    funds <- objects "SuperFunds" <$> liveGet live "/Superfunds"
    listed <- objects "Employees" <$> liveGet live "/Employees"
    let ids = Ids
            { ordinaryRate = named "EarningsRates" "EarningsRateID" "Ordinary Hours" items
            , allowanceRate = named "EarningsRates" "EarningsRateID" allowanceName items
            , deduction = named "DeductionTypes" "DeductionTypeID" "Union Fees/Subscriptions" items
            , annualLeave = named "LeaveTypes" "LeaveTypeID" "Annual Leave" items
            , personalLeave = listToMaybe [identifier | leave <- objects "LeaveTypes" items, Just name <- [Probe.textField "Name" leave], "Personal" `Text.isPrefixOf` name, Just identifier <- [Probe.textField "LeaveTypeID" leave]]
            , superFund = listToMaybe (mapMaybe (Probe.textField "SuperFundID") funds)
            }
        calendarIds = [(calendarType, identifier) | (calendarType, Just identifier, _) <- calendars]
    employees <- forM seedPeople \person -> seedPerson live writes ids calendarIds listed person
    pure Seeded
        { seededCalendars = calendarIds
        , seededEmployees = [(name, identifier) | (name, Just identifier, _) <- employees]
        , seededChanges = allowanceChanges <> concat [changes | (_, _, changes) <- calendars] <> concat [changes | (_, _, changes) <- employees]
        }

data Ids = Ids
    { ordinaryRate, allowanceRate, deduction, annualLeave, personalLeave, superFund :: !(Maybe Text) }

allowanceName :: Text
allowanceName = "Allowances subject to tax withholding and super"

payItems :: Live -> IO Aeson.Object
payItems live = do
    reply <- liveGet live "/PayItems"
    case KeyMap.lookup "PayItems" reply of
        Just (Aeson.Object items) -> pure items
        _                         -> fail "PayItems: unexpected reply"

objects :: Text -> Aeson.Object -> [Aeson.Object]
objects key parent = [row | Aeson.Object row <- Probe.arrayField key parent]

named :: Text -> Text -> Text -> Aeson.Object -> Maybe Text
named section idKey name items =
    find ((== Just name) . fmap Text.strip . Probe.textField "Name") (objects section items) >>= Probe.textField idKey

need :: Text -> Maybe value -> IO value
need label = maybe (fail (cs ("The demo company has no " <> label))) pure

-- | Xero validates every pay item in a request, so both standard allowances
-- need a type, and the complete list is sent to be sure none is dropped.
seedAllowanceTypes :: Live -> Bool -> IO [Text]
seedAllowanceTypes live writes = do
    items <- payItems live
    let isUntyped rate = Probe.textField "EarningsType" rate == Just "ALLOWANCE" && isNothing (Probe.textField "AllowanceType" rate)
        untyped = filter isUntyped (objects "EarningsRates" items)
        typed rate = if isUntyped rate then KeyMap.insert "AllowanceType" (Aeson.String "LAUNDRY") rate else rate
        section name edit = (name, Aeson.toJSON (map (KeyMap.delete "UpdatedDateUTC" . edit) (objects (keyText name) items)))
        body = Aeson.Object (KeyMap.fromList [section "EarningsRates" typed, section "DeductionTypes" keep, section "ReimbursementTypes" keep, section "LeaveTypes" keep])
    if null untyped then pure [] else do
        when writes do
            void' (livePost live "/PayItems" body)
            after <- payItems live
            let total source = sum [length (objects name source) | name <- ["EarningsRates", "DeductionTypes", "ReimbursementTypes", "LeaveTypes"]]
            when (total after /= total items) (fail "Setting allowance types changed the number of pay items.")
        pure ["allowance types on " <> tshow (length untyped) <> " pay items"]
  where
    keep row = row
    keyText = \case
        "EarningsRates"      -> "EarningsRates"
        "DeductionTypes"     -> "DeductionTypes"
        "ReimbursementTypes" -> "ReimbursementTypes"
        _                    -> "LeaveTypes"

-- | The suite's own calendars, so its pay runs never touch other periods.
seedCalendarOf :: Live -> Bool -> Day -> Text -> IO (Text, Maybe Text, [Text])
seedCalendarOf live writes today calendarType = do
    existing <- findCalendar
    case existing of
        Just identifier -> pure (calendarType, Just identifier, [])
        Nothing | not writes -> pure (calendarType, Nothing, ["pay calendar " <> name])
        Nothing -> do
            let monday = addDays (negate (diffDays today (fromGregorian 2026 1 5) `mod` 14)) today
                start = addDays (-28) monday
            void' (livePost live "/PayrollCalendars" (Aeson.toJSON
                [Aeson.object ["Name" Aeson..= name, "CalendarType" Aeson..= calendarType, "StartDate" Aeson..= xeroDate start, "PaymentDate" Aeson..= xeroDate (addDays periodDays start)]]))
            created <- findCalendar >>= need name
            pure (calendarType, Just created, ["pay calendar " <> name])
  where
    name = "Bepis Live " <> Text.toTitle calendarType
    periodDays = if calendarType == "WEEKLY" then 7 else 14
    findCalendar = do
        reply <- liveGet live "/PayrollCalendars"
        pure (find ((== Just name) . fmap Text.strip . Probe.textField "Name") (objects "PayrollCalendars" reply) >>= Probe.textField "PayrollCalendarID")

seedPerson :: Live -> Bool -> Ids -> [(Text, Text)] -> [Aeson.Object] -> SeedPerson -> IO (Text, Maybe Text, [Text])
seedPerson live writes ids calendars listed person = case existing of
    Nothing | not writes -> pure (name, Nothing, ["employee " <> name])
    _ -> do
        ordinary <- need "Ordinary Hours pay item" ids.ordinaryRate
        calendar <- if writes then need (person.seedCalendar <> " suite calendar") (lookup person.seedCalendar calendars) else pure (fromMaybe "" (lookup person.seedCalendar calendars))
        let details = Aeson.object
                [ "PayrollCalendarID" Aeson..= calendar
                , "EmploymentType" Aeson..= ("EMPLOYEE" :: Text)
                , "IncomeType" Aeson..= ("SALARYANDWAGES" :: Text)
                , "TaxDeclaration" Aeson..= Aeson.object
                    [ "EmploymentBasis" Aeson..= person.seedBasis
                    , "TFNExemptionType" Aeson..= ("PENDING" :: Text)
                    , "TaxScaleType" Aeson..= ("REGULAR" :: Text)
                    , "AustralianResidentForTaxPurposes" Aeson..= True
                    , "ResidencyStatus" Aeson..= ("AUSTRALIANRESIDENT" :: Text)
                    , "TaxFreeThresholdClaimed" Aeson..= True
                    ]
                ]
        (employeeId, created) <- case existing of
            Just identifier -> pure (identifier, [])
            Nothing -> do
                reply <- livePost live "/Employees" (Aeson.toJSON [merge identity (merge (Aeson.object ["OrdinaryEarningsRateID" Aeson..= ordinary]) details)])
                identifier <- need "new employee id" (listToMaybe (objects "Employees" reply) >>= Probe.textField "EmployeeID")
                pure (identifier, ["employee " <> name])
        detailChanges <- ensure employeeId "details" details
        -- Xero refuses any template change until a line uses the employee's
        -- ordinary rate, so earnings come first. The allowance and deduction are
        -- lines Bepis does not manage, present to prove they survive.
        allowance <- need "allowance pay item" ids.allowanceRate
        deductionId <- need "deduction type" ids.deduction
        annual <- need "Annual Leave" ids.annualLeave
        personal <- need "Personal leave" ids.personalLeave
        earningsChanges <- ensureTemplate employeeId "EarningsLines" $
            [ Aeson.object ["EarningsRateID" Aeson..= ordinary, "CalculationType" Aeson..= ("ANNUALSALARY" :: Text), "AnnualSalary" Aeson..= salary, "NumberOfUnitsPerWeek" Aeson..= (38 :: Int)]
            | Just salary <- [person.seedSalary] ]
            <> [Aeson.object ["EarningsRateID" Aeson..= ordinary, "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text), "RatePerUnit" Aeson..= (30 :: Int)] | isNothing person.seedSalary]
            <> [Aeson.object ["EarningsRateID" Aeson..= allowance, "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text), "RatePerUnit" Aeson..= (12.5 :: Scientific), "NormalNumberOfUnits" Aeson..= (1 :: Int)]]
        superChanges <- if person.seedIncomplete then pure [] else do
            fund <- need "super fund" ids.superFund
            membership <- ensure employeeId "super membership" (Aeson.object ["SuperMemberships" Aeson..= [Aeson.object ["SuperFundID" Aeson..= fund, "EmployeeNumber" Aeson..= ("LIVE" <> Text.toUpper (Text.take 6 person.seedFirstName))]]])
            current <- readEmployee employeeId
            case listToMaybe (objects "SuperMemberships" current) >>= Probe.textField "SuperMembershipID" of
                Nothing | not writes -> pure membership
                memberId -> do
                    membershipId <- need "super membership" memberId
                    (membership <>) <$> ensureTemplate employeeId "SuperLines"
                        [Aeson.object ["SuperMembershipID" Aeson..= membershipId, "ContributionType" Aeson..= ("SGC" :: Text), "CalculationType" Aeson..= ("STATUTORY" :: Text), "ExpenseAccountCode" Aeson..= ("478" :: Text), "LiabilityAccountCode" Aeson..= ("826" :: Text)]]
        deductionChanges <- ensureTemplate employeeId "DeductionLines" [Aeson.object ["DeductionTypeID" Aeson..= deductionId, "CalculationType" Aeson..= ("FIXEDAMOUNT" :: Text), "Amount" Aeson..= (5 :: Int)]]
        leaveChanges <- if person.seedBasis == "CASUAL" then pure [] else ensureTemplate employeeId "LeaveLines"
            [ leaveLine annual 152 "PAIDOUT", leaveLine personal 76 "NOTPAIDOUT" ]
        pure (name, Just employeeId, created <> detailChanges <> superChanges <> earningsChanges <> deductionChanges <> leaveChanges)
  where
    name = personName person
    existing = find (\row -> Probe.textField "FirstName" row == Just person.seedFirstName && Probe.textField "LastName" row == Just lastName) listed >>= Probe.textField "EmployeeID"
    identity = Aeson.object
        [ "FirstName" Aeson..= person.seedFirstName
        , "LastName" Aeson..= lastName
        , "DateOfBirth" Aeson..= xeroDate (fromGregorian 1990 1 1)
        , "StartDate" Aeson..= xeroDate (fromGregorian 2026 1 5)
        , "Gender" Aeson..= ("F" :: Text)
        , "HomeAddress" Aeson..= Aeson.object ["AddressLine1" Aeson..= ("1 Test Street" :: Text), "City" Aeson..= ("Melbourne" :: Text), "Region" Aeson..= ("VIC" :: Text), "PostalCode" Aeson..= ("3000" :: Text), "Country" Aeson..= ("AUSTRALIA" :: Text)]
        ]
    fullTimeHours = if person.seedCalendar == "WEEKLY" then 38 else 76 :: Int
    leaveLine leaveTypeId hours payout = Aeson.object
        ["LeaveTypeID" Aeson..= (leaveTypeId :: Text), "CalculationType" Aeson..= ("BASEDONORDINARYEARNINGS" :: Text), "AnnualNumberOfUnits" Aeson..= (hours :: Int), "FullTimeNumberOfUnitsPerPeriod" Aeson..= fullTimeHours, "EntitlementFinalPayPayoutType" Aeson..= (payout :: Text)]
    readEmployee employeeId = do
        reply <- liveGet live ("/Employees/" <> employeeId)
        need name (listToMaybe (objects "Employees" reply))
    ensureTemplate employeeId section wanted = ensure employeeId section (Aeson.object ["PayTemplate" Aeson..= Aeson.Object (KeyMap.fromList [(keyOf section, Aeson.toJSON wanted)])])
    keyOf = \case
        "SuperLines"     -> "SuperLines"
        "EarningsLines"  -> "EarningsLines"
        "DeductionLines" -> "DeductionLines"
        _                -> "LeaveLines" :: Aeson.Key
    ensure employeeId label wanted = do
        current <- readEmployee employeeId
        if covers wanted (Aeson.Object current) then pure [] else do
            when writes do
                let keys = Aeson.object ["EmployeeID" Aeson..= employeeId, "FirstName" Aeson..= person.seedFirstName, "LastName" Aeson..= lastName, "DateOfBirth" Aeson..= xeroDate (fromGregorian 1990 1 1)]
                void' (livePost live ("/Employees/" <> employeeId) (Aeson.toJSON [merge keys wanted]))
                after <- readEmployee employeeId
                unless (covers wanted (Aeson.Object after)) (fail (cs (name <> ": Xero did not keep " <> label)))
            pure [name <> " " <> (label :: Text)]

merge :: Aeson.Value -> Aeson.Value -> Aeson.Value
merge (Aeson.Object left) (Aeson.Object right) = Aeson.Object (KeyMap.union left right)
merge _ right = right

void' :: IO a -> IO ()
void' action = action >>= const (pure ())
