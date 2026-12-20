-- | Whether a venue has been switched to ADR 0012 leave accrual. ADR 0012
-- ships dormant: without an activation row a venue keeps
-- @hospitality-award-v1@ approvals and the original Xero submission path.
-- This module only reads; "Application.Xero.LeaveAccrualActivation" owns
-- the audited switch.
module Application.Xero.LeaveAccrualActivation.Status
    ( fetchLeaveAccrualActiveVenueIds
    , venueLeaveAccrualActive
    , fetchVenueLeaveAccrualActivation
    ) where

import qualified Data.List as List
import qualified Data.Set as Set
import Generated.Types
import IHP.ControllerPrelude

fetchLeaveAccrualActiveVenueIds :: (?modelContext :: ModelContext) => [UUID] -> IO (Set.Set UUID)
fetchLeaveAccrualActiveVenueIds [] = pure Set.empty
fetchLeaveAccrualActiveVenueIds venueIds =
    query @XeroLeaveAccrualActivation
        |> filterWhereIn (#venueId, List.nub venueIds)
        |> fetch
        |> fmap (Set.fromList . map (.venueId))

venueLeaveAccrualActive :: (?modelContext :: ModelContext) => UUID -> IO Bool
venueLeaveAccrualActive venueId =
    query @XeroLeaveAccrualActivation
        |> filterWhere (#venueId, venueId)
        |> fetchExists

fetchVenueLeaveAccrualActivation :: (?modelContext :: ModelContext) => UUID -> IO (Maybe XeroLeaveAccrualActivation)
fetchVenueLeaveAccrualActivation venueId =
    query @XeroLeaveAccrualActivation
        |> filterWhere (#venueId, venueId)
        |> fetchOneOrNothing
