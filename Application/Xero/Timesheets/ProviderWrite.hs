{-# OPTIONS_GHC -Werror=incomplete-patterns #-}

-- | Stable provider-write identity and recovery policy for Xero timesheets.
module Application.Xero.Timesheets.ProviderWrite
    ( XeroTimesheetWriteFailureAction (..)
    , XeroTimesheetWriteOperation (..)
    , xeroTimesheetOperationCreatesTimesheet
    , xeroTimesheetOperationForDecision
    , xeroTimesheetRequestForOperation
    , xeroTimesheetWriteFailureAction
    , xeroTimesheetWriteIdempotencyKey
    , xeroTimesheetWriteOperationFromPersistence
    ) where

import Application.Helper.Xero.Types (XeroClientError (..),
                                      XeroTimesheetCreateProtocol (..))
import Application.Xero.Timesheets.Reconciliation (XeroTimesheetReconciliationDecision (..))
import qualified Data.Aeson as Aeson
import qualified Data.Aeson.Key as AesonKey
import qualified Data.Aeson.KeyMap as AesonKeyMap
import qualified Data.Text as Text
import qualified Data.Vector as Vector
import IHP.Prelude
import Text.Read (readMaybe)

data XeroTimesheetWriteOperation
    = InitialXeroTimesheetCreate !XeroTimesheetCreateProtocol
    | UpdateXeroTimesheetDraft !Text
    -- | Revert a Bepis-approved timesheet to Draft, then replace it (v1).
    -- Persisted as "reopen-v1"; the request payload carries the TimesheetID.
    | ReopenApprovedXeroTimesheet !Text
    | ReplaceMissingXeroTimesheetDraft !XeroTimesheetCreateProtocol
    deriving (Eq, Show)

data XeroTimesheetWriteFailureAction
    = RefetchAfterMissingUpdate
    | RefetchAfterCreateConflict
    | FailUncertainXeroTimesheetWrite
    | FailXeroTimesheetWrite
    deriving (Eq, Show)

xeroTimesheetOperationForDecision :: XeroTimesheetCreateProtocol -> XeroTimesheetReconciliationDecision -> Maybe XeroTimesheetWriteOperation
xeroTimesheetOperationForDecision createProtocol CreateXeroTimesheet = Just (InitialXeroTimesheetCreate createProtocol)
xeroTimesheetOperationForDecision _ (UpdateXeroDraft timesheetId) = Just (UpdateXeroTimesheetDraft timesheetId)
xeroTimesheetOperationForDecision _ (ReopenBepisApprovedXeroTimesheet timesheetId) = Just (ReopenApprovedXeroTimesheet timesheetId)
xeroTimesheetOperationForDecision createProtocol (ReplaceMissingXeroDraft _) = Just (ReplaceMissingXeroTimesheetDraft createProtocol)
xeroTimesheetOperationForDecision _ XeroSubmissionInProgress = Nothing
xeroTimesheetOperationForDecision _ BlockXeroNonDraft {} = Nothing
xeroTimesheetOperationForDecision _ BlockDistinctXeroTimesheets {} = Nothing
xeroTimesheetOperationForDecision _ BlockUnknownXeroStatus {} = Nothing
xeroTimesheetOperationForDecision _ BlockMissingXeroTimesheetId {} = Nothing

xeroTimesheetOperationCreatesTimesheet :: XeroTimesheetWriteOperation -> Bool
xeroTimesheetOperationCreatesTimesheet InitialXeroTimesheetCreate {}       = True
xeroTimesheetOperationCreatesTimesheet UpdateXeroTimesheetDraft {}          = False
xeroTimesheetOperationCreatesTimesheet ReopenApprovedXeroTimesheet {}      = False
xeroTimesheetOperationCreatesTimesheet ReplaceMissingXeroTimesheetDraft {} = True

xeroTimesheetWriteIdempotencyKey ::
    UUID ->
    Int ->
    XeroTimesheetWriteOperation ->
    Text
xeroTimesheetWriteIdempotencyKey submissionId operationSequence operation =
    Text.intercalate
        ":"
        [ "xero-timesheet"
        , tshow submissionId
        , tshow operationSequence
        , xeroTimesheetWriteOperationName operation
        ]

xeroTimesheetWriteOperationName :: XeroTimesheetWriteOperation -> Text
xeroTimesheetWriteOperationName (InitialXeroTimesheetCreate XeroTimesheetCreateV1) = "create-v1"
xeroTimesheetWriteOperationName (InitialXeroTimesheetCreate XeroTimesheetCreateV2) = "create-v2"
xeroTimesheetWriteOperationName UpdateXeroTimesheetDraft {} = "replace-v1"
xeroTimesheetWriteOperationName ReopenApprovedXeroTimesheet {} = "reopen-v1"
xeroTimesheetWriteOperationName (ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV1) = "replace-missing-v1"
xeroTimesheetWriteOperationName (ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV2) = "replace-missing-v2"

xeroTimesheetRequestForOperation :: XeroTimesheetWriteOperation -> Aeson.Value -> Aeson.Value
xeroTimesheetRequestForOperation operation (Aeson.Array values) =
    Aeson.Array (Vector.map updateRequestObject values)
  where
    updateRequestObject (Aeson.Object object) =
        Aeson.Object $
            case operation of
                InitialXeroTimesheetCreate {} -> AesonKeyMap.delete timesheetIdKey object
                UpdateXeroTimesheetDraft timesheetId -> AesonKeyMap.insert timesheetIdKey (Aeson.String timesheetId) object
                ReopenApprovedXeroTimesheet timesheetId -> AesonKeyMap.insert timesheetIdKey (Aeson.String timesheetId) object
                ReplaceMissingXeroTimesheetDraft {} -> AesonKeyMap.delete timesheetIdKey object
    updateRequestObject value = value
    timesheetIdKey = AesonKey.fromText "TimesheetID"
xeroTimesheetRequestForOperation _ value = value

xeroTimesheetWriteOperationFromPersistence ::
    UUID ->
    Text ->
    Aeson.Value ->
    Either Text XeroTimesheetWriteOperation
xeroTimesheetWriteOperationFromPersistence submissionId idempotencyKey requestPayload = do
    persistedOperationName <-
        case Text.splitOn ":" idempotencyKey of
            ["xero-timesheet", persistedSubmissionId, operationSequence, operationName]
                | persistedSubmissionId == tshow submissionId
                , Just sequenceNumber <- readMaybe (cs operationSequence) :: Maybe Int
                , sequenceNumber >= 0 -> Right operationName
            _ -> Left invalidKeyMessage
    let operation =
            case requestTimesheetId requestPayload of
                Just timesheetId
                    | persistedOperationName == "reopen-v1" -> ReopenApprovedXeroTimesheet timesheetId
                    | otherwise -> UpdateXeroTimesheetDraft timesheetId
                Nothing -> operationWithoutTimesheetId persistedOperationName
    if persistedOperationMatches operation persistedOperationName
        then Right operation
        else Left invalidKeyMessage
  where
    persistedOperationMatches (InitialXeroTimesheetCreate XeroTimesheetCreateV1) name = name `elem` ["create", "create-v1"]
    persistedOperationMatches (UpdateXeroTimesheetDraft {}) name = name `elem` ["update", "replace-v1"]
    persistedOperationMatches (ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV1) name = name `elem` ["replace", "replace-missing-v1"]
    persistedOperationMatches operation name = xeroTimesheetWriteOperationName operation == name
    operationWithoutTimesheetId "create" = InitialXeroTimesheetCreate XeroTimesheetCreateV1
    operationWithoutTimesheetId "create-v1" = InitialXeroTimesheetCreate XeroTimesheetCreateV1
    operationWithoutTimesheetId "create-v2" = InitialXeroTimesheetCreate XeroTimesheetCreateV2
    operationWithoutTimesheetId "replace" = ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV1
    operationWithoutTimesheetId "replace-missing-v1" = ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV1
    operationWithoutTimesheetId "replace-missing-v2" = ReplaceMissingXeroTimesheetDraft XeroTimesheetCreateV2
    operationWithoutTimesheetId _ = InitialXeroTimesheetCreate XeroTimesheetCreateV1
    invalidKeyMessage = "Persisted Xero timesheet operation does not match its idempotency key."

requestTimesheetId :: Aeson.Value -> Maybe Text
requestTimesheetId (Aeson.Array values) =
    listToMaybe (Vector.toList values) >>= \case
        Aeson.Object object ->
            case AesonKeyMap.lookup (AesonKey.fromText "TimesheetID") object of
                Just (Aeson.String timesheetId) -> Just timesheetId
                _                               -> Nothing
        _ -> Nothing
requestTimesheetId _ = Nothing

xeroTimesheetWriteFailureAction :: XeroTimesheetWriteOperation -> XeroClientError -> XeroTimesheetWriteFailureAction
xeroTimesheetWriteFailureAction operation clientError =
    case clientError of
        XeroHttpError _ -> FailUncertainXeroTimesheetWrite
        XeroDecodeError _ -> FailUncertainXeroTimesheetWrite
        XeroHttpResponseError { statusCode }
            | statusCode `elem` [408, 502, 503, 504] -> FailUncertainXeroTimesheetWrite
            | statusCode == 404
            , UpdateXeroTimesheetDraft {} <- operation -> RefetchAfterMissingUpdate
            | statusCode == 404
            , ReopenApprovedXeroTimesheet {} <- operation -> RefetchAfterMissingUpdate
            | statusCode == 409
            , xeroTimesheetOperationCreatesTimesheet operation -> RefetchAfterCreateConflict
            | otherwise -> FailXeroTimesheetWrite
        XeroSemanticError _ -> FailXeroTimesheetWrite
        XeroNoTenantsError -> FailXeroTimesheetWrite
