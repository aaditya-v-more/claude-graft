'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync('Sources/Shared/SidebarStorage.swift', 'utf8').replace(/\r\n/g, '\n');
const script = source.split('static let script = #"""\n')[1].split('\n"""#')[0];
const context = {require, module: {exports: {}}, process: {versions: {}}, structuredClone, Date};
vm.runInNewContext(script, context);
const api = context.module.exports;
const plain = value => JSON.parse(JSON.stringify(value));
let checks = 0;
function check(what, run) { run(); checks++; console.log('  ok    ' + what); }
const frame = {version: 1, state: {pinnedOrder: ['chat:remote', 'code:local_a', 'cowork:space', 'code:local_b'],
    sortByByMode: {code: 'recency', cowork: 'created'}, groupByByMode: {code: 'project'}, sidebarWidth: 290,
    customGroupsByScope: {'account/org': {groups: [{id: 'g', name: 'Keep this'}]}}, lastSidebarScopeKey: 'account/org'}};
const raw = {pin: JSON.stringify({version: 0, state: {starredIds: ['local_a', 'local_b', 'remote'], unrelated: true}, updatedAt: 1}),
    local: {'dframe-store': JSON.stringify(frame),
        'ccd-sync-owner': 'account', 'ccd-sync-active': '1', 'ccd-sync-quarantine': null,
        'ccd-sync-pending:ccd/dframe-store': null,
        'LSS-persisted.starred-local-code-sessions': JSON.stringify({value: ['local_a', 'local_b', 'local_private'], tabId: 'existing', timestamp: 5}),
        'LSS-persisted.dframe-local-slice': JSON.stringify({value: {pinnedOrder: frame.state.pinnedOrder,
            homeProjectsPinnedOrder: ['project']}, tabId: 'existing', timestamp: 10})}};
const change = {shared: ['local_a', 'local_b', 'local_c'], pins: ['local_b', 'local_c'],
    order: ['local_c', 'local_b'], sort: 'alpha'};
const changed = api.patch(raw, change);
check('an unpin and a new pin reach the authoritative pin set', () => {
    assert.deepEqual(plain(JSON.parse(changed.pin).state.starredIds), ['local_c', 'local_b', 'remote']);
});
check('only shared Code positions change in the mixed pinned section', () => {
    assert.deepEqual(JSON.parse(changed.local['dframe-store']).state.pinnedOrder,
        ['chat:remote', 'code:local_c', 'cowork:space', 'code:local_b']);
});
check('groups, layout, and Cowork sort choices survive a Code sort change', () => {
    const result = JSON.parse(changed.local['dframe-store']);
    const expected = structuredClone(frame); expected.state.pinnedOrder = result.state.pinnedOrder;
    expected.state.sortByByMode.code = 'alpha'; assert.deepEqual(result, expected);
});
check('a changed sort is queued as this account’s own pending preference edit', () => {
    assert.equal(changed.local['ccd-sync-pending:ccd/dframe-store'], 'account/org');
    assert.equal(changed.local['ccd-sync-owner'], 'account');
});
check('pin and manual order changes alone do not queue an account settings upload', () => {
    const result = api.patch(raw, {...change, sort: 'recency'});
    assert.equal(result.local['ccd-sync-pending:ccd/dframe-store'], null);
});
check('sort changes cannot cross a pending account or organization boundary', () => {
    for (const [key, value] of [['ccd-sync-owner', 'another-account'],
        ['ccd-sync-quarantine', '1'], ['ccd-sync-pending:ccd/dframe-store', 'account/another-org']]) {
        assert.throws(() => api.patch({...raw, local: {...raw.local, [key]: value}}, change));
    }
});
check('a sort change preserves the identity of an existing local migration', () => {
    const result = api.patch({...raw, local: {...raw.local,
        'ccd-sync-pending:ccd/dframe-store': 'account/org|migrate'}}, change);
    assert.equal(result.local['ccd-sync-pending:ccd/dframe-store'], 'account/org');
});
check('local-only profiles do not gain a server preference queue', () => {
    const local = {...raw.local, 'ccd-sync-owner': null, 'ccd-sync-active': null};
    assert.equal(api.patch({...raw, local}, change).local['ccd-sync-pending:ccd/dframe-store'], null);
    assert.throws(() => api.patch({...raw, local: {...local, 'ccd-sync-active': '1'}}, change));
});
check('the fallback pin list cannot bring an unpinned chat back', () => {
    assert.deepEqual(JSON.parse(changed.local['LSS-persisted.starred-local-code-sessions']).value,
        ['local_c', 'local_b', 'local_private']);
});
check('the fallback order retains home projects and other sidebar sections', () => {
    const value = JSON.parse(changed.local['LSS-persisted.dframe-local-slice']).value;
    assert.deepEqual(value.homeProjectsPinnedOrder, ['project']);
    assert.deepEqual(value.pinnedOrder, ['chat:remote', 'code:local_c', 'cowork:space', 'code:local_b']);
});
check('the original snapshot stays available for rollback', () => {
    assert.deepEqual(JSON.parse(raw.local['dframe-store']), frame);
});
check('clearing every shared pin clears both browser fallback lists', () => {
    const result = api.patch(raw, {...change, pins: [], order: []});
    assert.deepEqual(JSON.parse(result.pin).state.starredIds, ['remote']);
    assert.deepEqual(JSON.parse(result.local['LSS-persisted.starred-local-code-sessions']).value, ['local_private']);
    assert.deepEqual(JSON.parse(result.local['dframe-store']).state.pinnedOrder, ['chat:remote', 'cowork:space']);
});
check('a newer unknown pin schema is refused', () => {
    assert.throws(() => api.patch({...raw, pin: JSON.stringify({version: 1, state: {starredIds: []}})}, change));
});
check('a malformed fallback is refused before any write', () => {
    assert.throws(() => api.patch({...raw, local: {...raw.local, 'LSS-persisted.dframe-local-slice': '{'}}, change));
});
check('an ordering request cannot add a chat outside the shared set', () => {
    assert.throws(() => api.patch(raw, {...change, pins: ['local_private'], order: ['local_private']}));
});
check('a repeated pin cannot create duplicate sidebar entries', () => {
    assert.throws(() => api.patch(raw, {...change, order: ['local_b', 'local_b']}));
});
const prefs = {mcpServers: {keep: {command: 'example'}}, preferences: {bypassPermissionsOptInByAccount: {own: true},
    epitaxyPrefs: {'starred-local-code-sessions': ['local_a', 'local_private'],
        'dframe-local-slice': {pinnedOrder: ['code:local_a', 'chat:remote'], homeProjectsPinnedOrder: ['project']},
        'epitaxy-auto-mode-consented.own': true}}};
