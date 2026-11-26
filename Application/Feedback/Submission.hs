-- | Shared construction and validation for new feedback submissions. Every
-- submission path (the Feedback dialog and system-composed support reports)
-- attributes the item to the current venue and effective user, starts Private,
-- and applies the same bounded-text rules before 'Mutations.submitFeedback'.
module Application.Feedback.Submission
    ( buildNewFeedbackItem
    , feedbackContentMaxLength
    , validateNewFeedbackItem
    ) where

import Application.Helper.Controller.Input (boundedText, normalizeTextField)
import Application.Helper.ControllerContext (currentVenueId,
                                             effectiveCurrentUser)
import Data.Coerce (coerce)
import qualified Data.Text as Text
import Generated.Types
import IHP.ControllerPrelude

buildNewFeedbackItem :: (?context :: ControllerContext) => UserFeedbackItem
buildNewFeedbackItem =
    newRecord @UserFeedbackItem
        |> set #venueId (coerce currentVenueId)
        |> set #submittedByUserId (coerce effectiveCurrentUser.id)
        |> set #title ""
        |> set #feedbackType Bug
        |> set #lifecycle Private
        |> set #content ""

feedbackContentMaxLength :: Int
feedbackContentMaxLength = 3000

validateNewFeedbackItem :: (?context :: ControllerContext) => FeedbackTypeEnum -> Text -> Text -> UserFeedbackItem
validateNewFeedbackItem feedbackType title content =
    buildNewFeedbackItem
        |> set #feedbackType feedbackType
        |> set #title title
        |> normalizeTextField #title
        |> validateField #title nonEmpty
        |> validateField #title (boundedText 120)
        |> set #content content
        |> normalizeTextField #content
        |> validateField #content nonEmpty
        |> validateField #content feedbackContentMinLength
        |> validateField #content (boundedText feedbackContentMaxLength)

feedbackContentMinLength :: Text -> ValidatorResult
feedbackContentMinLength content
    | Text.length content >= 3 = Success
    | otherwise = Failure "Please enter at least 3 characters"
