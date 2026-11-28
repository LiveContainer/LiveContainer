// Runs the real UI handlers against a fake Tauri bridge; no GUI or personal save files.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');
const source = readFileSync(join(__dirname, '../ui/app.js'), 'utf8').split('if (tauri()) start();')[0];

function ui({ enabled = true, checked = true, second = false } = {}) {
  const calls = [], handlers = {}, elements = {};
  const state = {
    platform: 'linux', source: 'remote', settings: { sync: { enabled: true } }, pending: [], history: [],
    apps: [{ app: { id: 'horizon', name: 'Horizon', desktop: {} }, status: 'unavailable', syncable: true, savePath: '/temp/saves', sync: { enabled, launch: '' } }],
  };
  if (second) state.apps.push({ ...state.apps[0], app: { id: 'test', name: 'Test', desktop: {} } });
  const worlds = [
    { name: 'A <world>', stream: { key: 'w-a' }, size: 5000000, status: 'neverSynced', first: 'push' },
    { name: 'Remote', stream: { key: 'w-r' }, size: 0, remoteSize: 2000000, status: 'neverSynced', first: 'pull' },
    { name: 'Same', stream: { key: 'w-s' }, size: 3000000, status: 'neverSynced', first: 'adopt' },
    { name: 'Busy', stream: { key: 'w-b' }, size: 4000000, status: 'inUse' },
  ];
  const context = vm.createContext({
    window: { __TAURI__: { core: { invoke: async (cmd, args) => {
      calls.push({ cmd, args });
      if (cmd === 'app_worlds') return { checked, worlds, remoteError: checked ? null : 'Offline' };
      if (cmd === 'state') return state;
    } } } },
    document: {
      activeElement: null, addEventListener: (name, f) => { handlers[name] = f; },
      querySelector: (s) => elements[s] ||= { hidden: true, innerHTML: '', classList: { toggle() {} } },
      querySelectorAll: () => [],
    },
    setTimeout: () => 0, clearTimeout() {}, console,
  });
  vm.runInContext(source + '\nglobalThis.api = { setup(s) { S = s; }, library, appPage, requestSync, preview() { return firstSync; } };', context);
  context.api.setup(state);
  const click = (act) => handlers.click({ target: { closest: (s) => s === '[data-act]' ? { type: 'button', dataset: { act } } : null }, stopPropagation() {} });
  return { api: context.api, calls, elements, click };
}

test('external install remains in Library with discovery and no download buttons', () => {
  const u = ui({ enabled: false });
  const library = u.api.library(), page = u.api.appPage('horizon');
  assert.match(library, /Installed outside Crow/);
  assert.match(page, /Open save folder/);
  assert.match(page, /Resolved save folder/);
  assert.match(page, /Launch command/);
  assert.doesNotMatch(library + page, /data-act="install"/);
});

test('first sync previews all actions and totals; Cancel never starts sync', async () => {
  const u = ui();
  await u.api.requestSync('horizon');
  assert.deepEqual(u.calls.map((c) => c.cmd), ['app_worlds']);
  const modal = u.elements['#modal'].innerHTML;
  assert.match(modal, /A &lt;world&gt;/);
  assert.match(modal, /push/);
  assert.match(modal, /pull/);
  assert.match(modal, /adopt if identical/);
  assert.match(modal, /Total upload: 5.0 MB/);
  assert.match(modal, /Total download: 2.0 MB/);
  assert.match(modal, /skip \(in use\)/);
  await u.click('cancel-first');
  assert.equal(u.api.preview(), null);
  assert.equal(u.calls.length, 1);
});

test('per-world approval contains only the selected world', async () => {
  const u = ui();
  await u.api.requestSync('horizon', 'w-r');
  await u.click('confirm-first');
  assert.equal(u.calls[1].cmd, 'sync_now');
  assert.equal(u.calls[1].args.stream, 'w-r');
  assert.deepEqual(Array.from(u.calls[1].args.approve), ['w-r']);
});

test('global sync discovers all apps before the first mutation', async () => {
  const u = ui({ second: true });
  await u.api.requestSync(null);
  assert.deepEqual(u.calls.map((c) => c.cmd), ['app_worlds', 'app_worlds']);
  await u.click('confirm-first');
  assert.deepEqual(u.calls.slice(2).map((c) => [c.cmd, c.args.id]), [['sync_now', 'horizon'], ['sync_now', 'test']]);
  assert.ok(u.calls.slice(2).every((c) => !c.args.approve.includes('w-b')));
});

test('Play waits for first-sync approval and passes it to the process launcher', async () => {
  const u = ui();
  await u.api.requestSync('horizon', null, true);
  assert.equal(u.calls.length, 1);
  await u.click('confirm-first');
  assert.equal(u.calls[1].cmd, 'play');
  assert.deepEqual(Array.from(u.calls[1].args.approve), ['w-a', 'w-r', 'w-s']);
});

test('an unchecked or offline bucket cannot bypass the first-sync preview', async () => {
  const u = ui({ checked: false });
  await u.api.requestSync('horizon');
  assert.equal(u.calls.length, 1);
  assert.equal(u.api.preview(), null);
  assert.match(u.elements['#toast'].textContent, /Offline/);
});
