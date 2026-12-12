'use strict';
// Run with Node after windows/fetch-electron.ps1 stages the sidebar runtime.
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const repo = path.resolve(__dirname, '..');
const electron = path.join(repo, 'windows/dist/ClaudeGraft/electron/electron.exe');
assert.equal(process.platform, 'win32');
assert.ok(fs.existsSync(electron), 'Stage Electron first with windows/fetch-electron.ps1');
const read = file => fs.readFileSync(path.join(repo, file), 'utf8').replace(/\r\n/g, '\n');
const seed = read('Tests/Sidebar/main.swift').split('let seedScript = #"""\n')[1].split('\n"""#')[0];
const helper = read('windows/ClaudeGraft.Core/SidebarStorage.cs').split('public const string Script = """\n')[1].split('\n""";')[0];
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'graft-sidebar-'));
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^(ELECTRON|NODE)_/i.test(key)));
let calls = 0;

function run(script, request) {
    const scratch = path.join(root, 'run-' + ++calls);
    fs.mkdirSync(scratch);
    const app = path.join(scratch, 'main.js');
    const file = path.join(scratch, 'request.json');
    const output = path.join(scratch, 'result.json');
    const backup = path.join(scratch, 'backup.json');
    fs.writeFileSync(app, script);
    fs.writeFileSync(file, JSON.stringify({...request, scratch, output, backup}));
    const result = spawnSync(electron, [app, script === seed ? file : '--request=' + file],
        {cwd: scratch, env, encoding: 'utf8', windowsHide: true, timeout: 30000});
    if (result.error) throw result.error;
    assert.equal(result.status, 0, result.stderr);
    return JSON.parse(fs.readFileSync(output, 'utf8'));
}

const profiles = ['first', 'second'].map(name => ({path: path.join(root, name)}));
const preferences = profile => path.join(profile.path, 'claude_desktop_config.json');
function snapshots() {
    const result = run(helper, {action: 'read', profiles});
    assert.ok(result.ok, result.error);
    return result.profiles;
}

try {
    for (const [index, profile] of profiles.entries()) {
        fs.mkdirSync(profile.path);
        fs.writeFileSync(preferences(profile), '{"preferences":{"custom":"keep"}}\n');
        assert.equal(run(seed, {profile: profile.path, scope: 'account-' + index + '/org', time: 1,
            pins: index ? [] : ['local_a'], noPinRecord: !!index, sort: 'recency'}), true);
    }
    const before = snapshots();
    assert.deepEqual(before.map(p => p.pins), [['local_a'], []]);
    console.log('ok two profiles reopen with their own pins, including one without a pin record');
    const changes = profiles.map((profile, i) => ({...profile, change: {
        expected: before[i].fingerprint, shared: ['local_a', 'local_b'], pins: ['local_b', 'local_a'],
        order: ['local_b', 'local_a'], sort: 'alpha',
    }}));
    const write = () => run(helper, {action: 'write', profiles: changes});
    // A read-only destination lets the database commit and refuses the subsequent rename.
    fs.chmodSync(preferences(profiles[1]), 0o444);
    try {
        const failed = write();
        assert.equal(failed.ok, false);
        assert.match(failed.error, /EPERM|EACCES/);
    } finally {
        fs.chmodSync(preferences(profiles[1]), 0o600);
    }
    assert.deepEqual(snapshots(), before);
    console.log('ok a failed second write restores both databases and their desktop preferences');
    const result = write();
    assert.ok(result.ok, result.error);
    const after = snapshots();
    for (const profile of after) {
        assert.deepEqual(profile.order, ['local_b', 'local_a']);
        assert.equal(profile.sort, 'alpha');
        const prefs = JSON.parse(fs.readFileSync(preferences(profile), 'utf8')).preferences;
        assert.equal(prefs.custom, 'keep');
        assert.deepEqual(prefs.epitaxyPrefs['starred-local-code-sessions'], profile.order);
        assert.equal(run(seed, {profile: profile.path, verify: true}), true);
    }
    console.log('ok the retry updates pins, order and sort without touching other data or mixing account scopes');
    assert.equal(write().ok, false);
    assert.deepEqual(snapshots(), after);
    console.log('ok a stale request leaves both updated profiles alone');
} finally {
    fs.rmSync(root, {recursive: true, force: true, maxRetries: 5});
}
