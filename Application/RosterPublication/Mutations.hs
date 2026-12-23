{-# LANGUAGE RankNTypes #-}

module Application.RosterPublication.Mutations
    ( normalizePublishedRosterWindows
    , withRosterCalendarLockInCurrentTransaction
    , withRosterWindowDateLock
    , withRosterWindowDateLockInCurrentTransaction
    ) where

import Application.RosterPublication (calendarHoldFrom)
import qualified Database.PostgreSQL.Simple as PG
import Generated.Types
import IHP.ControllerPrelude

-- QueryBuilder cannot express this window-function update. Keep the unavoidable
-- set-based normalization beside the publication locks that serialize it.
-- Returns the days it moved to Draft.
normalizePublishedRosterWindows :: (?modelContext :: ModelContext) => UTCTime -> Id Venue -> Int -> IO [Id RosterDay]
normalizePublishedRosterWindows now venueId rosterWeekStartsOn = do
    draftedDayIds :: [PG.Only UUID] <- unsafeSqlQuery
        "WITH published_groups AS ( \
        \    SELECT id, COUNT(*) OVER ( \
        \        PARTITION BY roster_group_id, \
        \        operational_date - (((EXTRACT(DOW FROM operational_date)::int - ? + 7) % 7)::int) \
        \    ) AS published_day_count \
        \    FROM roster_days \
        \    WHERE venue_id = ? AND publication_state = 'published' \
        \) \
        \UPDATE roster_days \
        \SET publication_state = 'draft', calendar_hold_until = ? \
        \FROM published_groups \
        \WHERE roster_days.id = published_groups.id \
        \AND published_groups.published_day_count < 7 \
        \RETURNING roster_days.id"
        (rosterWeekStartsOn, unpackId venueId, calendarHoldFrom now)
    pure [Id dayId | PG.Only dayId <- draftedDayIds]

withRosterCalendarLockInCurrentTransaction :: (?modelContext :: ModelContext) => Id Venue -> IO value -> IO value
withRosterCalendarLockInCurrentTransaction venueId action = do
    let lockKey = "roster-calendar:" <> tshow venueId
    _ :: Bool <- unsafeSqlQueryScalar
        "SELECT TRUE FROM (SELECT pg_advisory_xact_lock(hashtext(?))) AS roster_calendar_lock"
        (PG.Only lockKey)
    action

-- Keep the body context-polymorphic until 'withTransaction' installs its
-- transaction runner; accepting a pre-bound 'IO' action lets writes escape it.
withRosterWindowDateLock :: (?modelContext :: ModelContext) => Id Venue -> Id RosterGroup -> Day -> Day -> ((?modelContext :: ModelContext) => IO value) -> IO value
withRosterWindowDateLock venueId rosterGroupId windowStart windowEnd action =
    withTransaction do
        withRosterWindowDateLockInCurrentTransaction venueId rosterGroupId windowStart windowEnd action

withRosterWindowDateLockInCurrentTransaction :: (?modelContext :: ModelContext) => Id Venue -> Id RosterGroup -> Day -> Day -> IO value -> IO value
withRosterWindowDateLockInCurrentTransaction venueId rosterGroupId windowStart windowEnd action =
    withRosterCalendarLockInCurrentTransaction venueId do
        let lockKey = "roster-window-date:" <> tshow venueId <> ":" <> tshow rosterGroupId <> ":" <> tshow windowStart <> ":" <> tshow windowEnd
        _ :: Bool <- unsafeSqlQueryScalar
            "SELECT TRUE FROM (SELECT pg_advisory_xact_lock(hashtext(?))) AS roster_window_date_lock"
            (PG.Only lockKey)
        action
