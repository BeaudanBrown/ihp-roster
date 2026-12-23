module Application.RosterPublication
    ( calendarHoldFrom
    , publishRosterDay
    , returnRosterDayToDraft
    , rosterDaysArePublished
    ) where

import Generated.Types
import IHP.Prelude

rosterDaysArePublished :: [RosterDay] -> Bool
rosterDaysArePublished rosterDays =
    length rosterDays == 7
        && length (nub (map (.operationalDate) rosterDays)) == 7
        && all ((== Published) . (.publicationState)) rosterDays

publishRosterDay :: RosterDay -> RosterDay
publishRosterDay day =
    day
        |> set #publicationState Published
        |> set #calendarHoldUntil Nothing

-- | Staff calendars keep a day's shifts for a while after it leaves Published,
-- so that a quick correction does not empty and refill them. A day that is
-- already Draft keeps its original deadline.
returnRosterDayToDraft :: UTCTime -> RosterDay -> RosterDay
returnRosterDayToDraft now day
    | day.publicationState == Draft = day
    | otherwise =
        day
            |> set #publicationState Draft
            |> set #calendarHoldUntil (Just (calendarHoldFrom now))

calendarHoldFrom :: UTCTime -> UTCTime
calendarHoldFrom = addUTCTime (2 * 60 * 60)
