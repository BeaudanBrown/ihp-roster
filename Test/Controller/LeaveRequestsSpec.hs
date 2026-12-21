module Test.Controller.LeaveRequestsSpec where

import qualified Application.Helper.FrontendContract.Surface.LeaveRequests.Live as LeaveLive
import Application.Helper.FrontendContract.Surface.LeaveRequests.Resource
import Application.Helper.FrontendContract.Surface.Profile.Resource (staffLeaveRequestsResource)
import qualified Application.Helper.FrontendContract.Surface.Roster.Live as RosterLive
import Application.Helper.LiveUpdate
import Application.Helper.RosterGroups (ensureVenueDefaultRosterGroup)
import Application.Helper.SurfaceResource
import Config
import Control.Exception.Safe (SomeException, try)
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.KeyMap as AesonKeyMap
import qualified Data.ByteString.Lazy.Char8 as LByteString
import qualified Data.Set as Set
import qualified Data.Text as Text
import Data.Time.Calendar (addDays, fromGregorian)
import Data.Time.Clock (UTCTime (..), getCurrentTime, secondsToDiffTime)
import Generated.Types
import IHP.ControllerPrelude
import IHP.FrameworkConfig
import IHP.HaskellSupport
import IHP.ModelSupport (inputValue)
import IHP.Prelude
import IHP.Hspec
import IHP.Test.Mocking
import Network.HTTP.Types.Status
import Network.Wai (Response, responseHeaders, responseStatus)
import Test.Hspec
import Test.Support
import Test.Support.Concurrency (runConcurrentActionsFromBarrier)
import Web.FrontController ()
import Web.LeaveRequests.Blackouts (currentVenueCalendarDay)
import Web.LeaveRequests.Mutations (LeaveReviewDecision (..),
                                    leaveReviewTouchedResources)
import Web.Routes
import Web.Types
import Web.LeaveRequests.Policy (LeavePolicyConflicts (..))
import Web.View.LeaveRequests.Index (leavePendingCountFragmentId, leaveApprovedCountFragmentId, leaveDeniedCountFragmentId, leaveArchiveCountFragmentId)
import Web.View.LeaveRequests.Policy (PolicyAudience (..), PolicyRow (..), policyRows)

leaveTabCountShouldBe :: Response -> Text -> Text -> Int -> Expectation
leaveTabCountShouldBe response label countId count = do
    body <- responseBody response
    let bodyText = cs (LByteString.unpack body)
        tab = fst (Text.breakOn "</button>" (snd (Text.breakOn ("id=\"leave-" <> Text.toLower label <> "-tab\"") bodyText)))
    tab `shouldSatisfy` Text.isInfixOf ("aria-label=\"" <> label <> "\"")
    tab `shouldSatisfy` Text.isInfixOf ("aria-describedby=\"" <> countId <> "\"")
    tab `shouldSatisfy` Text.isInfixOf ("id=\"" <> countId <> "\">" <> tshow count <> "</span>")

confirmationTokenFrom :: Response -> IO Text
confirmationTokenFrom response = do
    body <- cs . LByteString.unpack <$> responseBody response
    let marker = "name=\"policyToken\" value=\""
    body `shouldSatisfy` Text.isInfixOf marker
    let token = Text.takeWhile (/= '"') (snd (Text.breakOnEnd marker body))
    token `shouldNotBe` ""
    pure token

-- Leave activity is decided on the venue's local calendar day, which runs ahead
-- of the UTC date for part of every day, so fixtures must derive "today" here.
currentVenueDayOf :: (?modelContext :: ModelContext) => Venue -> IO Day
currentVenueDayOf venue = do
    venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
    currentVenueCalendarDay venueConfig

