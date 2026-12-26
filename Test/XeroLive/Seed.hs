-- | Rebuilds the demo company's test data after a reset. Reads, compares and
-- writes only what differs, so running it again changes nothing. Pay templates
-- are restored exactly: lines left by an earlier run are removed.
module Test.XeroLive.Seed
    ( SeedPerson (..)
    , Seeded (..)
    , objects
    , personName
    , seedDemoCompany
    , seedPeople
    ) where

import Application.Xero.GeneralPayItems (generalPayItemName, generalPayItems)
import qualified Application.Script.XeroPayItemProbe as Probe
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as KeyMap
import qualified Data.IORef as IORef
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
    -- | Found in the company, but neither Xero's demo data nor the suite's.
    , seededStrangers :: ![Text]
    -- | Put one test employee back to the seeded state.
    , seededRestore   :: !(Text -> IO ())
    }

seedDemoCompany :: Live -> Bool -> IO Seeded
seedDemoCompany live writes = do
    allowanceChanges <- seedAllowanceTypes live writes
    today <- utctDay <$> getCurrentTime
    calendars <- forM ["WEEKLY", "FORTNIGHTLY"] (seedCalendarOf live writes today)
    calendarNames <- mapMaybe (Probe.textField "Name") . objects "PayrollCalendars" <$> liveGet live "/PayrollCalendars"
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
        , seededStrangers = strangers "employee" (standardEmployees <> map personName seedPeople) (mapMaybe fullName listed)
            <> strangers "pay calendar" (["Weekly Calendar", "Fortnightly Calendar"] <> map calendarName ["WEEKLY", "FORTNIGHTLY"]) calendarNames
            <> strangers "pay item" (standardEarnings <> map generalPayItemName generalPayItems) (mapMaybe (Probe.textField "Name") (objects "EarningsRates" items))
        , seededRestore = \name -> do
            person <- need ("test employee called " <> name) (find ((== name) . personName) seedPeople)
            current <- objects "Employees" <$> liveGet live "/Employees"
            void' (seedPerson live True ids calendarIds current person)
        }
  where
    strangers kind known found = [kind <> " " <> name | name <- map tidy found, name `notElem` known]
    fullName row = (\first family -> first <> " " <> family) <$> Probe.textField "FirstName" row <*> Probe.textField "LastName" row
    tidy = Text.unwords . Text.words

-- | What a freshly reset Australian demo company contains.
standardEmployees, standardEarnings :: [Text]
standardEmployees = ["James Lebron", "Odette Garrison", "Oliver Gray", "Sally Martin", "Sonia Michaels", "Tracy Green"]
standardEarnings =
    [ "Allowances exempt from tax withholding and super", "Overtime Hours (exempt from super)", "Redundancy"
    , "Bonus (For work done outside normal hours)", "Paid Parental Leave", "Worker Compensation", "Ordinary Hours"
    , allowanceName, "Commission", "Lumpsum W", "Director Fees", "ETP Leave Earning"
    ]

