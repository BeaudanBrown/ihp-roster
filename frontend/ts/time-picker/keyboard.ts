import type { TimePickerOption } from "../generated/contracts";

export type TimePickerStepDirection = -1 | 1;

// Short input names a whole hour; the third digit starts a minute prefix.
function compactTimePrefix(digits: string): string | null {
    if (!/^\d{1,4}$/.test(digits)) return null;
    const hour = digits.slice(0, 2).padStart(2, "0");
    if (Number(hour) > 23) return null;
    return `${hour}:${digits.slice(2) || "00"}`;
}

export function compactTimePickerOption(
    digits: string,
    options: ReadonlyArray<TimePickerOption>,
): TimePickerOption | null {
    const prefix = compactTimePrefix(digits);
    return prefix === null ? null : options.find((option) => option.value.startsWith(prefix)) ?? null;
}

// Native minute inputs have no rendered option inventory. Validated HH:MM
// values sort chronologically, including within either side of a wrapped range.
export function compactNativeMinuteValue(digits: string, start: string, end: string): string | null {
    const prefix = compactTimePrefix(digits);
    if (prefix === null) return null;
    const hour = prefix.slice(0, 2);
    for (let minute = 0; minute < 60; minute += 1) {
        const value = hour + ":" + String(minute).padStart(2, "0");
        const inRange = start <= end ? value >= start && value <= end : value >= start || value <= end;
        if (inRange && value.startsWith(prefix)) return value;
    }
    return null;
}

export function steppedTimePickerOption(
    options: ReadonlyArray<TimePickerOption>,
    currentValue: string,
    direction: TimePickerStepDirection,
): TimePickerOption | null {
    if (options.length === 0) return null;

    const currentIndex = options.findIndex((option) => option.value === currentValue);
    if (currentIndex < 0) {
        return direction === 1 ? options[0] : options[options.length - 1];
    }

    const nextIndex = (currentIndex + direction + options.length) % options.length;
    return options[nextIndex] ?? null;
}