tests :: Spec
tests = aroundAll withDatabaseTestContext do
    describe "LeaveRequestsController" do
        it "redirects unauthenticated users through shared controller middleware" $ withContext do
            let requestId = "00000000-0000-0000-0000-000000000000" :: Id LeaveRequest
            actionResponsesShouldHaveStatus status302
                [ ("index", callAction LeaveRequestsAction)
                , ("content fragment", callAction ShowleaveRequestsContentLiveFragmentAction)
                , ("new staff request dialog", callAction NewStaffLeaveRequestAction)
                , ("create staff request", callAction CreateStaffLeaveRequestAction)
                , ("create request", callAction CreateLeaveRequestAction)
                , ("approve", callAction ApproveLeaveRequestAction { leaveRequestId = requestId })
                , ("deny", callAction DenyLeaveRequestAction { leaveRequestId = requestId })
                ]

        it "provides venue-scoped inclusive unavailability blackout persistence" $ withContext do
            relations <- sqlQuery
                "SELECT to_regclass('unavailability_blackouts')::text"
                ()
            relations `shouldBe` [Only (Just ("unavailability_blackouts" :: Text))]

        it "lets venue admins create inclusive blackout periods" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Create Venue"
                admin <- createUserRecord "blackout-create-admin@example.com" "admin" True
                owner <- createUserRecord "blackout-create-owner@example.com" "admin" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- createVenueMembershipRecord venue owner VenueOwner
                today <- currentVenueDayOf venue
                let firstBlockedDate = addDays 2 today
                let lastBlockedDate = addDays 4 today

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateUnavailabilityBlackoutAction
                        [ ("startDate", cs (tshow firstBlockedDate))
                        , ("endDate", cs (tshow lastBlockedDate))
                        , ("reason", "Annual stocktake")
                        ]

                response `responseStatusShouldBe` status302
                blackout <- query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                blackout.startDate `shouldBe` firstBlockedDate
                blackout.endDate `shouldBe` lastBlockedDate
                blackout.reason `shouldBe` "Annual stocktake"

                ownerResponse <- withPasskeyVerifiedUserAndCurrentVenue owner venue.id do
                    callActionWithParams CreateUnavailabilityBlackoutAction
                        [ ("startDate", cs (tshow (addDays 1 lastBlockedDate)))
                        , ("endDate", cs (tshow (addDays 1 lastBlockedDate)))
                        , ("reason", "Owner closure")
                        ]
                ownerResponse `responseStatusShouldBe` status302
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 2)

        it "accepts a start on venue-local today" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Venue Local Today"
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- config |> set #timezone "Etc/GMT+12" |> updateRecord
                admin <- createUserRecord "blackout-local-admin@example.com" "admin" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                now <- getCurrentTime
                venueToday :: Day <- sqlQueryScalar "SELECT (?::timestamptz AT TIME ZONE 'Etc/GMT+12')::date" (Only now)

                response <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateUnavailabilityBlackoutAction
                        [ ("startDate", cs (tshow venueToday))
                        , ("endDate", cs (tshow venueToday))
                        , ("reason", "Local calendar date")
                        ]

                response `responseStatusShouldBe` status302
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 1)

        it "enforces staff-visible reason and 366-day inclusive limits" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Validation Venue"
                admin <- createUserRecord "blackout-validation-admin@example.com" "admin" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                let submit endDate reason = withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                        callActionWithParams CreateUnavailabilityBlackoutAction
                            [ ("startDate", cs (tshow today))
                            , ("endDate", cs (tshow endDate))
                            , ("reason", reason)
                            ]

                _ <- submit today " x "
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 0)
                _ <- submit (addDays 366 today) "Too long"
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 0)
                whitespaceResult <- (try $
                    newRecord @UnavailabilityBlackout
                        |> set #venueId (unpackId venue.id)
                        |> set #startDate today
                        |> set #endDate today
                        |> set #reason "   "
                        |> createRecord) :: IO (Either SomeException UnavailabilityBlackout)
                whitespaceResult `shouldSatisfy` either (const True) (const False)
                let maximumReason = cs (Text.replicate 160 "r")
                validResponse <- submit (addDays 365 today) maximumReason
                validResponse `responseStatusShouldBe` status302
                saved <- query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                Text.length saved.reason `shouldBe` 160
                saved.endDate `shouldBe` addDays 365 today

        it "rejects inclusive blackout overlaps while allowing the next date" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Overlap Venue"
                admin <- createUserRecord "blackout-overlap-admin@example.com" "admin" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                today <- currentVenueDayOf venue
                let firstBlockedDate = addDays 2 today
                let lastBlockedDate = addDays 4 today
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate firstBlockedDate
                    |> set #endDate lastBlockedDate
                    |> set #reason "Existing closure"
                    |> createRecord

                overlapResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateUnavailabilityBlackoutAction
                            [ ("startDate", cs (tshow lastBlockedDate))
                            , ("endDate", cs (tshow (addDays 1 lastBlockedDate)))
                            , ("reason", "Overlapping closure")
                            ]
                overlapResponse `responseStatusShouldBe` status200
                overlapResponse `responseBodyShouldContain` "Blackout periods cannot overlap"
                overlapResponse `responseBodyShouldContain` "Overlapping closure"
                overlapResponse `responseBodyShouldContain` "invalid-feedback"
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 1)

                adjacentResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams CreateUnavailabilityBlackoutAction
                        [ ("startDate", cs (tshow (addDays 1 lastBlockedDate)))
                        , ("endDate", cs (tshow (addDays 1 lastBlockedDate)))
                        , ("reason", "Adjacent closure")
                        ]
                adjacentResponse `responseStatusShouldBe` status302
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 2)

        it "serializes the fifth place across different staff and counts people, not requests" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Fifth place race"
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- config |> set #unavailableStaffWarningThreshold (Just 5) |> set #unavailableStaffDailyMaximum (Just 5) |> updateRecord
                day <- addDays 2 <$> currentVenueCalendarDay config
                let end = addDays 1 day
                forM_ ["One", "Two", "Three", "Four"] \name -> do
                    staff <- createStaffRecord venue Nothing name "Present"
                    _ <- createLeaveRequestRecord venue staff day end LeaveRequestStatusEnumApproved
                    pure ()
                let setup name = do
                        user <- createUserRecord (name <> "@example.com") "staff" True
                        _ <- createVenueMembershipRecord venue user Worker
                        staff <- createStaffRecord venue (Just user) name "Racer"
                        pure (user, staff)
                (first, firstStaff) <- setup "first-racer"
                (second, _) <- setup "second-racer"
                let submit user = withUserAndCurrentVenue user venue.id do
                        callActionWithParams CreateLeaveRequestAction
                            [("responseContext", "self-service"), ("startDate", cs (tshow day)), ("endDate", cs (tshow end)), ("notes", "Race")]
                results <- runConcurrentActionsFromBarrier [submit first, submit second]
                lefts results `shouldSatisfy` null
                admitted <- query @LeaveRequest |> filterWhere (#status, LeaveRequestStatusEnumPending) |> fetchOne
                let winner = if admitted.staffId == unpackId firstStaff.id then first else second
                _ <- submit winner
                query @LeaveRequest |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 6)
                manager <- createUserRecord "race-manager@example.com" "manager" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createStaffRecord venue (Just manager) "Race" "Manager"
                fragment <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("fragment", "leave-availability-warnings")]
                fragment `responseBodyShouldContain` "5 staff unavailable"

        it "serializes concurrent overlapping blackout creation" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Concurrent Blackout Venue"
                admin <- createUserRecord "concurrent-blackout-admin@example.com" "admin" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                today <- currentVenueDayOf venue
                let createAction reason = withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                        callActionWithParams CreateUnavailabilityBlackoutAction
                            [ ("startDate", cs (tshow (addDays 2 today)))
                            , ("endDate", cs (tshow (addDays 4 today)))
                            , ("reason", reason)
                            ]

                results <- runConcurrentActionsFromBarrier
                    [createAction "Concurrent closure one", createAction "Concurrent closure two"]

                lefts results `shouldSatisfy` null
                mapM_ (`responseStatusShouldBe` status302) (rights results)
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 1)

        it "uses effective staff ownership with actual founder audit attribution" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Impersonated Self-Service Leave Venue"
                founder <- createUserRecordWithPlatformRole "leave-impersonated-founder@example.com" "staff" (Just SuperAdmin) True
                worker <- createUserRecord "leave-impersonated-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue worker Worker
                staff <- createStaffRecord venue (Just worker) "Leave" "Worker"
                today <- currentVenueDayOf venue

                response <- withPasskeyVerifiedUserAndCurrentVenue founder venue.id do
                    _ <- callActionWithParams
                        StartSupportImpersonationAction
                        [("userId", cs (inputValue worker.id))]
                    callActionWithParams CreateLeaveRequestAction
                        [ ("responseContext", "self-service")
                        , ("startDate", cs (tshow (addDays 2 today)))
                        , ("endDate", cs (tshow (addDays 3 today)))
                        , ("notes", "Effective worker request")
                        ]

                response `responseStatusShouldBe` status302
                leaveRequest <- query @LeaveRequest |> fetchOne
                leaveRequest.staffId `shouldBe` unpackId staff.id
                leaveEvent <- query @LeaveRequestEvent |> filterWhere (#eventType, LeaveRequestEventTypeEnumCreated) |> fetchOne
                leaveEvent.actorUserId `shouldBe` unpackId founder.id
                leaveEvent.payload `shouldSatisfy` \case
                    Aeson.Object payload -> case AesonKeyMap.lookup "requestContext" payload of
                        Just (Aeson.Object requestContext) ->
                            AesonKeyMap.lookup "accessMode" requestContext == Just (Aeson.String "impersonation")
                                && AesonKeyMap.lookup "effectiveUserId" requestContext == Just (Aeson.toJSON worker.id)
                        _ -> False
                    _ -> False

        it "rejects a self-service unavailable range at inclusive blackout boundaries with the visible reason" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Submission Venue"
                worker <- createUserRecord "blackout-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue worker Worker
                staff <- createStaffRecord venue (Just worker) "Blocked" "Worker"
                today <- currentVenueDayOf venue
                let blockedDate = addDays 3 today
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate blockedDate
                    |> set #endDate blockedDate
                    |> set #reason "Annual fire inspection"
                    |> createRecord

                blockedResponse <- withUserAndCurrentVenue worker venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("responseContext", "self-service")
                            , ("startDate", cs (tshow blockedDate))
                            , ("endDate", cs (tshow (addDays 1 blockedDate)))
                            , ("notes", "Need this date")
                            ]
                blockedResponse `responseStatusShouldBe` status200
                blockedResponse `responseBodyShouldContain` "Annual fire inspection"
                blockedResponse `responseBodyShouldContain` "Need this date"
                blockedResponse `responseBodyShouldContain` "Venue limits exceeded"
                blockedResponse `responseBodyShouldContain` "<th scope=\"col\">Unavailable staff</th>"
                blockedResponse `responseBodyShouldNotContain` "&lt;table"
                blockedResponse `responseBodyShouldNotContain` "Add anyway"
                query @LeaveRequest |> filterWhere (#staffId, unpackId staff.id) |> fetchCount >>= (`shouldBe` 0)

                beforeResponse <- withUserAndCurrentVenue worker venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("responseContext", "self-service")
                            , ("startDate", cs (tshow (addDays (-1) blockedDate)))
                            , ("endDate", cs (tshow blockedDate))
                            , ("notes", "Boundary before")
                            ]
                beforeResponse `responseStatusShouldBe` status200
                query @LeaveRequest |> filterWhere (#staffId, unpackId staff.id) |> fetchCount >>= (`shouldBe` 1)

        it "tabulates policy conflicts by day, merging identical consecutive rows per audience" $ withContext do
            let day = fromGregorian 2099 11
                draft = newRecord @LeaveRequest |> set #startDate (day 9) |> set #endDate (day 16)
                blackout = newRecord @UnavailabilityBlackout |> set #startDate (day 1) |> set #endDate (day 11) |> set #reason "Stocktake"
                conflicts = LeavePolicyConflicts [blackout] [(day 10, 3, 2), (day 11, 3, 2), (day 12, 3, 2), (day 13, 4, 2), (day 15, 3, 2)]
                row first lastDay blackoutCell capacityCell = PolicyRow (day first) (day lastDay) blackoutCell capacityCell
            policyRows ManagerPolicyAudience draft conflicts `shouldBe`
                [ row 9 9 "Stocktake" "—"
                , row 10 11 "Stocktake" "3 (maximum 2)"
                , row 12 12 "—" "3 (maximum 2)"
                , row 13 13 "—" "4 (maximum 2)"
                , row 15 15 "—" "3 (maximum 2)"
                ]
            policyRows StaffPolicyAudience draft conflicts `shouldBe`
                [ row 9 9 "Stocktake" "—"
                , row 10 11 "Stocktake" "Daily maximum reached"
                , row 12 13 "—" "Daily maximum reached"
                , row 15 15 "—" "Daily maximum reached"
                ]

        it "previews scoped exceptions without writing, retains the draft and consumes confirmation only once" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout No Override Venue"
                manager <- createUserRecord "blackout-manager@example.com" "manager" True
                superAdmin <- createUserRecordWithPlatformRole "blackout-support@example.com" "staff" (Just SuperAdmin) True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Target" "Staff"
                today <- currentVenueDayOf venue
                let blockedDate = addDays 5 today
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- config |> set #unavailableStaffWarningThreshold Nothing |> set #unavailableStaffDailyMaximum (Just 1) |> updateRecord
                counted <- createStaffRecord venue Nothing "Existing" "Person"
                _ <- createLeaveRequestRecord venue counted blockedDate (addDays 1 blockedDate) LeaveRequestStatusEnumApproved
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate blockedDate
                    |> set #endDate blockedDate
                    |> set #reason "Mandatory training day"
                    |> createRecord
                let requestParams =
                        [ ("staffId", cs (tshow staff.id))
                        , ("origin", "page")
                        , ("startDate", cs (tshow blockedDate))
                        , ("endDate", cs (tshow (addDays 1 blockedDate)))
                        , ("notes", "Manager entry")
                        ]

                managerResponse <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction requestParams
                managerResponse `responseStatusShouldBe` status200
                managerResponse `responseBodyShouldContain` "Mandatory training day"

                supportResponse <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction requestParams
                supportResponse `responseStatusShouldBe` status200
                supportResponse `responseBodyShouldContain` "Mandatory training day"
                managerResponse `responseBodyShouldContain` "Venue limits exceeded"
                managerResponse `responseBodyShouldContain` "Target Staff</strong> · "
                managerResponse `responseBodyShouldContain` "2 (maximum 1)"
                managerResponse `responseBodyShouldContain` "Add anyway"
                managerResponse `responseBodyShouldContain` "Back to edit"
                supportResponse `responseBodyShouldContain` "Add anyway"
                token <- confirmationTokenFrom managerResponse
                let decision edit = [("policyToken", cs token), ("returnToEdit", edit)]
                back <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (requestParams <> decision "true")
                back `responseBodyShouldContain` "Manager entry"
                back `responseBodyShouldNotContain` "Add anyway"
                wrongActor <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    callActionWithParams CreateStaffLeaveRequestAction (requestParams <> decision "false")
                wrongActor `responseBodyShouldContain` "no longer valid"
                query @LeaveRequest |> filterWhere (#staffId, unpackId staff.id) |> fetchCount >>= (`shouldBe` 0)
                supportManagementResponse <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    callActionWithParams CreateUnavailabilityBlackoutAction
                        [ ("startDate", cs (tshow (addDays 1 blockedDate)))
                        , ("endDate", cs (tshow (addDays 1 blockedDate)))
                        , ("reason", "Support override period")
                        ]
                supportManagementResponse `responseStatusShouldBe` status302
                confirmed <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callActionWithParams CreateStaffLeaveRequestAction (requestParams <> decision "false")
                confirmed `responseStatusShouldBe` status302
                _ <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callActionWithParams CreateStaffLeaveRequestAction (requestParams <> decision "false")
                query @UnavailabilityBlackout |> filterWhere (#venueId, unpackId venue.id) |> fetchCount >>= (`shouldBe` 2)
                requests <- query @LeaveRequest |> filterWhere (#staffId, unpackId staff.id) |> fetch
                map (.status) requests `shouldBe` [LeaveRequestStatusEnumApproved]
                query @LeaveRequestEvent |> fetchCount >>= (`shouldBe` 2)
                audit <- query @AuditEvent |> filterWhere (#eventType, "leave_policy_override") |> fetchOne
                audit.actorUserId `shouldBe` unpackId manager.id
                tshow audit.payload `shouldSatisfy` Text.isInfixOf "Mandatory training day"
                tshow audit.payload `shouldSatisfy` Text.isInfixOf "projected"

        it "rechecks denied approval against a worse overage, then approves that request once" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Approval policy venue"
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- config |> set #unavailableStaffWarningThreshold Nothing |> set #unavailableStaffDailyMaximum (Just 1) |> updateRecord
                manager <- createUserRecord "reinstating@example.com" "manager" True
                _ <- createVenueMembershipRecord venue manager Manager
                day <- addDays 2 <$> currentVenueCalendarDay config
                let end = addDays 1 day
                counted <- createStaffRecord venue Nothing "Already" "Counted"
                target <- createStaffRecord venue Nothing "Approval" "Target"
                _ <- createLeaveRequestRecord venue counted day end LeaveRequestStatusEnumPending
                draft <- createLeaveRequestRecord venue target day end LeaveRequestStatusEnumDenied
                let submit params = withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            callActionWithParams (ApproveLeaveRequestAction draft.id) params
                    confirm token = submit [("policyToken", cs token), ("returnToEdit", "false")]
                preview <- submit []
                preview `responseBodyShouldContain` "2 (maximum 1)"
                preview `responseBodyShouldContain` "Approve anyway"
                preview `responseBodyShouldContain` "Back to review"
                oldToken <- confirmationTokenFrom preview
                other <- createStaffRecord venue Nothing "Other" "Person"
                _ <- createLeaveRequestRecord venue other day end LeaveRequestStatusEnumApproved
                worse <- confirm oldToken
                worse `responseBodyShouldContain` "3 (maximum 1)"
                before <- fetch draft.id
                before.status `shouldBe` LeaveRequestStatusEnumDenied
                token <- confirmationTokenFrom worse
                _ <- confirm token
                _ <- confirm token
                after <- fetch draft.id
                after.status `shouldBe` LeaveRequestStatusEnumApproved
                query @LeaveRequest |> fetchCount >>= (`shouldBe` 3)
                exceptions <- query @AuditEvent |> filterWhere (#eventType, "leave_policy_override") |> fetch
                map (.actorUserId) exceptions `shouldBe` [unpackId manager.id]
                map (.targetId) exceptions `shouldBe` [unpackId draft.id]

        it "lets admins edit and remove blackouts while managers cannot manage them" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Manage Venue"
                foreignVenue <- createVenueWithConfig "Foreign Blackout Manage Venue"
                admin <- createUserRecord "blackout-manage-admin@example.com" "admin" True
                manager <- createUserRecord "blackout-manage-manager@example.com" "manager" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- createVenueMembershipRecord foreignVenue admin VenueAdmin
                _ <- createVenueMembershipRecord venue manager Manager
                today <- currentVenueDayOf venue
                blackout <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate (addDays 2 today)
                    |> set #endDate (addDays 3 today)
                    |> set #reason "Original reason"
                    |> createRecord

                managerResponse <- withPasskeyVerifiedUserAndCurrentVenue manager venue.id do
                    callActionWithParams (UpdateUnavailabilityBlackoutAction blackout.id)
                        [ ("startDate", cs (tshow (addDays 3 today)))
                        , ("endDate", cs (tshow (addDays 4 today)))
                        , ("reason", "Manager changed")
                        ]
                managerResponse `responseStatusShouldBe` status302
                managerRejected <- fetch blackout.id
                managerRejected.reason `shouldBe` "Original reason"

                crossVenueResponse <- withPasskeyVerifiedUserAndCurrentVenue admin foreignVenue.id do
                    callActionWithParams (UpdateUnavailabilityBlackoutAction blackout.id)
                        [ ("startDate", cs (tshow (addDays 3 today)))
                        , ("endDate", cs (tshow (addDays 4 today)))
                        , ("reason", "Cross venue change")
                        ]
                crossVenueResponse `responseStatusShouldBe` status403
                crossVenueRejected <- fetch blackout.id
                crossVenueRejected.reason `shouldBe` "Original reason"

                updateResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callActionWithParams (UpdateUnavailabilityBlackoutAction blackout.id)
                        [ ("startDate", cs (tshow (addDays 3 today)))
                        , ("endDate", cs (tshow (addDays 4 today)))
                        , ("reason", "Updated closure")
                        ]
                updateResponse `responseStatusShouldBe` status302
                updated <- fetch blackout.id
                updated.startDate `shouldBe` addDays 3 today
                updated.endDate `shouldBe` addDays 4 today
                updated.reason `shouldBe` "Updated closure"

                deleteResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction (DeleteUnavailabilityBlackoutAction blackout.id)
                deleteResponse `responseStatusShouldBe` status302
                query @UnavailabilityBlackout |> filterWhere (#id, blackout.id) |> fetchCount >>= (`shouldBe` 0)

        it "renders active blackout visibility by role and pre-existing exceptions for admins" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Blackout Visibility Venue"
                admin <- createUserRecord "blackout-visibility-admin@example.com" "admin" True
                manager <- createUserRecord "blackout-visibility-manager@example.com" "manager" True
                worker <- createUserRecord "blackout-visibility-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue admin VenueAdmin
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue worker Worker
                staff <- createStaffRecord venue (Just worker) "Visible" "Worker"
                today <- currentVenueDayOf venue
                existingRequest <- createLeaveRequestRecord venue staff today (addDays 1 today) LeaveRequestStatusEnumApproved
                activeBlackout <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate today
                    |> set #endDate (addDays 1 today)
                    |> set #reason "Kitchen renovation"
                    |> createRecord
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate (addDays (-3) today)
                    |> set #endDate (addDays (-1) today)
                    |> set #reason "Ended closure"
                    |> createRecord

                retainedRequest <- fetch existingRequest.id
                inputValue retainedRequest.status `shouldBe` "approved"
                adminResponse <- withPasskeyVerifiedUserAndCurrentVenue admin venue.id do
                    callAction LeaveRequestsAction
                adminResponse `responseBodyShouldContain` "Kitchen renovation"
                adminResponse `responseBodyShouldContain` "Add blackout"
                adminResponse `responseBodyShouldContain` "Pre-existing exceptions"
                adminResponse `responseBodyShouldContain` "Visible Worker"
                adminResponse `responseBodyShouldNotContain` "Ended closure"

                managerResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction
                managerResponse `responseBodyShouldContain` "Kitchen renovation"
                managerResponse `responseBodyShouldNotContain` "Add blackout"
                managerResponse `responseBodyShouldNotContain` "Pre-existing exceptions"

                workerResponse <- withUserAndCurrentVenue worker venue.id do
                    callAction ShowVisibleUnavailabilityBlackoutsFragmentAction
                workerResponse `responseStatusShouldBe` status200
                workerResponse `responseBodyShouldContain` activeBlackout.reason
                workerResponse `responseBodyShouldNotContain` "Ended closure"


        it "renders staff blackout fragments for support-mode super-admins" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Support Staff Blackout Fragment Venue"
                superAdmin <- createUserRecordWithPlatformRole "support-staff-blackout-fragment@example.com" "staff" (Just SuperAdmin) True
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate (addDays (-1) today)
                    |> set #endDate (addDays 1 today)
                    |> set #reason "Support-visible closure"
                    |> createRecord

                response <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams ShowVisibleUnavailabilityBlackoutsFragmentAction [("surface", "staff")]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "id=\"staff-visible-unavailability-blackouts\""
                response `responseBodyShouldContain` "Support-visible closure"
                response `responseBodyShouldNotContain` "Founder support"

        it "redirects venue-less super-admins from leave to support" $ withContext do
            withCleanDb do
                user <- createUserRecordWithPlatformRole "leave-bootstrap-super-admin@example.com" "staff" (Just SuperAdmin) True

                response <- withUser user do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status302
                responseHeaders response `shouldContain` [("Location", "http://localhost/Support")]

        it "limits availability warnings to today onward without deleting request history" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Current Availability Warnings"
                manager <- createUserRecord "current-warnings-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Current" "Worker"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- venueConfig |> set #unavailableStaffWarningThreshold (Just 1) |> updateRecord
                today <- currentVenueCalendarDay venueConfig
                historical <- createLeaveRequestRecord venue staff (addDays (-10) today) today LeaveRequestStatusEnumApproved
                spanning <- createLeaveRequestRecord venue staff (addDays (-2) today) (addDays 2 today) LeaveRequestStatusEnumPending
                future <- createLeaveRequestRecord venue staff (addDays 4 today) (addDays 5 today) LeaveRequestStatusEnumApproved

                response <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("fragment", "leave-availability-warnings")]
                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" today))
                response `responseBodyShouldContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" (addDays 4 today)))
                response `responseBodyShouldNotContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" (addDays (-10) today)))
                requests <- query @LeaveRequest |> filterWhere (#venueId, unpackId venue.id) |> fetch
                map (.id) requests `shouldMatchList` [historical.id, spanning.id, future.id]

        it "omits past-only warnings and includes a single venue-local today across UTC boundaries" $ withContext do
            forM_ ["Etc/GMT+12", "Pacific/Kiritimati"] \timezone -> withCleanDb do
                venue <- createVenueWithConfig "Local Warning Day"
                manager <- createUserRecord "local-warning-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Local" "Worker"
                config <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                config <- config |> set #timezone timezone |> set #unavailableStaffWarningThreshold (Just 1) |> updateRecord
                today <- currentVenueCalendarDay config
                _ <- createLeaveRequestRecord venue staff (addDays (-1) today) today LeaveRequestStatusEnumApproved
                pastResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("fragment", "leave-availability-warnings")]
                pastResponse `responseStatusShouldBe` status200
                pastResponse `responseBodyShouldNotContain` "Unavailable-staff threshold reached"
                _ <- createLeaveRequestRecord venue staff today (addDays 1 today) LeaveRequestStatusEnumApproved
                forM_ [False, True] \fragment -> do
                    response <- withUserAndCurrentVenue manager venue.id do
                        if fragment
                            then callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("fragment", "leave-availability-warnings")]
                            else callAction LeaveRequestsAction
                    response `responseStatusShouldBe` status200
                    response `responseBodyShouldContain` "Unavailable-staff threshold reached"
                    response `responseBodyShouldContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" today))

        it "renders grouped threshold warnings for distinct active linked and trial staff" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Threshold Venue"
                foreignVenue <- createVenueWithConfig "Foreign Leave Threshold Venue"
                manager <- createUserRecord "leave-threshold-manager@example.com" "staff" True
                linkedUser <- createUserRecord "leave-threshold-linked@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue linkedUser Worker
                linkedStaff <- createStaffRecord venue (Just linkedUser) "Linked" "Worker"
                trialStaff <- createStaffRecord venue Nothing "Trial" "Worker"
                inactiveStaff <- createStaffRecord venue Nothing "Inactive" "Worker" >>= updateRecord . set #isActive False
                now <- getCurrentTime
                archivedStaff <- createStaffRecord venue Nothing "Archived" "Worker"
                    >>= updateRecord
                        . set #archivedAt (Just now)
                        . set #archivedByUserId (Just (unpackId manager.id))
                        . set #archiveReason (Just "threshold_test")
                deletedStaff <- createStaffRecord venue Nothing "Deleted" "Worker"
                foreignStaff <- createStaffRecord foreignVenue Nothing "Foreign" "Worker"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- venueConfig |> set #unavailableStaffWarningThreshold (Just 2) |> updateRecord
                today <- currentVenueCalendarDay venueConfig
                let firstWarningDay = addDays 1 today
                let availableAgain = addDays 4 today
                let pastWarningDay = addDays (-8) today
                _ <- createLeaveRequestRecord venue linkedStaff pastWarningDay (addDays 1 pastWarningDay) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue trialStaff pastWarningDay (addDays 1 pastWarningDay) LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue linkedStaff firstWarningDay availableAgain LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue trialStaff firstWarningDay (addDays 3 today) LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue trialStaff (addDays 3 today) availableAgain LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue inactiveStaff firstWarningDay availableAgain LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue archivedStaff firstWarningDay availableAgain LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue deletedStaff firstWarningDay availableAgain LeaveRequestStatusEnumApproved
                    >>= updateRecord
                        . set #deletedAt (Just now)
                        . set #deletedByUserId (Just (unpackId manager.id))
                        . set #deleteReason (Just "threshold_test")
                _ <- createLeaveRequestRecord venue linkedStaff firstWarningDay availableAgain LeaveRequestStatusEnumDenied
                _ <- createLeaveRequestRecord foreignVenue foreignStaff firstWarningDay availableAgain LeaveRequestStatusEnumApproved

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Unavailable-staff threshold reached"
                response `responseBodyShouldContain` "Warning threshold: 2 active staff"
                response `responseBodyShouldContain` "2 staff unavailable"
                response `responseBodyShouldContain` "Linked Worker"
                response `responseBodyShouldContain` "Trial Worker"
                response `responseBodyShouldContain` "Pending and approved"
                response `responseBodyShouldContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" firstWarningDay))
                response `responseBodyShouldContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" (addDays 3 today)))
                warningFragment <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("fragment", "leave-availability-warnings")]
                warningFragment `responseStatusShouldBe` status200
                warningFragment `responseBodyShouldContain` "Unavailable-staff threshold reached"
                warningFragment `responseBodyShouldNotContain` (cs (formatTime defaultTimeLocale "%d/%m/%Y" pastWarningDay))
                response `responseBodyShouldNotContain` "3 staff unavailable"
                response `responseBodyShouldNotContain` "Foreign Worker"

        it "shows managers the disabled threshold state and withholds warnings from workers" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Disabled Threshold Venue"
                manager <- createUserRecord "leave-disabled-threshold-manager@example.com" "staff" True
                worker <- createUserRecord "leave-disabled-threshold-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue worker Worker
                _ <- createStaffRecord venue (Just worker) "Threshold" "Worker"

                managerResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction
                workerResponse <- withUserAndCurrentVenue worker venue.id do
                    callAction LeaveRequestsAction

                managerResponse `responseStatusShouldBe` status200
                managerResponse `responseBodyShouldContain` "id=\"leave-availability-warnings\""
                managerResponse `responseBodyShouldNotContain` "Unavailable-staff warnings are disabled for this venue."
                workerResponse `responseStatusShouldBe` status302
                workerResponse `responseBodyShouldNotContain` "Unavailable-staff warnings"

        it "records touched resources for approved leave mutations" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Touched Leave Venue"
                manager <- createUserRecord "leave-touched-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Touched" "Staff"
                leaveRequest <- createLeaveRequestRecord venue staff (fromGregorian 2025 1 8) (fromGregorian 2025 1 15) LeaveRequestStatusEnumPending
                Set.fromList (leaveReviewTouchedResources (fromGregorian 2025 1 10) ApproveLeave LeaveRequestStatusEnumPending leaveRequest)
                    `shouldBe` Set.fromList
                        [ leaveAvailabilityWarningsResource (unpackId venue.id)
                        , pendingLeaveRequestsResource (unpackId venue.id)
                        , approvedLeaveRequestsResource (unpackId venue.id)
                        , staffLeaveRequestsResource leaveRequest.staffId
                        ]
                Set.fromList (leaveReviewTouchedResources (fromGregorian 2025 1 16) ApproveLeave LeaveRequestStatusEnumPending leaveRequest)
                    `shouldBe` Set.fromList
                        [ leaveAvailabilityWarningsResource (unpackId venue.id)
                        , archivedLeaveRequestsResource (unpackId venue.id)
                        , staffLeaveRequestsResource leaveRequest.staffId
                        ]

        it "renders a subscribed leave shell for authenticated viewers" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                user <- createUserRecord "leave-shell@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Manager
                _ <- createStaffRecord venue (Just user) "Shell" "Viewer"

                response <- withUserAndCurrentVenue user venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "data-bepis-surface=\"leave-requests\""
                response `responseBodyShouldContain` "leave-requests-content"
                response `responseBodyShouldContain` "id=\"leave-requests-content\""

        it "renders the complete manager Staff and Settings side panel" $ withContext do
            withCleanDb do
                now <- getCurrentTime
                venue <- createVenueWithConfig "Leave Side Panel Venue"
                today <- currentVenueDayOf venue
                manager <- createUserRecord "leave-side-panel-manager@example.com" "staff" True
                workerUser <- createUserRecord "leave-side-panel-worker@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerUser Worker
                worker <- createStaffRecord venue (Just workerUser) "Ava" "Available"
                trial <- createStaffRecord venue Nothing "Tia" "Trial"
                inactive <- createStaffRecord venue Nothing "Ina" "Inactive" >>= updateRecord . set #isActive False
                archived <- createStaffRecord venue Nothing "Arlo" "Archived" >>= updateRecord . set #archivedAt (Just now)
                _ <- createLeaveRequestRecord venue worker (addDays 1 today) (addDays 2 today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue worker (addDays 3 today) (addDays 4 today) LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue worker (addDays (-3) today) (addDays (-2) today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue trial (addDays 5 today) (addDays 6 today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue inactive (addDays 7 today) (addDays 8 today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue archived (addDays 9 today) (addDays 10 today) LeaveRequestStatusEnumPending

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "class=\"app-panel-header app-side-panel-header app-side-panel-header-tabs\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-side-panel-root=\"true\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-side-panel-toggle=\"true\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-side-panel-tab=\"staff\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-side-panel-tab=\"settings\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-staff-panel-sort-root=\"true\""
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-staff-highlight-source=\"staff:"
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-staff-highlight-member=\"staff:"
                response `responseBodyShouldContain` "data-bepis-leave-requests-leave-staff-highlight-pin=\"staff:"
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                    staffPane = fst (Text.breakOn "id=\"leave-settings-pane\" role=\"tabpanel\"" (snd (Text.breakOn "id=\"leave-staff-pane\" role=\"tabpanel\"" bodyText)))
                    hasStaff staff = Text.isInfixOf ("staff:" <> tshow staff.id) staffPane
                hasStaff worker `shouldBe` True
                hasStaff trial `shouldBe` True
                hasStaff inactive `shouldBe` False
                hasStaff archived `shouldBe` False
                Text.isInfixOf "&quot;staffName&quot;:&quot;Ava&quot;" staffPane `shouldBe` True
                Text.isInfixOf "&quot;staffName&quot;:&quot;Tia&quot;" staffPane `shouldBe` True
                response `responseBodyShouldContain` "leave-staff-count-total\">2</span>"
                response `responseBodyShouldContain` "leave-staff-count-pending\">(1)</span>"
                response `responseBodyShouldContain` cs (pathTo (EditStaffAction worker.id))
                response `responseBodyShouldContain` "hx-target=\"#dialog-overlay-mount\""
                response `responseBodyShouldContain` "Submission blackout periods"

        it "denies the leave review page to ordinary staff" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                user <- createUserRecord "leave-staff-blocked@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Worker
                _ <- createStaffRecord venue (Just user) "Blocked" "Worker"

                response <- withUserAndCurrentVenue user venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders response) `shouldBe` Just "http://localhost/RosterWeeks"

        it "lets super-admin review leave without self-service leave creation" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Support Leave Venue"
                today <- currentVenueDayOf venue
                superAdmin <- createUserRecordWithPlatformRole "leave-super-admin@example.com" "staff" (Just SuperAdmin) True
                worker <- createStaffRecord venue Nothing "Liv" "Worker"
                _ <- createLeaveRequestRecord venue worker (addDays 10 today) (addDays 12 today) LeaveRequestStatusEnumPending

                response <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                leaveTabCountShouldBe response "Pending" leavePendingCountFragmentId 1
                response `responseBodyShouldContain` "Approve"
                response `responseBodyShouldContain` "hx-swap=\"none\""
                response `responseBodyShouldContain` "data-bepis-surface-action=\"approve-leave-request\""
                response `responseBodyShouldContain` "data-bepis-surface-action=\"deny-leave-request\""
                -- Support may add time for staff through the manager dialog, but the
                -- self-service form has no staff identity to submit as.
                response `responseBodyShouldContain` "aria-label=\"Add unavailable time\""
                response `responseBodyShouldNotContain` "self-service-leave-form"

        it "denies super-admin self-service leave creation and the manager dialog without a staff identity" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Support Leave Create Venue"
                superAdmin <- createUserRecordWithPlatformRole "leave-create-super-admin@example.com" "staff" (Just SuperAdmin) True

                createResponse <- withPasskeyVerifiedUserAndCurrentVenue superAdmin venue.id do
                    callActionWithParams CreateLeaveRequestAction
                        [ ("startDate", "2025-01-08")
                        , ("endDate", "2025-01-10")
                        , ("notes", "No staff identity")
                        ]

                createResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders createResponse) `shouldBe` Just "http://localhost/Support"
                leaveExists <- query @LeaveRequest |> filterWhere (#venueId, unpackId venue.id) |> fetchExists
                leaveExists `shouldBe` False

        it "renders the manager add-unavailable-time dialog with a staff picker and no default selection" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Dialog Venue"
                manager <- createUserRecord "leave-dialog-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createStaffRecord venue Nothing "Zara" "Active"
                _ <- createStaffRecord venue Nothing "Aaron" "Active"
                archivedStaff <- createStaffRecord venue Nothing "Gone" "Archived"
                _ <- archivedStaff |> set #isActive False |> updateRecord
                foreignVenue <- createVenueWithConfig "Leave Dialog Foreign Venue"
                _ <- createStaffRecord foreignVenue Nothing "Foreign" "Person"

                response <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callAction NewStaffLeaveRequestAction

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Choose staff member"
                response `responseBodyShouldContain` "Aaron Active"
                response `responseBodyShouldContain` "Zara Active"
                response `responseBodyShouldNotContain` "Gone Archived"
                response `responseBodyShouldNotContain` "Foreign Person"
                response `responseBodyShouldContain` "value=\"page\""
                response `responseBodyShouldNotContain` "data-disable-javascript-submission"

        it "denies the manager dialog and creation to non-managers without writing" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Worker Denied Venue"
                worker <- createUserRecord "leave-worker-denied@example.com" "staff" True
                _ <- createVenueMembershipRecord venue worker Worker
                target <- createStaffRecord venue (Just worker) "Work" "Er"
                today <- currentVenueDayOf venue

                dialog <- withUserAndCurrentVenue worker venue.id do
                    callAction NewStaffLeaveRequestAction
                created <- withUserAndCurrentVenue worker venue.id do
                    callActionWithParams CreateStaffLeaveRequestAction
                        [ ("staffId", cs (tshow target.id))
                        , ("origin", "page")
                        , ("startDate", cs (tshow (addDays 3 today)))
                        , ("endDate", cs (tshow (addDays 4 today)))
                        , ("notes", "Self approved?")
                        ]

                forM_ [dialog, created] \response ->
                    responseStatus response `shouldSatisfy` (`elem` [status302, status403])
                query @LeaveRequest |> filterWhere (#venueId, unpackId venue.id) |> fetchExists >>= (`shouldBe` False)

        it "lets a manager add an Approved period for another staff member with Created and Approved history" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager add venue"
                manager <- createUserRecord "manager-add@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                target <- createStaffRecord venue Nothing "Target" "Person"
                today <- currentVenueDayOf venue
                let params origin =
                        [ ("staffId", cs (tshow target.id))
                        , ("origin", origin)
                        , ("startDate", cs (tshow (addDays 3 today)))
                        , ("endDate", cs (tshow (addDays 5 today)))
                        , ("notes", "Away")
                        ]

                response <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (params "page")

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "Unavailable period added"
                request <- query @LeaveRequest |> filterWhere (#staffId, unpackId target.id) |> fetchOne
                request.status `shouldBe` LeaveRequestStatusEnumApproved
                request.notes `shouldBe` Just "Away"
                events <- query @LeaveRequestEvent |> filterWhere (#leaveRequestId, unpackId request.id) |> orderByAsc #createdAt |> fetch
                map (.eventType) events `shouldBe` [LeaveRequestEventTypeEnumCreated, LeaveRequestEventTypeEnumApproved]
                forM_ events \event -> event.actorUserId `shouldBe` unpackId manager.id
                approvedAudit <- query @AuditEvent |> filterWhere (#eventType, "leave_approved") |> fetchOne
                approvedAudit.actorUserId `shouldBe` unpackId manager.id
                tshow approvedAudit.payload `shouldSatisfy` Text.isInfixOf "pending"

        it "lets a manager add an Approved period from Staff Edit through the same route" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager staff edit venue"
                manager <- createUserRecord "manager-staff-edit@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                target <- createStaffRecord venue Nothing "Edit" "Target"
                today <- currentVenueDayOf venue

                response <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction
                            [ ("staffId", cs (tshow target.id))
                            , ("origin", "staff-edit")
                            , ("startDate", cs (tshow (addDays 2 today)))
                            , ("endDate", cs (tshow (addDays 3 today)))
                            , ("notes", "")
                            ]

                response `responseStatusShouldBe` status200
                request <- query @LeaveRequest |> filterWhere (#staffId, unpackId target.id) |> fetchOne
                request.status `shouldBe` LeaveRequestStatusEnumApproved

        it "lets a manager add a period for themselves through the manager route as Approved" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager self add venue"
                manager <- createUserRecord "manager-self-add@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                ownStaff <- createStaffRecord venue (Just manager) "Own" "Record"
                today <- currentVenueDayOf venue

                _ <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction
                            [ ("staffId", cs (tshow ownStaff.id))
                            , ("origin", "page")
                            , ("startDate", cs (tshow (addDays 2 today)))
                            , ("endDate", cs (tshow (addDays 3 today)))
                            , ("notes", "")
                            ]

                request <- query @LeaveRequest |> filterWhere (#staffId, unpackId ownStaff.id) |> fetchOne
                request.status `shouldBe` LeaveRequestStatusEnumApproved

        it "keeps self-service creation Pending even for a manager acting as their own staff" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager self-service venue"
                manager <- createUserRecord "manager-self-service@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                ownStaff <- createStaffRecord venue (Just manager) "Own" "Service"
                today <- currentVenueDayOf venue

                _ <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("responseContext", "self-service")
                            , ("startDate", cs (tshow (addDays 2 today)))
                            , ("endDate", cs (tshow (addDays 3 today)))
                            , ("notes", "")
                            ]

                request <- query @LeaveRequest |> filterWhere (#staffId, unpackId ownStaff.id) |> fetchOne
                request.status `shouldBe` LeaveRequestStatusEnumPending
                query @LeaveRequestEvent |> fetchCount >>= (`shouldBe` 1)

        it "rejects inactive, archived and foreign targets for manager creation without writing" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager invalid target venue"
                foreignVenue <- createVenueWithConfig "Manager invalid target foreign"
                manager <- createUserRecord "manager-invalid-target@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                inactive <- createStaffRecord venue Nothing "Inactive" "Person" >>= updateRecord . set #isActive False
                foreignStaff <- createStaffRecord foreignVenue Nothing "Foreign" "Person"
                today <- currentVenueDayOf venue
                let params staff =
                        [ ("staffId", cs (tshow staff.id))
                        , ("origin", "page")
                        , ("startDate", cs (tshow (addDays 2 today)))
                        , ("endDate", cs (tshow (addDays 3 today)))
                        , ("notes", "")
                        ]
                inactiveResponse <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (params inactive)
                foreignResponse <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (params foreignStaff)

                responseStatus inactiveResponse `shouldSatisfy` (`elem` [status302, status403])
                foreignResponse `responseStatusShouldBe` status403
                query @LeaveRequest |> fetchCount >>= (`shouldBe` 0)
                query @LeaveRequestEvent |> fetchCount >>= (`shouldBe` 0)

        it "returns validation failures to the originating dialog" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager validation venue"
                manager <- createUserRecord "manager-validation@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                target <- createStaffRecord venue Nothing "Valid" "Target"
                today <- currentVenueDayOf venue
                let params origin =
                        [ ("staffId", cs (tshow target.id))
                        , ("origin", origin)
                        , ("startDate", cs (tshow (addDays 5 today)))
                        , ("endDate", cs (tshow (addDays 5 today)))
                        , ("notes", "")
                        ]
                pageResponse <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (params "page")
                editResponse <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction (params "staff-edit")

                lookup "HX-Retarget" (responseHeaders pageResponse) `shouldBe` Just "#dialog-overlay-mount"
                pageResponse `responseBodyShouldContain` "Choose staff member"
                pageResponse `responseBodyShouldContain` "Available again must be at least one day after"
                lookup "HX-Retarget" (responseHeaders editResponse) `shouldBe` Just "#staff-leave-request-form-fragment"
                editResponse `responseBodyShouldNotContain` "Choose staff member"
                query @LeaveRequest |> fetchCount >>= (`shouldBe` 0)

        it "keeps the venue-limit confirmation inside the originating dialog and records the override" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Manager limits venue"
                manager <- createUserRecord "manager-limits@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                target <- createStaffRecord venue Nothing "Limit" "Target"
                today <- currentVenueDayOf venue
                let blocked = addDays 5 today
                _ <- newRecord @UnavailabilityBlackout
                    |> set #venueId (unpackId venue.id)
                    |> set #startDate blocked
                    |> set #endDate blocked
                    |> set #reason "Stocktake day"
                    |> createRecord
                let params =
                        [ ("staffId", cs (tshow target.id))
                        , ("origin", "page")
                        , ("startDate", cs (tshow blocked))
                        , ("endDate", cs (tshow (addDays 1 blocked)))
                        , ("notes", "Override me")
                        ]
                preview <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction params

                preview `responseBodyShouldContain` "Venue limits exceeded"
                preview `responseBodyShouldContain` "Stocktake day"
                preview `responseBodyShouldContain` "/CreateStaffLeaveRequest"
                preview `responseBodyShouldContain` "name=\"origin\" value=\"page\""
                query @LeaveRequest |> fetchCount >>= (`shouldBe` 0)

                token <- confirmationTokenFrom preview
                confirmed <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction
                            (params <> [("policyToken", cs token), ("returnToEdit", "false")])
                confirmed `responseStatusShouldBe` status200
                request <- query @LeaveRequest |> filterWhere (#staffId, unpackId target.id) |> fetchOne
                request.status `shouldBe` LeaveRequestStatusEnumApproved
                override <- query @AuditEvent |> filterWhere (#eventType, "leave_policy_override") |> fetchOne
                tshow override.payload `shouldSatisfy` Text.isInfixOf "Stocktake day"

        it "rejects foreign staff context before malformed submission fields for native and HTMX requests" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave authorized venue"
                foreignVenue <- createVenueWithConfig "Leave foreign venue"
                manager <- createUserRecord "foreign-leave-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord foreignVenue Nothing "Foreign" "Staff"
                forM_ [[], [("HX-Request", "true")]] \headers -> do
                    response <- withUserAndCurrentVenue manager venue.id do
                        withRequestHeaders headers do
                            callActionWithParams CreateStaffLeaveRequestAction
                                [ ("staffId", idToParam staff.id)
                                , ("origin", "page")
                                , ("startDate", "malformed")
                                ]
                    response `responseStatusShouldBe` status403
                query @LeaveRequest |> fetchCount >>= (`shouldBe` 0)
                query @LeaveRequestEvent |> fetchCount >>= (`shouldBe` 0)
                query @LiveInvalidationEvent |> fetchCount >>= (`shouldBe` 0)

        it "rejects missing required leave dates without creating a row" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Required Venue"
                user <- createUserRecord "leave-required@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Worker
                _ <- createStaffRecord venue (Just user) "Liv" "Required"

                response <- withUserAndCurrentVenue user venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("endDate", "2025-01-10")
                            , ("notes", "  <script>alert(1)</script>  ")
                            ]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "is required by the Surface request contract"
                leaveExists <- query @LeaveRequest |> filterWhere (#venueId, unpackId venue.id) |> fetchExists
                leaveExists `shouldBe` False

        it "renders manager header tabs with accessible live counts" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                today <- currentVenueDayOf venue
                manager <- createUserRecord "leave-manager-headings@example.com" "staff" True
                workerUser <- createUserRecord "leave-worker-headings@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerUser Worker
                staff <- createStaffRecord venue (Just workerUser) "Hana" "Headings"
                _ <- createLeaveRequestRecord venue staff (addDays 10 today) (addDays 12 today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue staff (addDays 13 today) (addDays 14 today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue staff (addDays 15 today) (addDays 16 today) LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue staff (addDays 17 today) (addDays 18 today) LeaveRequestStatusEnumDenied

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                leaveTabCountShouldBe response "Pending" leavePendingCountFragmentId 2
                leaveTabCountShouldBe response "Approved" leaveApprovedCountFragmentId 1
                leaveTabCountShouldBe response "Denied" leaveDeniedCountFragmentId 1
                leaveTabCountShouldBe response "Archive" leaveArchiveCountFragmentId 0
                response `responseBodyShouldNotContain` "Needs a decision"
                response `responseBodyShouldNotContain` "Already confirmed"
                response `responseBodyShouldNotContain` "Rejected requests"

        it "archives requests on their exclusive end date and renders the archive read-only" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                manager <- createUserRecord "leave-manager-archive@example.com" "staff" True
                workerUser <- createUserRecord "leave-worker-archive@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerUser Worker
                staff <- createStaffRecord venue (Just workerUser) "Ari" "Archive"
                _ <- createLeaveRequestRecord venue staff (addDays (-20) today) (addDays (-18) today) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue staff (addDays (-17) today) (addDays (-16) today) LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue staff (addDays (-15) today) (addDays (-14) today) LeaveRequestStatusEnumDenied
                _ <- createLeaveRequestRecord venue staff (addDays (-1) today) today LeaveRequestStatusEnumApproved
                _ <- createLeaveRequestRecord venue staff (addDays 1 today) (addDays 2 today) LeaveRequestStatusEnumPending

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                leaveTabCountShouldBe response "Pending" leavePendingCountFragmentId 1
                leaveTabCountShouldBe response "Approved" leaveApprovedCountFragmentId 0
                leaveTabCountShouldBe response "Denied" leaveDeniedCountFragmentId 0
                leaveTabCountShouldBe response "Archive" leaveArchiveCountFragmentId 4
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                    pendingSection = fst (Text.breakOn "id=\"leave-approved\"" (snd (Text.breakOn "id=\"leave-pending\"" bodyText)))
                    archiveSection = snd (Text.breakOn "id=\"leave-archive\"" bodyText)
                Text.isInfixOf "class=\"tab-pane active show\"" pendingSection `shouldBe` True
                Text.isInfixOf "role=\"tabpanel\" aria-labelledby=\"leave-pending-tab\"" pendingSection `shouldBe` True
                Text.isInfixOf ">Actions<" archiveSection `shouldBe` False
                Text.isInfixOf ">Approve<" archiveSection `shouldBe` False
                Text.isInfixOf ">Deny<" archiveSection `shouldBe` False
                Text.isInfixOf ">Delete<" archiveSection `shouldBe` False

        it "lets staff delete their own approved and denied requests and retains deletion provenance" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Self Delete Venue"
                worker <- createUserRecord "leave-self-delete@example.com" "staff" True
                _ <- createVenueMembershipRecord venue worker Worker
                staff <- createStaffRecord venue (Just worker) "Self" "Delete"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                forM_ [LeaveRequestStatusEnumApproved, LeaveRequestStatusEnumDenied] \status -> do
                    request <- createLeaveRequestRecord venue staff today (addDays 1 today) status
                    withUserAndCurrentVenue worker venue.id do
                        withRequestHeaders [("HX-Request", "true")] do
                            confirmation <- callAction (ShowSelfServiceLeaveDeleteConfirmationAction request.id)
                            confirmation `responseStatusShouldBe` status200
                            confirmation `responseBodyShouldContain` "/DeleteSelfServiceLeaveRequest"
                            response <- callAction (DeleteSelfServiceLeaveRequestAction request.id)
                            response `responseStatusShouldBe` status200
                            response `responseBodyShouldContain` "Unavailable period deleted"
                            lookup "HX-Trigger" (responseHeaders response)
                                `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-history" . cs)

                    deleted <- fetch request.id
                    deleted.status `shouldBe` status
                    deleted.deletedAt `shouldSatisfy` isJust
                    deleted.deletedByUserId `shouldBe` Just (unpackId worker.id)
                    event <- query @LeaveRequestEvent |> filterWhere (#leaveRequestId, unpackId request.id) |> fetchOne
                    event.eventType `shouldBe` LeaveRequestEventTypeEnumDeleted
                    event.previousStatus `shouldBe` Just status
                    event.actorUserId `shouldBe` unpackId worker.id
                    audit <- query @AuditEvent |> filterWhere (#targetId, unpackId request.id) |> fetchOne
                    audit.eventType `shouldBe` "leave_deleted"

        it "scopes manager and self-service deletion to active requests and the authorized staff or venue" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Manager Delete Venue"
                foreignVenue <- createVenueWithConfig "Foreign Leave Manager Delete Venue"
                manager <- createUserRecord "leave-manager-delete@example.com" "staff" True
                worker <- createUserRecord "leave-worker-delete@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue worker Worker
                staff <- createStaffRecord venue (Just worker) "Own" "Leave"
                otherStaff <- createStaffRecord venue Nothing "Other" "Leave"
                foreignStaff <- createStaffRecord foreignVenue Nothing "Foreign" "Leave"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                archived <- createLeaveRequestRecord venue staff (addDays (-1) today) today LeaveRequestStatusEnumApproved
                active <- createLeaveRequestRecord venue otherStaff (addDays 1 today) (addDays 2 today) LeaveRequestStatusEnumApproved
                foreignRequest <- createLeaveRequestRecord foreignVenue foreignStaff (addDays 1 today) (addDays 2 today) LeaveRequestStatusEnumApproved
                let managerParams = [("responseContext", "manager")]

                withUserAndCurrentVenue worker venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        forM_ [archived, active] \request -> do
                            confirmation <- callAction (ShowSelfServiceLeaveDeleteConfirmationAction request.id)
                            confirmation `responseBodyShouldNotContain` "/DeleteSelfServiceLeaveRequest"
                            _ <- callAction (DeleteSelfServiceLeaveRequestAction request.id)
                            pure ()
                        _ <- callActionWithParams (DeleteStaffLeaveRequestAction active.id) managerParams
                        pure ()
                untouchedActive <- fetch active.id
                untouchedActive.deletedAt `shouldBe` Nothing

                withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        forM_ [archived, foreignRequest] \request -> do
                            confirmation <- callActionWithParams (ShowStaffLeaveDeleteConfirmationAction request.id) managerParams
                            confirmation `responseBodyShouldNotContain` "/DeleteStaffLeaveRequest"
                            _ <- callActionWithParams (DeleteStaffLeaveRequestAction request.id) managerParams
                            pure ()
                        _ <- callAction (DenyLeaveRequestAction archived.id)
                        confirmation <- callActionWithParams (ShowStaffLeaveDeleteConfirmationAction active.id) managerParams
                        confirmation `responseBodyShouldContain` "/DeleteStaffLeaveRequest"
                        confirmation `responseBodyShouldContain` "responseContext=manager"
                        confirmation `responseBodyShouldContain` "Delete unavailable period?"
                        confirmation `responseBodyShouldNotContain` "availability block"
                        confirmation `responseBodyShouldNotContain` "assigned shifts"
                        response <- callActionWithParams (DeleteStaffLeaveRequestAction active.id) managerParams
                        response `responseStatusShouldBe` status200
                        response `responseBodyShouldContain` "Unavailable period deleted"
                        let refresh = cs <$> lookup "HX-Trigger" (responseHeaders response)
                        refresh `shouldSatisfy` maybe False (Text.isInfixOf "leave-section-list")
                        refresh `shouldSatisfy` maybe False (Text.isInfixOf "\"leaveSection\":\"approved\"")

                forM_ [archived, foreignRequest] \request -> do
                    stored <- fetch request.id
                    stored.deletedAt `shouldBe` Nothing
                archivedAfter <- fetch archived.id
                archivedAfter.status `shouldBe` LeaveRequestStatusEnumApproved
                deleted <- fetch active.id
                deleted.deletedByUserId `shouldBe` Just (unpackId manager.id)
                query @LeaveRequestEvent |> fetchCount >>= (`shouldBe` 1)

        it "paginates archived manager leave requests without changing active sections" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Archive Pagination Venue"
                today <- currentVenueDayOf venue
                manager <- createUserRecord "leave-manager-archive-pagination@example.com" "staff" True
                workerUser <- createUserRecord "leave-worker-archive-pagination@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerUser Worker
                staff <- createStaffRecord venue (Just workerUser) "Page" "Archive"
                _ <- createLeaveRequestRecord venue staff (addDays 2 today) (addDays 3 today) LeaveRequestStatusEnumPending
                forM_ [1 .. 12 :: Int] \index -> do
                    let endDate = addDays (negate (toInteger index)) today
                    leaveRequest <- createLeaveRequestRecord venue staff (addDays (-1) endDate) endDate LeaveRequestStatusEnumApproved
                    leaveRequest
                        |> set #notes (Just ("archive-page-note-" <> tshow index))
                        |> updateRecord

                firstPageResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction
                olderPageResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams LeaveRequestsAction [("archivePage", "2")]
                fragmentResponse <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction [("archivePage", "2")]

                firstPageResponse `responseStatusShouldBe` status200
                leaveTabCountShouldBe firstPageResponse "Pending" leavePendingCountFragmentId 1
                leaveTabCountShouldBe firstPageResponse "Archive" leaveArchiveCountFragmentId 12
                firstPageResponse `responseBodyShouldContain` "archive-page-note-1"
                firstPageResponse `responseBodyShouldContain` "archive-page-note-10"
                firstPageResponse `responseBodyShouldNotContain` "archive-page-note-11"
                firstPageResponse `responseBodyShouldContain` "Older"
                firstPageResponse `responseBodyShouldContain` "archivePage=2"
                firstPageResponse `responseBodyShouldContain` "data-bepis-surface-action=\"archive-leave-requests-page\""

                olderPageResponse `responseStatusShouldBe` status200
                leaveTabCountShouldBe olderPageResponse "Pending" leavePendingCountFragmentId 1
                leaveTabCountShouldBe olderPageResponse "Archive" leaveArchiveCountFragmentId 12
                olderPageResponse `responseBodyShouldContain` "archive-page-note-11"
                olderPageResponse `responseBodyShouldContain` "archive-page-note-12"
                olderPageResponse `responseBodyShouldNotContain` "archive-page-note-10"

                fragmentResponse `responseStatusShouldBe` status200
                fragmentResponse `responseBodyShouldContain` "id=\"leave-requests-content\""
                fragmentResponse `responseBodyShouldContain` "archive-page-note-11"
                fragmentResponse `responseBodyShouldNotContain` "id=\"app\""

                let transports =
                        [ (LeaveRequestsAction, [])
                        , (ShowleaveRequestsContentLiveFragmentAction, [])
                        , (ShowleaveRequestsContentLiveFragmentAction, [("fragment", "leave-section-list"), ("section", "archive")])
                        , (ShowleaveRequestsContentLiveFragmentAction, [("swapOob", "true")])
                        ]
                    archiveNotes body =
                        map (Text.takeWhile (/= '<') . Text.drop 1 . snd)
                            (Text.breakOnAll ">archive-page-note-" (cs (LByteString.unpack body)))
                forM_ [("0", [1 .. 10]), ("-9", [1 .. 10]), ("malformed", [1 .. 10]), ("99", [11, 12] :: [Int])] \(page, expected) ->
                    forM_ transports \(action, transportParams) -> do
                        response <- withUserAndCurrentVenue manager venue.id do
                            callActionWithParams action ([("archivePage", page), ("openSection", "archive")] <> transportParams)
                        response `responseStatusShouldBe` status200
                        body <- responseBody response
                        archiveNotes body `shouldBe` map (\index -> "archive-page-note-" <> tshow index) expected

                -- Equal archive end dates retain the input's start-date order,
                -- including when the tie crosses the page boundary.
                forM_ [(2, "tie-a"), (3, "tie-b")] \(duration, suffix) -> do
                    let endDate = addDays (-10) today
                    request <- createLeaveRequestRecord venue staff (addDays (negate duration) endDate) endDate LeaveRequestStatusEnumDenied
                    _ <- request |> set #notes (Just ("archive-page-note-" <> suffix)) |> updateRecord
                    pure ()
                forM_ transports \(action, transportParams) -> do
                    response <- withUserAndCurrentVenue manager venue.id do
                        callActionWithParams action ([("archivePage", "2"), ("openSection", "archive")] <> transportParams)
                    body <- responseBody response
                    archiveNotes body `shouldBe`
                        [ "archive-page-note-tie-a", "archive-page-note-tie-b"
                        , "archive-page-note-11", "archive-page-note-12"
                        ]

        it "returns only the archive page content for archive pagination OOB swaps" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Archive OOB Pagination Venue"
                today <- currentVenueDayOf venue
                manager <- createUserRecord "leave-manager-archive-oob@example.com" "staff" True
                workerUser <- createUserRecord "leave-worker-archive-oob@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerUser Worker
                staff <- createStaffRecord venue (Just workerUser) "Oob" "Archive"
                forM_ [1 .. 12 :: Int] \index -> do
                    let endDate = addDays (negate (toInteger index)) today
                    leaveRequest <- createLeaveRequestRecord venue staff (addDays (-1) endDate) endDate LeaveRequestStatusEnumApproved
                    leaveRequest
                        |> set #notes (Just ("archive-oob-note-" <> tshow index))
                        |> updateRecord

                response <- withUserAndCurrentVenue manager venue.id do
                    callActionWithParams ShowleaveRequestsContentLiveFragmentAction
                        [ ("archivePage", "2")
                        , ("openSection", "archive")
                        , ("swapOob", "true")
                        ]

                response `responseStatusShouldBe` status200
                response `responseBodyShouldContain` "id=\"leave-archive-page-content\""
                response `responseBodyShouldContain` "hx-swap-oob=\"outerHTML\""
                response `responseBodyShouldContain` "archive-oob-note-11"
                response `responseBodyShouldContain` "archive-oob-note-12"
                response `responseBodyShouldNotContain` "id=\"leave-requests-content\""
                response `responseBodyShouldNotContain` "id=\"leave-pending\""
                response `responseBodyShouldNotContain` "id=\"leave-archive-collapse\""

        it "renders manager tabs with zero live counts instead of empty-state copy when there are no leave requests" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                manager <- createUserRecord "leave-manager-empty@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction LeaveRequestsAction

                response `responseStatusShouldBe` status200
                leaveTabCountShouldBe response "Pending" leavePendingCountFragmentId 0
                leaveTabCountShouldBe response "Approved" leaveApprovedCountFragmentId 0
                leaveTabCountShouldBe response "Denied" leaveDeniedCountFragmentId 0
                leaveTabCountShouldBe response "Archive" leaveArchiveCountFragmentId 0
                response `responseBodyShouldNotContain` "No unavailable periods yet."
                response `responseBodyShouldNotContain` "No requests in this section."
                forM_ [[], [("swapOob", "true")]] \transportParams -> do
                    emptyFragment <- withUserAndCurrentVenue manager venue.id do
                        callActionWithParams ShowleaveRequestsContentLiveFragmentAction
                            ([("fragment", "leave-section-list"), ("section", "archive"), ("archivePage", "99")] <> transportParams)
                    emptyFragment `responseStatusShouldBe` status200
                    emptyFragment `responseBodyShouldContain` "id=\"leave-archive-page-content\""
                    emptyFragment `responseBodyShouldNotContain` "aria-label=\"Unavailability archive pages\""
                    emptyFragment `responseBodyShouldNotContain` "class=\"leave-request-row\""

        it "scopes leave fragment refetches to the current viewer visibility" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                manager <- createUserRecord "leave-fragment-manager@example.com" "staff" True
                workerAUser <- createUserRecord "leave-fragment-worker-a@example.com" "staff" True
                workerBUser <- createUserRecord "leave-fragment-worker-b@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                _ <- createVenueMembershipRecord venue workerAUser Worker
                _ <- createVenueMembershipRecord venue workerBUser Worker
                workerA <- createStaffRecord venue (Just workerAUser) "Ava" "Viewer"
                workerB <- createStaffRecord venue (Just workerBUser) "Bea" "Viewer"
                _ <- createLeaveRequestRecord venue workerA (fromGregorian 2025 1 8) (fromGregorian 2025 1 10) LeaveRequestStatusEnumPending
                _ <- createLeaveRequestRecord venue workerB (fromGregorian 2025 1 11) (fromGregorian 2025 1 12) LeaveRequestStatusEnumPending

                managerResponse <- withUserAndCurrentVenue manager venue.id do
                    callAction ShowleaveRequestsContentLiveFragmentAction
                workerResponse <- withUserAndCurrentVenue workerAUser venue.id do
                    callAction ShowleaveRequestsContentLiveFragmentAction

                managerResponse `responseStatusShouldBe` status200
                managerResponse `responseBodyShouldContain` "Ava Viewer"
                managerResponse `responseBodyShouldContain` "Bea Viewer"
                workerResponse `responseStatusShouldBe` status302
                lookup "Location" (responseHeaders workerResponse) `shouldBe` Just "http://localhost/RosterWeeks"

        it "does not bump cold roster week scopes when denying previously approved leave" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                rosterGroup <- ensureVenueDefaultRosterGroup venue
                manager <- createUserRecord "leave-deny-live-update@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Dina" "Leave"
                _ <- createRosterWeekRecord venue 0 False
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                leaveRequest <- createLeaveRequestRecord venue staff today (addDays 2 today) LeaveRequestStatusEnumApproved

                versionBefore <- currentLiveUpdateVersion (RosterLive.rosterWeekLiveScope (unpackId venue.id) (unpackId rosterGroup.id) (testAnchorForOffset 0) (addDays 7 (testAnchorForOffset 0)) 1)

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction DenyLeaveRequestAction { leaveRequestId = leaveRequest.id }

                response `responseStatusShouldBe` status302

                versionAfter <- currentLiveUpdateVersion (RosterLive.rosterWeekLiveScope (unpackId venue.id) (unpackId rosterGroup.id) (testAnchorForOffset 0) (addDays 7 (testAnchorForOffset 0)) 1)
                versionAfter `shouldBe` versionBefore
                updated <- fetch leaveRequest.id
                updated.status `shouldBe` LeaveRequestStatusEnumDenied

        it "plans manager leave-page actor keys from the same rendered-section resource as passive viewers" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Manager Actor Venue"
                manager <- createUserRecord "leave-manager-actor@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                managerStaff <- createStaffRecord venue (Just manager) "Mara" "Manager"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- venueConfig |> set #unavailableStaffWarningThreshold (Just 1) |> updateRecord

                response <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateStaffLeaveRequestAction
                            [ ("staffId", cs (tshow managerStaff.id))
                            , ("origin", "page")
                            , ("startDate", "2025-01-13")
                            , ("endDate", "2025-01-14")
                            , ("notes", "Manager actor dependency")
                            ]

                response `responseStatusShouldBe` status200
                let triggerHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "bepis:live-fragments-refresh")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "leave-section-count")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "leave-section-list")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "leave-availability-warnings")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "leave-side-panel-content")
                triggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "\"leaveSection\":\"archive\"")
                triggerHeader `shouldSatisfy` maybe True (not . Text.isInfixOf "\"leaveSection\":\"pending\"")

        it "creating self-service leave updates actor fragments without manager-scope fanout" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                user <- createUserRecord "leave-htmx-create@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Worker
                _ <- createStaffRecord venue (Just user) "Liv" "Create"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                _ <- venueConfig |> set #unavailableStaffWarningThreshold (Just 1) |> updateRecord

                versionBefore <- currentLiveUpdateVersion (LeaveLive.leaveRequestsLiveScope (unpackId venue.id))

                response <- withUserAndCurrentVenue user venue.id do
                    withRequestHeaders
                        [ ("HX-Request", "true")
                        , ("X-Live-Update-Client-Id", "leave-create-client")
                        ] do
                            callActionWithParams CreateLeaveRequestAction
                                [ ("startDate", "2025-01-13")
                                , ("endDate", "2025-01-14")
                                , ("notes", "Family event")
                                , ("responseContext", "self-service")
                                ]

                response `responseStatusShouldBe` status200
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                lookup "HX-Reswap" (responseHeaders response) `shouldBe` Just "none"
                bodyText `shouldNotContain` "id=\"profile-leave\""
                bodyText `shouldNotContain` "id=\"self-service-leave-form-fragment\""
                bodyText `shouldNotContain` "id=\"self-service-leave-history-fragment\""
                bodyText `shouldContain` "Unavailable period submitted"
                bodyText `shouldNotContain` "id=\"profile-content-fragment\""
                let actorRefreshHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-form")
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-history")

                versionAfter <- currentLiveUpdateVersion (LeaveLive.leaveRequestsLiveScope (unpackId venue.id))
                versionAfter `shouldBe` versionBefore

        it "resets the shared self-service form and refreshes profile history when mounted" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Shared Leave Venue"
                user <- createUserRecord "leave-shared-create@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Worker
                _ <- createStaffRecord venue (Just user) "Rae" "Roster"

                response <- withUserAndCurrentVenue user venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("startDate", "2025-01-13")
                            , ("endDate", "2025-01-14")
                            , ("notes", "Shared quick tool")
                            , ("responseContext", "self-service")
                            ]

                response `responseStatusShouldBe` status200
                lookup "HX-Reswap" (responseHeaders response) `shouldBe` Just "none"
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                bodyText `shouldContain` "Unavailable period submitted"
                bodyText `shouldNotContain` "id=\"self-service-leave-form-fragment\""
                bodyText `shouldNotContain` "id=\"self-service-leave-history-fragment\""
                bodyText `shouldNotContain` "id=\"roster-content\""
                bodyText `shouldNotContain` "id=\"profile-leave\""
                bodyText `shouldNotContain` "id=\"leave-requests-content\""
                let actorRefreshHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-form")
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-history")

        it "redirects self-service submission when no operational staff record exists" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                incompleteUser <- createUserRecord "leave-profile-no-staff@example.com" "staff" False
                _ <- createVenueMembershipRecord venue incompleteUser Worker
                user <- incompleteUser |> set #isProfileCompleted True |> updateRecord

                response <- withUserAndCurrentVenue user venue.id do
                    withRequestHeaders [("HX-Request", "true")] do
                        callActionWithParams CreateLeaveRequestAction
                            [ ("startDate", "2025-01-13")
                            , ("endDate", "2025-01-14")
                            , ("notes", "Family event")
                            , ("responseContext", "profile")
                            , ("section", "leave")
                            ]

                response `responseStatusShouldBe` status302

        it "infers shared self-service context from the HTMX target when responseContext is missing" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                user <- createUserRecord "leave-profile-target-inference@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Manager
                _ <- createStaffRecord venue (Just user) "Admin" "Crew"

                response <- withUserAndCurrentVenue user venue.id do
                    withRequestHeaders
                        [ ("HX-Request", "true")
                        , ("HX-Target", "self-service-leave-form-fragment")
                        ] do
                            callActionWithParams CreateLeaveRequestAction
                                [ ("startDate", "2025-01-13")
                                , ("endDate", "2025-01-14")
                                , ("notes", "HTMX target inference")
                                ]

                response `responseStatusShouldBe` status200
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                lookup "HX-Reswap" (responseHeaders response) `shouldBe` Just "none"
                bodyText `shouldNotContain` "id=\"profile-leave\""
                bodyText `shouldNotContain` "id=\"self-service-leave-form-fragment\""
                bodyText `shouldNotContain` "id=\"self-service-leave-history-fragment\""
                bodyText `shouldContain` "Unavailable period submitted"
                bodyText `shouldNotContain` "id=\"leave-requests-content\""
                let actorRefreshHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-form")
                actorRefreshHeader `shouldSatisfy` maybe False (Text.isInfixOf "self-service-leave-history")

        it "manager review actions bump the leave scope version" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                manager <- createUserRecord "leave-live-manager@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Dina" "Leave"
                today <- currentVenueDayOf venue
                leaveRequest <- createLeaveRequestRecord venue staff (addDays 7 today) (addDays 9 today) LeaveRequestStatusEnumPending

                versionBefore <- currentLiveUpdateVersion (LeaveLive.leaveRequestsLiveScope (unpackId venue.id))

                response <- withUserAndCurrentVenue manager venue.id do
                    withRequestHeaders [("HX-Request", "true"), ("X-Live-Update-Client-Id", "leave-approve-client")] do
                        callAction ApproveLeaveRequestAction { leaveRequestId = leaveRequest.id }

                response `responseStatusShouldBe` status200
                body <- responseBody response
                let bodyText = cs (LByteString.unpack body)
                lookup "HX-Reswap" (responseHeaders response) `shouldBe` Just "none"
                bodyText `shouldNotContain` "id=\"leave-requests-content\""
                bodyText `shouldContain` "id=\"dialog-overlay-mount\" hx-swap-oob=\"innerHTML\""
                let leaveReviewTriggerHeader = cs <$> lookup "HX-Trigger" (responseHeaders response)
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "bepis:live-fragments-refresh")
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "\"kind\":\"leave-section-count\"")
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "\"kind\":\"leave-section-list\"")
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "\"leaveSection\":\"pending\"")
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (Text.isInfixOf "\"leaveSection\":\"approved\"")
                leaveReviewTriggerHeader `shouldSatisfy` maybe False (not . Text.isInfixOf "leave-requests-content")
                versionAfter <- currentLiveUpdateVersion (LeaveLive.leaveRequestsLiveScope (unpackId venue.id))
                versionAfter `shouldBe` versionBefore

        it "writes an audit event when approving a leave request" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                manager <- createUserRecord "leave-approve@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Ava" "Leave"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                leaveRequest <- createLeaveRequestRecord venue staff today (addDays 1 today) LeaveRequestStatusEnumPending

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction ApproveLeaveRequestAction { leaveRequestId = leaveRequest.id }

                response `responseStatusShouldBe` status302

                updatedLeaveRequest <- fetch leaveRequest.id
                inputValue updatedLeaveRequest.status `shouldBe` "approved"

                leaveEvent <- query @LeaveRequestEvent |> fetchOne
                inputValue leaveEvent.eventType `shouldBe` "approved"
                fmap inputValue leaveEvent.previousStatus `shouldBe` Just "pending"
                fmap inputValue leaveEvent.newStatus `shouldBe` Just "approved"

                auditEvent <- query @AuditEvent |> fetchOne
                auditEvent.venueId `shouldBe` unpackId venue.id
                auditEvent.actorUserId `shouldBe` unpackId manager.id
                auditEvent.eventType `shouldBe` "leave_approved"
                auditEvent.targetTable `shouldBe` "leave_requests"
                auditEvent.targetId `shouldBe` unpackId leaveRequest.id

        it "writes an audit event when denying a leave request" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                manager <- createUserRecord "leave-deny@example.com" "staff" True
                _ <- createVenueMembershipRecord venue manager Manager
                staff <- createStaffRecord venue Nothing "Dina" "Leave"
                venueConfig <- query @VenueConfig |> filterWhere (#venueId, unpackId venue.id) |> fetchOne
                today <- currentVenueCalendarDay venueConfig
                leaveRequest <- createLeaveRequestRecord venue staff today (addDays 1 today) LeaveRequestStatusEnumPending

                response <- withUserAndCurrentVenue manager venue.id do
                    callAction DenyLeaveRequestAction { leaveRequestId = leaveRequest.id }

                response `responseStatusShouldBe` status302

                updatedLeaveRequest <- fetch leaveRequest.id
                inputValue updatedLeaveRequest.status `shouldBe` "denied"

                leaveEvent <- query @LeaveRequestEvent |> fetchOne
                inputValue leaveEvent.eventType `shouldBe` "denied"
                fmap inputValue leaveEvent.previousStatus `shouldBe` Just "pending"
                fmap inputValue leaveEvent.newStatus `shouldBe` Just "denied"

                auditEvent <- query @AuditEvent |> fetchOne
                auditEvent.eventType `shouldBe` "leave_denied"
                auditEvent.targetId `shouldBe` unpackId leaveRequest.id

        it "writes a leave event when creating a leave request" $ withContext do
            withCleanDb do
                venue <- createVenueWithConfig "Leave Venue"
                user <- createUserRecord "leave-create@example.com" "staff" True
                _ <- createVenueMembershipRecord venue user Worker
                _ <- createStaffRecord venue (Just user) "Liv" "Create"

                response <- withUserAndCurrentVenue user venue.id do
                    callActionWithParams CreateLeaveRequestAction
                        [ ("startDate", "2025-01-13")
                        , ("endDate", "2025-01-14")
                        , ("notes", "Family event")
                        ]

                response `responseStatusShouldBe` status302

                leaveEvent <- query @LeaveRequestEvent |> fetchOne
                inputValue leaveEvent.eventType `shouldBe` "created"
                leaveEvent.previousStatus `shouldBe` Nothing
                fmap inputValue leaveEvent.newStatus `shouldBe` Just "pending"

