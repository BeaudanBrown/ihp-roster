import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { isSurfaceFragmentKey, isTimesheetsMountedFragmentConfig, parseFrontendSurfaceMountConfig } from '../../frontend/ts/generated/contracts.ts';

// stdin comes directly from frontendSurfaceMountConfigJson in FrontendSurfaceDslSpec.
const mount = parseFrontendSurfaceMountConfig(JSON.parse(readFileSync(0, 'utf8')));
const [fragment] = mount.fragments;
assert.equal(mount.surface, 'timesheets');
assert.equal(isTimesheetsMountedFragmentConfig(fragment), true);
const foreignKey = { surface: 'roster', kind: 'roster-content', params: null };
assert.equal(isSurfaceFragmentKey(foreignKey), true);
for (const change of [{ fragmentKey: foreignKey }, { targetId: '' }, { url: '' }, { unexpected: true }]) {
    const invalid = { ...fragment, ...change };
    assert.equal(isTimesheetsMountedFragmentConfig(invalid), false);
    assert.throws(() => parseFrontendSurfaceMountConfig({ ...mount, fragments: [invalid] }));
}