calendarName :: Text -> Text
calendarName calendarType = "Bepis Live " <> Text.toTitle calendarType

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
                -- Every run posts two weeks and a fortnight, so start well back.
                start = addDays (-112) monday
            void' (livePost live "/PayrollCalendars" (Aeson.toJSON
                [Aeson.object ["Name" Aeson..= name, "CalendarType" Aeson..= calendarType, "StartDate" Aeson..= xeroDate start, "PaymentDate" Aeson..= xeroDate (addDays periodDays start)]]))
            created <- findCalendar >>= need name
            pure (calendarType, Just created, ["pay calendar " <> name])
  where
    name = calendarName calendarType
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
        -- Submitting Timesheets moves the ordinary rate to Bepis's own item. Move
        -- it back before the template drops that item's line.
        let details = Aeson.object
                [ "PayrollCalendarID" Aeson..= calendar
                , "OrdinaryEarningsRateID" Aeson..= ordinary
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
                reply <- livePost live "/Employees" (Aeson.toJSON [merge identity details])
                identifier <- need "new employee id" (listToMaybe (objects "Employees" reply) >>= Probe.textField "EmployeeID")
                pure (identifier, ["employee " <> name])
        latest <- readEmployee employeeId >>= IORef.newIORef
        let ensure = ensureOn latest employeeId
            ensureTemplate = ensureTemplateOn latest employeeId
        detailChanges <- ensure "details" details
        -- Xero refuses any template change until a line uses the employee's
        -- ordinary rate, so earnings come first. The allowance and deduction are
        -- lines Bepis does not manage, present to prove they survive.
        allowance <- need "allowance pay item" ids.allowanceRate
        deductionId <- need "deduction type" ids.deduction
        annual <- need "Annual Leave" ids.annualLeave
        personal <- need "Personal leave" ids.personalLeave
        earningsChanges <- ensureTemplate "EarningsLines" $
            [ Aeson.object ["EarningsRateID" Aeson..= ordinary, "CalculationType" Aeson..= ("ANNUALSALARY" :: Text), "AnnualSalary" Aeson..= salary, "NumberOfUnitsPerWeek" Aeson..= (38 :: Int)]
            | Just salary <- [person.seedSalary] ]
            <> [Aeson.object ["EarningsRateID" Aeson..= ordinary, "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text), "RatePerUnit" Aeson..= (30 :: Int)] | isNothing person.seedSalary]
            <> [Aeson.object ["EarningsRateID" Aeson..= allowance, "CalculationType" Aeson..= ("ENTEREARNINGSRATE" :: Text), "RatePerUnit" Aeson..= (12.5 :: Scientific), "NormalNumberOfUnits" Aeson..= (1 :: Int)] | paid]
        superChanges <- if person.seedIncomplete then ensureTemplate "SuperLines" [] else do
            fund <- need "super fund" ids.superFund
            membership <- ensure "super membership" (Aeson.object ["SuperMemberships" Aeson..= [Aeson.object ["SuperFundID" Aeson..= fund, "EmployeeNumber" Aeson..= ("LIVE" <> Text.toUpper (Text.take 6 person.seedFirstName))]]])
            current <- IORef.readIORef latest
            case listToMaybe (objects "SuperMemberships" current) >>= Probe.textField "SuperMembershipID" of
                Nothing | not writes -> pure membership
                memberId -> do
                    membershipId <- need "super membership" memberId
                    (membership <>) <$> ensureTemplate "SuperLines"
                        [Aeson.object ["SuperMembershipID" Aeson..= membershipId, "ContributionType" Aeson..= ("SGC" :: Text), "CalculationType" Aeson..= ("STATUTORY" :: Text), "ExpenseAccountCode" Aeson..= ("478" :: Text), "LiabilityAccountCode" Aeson..= ("826" :: Text)]]
        deductionChanges <- ensureTemplate "DeductionLines" [Aeson.object ["DeductionTypeID" Aeson..= deductionId, "CalculationType" Aeson..= ("FIXEDAMOUNT" :: Text), "Amount" Aeson..= (5 :: Int)] | paid]
        leaveChanges <- ensureTemplate "LeaveLines" $
            if person.seedBasis == "CASUAL" then [] else [leaveLine annual 152 "PAIDOUT", leaveLine personal 76 "NOTPAIDOUT"]
        pure (name, Just employeeId, created <> detailChanges <> superChanges <> earningsChanges <> deductionChanges <> leaveChanges)
  where
    name = personName person
    -- Xero won't post a pay run that pays someone without super.
    paid = not person.seedIncomplete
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
    ensureTemplateOn latest employeeId section wanted =
        ensureWhen (\current -> length (templateLines section current) == length wanted) latest employeeId section
            (Aeson.object ["PayTemplate" Aeson..= Aeson.Object (KeyMap.fromList [(keyOf section, Aeson.toJSON wanted)])])
    templateLines section current = case KeyMap.lookup "PayTemplate" current of
        Just (Aeson.Object template) -> objects section template
        _                            -> []
    ensureOn = ensureWhen (const True)
    keyOf = \case
        "SuperLines"     -> "SuperLines"
        "EarningsLines"  -> "EarningsLines"
        "DeductionLines" -> "DeductionLines"
        _                -> "LeaveLines" :: Aeson.Key
    ensureWhen exact latest employeeId label wanted = do
        current <- IORef.readIORef latest
        let matches row = exact row && (covers wanted (Aeson.Object row) || emptySection wanted)
        if matches current then pure [] else do
            when writes do
                let keys = Aeson.object ["EmployeeID" Aeson..= employeeId, "FirstName" Aeson..= person.seedFirstName, "LastName" Aeson..= lastName, "DateOfBirth" Aeson..= xeroDate (fromGregorian 1990 1 1)]
                void' (livePost live ("/Employees/" <> employeeId) (Aeson.toJSON [merge keys wanted]))
                after <- readEmployee employeeId
                IORef.writeIORef latest after
                unless (matches after) (fail (cs (name <> ": Xero did not keep " <> label)))
            pure [name <> " " <> (label :: Text)]

-- | Xero may leave an empty section out of its reply.
emptySection :: Aeson.Value -> Bool
emptySection = \case
    Aeson.Object wanted | Just (Aeson.Object template) <- KeyMap.lookup "PayTemplate" wanted -> all (== Aeson.toJSON ([] :: [Text])) (KeyMap.elems template)
    _ -> False

merge :: Aeson.Value -> Aeson.Value -> Aeson.Value
merge (Aeson.Object left) (Aeson.Object right) = Aeson.Object (KeyMap.union left right)
merge _ right = right

void' :: IO a -> IO ()
void' action = action >>= const (pure ())
