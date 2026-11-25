import {
    parseRosterWeekOverviewDayConfig,
    parseRosterWeekOverviewPanelConfig,
    type RosterWeekOverviewDayConfig,
    type RosterWeekOverviewPanelConfig,
} from "../generated/contracts";

export function parseRosterWeekOverviewPanelConfiguration(
    raw: string,
): RosterWeekOverviewPanelConfig {
    return parseRosterWeekOverviewPanelConfig(JSON.parse(raw) as unknown);
}

export function parseRosterWeekOverviewDayConfiguration(
    raw: string,
): RosterWeekOverviewDayConfig {
    return parseRosterWeekOverviewDayConfig(JSON.parse(raw) as unknown);
}
