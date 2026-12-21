import { parseHoverPreviewConfig, type HoverPreviewConfig } from "../generated/contracts";

const maximumOpenDelayMs = 5000;

export function parseHoverPreviewConfiguration(raw: string): HoverPreviewConfig {
    const config = parseHoverPreviewConfig(JSON.parse(raw) as unknown);
    if (config.openDelayMs < 0 || config.openDelayMs > maximumOpenDelayMs) {
        throw new Error("hover preview openDelayMs is out of range");
    }
    return config;
}

/** Only fine pointers hover; touch and unknown pointers go straight to the trigger's own action. */
export function pointerTypeOpensPreview(pointerType: string): boolean {
    return pointerType === "mouse" || pointerType === "pen";
}
