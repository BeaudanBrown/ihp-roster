import {
    parseTimePickerConfiguration,
    parseTimePickerOptionConfiguration,
    timePickerOptionsForConfiguration,
} from "../time-picker/configuration";
import { compactNativeMinuteValue, compactTimePickerOption, steppedTimePickerOption } from "../time-picker/keyboard";
import { assertDeepEqual, assertEqual, assertThrows, test } from "./harness";

const overnightConfig = {
    rangeStart: "23:45",
    rangeEnd: "00:15",
    stepMinutes: 15,
    emptyLabel: "Start",
} as const;

const optionInventory = [
    { value: "23:30", label: "11:30 PM" },
    { value: "23:45", label: "11:45 PM" },
    { value: "00:00", label: "12:00 AM" },
    { value: "00:15", label: "12:15 AM" },
    { value: "00:30", label: "12:30 AM" },
] as const;

test("time picker parses exact generated field and option payloads", () => {
    assertDeepEqual(parseTimePickerConfiguration(JSON.stringify(overnightConfig)), overnightConfig);
    assertDeepEqual(
        parseTimePickerOptionConfiguration(JSON.stringify(optionInventory[1])),
        optionInventory[1],
    );
});

test("time picker uses the Haskell-rendered option inventory for wrapped ranges", () => {
    assertDeepEqual(timePickerOptionsForConfiguration(overnightConfig, optionInventory), [
        { value: "23:45", label: "11:45 PM" },
        { value: "00:00", label: "12:00 AM" },
        { value: "00:15", label: "12:15 AM" },
    ]);
});

test("time picker keyboard stepping wraps and selects a boundary from an empty value", () => {
    assertDeepEqual(steppedTimePickerOption(optionInventory, "23:45", 1), optionInventory[2]);
    assertDeepEqual(steppedTimePickerOption(optionInventory, "00:30", 1), optionInventory[0]);
    assertDeepEqual(steppedTimePickerOption(optionInventory, "23:30", -1), optionInventory[4]);
    assertDeepEqual(steppedTimePickerOption(optionInventory, "", 1), optionInventory[0]);
    assertDeepEqual(steppedTimePickerOption(optionInventory, "", -1), optionInventory[4]);
});

test("time picker compact typing preserves the latest valid interval selection", () => {
    const options = ["01:00", "12:00", "12:15", "12:30", "12:45"].map((value) => ({ value, label: value }));
    assertEqual(compactTimePickerOption("1", options)?.value, "01:00");
    assertEqual(compactTimePickerOption("12", options)?.value, "12:00");
    assertEqual(compactTimePickerOption("121", options)?.value, "12:15");
    assertEqual(compactTimePickerOption("1215", options)?.value, "12:15");
    assertEqual(compactTimePickerOption("1217", options), null);
    assertEqual(compactNativeMinuteValue("121", "00:00", "23:45"), "12:10");
    assertEqual(compactNativeMinuteValue("1217", "00:00", "23:45"), "12:17");
});

test("compact typing selects exactly the offered overnight quarter hours", () => {
    const options = timePickerOptionsForConfiguration(overnightConfig, optionInventory);
    for (const option of options) {
        assertEqual(compactTimePickerOption(option.value.replace(":", ""), options), option);
    }
    assertEqual(compactTimePickerOption("2330", options), null);
    assertEqual(compactTimePickerOption("0030", options), null);
});

test("off-quarter starts are invalid only for quarter-hour pickers", () => {
    const offQuarter = { ...overnightConfig, rangeStart: "23:47" };
    assertThrows(() => parseTimePickerConfiguration(JSON.stringify(offQuarter)), "must start on a quarter hour");
    const minuteConfig = { ...offQuarter, stepMinutes: 1 };
    assertDeepEqual(parseTimePickerConfiguration(JSON.stringify(minuteConfig)), minuteConfig);
    assertEqual(compactNativeMinuteValue("2347", minuteConfig.rangeStart, minuteConfig.rangeEnd), "23:47");
    assertEqual(compactNativeMinuteValue("0015", minuteConfig.rangeStart, minuteConfig.rangeEnd), "00:15");
    assertEqual(compactNativeMinuteValue("0016", minuteConfig.rangeStart, minuteConfig.rangeEnd), null);
});

test("time picker rejects malformed payloads instead of supplying fallback data or copy", () => {
    assertThrows(
        () => parseTimePickerConfiguration(JSON.stringify({ ...overnightConfig, extra: true })),
        "Invalid TimePickerConfig",
    );
    assertThrows(
        () => parseTimePickerConfiguration(JSON.stringify({ ...overnightConfig, emptyLabel: "   " })),
        "emptyLabel must not be empty",
    );
    assertThrows(
        () => parseTimePickerOptionConfiguration(JSON.stringify({ value: "23:45", label: "11:45 PM", extra: true })),
        "Invalid TimePickerOption",
    );
    assertThrows(
        () => timePickerOptionsForConfiguration(overnightConfig, optionInventory.filter((option) => option.value !== "00:00")),
        "missing rendered option 00:00",
    );
});
