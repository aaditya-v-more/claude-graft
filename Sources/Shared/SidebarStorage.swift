import Foundation

/// The launcher carries this with it so a shortcut does not depend on Graft
/// still being installed. Chromium, rather than a second database writer,
/// owns the storage locks and commits the IndexedDB transaction.
enum SidebarStorage {
    static let script = #"""
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const FRAME = 'dframe-store';
const PINS = 'store:pin-state:dframe-starred-code';
const LEGACY_PINS = 'LSS-persisted.starred-local-code-sessions';
const SLICE = 'LSS-persisted.dframe-local-slice';
const OWNER = 'ccd-sync-owner';
const ACTIVE = 'ccd-sync-active';
const QUARANTINE = 'ccd-sync-quarantine';
const PENDING = 'ccd-sync-pending:ccd/dframe-store';
const unique = values => [...new Set(values)];
const object = value => value !== null && typeof value === 'object' && !Array.isArray(value);
const strings = value => Array.isArray(value) && value.every(item => typeof item === 'string');
const localID = value => /^local_[a-zA-Z0-9-]+$/.test(value);
const digest = value => crypto.createHash('sha256').update(JSON.stringify(value)).digest('hex');
function requireShape(ok) { if (!ok) throw Error('unsupported-storage'); }
function parse(value) { try { return JSON.parse(value); } catch { throw Error('unreadable-storage'); } }

// Unrelated entries retain their positions; only slots belonging to shared
// Code sessions can be replaced or removed.
function replaceShared(existing, shared, wanted) {
    let next = 0;
    const result = [];
    for (const item of existing) {
        if (!shared.has(item)) result.push(item);
        else if (next < wanted.length) result.push(wanted[next++]);
    }
    return unique(result.concat(wanted.slice(next)));
}

// Claude persists a pin store only once it differs from its default, so a
// profile that has never pinned a Code session, or unpinned the last one, has
// no record at all. That is an empty pin set, not an uninitialized profile;
// reading it as the latter refused every sync between two such profiles.
const EMPTY_PINS = {version: 0, state: {starredIds: []}};

function decode(raw) {
    const frame = parse(raw.local[FRAME]);
    const pin = raw.pin === null ? structuredClone(EMPTY_PINS) : parse(raw.pin);
    requireShape(object(frame) && frame.version === 1 && object(frame.state)
        && strings(frame.state.pinnedOrder)
        && object(frame.state.sortByByMode)
        && object(pin) && pin.version === 0 && object(pin.state)
        && strings(pin.state.starredIds));
    const sort = frame.state.sortByByMode.code ?? 'recency';
    requireShape(['recency', 'alpha', 'created'].includes(sort));
    for (const key of [LEGACY_PINS, SLICE]) {
        if (raw.local[key] === null) continue;
        const value = parse(raw.local[key]);
        requireShape(object(value) && (key === LEGACY_PINS ? strings(value.value)
            : object(value.value) && strings(value.value.pinnedOrder)));
    }
    return {frame, pin, sort};
}

function snapshot(raw) {
    const {frame, pin, sort} = decode(raw);
    const pins = unique(pin.state.starredIds.filter(localID));
    const pinned = new Set(pins);
    const order = unique(frame.state.pinnedOrder.filter(id => id.startsWith('code:'))
        .map(id => id.slice(5)).filter(id => pinned.has(id)).concat(pins));
    const slice = raw.local[SLICE] === null ? null : parse(raw.local[SLICE]);
    return {pins: pins.sort(), order, sort,
        orderTime: typeof slice?.timestamp === 'number' ? slice.timestamp : 0,
        scope: frame.state.lastSidebarScopeKey ?? null, fingerprint: digest(raw)};
}

function patch(raw, change) {
    const {frame, pin, sort} = decode(raw);
    requireShape(strings(change.shared) && change.shared.every(localID)
        && strings(change.pins) && strings(change.order)
        && change.pins.every(id => change.shared.includes(id))
        && change.order.length === new Set(change.order).size
        && change.order.length === change.pins.length
        && change.order.every(id => change.pins.includes(id))
        && ['recency', 'alpha', 'created'].includes(change.sort));
    const shared = new Set(change.shared);
    const sharedKeys = new Set(change.shared.map(id => 'code:' + id));
    const orderKeys = change.order.map(id => 'code:' + id);
    const now = Math.max(Date.now(), (pin.updatedAt ?? 0) + 1);
    pin.state.starredIds = replaceShared(pin.state.starredIds, shared, change.order);
    pin.updatedAt = now;
    frame.state.pinnedOrder = replaceShared(frame.state.pinnedOrder, sharedKeys, orderKeys);
    frame.state.sortByByMode.code = change.sort;
    const local = {...raw.local, [FRAME]: JSON.stringify(frame)};
    if (sort !== change.sort) {
        // Claude reconciles this store with its account settings on startup.
        // Use its own account-scoped pending-edit marker, otherwise the server
        // immediately restores the old sort choice. Pins are local-only and
        // must not create an account preference upload by themselves.
        const scope = frame.state.lastSidebarScopeKey;
        const owner = raw.local[OWNER];
        requireShape(raw.local[QUARANTINE] !== '1');
        if (owner !== null) {
            requireShape(typeof scope === 'string' && scope.split('/').length === 2
                && owner === scope.split('/')[0]);
            const pending = raw.local[PENDING];
            requireShape(pending === null || pending === '1' || pending === scope
                || pending === scope + '|migrate');
            local[PENDING] = scope;
        } else {
            requireShape(raw.local[ACTIVE] !== '1' && raw.local[PENDING] === null);
        }
    }
    const legacy = raw.local[LEGACY_PINS] === null ? {value: [], tabId: 'graft', timestamp: 0}
        : parse(raw.local[LEGACY_PINS]);
    legacy.value = replaceShared(legacy.value, shared, change.order);
    legacy.timestamp = Math.max(now, (legacy.timestamp ?? 0) + 1);
    local[LEGACY_PINS] = JSON.stringify(legacy);
    const slice = raw.local[SLICE] === null
        ? {value: {pinnedOrder: [], homeProjectsPinnedOrder: []}, tabId: 'graft', timestamp: 0}
        : parse(raw.local[SLICE]);
    slice.value.pinnedOrder = replaceShared(slice.value.pinnedOrder, sharedKeys, orderKeys);
    slice.timestamp = Math.max(now, (slice.timestamp ?? 0) + 1);
    local[SLICE] = JSON.stringify(slice);
    return {...raw, local, pin: JSON.stringify(pin)};
}

function patchPreferences(data, change) {
    const result = structuredClone(data);
    requireShape(object(result) && (result.preferences === undefined || object(result.preferences)));
    const prefs = result.preferences ??= {};
    requireShape(prefs.epitaxyPrefs === undefined || object(prefs.epitaxyPrefs));
    const epi = prefs.epitaxyPrefs ??= {};
    const pins = epi['starred-local-code-sessions'] ?? [];
    const slice = epi['dframe-local-slice'] ?? {pinnedOrder: [], homeProjectsPinnedOrder: []};
    requireShape(strings(pins) && object(slice) && strings(slice.pinnedOrder));
    epi['starred-local-code-sessions'] = replaceShared(pins, new Set(change.shared), change.order);
    epi['dframe-local-slice'] = {...slice, pinnedOrder: replaceShared(slice.pinnedOrder,
        new Set(change.shared.map(id => 'code:' + id)), change.order.map(id => 'code:' + id))};
    return result;
}

// This function runs in an empty, offline document. No Claude application
// scripts, cookies, credentials, extensions or sessions are loaded.
async function storageOperation(action, raw) {
    const names = await indexedDB.databases();
    if (!names.some(db => db.name === 'keyval-store')) throw Error('not-initialized');
    const db = await new Promise((resolve, reject) => {
        const request = indexedDB.open('keyval-store');
        request.onupgradeneeded = () => { request.transaction.abort(); reject(Error('not-initialized')); };
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(Error('unreadable-storage'));
    });
    try {
        if (!db.objectStoreNames.contains('keyval')) throw Error('unsupported-storage');
        if (action === 'read') {
            const pin = await new Promise((resolve, reject) => {
                const transaction = db.transaction('keyval', 'readonly');
                const request = transaction.objectStore('keyval').get('store:pin-state:dframe-starred-code');
                request.onsuccess = () => resolve(request.result);
                request.onerror = () => reject(Error('unreadable-storage'));
            });
            if (localStorage.getItem('dframe-store') === null) throw Error('not-initialized');
            if (pin !== undefined && typeof pin !== 'string') throw Error('unsupported-storage');
            return {pin: pin ?? null, local: Object.fromEntries(['dframe-store',
                'LSS-persisted.starred-local-code-sessions', 'LSS-persisted.dframe-local-slice',
                'ccd-sync-owner', 'ccd-sync-active', 'ccd-sync-quarantine', 'ccd-sync-pending:ccd/dframe-store']
                .map(key => [key, localStorage.getItem(key)]))};
        }
        await new Promise((resolve, reject) => {
            const transaction = db.transaction('keyval', 'readwrite', {durability: 'strict'});
            // Restoring a profile that had no record puts it back without one.
            if (raw.pin === null) transaction.objectStore('keyval').delete('store:pin-state:dframe-starred-code');
            else transaction.objectStore('keyval').put(raw.pin, 'store:pin-state:dframe-starred-code');
            transaction.oncomplete = resolve;
            transaction.onerror = transaction.onabort = () => reject(Error('write-failed'));
        });
        for (const key of ['dframe-store', 'LSS-persisted.starred-local-code-sessions',
            'LSS-persisted.dframe-local-slice', 'ccd-sync-pending:ccd/dframe-store']) {
            if (raw.local[key] === null) localStorage.removeItem(key);
            else localStorage.setItem(key, raw.local[key]);
        }
        return true;
    } finally { db.close(); }
}

// The mode given to writeFileSync passes through the umask, so a file that
// was wider than the umask allows would come back narrower without the chmod.
function atomicWrite(file, text, mode = 0o600) {
    const temporary = file + '.graft-' + crypto.randomUUID();
    try {
        fs.writeFileSync(temporary, text, {mode, flag: 'wx'});
        fs.chmodSync(temporary, mode);
        fs.renameSync(temporary, file);
    } finally { try { fs.unlinkSync(temporary); } catch {} }
}
function atomicJSON(file, data) { atomicWrite(file, JSON.stringify(data)); }

// claude_desktop_config.json is a file people open and edit by hand. Rewritten
// as one compact line it was correct and unreadable, so the layout it had is
// kept: its indent, or none if it had none, and its final newline.
function preferencesText(original, data) {
    if (original === null) return JSON.stringify(data, null, 2);
    const indent = /\n([ \t]+)\S/.exec(original)?.[1] ?? '';
    const text = indent ? JSON.stringify(data, null, indent) : JSON.stringify(data);
    return original.endsWith('\n') ? text + '\n' : text;
}

// Project order. Claude keeps it per account in one Local Storage entry, beside
// the saved environments its `preset::` entries refer to. Kept apart from the
// pin pass on purpose: a profile whose pin stores this helper cannot read must
// still get its projects in the right order. Runs in the page, so it can use
// nothing from this file.
function projectsOperation(keys, values) {
    if (values !== null) for (const [key, value] of Object.entries(values)) {
        if (value === null) localStorage.removeItem(key);
        else localStorage.setItem(key, value);
    }
    return Object.fromEntries(keys.map(key => [key, localStorage.getItem(key)]));
}

// Reads open a clone of each profile's Local Storage, so the database a Claude
// is about to open is never locked for a read. Only a write opens the real one,
// and only for the profiles that change.
// Claude builds the sidebar from this preference at startup, not from the timed
// Local Storage copy. Only the one key changes, and the file keeps the layout,
// key order and mode it had, as the pin pass keeps them.
function writeProjectPreference(profilePath, prefs) {
    const file = path.join(profilePath, 'claude_desktop_config.json');
    let text = null, mode = 0o600;
    if (fs.existsSync(file)) {
        const stat = fs.lstatSync(file);
        if (!stat.isFile()) throw Error('unreadable-preferences');
        mode = stat.mode & 0o777;
        text = fs.readFileSync(file, 'utf8');
    }
    const root = text === null ? {} : parse(text);
    if (!object(root) || (root.preferences !== undefined && !object(root.preferences))
        || (root.preferences?.epitaxyPrefs !== undefined && !object(root.preferences.epitaxyPrefs)))
        throw Error('unreadable-preferences');
    root.preferences ??= {};
    root.preferences.epitaxyPrefs ??= {};
    root.preferences.epitaxyPrefs[prefs.key] = prefs.order;
    const written = preferencesText(text, root);
    atomicWrite(file, written, mode);
    return {file, text, mode, written};
}

async function runProjects(request) {
    const {app, BrowserWindow, session} = require('electron');
    requireShape(['projects-read', 'projects-write'].includes(request.action) && Array.isArray(request.profiles)
        && request.profiles.length > 0 && request.profiles.length <= 32
        && request.profiles.every(item => strings(item.keys) && item.keys.length > 0
            && item.keys.every(key => key.startsWith('LSS-persisted.code-projects-order.')
                || key.startsWith('persisted.ccd-session-presets.'))
            && (request.action === 'projects-read' ? item.values === undefined
                : object(item.values) && (Object.keys(item.values).length > 0 || item.prefs !== undefined)
                  && Object.entries(item.values).every(([key, value]) =>
                      key.startsWith('LSS-persisted.code-projects-order.') && item.keys.includes(key)
                      && typeof value === 'string')
                  && (item.prefs === undefined || (object(item.prefs) && typeof item.prefs.key === 'string'
                      && item.prefs.key.startsWith('code-projects-order.') && strings(item.prefs.order))))));
    const writing = request.action === 'projects-write';
    app.setPath('userData', path.join(request.scratch, 'runtime'));
    app.commandLine.appendSwitch('disable-gpu');
    app.commandLine.appendSwitch('disable-background-networking');
    app.commandLine.appendSwitch('disable-component-update');
    app.commandLine.appendSwitch('host-resolver-rules', 'MAP * ~NOTFOUND');
    const timeout = setTimeout(() => app.exit(2), 20000);
    await app.whenReady();
    app.dock?.hide();
    const results = [], windows = [], touched = [];
    try {
        for (const [index, profile] of request.profiles.entries()) {
            const scratch = path.join(request.scratch, 'profile-' + index);
            fs.mkdirSync(scratch, {recursive: true, mode: 0o700});
            const original = path.join(profile.path, 'Local Storage');
            if (!fs.statSync(original).isDirectory()) throw Error('not-initialized');
            const item = {profile};
            if (writing) touched.push(item);
            if (writing && profile.prefs) item.prefs = writeProjectPreference(profile.path, profile.prefs);
            // A profile that may be opening as this runs is given the
            // preference alone; its database is not opened at all.
            if (writing && Object.keys(profile.values).length === 0) {
                results.push({path: profile.path, values: {}});
                continue;
            }
            if (writing) fs.symlinkSync(original, path.join(scratch, 'Local Storage'), process.platform === 'win32' ? 'junction' : 'dir');
            else fs.cpSync(original, path.join(scratch, 'Local Storage'), {recursive: true,
                filter: source => path.basename(source) !== 'LOCK'});
            const ses = session.fromPath(scratch, {cache: false});
            ses.setPermissionRequestHandler((contents, permission, callback) => callback(false));
            await ses.protocol.handle('https', req => {
                if (req.url !== 'https://claude.ai/') return new Response('', {status: 403});
                return new Response('<!doctype html><title>Project order</title>', {headers: {
                    'Content-Type': 'text/html', 'Content-Security-Policy': "default-src 'none'"}});
            });
            // Kept until the pass ends, as the pin pass does: closing one before
            // the next profile's window opens leaves that one's renderer unable
            // to start.
            const window = new BrowserWindow({show: false, webPreferences: {
                session: ses, sandbox: true, contextIsolation: true, nodeIntegration: false}});
            windows.push(window);
            {
                await window.loadURL('https://claude.ai/');
                const call = values => window.webContents.executeJavaScript('(' + projectsOperation.toString()
                    + ')(' + JSON.stringify(profile.keys) + ',' + JSON.stringify(values) + ')');
                let values = await call(null);
                if (writing) {
                    item.call = call; item.ses = ses; item.raw = values;
                    await call(profile.values);
                    await ses.flushStorageData();
                    values = await call(null);
                    for (const [key, value] of Object.entries(profile.values))
                        if (values[key] !== value) throw Error('verification-failed');
                }
                results.push({path: profile.path, values});
            }
        }
        atomicJSON(request.output, {ok: true, profiles: results});
    } catch (error) {
        let rollbackFailed = false;
        // A later profile can refuse its settings replacement after earlier
        // profiles committed. Restore those too, but only while each value is
        // still ours: a stock Claude launch does not wait for Graft's lock.
        for (const item of touched.reverse()) {
            try {
                if (item.call) {
                    const current = await item.call(null), restore = {};
                    for (const [key, value] of Object.entries(item.profile.values)) {
                        if (current[key] === value) restore[key] = item.raw[key];
                        else if (current[key] !== item.raw[key]) throw Error('rollback-conflict');
                    }
                    await item.call(restore);
                    await item.ses.flushStorageData();
                }
                if (item.prefs) {
                    const {file, text, mode, written} = item.prefs;
                    const current = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : null;
                    if (current === written) {
                        if (text === null) fs.unlinkSync(file);
                        else atomicWrite(file, text, mode);
                    } else if (current !== text) throw Error('rollback-conflict');
                }
            } catch { rollbackFailed = true; }
        }
        atomicJSON(request.output, {ok: false, error: rollbackFailed ? 'rollback-incomplete'
            : String(error.message ?? error).slice(0, 300)});
    } finally {
        for (const window of windows) window.destroy();
        clearTimeout(timeout);
        app.quit();
    }
}

function currentPreferences(file) {
    const info = fs.lstatSync(file, {throwIfNoEntry: false});
    if (!info) return null;
    requireShape(info.isFile());
    return fs.readFileSync(file, 'utf8');
}

// A later profile can fail after earlier ones committed. Undo only our writes,
// since a Claude opened outside Graft does not wait for the launch lock.
async function writePins(opened) {
    const touched = [];
    try {
        for (const item of opened) {
            const current = await item.evaluate('read', null);
            if (JSON.stringify(current) !== JSON.stringify(item.raw)
                || currentPreferences(item.prefsPath) !== item.prefsText) throw Error('changed-during-sync');
            touched.push(item);
            await item.evaluate('write', item.next);
            if (currentPreferences(item.prefsPath) !== item.prefsText) throw Error('changed-during-sync');
            atomicWrite(item.prefsPath, preferencesText(item.prefsText, item.nextPrefs), item.prefsMode);
            item.wrotePrefs = true;
            await item.ses.flushStorageData();
            const readBack = await item.evaluate('read', null);
            requireShape(JSON.stringify(readBack) === JSON.stringify(item.next));
        }
    } catch (error) {
        let complete = true;
        for (const item of touched.reverse()) {
            try {
                const current = await item.evaluate('read', null);
                // IndexedDB may have committed before a local storage write failed.
                if ((current.pin !== item.raw.pin && current.pin !== item.next.pin)
                    || Object.entries(current.local).some(([key, value]) =>
                        value !== item.raw.local[key] && value !== item.next.local[key]))
                    throw Error('rollback-conflict');
                await item.evaluate('write', item.raw);
                await item.ses.flushStorageData();
            } catch { complete = false; }
            if (!item.wrotePrefs) continue;
            try {
                const current = currentPreferences(item.prefsPath);
                if (current === item.prefsText) continue;
                if (current !== preferencesText(item.prefsText, item.nextPrefs)) throw Error('rollback-conflict');
                if (item.prefsText !== null) atomicWrite(item.prefsPath, item.prefsText, item.prefsMode);
                else fs.unlinkSync(item.prefsPath);
            } catch { complete = false; }
        }
        if (!complete) throw Error('rollback-incomplete');
        throw error;
    }
}

async function run() {
    const {app, BrowserWindow, session, protocol} = require('electron');
    const requestPath = process.argv.at(-1);
    const request = parse(fs.readFileSync(requestPath, 'utf8'));
    if (typeof request.action === 'string' && request.action.startsWith('projects-')) return runProjects(request);
    requireShape(['read', 'write'].includes(request.action) && Array.isArray(request.profiles)
        && request.profiles.length > 0 && request.profiles.length <= 32);
    app.setPath('userData', path.join(request.scratch, 'runtime'));
    app.commandLine.appendSwitch('disable-gpu');
    app.commandLine.appendSwitch('disable-background-networking');
    app.commandLine.appendSwitch('disable-component-update');
    app.commandLine.appendSwitch('host-resolver-rules', 'MAP * ~NOTFOUND');
    protocol.registerSchemesAsPrivileged([{scheme: 'app', privileges: {standard: true, secure: true}}]);
    const timeout = setTimeout(() => app.exit(2), 20000);
    await app.whenReady();
    app.dock?.hide();
    const opened = [];
    try {
        for (const [index, profile] of request.profiles.entries()) {
            const scratch = path.join(request.scratch, 'profile-' + index);
            fs.mkdirSync(scratch, {recursive: true, mode: 0o700});
            for (const name of ['Local Storage', 'IndexedDB']) {
                const original = path.join(profile.path, name);
                if (!fs.lstatSync(original).isDirectory()) throw Error('not-initialized');
                fs.symlinkSync(original, path.join(scratch, name), process.platform === 'win32' ? 'junction' : 'dir');
            }
            const ses = session.fromPath(scratch, {cache: false});
            ses.setPermissionRequestHandler((contents, permission, callback) => callback(false));
            const origins = ['https://claude.ai', 'app://localhost'];
            for (const scheme of ['https', 'http', 'app']) await ses.protocol.handle(scheme, req => {
                if (!origins.some(origin => req.url === origin + '/')) return new Response('', {status: 403});
                return new Response('<!doctype html><title>Sidebar storage</title>', {headers: {
                    'Content-Type': 'text/html', 'Content-Security-Policy': "default-src 'none'"}});
            });
            const window = new BrowserWindow({show: false, webPreferences: {
                session: ses, sandbox: true, contextIsolation: true, nodeIntegration: false}});
            const evaluate = (action, raw) => window.webContents.executeJavaScript(
                '(' + storageOperation.toString() + ')(' + JSON.stringify(action) + ',' + JSON.stringify(raw) + ')');
            const candidates = [];
            for (const origin of origins) {
                await window.loadURL(origin + '/');
                try {
                    const raw = await evaluate('read', null);
                    candidates.push({origin, raw});
                } catch (error) {
                    if (!String(error).includes('not-initialized')) throw error;
                }
            }
            requireShape(candidates.length === 1);
            const {origin, raw} = candidates[0];
            await window.loadURL(origin + '/');
            const prefsPath = path.join(profile.path, 'claude_desktop_config.json');
            let prefsText = null, prefsMode = 0o600;
            if (fs.existsSync(prefsPath)) {
                const stat = fs.lstatSync(prefsPath);
                requireShape(stat.isFile());
                prefsMode = stat.mode & 0o777;
                prefsText = fs.readFileSync(prefsPath, 'utf8');
            }
            const prefs = prefsText === null ? {} : parse(prefsText);
            const state = snapshot(raw);
            state.fingerprint = digest({raw, prefsText, origin});
            const entry = {profile, window, ses, evaluate, raw, prefs, prefsText, prefsMode, prefsPath, state, origin};
            opened.push(entry);
            if (request.action === 'write') {
                requireShape(profile.change.expected === state.fingerprint);
                entry.next = patch(raw, profile.change);
                entry.nextPrefs = patchPreferences(prefs, profile.change);
            }
        }
        if (request.action === 'write') {
            // Preflight every participant before the first write. The saved
            // values also make an interrupted pass recoverable without copying
            // another account's browser database over this one.
            atomicJSON(request.backup, opened.map(item => ({profile: item.profile.path,
                origin: item.origin, raw: item.raw,
                preferences: item.prefs.preferences?.epitaxyPrefs ?? null})));
            await writePins(opened);
        }
        atomicJSON(request.output, {ok: true, profiles: opened.map(item => ({path: item.profile.path,
            ...item.state, ...(request.action === 'write' ? snapshot(item.next) : {})}))});
    } catch (error) {
        atomicJSON(request.output, {ok: false, error: String(error.message ?? error).slice(0,300)});
    } finally {
        for (const item of opened) item.window.destroy();
        clearTimeout(timeout);
        app.quit();
    }
}
if (process.versions.electron) run().catch(() => require('electron').app.exit(1));
else module.exports = {writePins, replaceShared, decode, snapshot, patch, patchPreferences, preferencesText, atomicWrite, projectsOperation};
"""#
}