check('desktop preference changes preserve MCP definitions and permission choices', () => {
    const result = plain(api.patchPreferences(prefs, change));
    const expected = structuredClone(prefs);
    expected.preferences.epitaxyPrefs['starred-local-code-sessions'] = ['local_c', 'local_private', 'local_b'];
    expected.preferences.epitaxyPrefs['dframe-local-slice'].pinnedOrder = ['code:local_c', 'chat:remote', 'code:local_b'];
    assert.deepEqual(result, expected); assert.equal(prefs.preferences.epitaxyPrefs['starred-local-code-sessions'][0], 'local_a');
});
check('an unreadable desktop preference collection is refused', () => {
    assert.throws(() => api.patchPreferences({preferences: {epitaxyPrefs: 'invalid'}}, change));
});
check('missing fallback settings can be initialized without importing another account', () => {
    const result = plain(api.patchPreferences({}, change));
    assert.deepEqual(Object.keys(result.preferences), ['epitaxyPrefs']);
    assert.deepEqual(result.preferences.epitaxyPrefs['starred-local-code-sessions'], change.order);
});
check('a profile that never pinned anything reads as an empty pin set', () => {
    const unpinned = {...raw, pin: null};
    assert.deepEqual(plain(api.snapshot(unpinned).pins), []);
    const result = api.patch(unpinned, change);
    assert.deepEqual(plain(JSON.parse(result.pin).state.starredIds), ['local_c', 'local_b']);
    assert.equal(JSON.parse(result.pin).version, 0);
});
check('a second application of the same change preserves the chosen pins and order', () => {
    const result = api.patch(changed, change);
    const a = plain(api.snapshot(changed)), b = plain(api.snapshot(result));
    assert.deepEqual([a.pins,a.order,a.sort], [b.pins,b.order,b.sort]);
});
check('desktop settings written back keep the indent and final newline they had', () => {
    const data = {preferences: {a: 1}};
    assert.equal(api.preferencesText('{\n    "x": 1\n}\n', data), JSON.stringify(data, null, 4) + '\n');
    assert.equal(api.preferencesText('{\n\t"x": 1\n}', data), JSON.stringify(data, null, '\t'));
    assert.equal(api.preferencesText('{"x":1}', data), JSON.stringify(data));
});
check('a settings file written for the first time is indented by two spaces', () => {
    assert.equal(api.preferencesText(null, {a: 1}), '{\n  "a": 1\n}');
});
check('a settings file written back keeps its permissions', () => {
    const os = require('node:os'), path = require('node:path');
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'graft-prefs-'));
    try {
        const file = path.join(folder, 'claude_desktop_config.json');
        fs.writeFileSync(file, '{}'); fs.chmodSync(file, 0o664);
        const mode = fs.statSync(file).mode & 0o777;
        api.atomicWrite(file, '{ "kept": true }', mode);
        assert.equal(fs.statSync(file).mode & 0o777, mode);
        assert.equal(fs.readFileSync(file, 'utf8'), '{ "kept": true }');
        assert.deepEqual(fs.readdirSync(folder), ['claude_desktop_config.json']);
    } finally { fs.rmSync(folder, {recursive: true, force: true}); }
});
check('project rollback removes a key that did not exist rather than storing the text null', () => {
    const values = new Map([['existing', 'before'], ['unrelated', 'keep']]);
    context.localStorage = {getItem: key => values.get(key) ?? null,
        setItem: (key, value) => values.set(key, value), removeItem: key => values.delete(key)};
    const before = api.projectsOperation(['existing', 'missing'], null);
    api.projectsOperation(['existing', 'missing'], {existing: 'changed', missing: 'created'});
    api.projectsOperation(['existing', 'missing'], before);
    assert.deepEqual(plain(api.projectsOperation(['existing', 'missing'], null)), {existing: 'before', missing: null});
    assert.equal(values.get('unrelated'), 'keep');
    assert.equal(values.has('missing'), false);
});
async function checkPinRollback(helper, platform) {
    const os = require('node:os'), path = require('node:path');
    const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'graft-pin-sync-'));
    const original = '{\n\t"keep": 1,\n\t"keep": 2\n}\n';
    const edit = '{"keep":"edited during sync"}';
    const profile = (name, text) => {
        const prefsPath = path.join(folder, name);
        if (text !== null) fs.writeFileSync(prefsPath, text);
        return {prefsPath, prefsText: text, prefsMode: 0o600, nextPrefs: prefs,
            raw, next: changed, current: raw, ses: {flushStorageData() {}},
            async evaluate(action, value) {
                if (action === 'write') this.current = value;
                return this.current;
            }};
    };
    try {
        const first = profile('first', original), last = profile('last', null);
        let fail = true;
        last.ses.flushStorageData = () => {
            if (fail) { fail = false; throw Error('save-failed'); }
        };
        await assert.rejects(helper.writePins([first, last]), /save-failed/);
        check(platform + ' rolls back every profile after a later write fails', () => {
            assert.deepEqual(first.current, raw);
            assert.deepEqual(last.current, raw);
            assert.equal(fs.readFileSync(first.prefsPath, 'utf8'), original);
            assert.equal(fs.existsSync(last.prefsPath), false);
        });
        for (const [place, later] of [
            ['pin', {...raw, pin: null}],
            ['sort', {...raw, local: {...raw.local, 'dframe-store': changed.local['dframe-store']}}],
        ]) {
            const start = profile('start', original), end = profile('end', null);
            start.ses.flushStorageData = () => { if (start.current === changed) end.current = later; };
            await assert.rejects(helper.writePins([start, end]), /changed-during-sync/);
            check(platform + ' preserves a ' + place + ' edit made while the preceding profile saves', () => {
                assert.deepEqual(start.current, raw);
                assert.deepEqual(end.current, later);
                assert.equal(fs.readFileSync(start.prefsPath, 'utf8'), original);
                assert.equal(fs.existsSync(end.prefsPath), false);
            });
        }
        const edited = profile('edited', original);
        edited.evaluate = async function(action, value) {
            if (action === 'write') this.current = value;
            if (value === changed) fs.writeFileSync(this.prefsPath, edit);
            return this.current;
        };
        await assert.rejects(helper.writePins([edited]), /changed-during-sync/);
        check(platform + ' keeps a settings edit made during the browser write', () => {
            assert.deepEqual(edited.current, raw);
            assert.equal(fs.readFileSync(edited.prefsPath, 'utf8'), edit);
        });
        const concurrent = profile('concurrent', original);
        concurrent.ses.flushStorageData = () => {
            if (concurrent.current === changed) {
                fs.writeFileSync(concurrent.prefsPath, edit);
                throw Error('save-failed');
            }
        };
        await assert.rejects(helper.writePins([concurrent]), /rollback-incomplete/);
        check(platform + ' leaves a later settings edit intact during rollback', () => {
            assert.deepEqual(concurrent.current, raw);
            assert.equal(fs.readFileSync(concurrent.prefsPath, 'utf8'), edit);
        });
    } finally { fs.rmSync(folder, {recursive: true, force: true}); }
}

(async () => {
    await checkPinRollback(api, 'Mac');
    const windows = fs.readFileSync('windows/ClaudeGraft.Core/SidebarStorage.cs', 'utf8').replace(/\r\n/g, '\n');
    const winContext = {require, module: {exports: {}}, process: {versions: {}}, structuredClone, Date};
    vm.runInNewContext(windows.split('public const string Script = """\n')[1].split('\n""";')[0], winContext);
    await checkPinRollback(winContext.module.exports, 'Windows');
    console.log(`${checks}/${checks} sidebar storage checks passed`);
})().catch(error => { console.error(error); process.exitCode = 1; });
