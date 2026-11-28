// Sample backend for previewing the UI in a plain browser (open ui/index.html). Unused inside Crow.
'use strict';
(() => {
  const icon = 'https://raw.githubusercontent.com/Worrcc/crow-lc/main/assets/testapp-icon.png';
  const horizon = { id: 'minecraft-horizon', name: 'Minecraft Horizon', developer: 'Worrcc', summary: 'Minecraft 26.3, rewritten in Rust.', description: 'Rust rewrite of Minecraft Java 26.3.', version: '0.2.0.95', build: 95, changelog: 'Build 95.', icon: 'https://raw.githubusercontent.com/Worrcc/Horizon-iOS-worc/ios-95/ios/App/Icons/AppIcon-1024.png', desktop: {}, saves: {} };
  const test = { id: 'crow-test-app', name: 'Crow Test App', developer: 'Worrcc', summary: 'A tiny test app for Crow.', description: 'Exists only to test Crow.', version: '1.0.1', build: 2, changelog: 'Test build 1.0.1 (2)', icon, desktop: { linux: {} }, saves: {} };
  const other = { id: 'ios-only', name: 'Sample Tracker', developer: 'Worrcc', summary: 'Small habits. Steady progress.', version: '1.4.2', build: 3, icon, desktop: {} };
  const conflict = { stream: 'w-189e1656179a6b48', name: 'New World (1)', remoteRevision: 'r2', this: { device: 'Linux PC', time: '2026-11-27T18:00:00Z', size: 60011520, build: '0.2.0.91' }, other: { device: "Worc's iPhone", time: '2026-11-27T18:04:11Z', size: 61833216, build: '0.2.0.95' } };
  const state = {
    platform: 'linux', source: 'remote', manifestError: null, hasKeys: true, download: null,
    settings: { manifestUrl: 'https://raw.githubusercontent.com/Worrcc/crow-lc/main/apps.json', sync: { endpoint: 'https://example.r2.cloudflarestorage.com', region: 'auto', bucket: 'crow-saves', prefix: '', deviceName: 'Linux PC', deviceId: 'x', enabled: true, apps: {} } },
    apps: [
      { app: horizon, status: 'unavailable', installed: null, running: false, hasSaves: true, syncable: true, savePath: '/home/you/.local/share/horizon/saves', sync: { enabled: false, launch: '' }, badge: null },
      { app: test, status: 'installed', installed: { version: '1.0.1', build: 2 }, running: false, hasSaves: true, syncable: true, savePath: '/home/you/crow-test-saves', sync: { enabled: true, launch: '' }, badge: { state: 'synced', text: 'Synced 18:04' } },
      { app: other, status: 'unavailable', installed: null, running: false, hasSaves: false, sync: {}, badge: null },
    ],
    history: [{ id: 'crow-test-app', name: 'Crow Test App', version: '1.0.1', at: '2026-11-27T09:32:00Z' }],
    pending: [],
  };
  const listeners = {};
  window.__CROW_MOCK__ = {
    core: {
      invoke: async (cmd, args = {}) => {
        if (cmd === 'state') return JSON.parse(JSON.stringify(state));
        const x = state.apps.find((x) => x.app.id === (args.id || args.appId));
        if (cmd === 'app_worlds') return { checked: x.sync.enabled, root: x.savePath, worlds: x.app.id === horizon.id ? [
          { name: 'New World', stream: { key: 'w-new', folder: 'New World' }, size: 61685973, modified: '2026-11-27T18:00:00Z', status: x.sync.enabled ? 'neverSynced' : 'local', first: x.sync.enabled ? 'push' : null },
          { name: 'New World (1)', stream: { key: conflict.stream, folder: 'New World (1)' }, size: 621970844, modified: '2026-11-27T18:00:00Z', status: 'inUse' },
        ] : [{ name: 'main', stream: { key: 'main' }, size: 100, modified: '2026-11-27T18:00:00Z', status: 'inSync' }] };
        if (cmd === 'set_app_sync') { x.sync.enabled = args.enabled; x.sync.path = args.path; if (args.path) x.savePath = args.path; }
        if (cmd === 'set_app_launch') x.sync.launch = args.launch;
        if (cmd === 'browse_save_folder') return null;
        if (cmd === 'test_connection') return 'Connection works (preview only).';
        if (cmd === 'sync_now' && x?.app.id === horizon.id && args.approve?.length) {
          state.pending = [{ appId: horizon.id, appName: horizon.name, stream: { key: conflict.stream, folder: 'New World (1)' }, kind: 'conflict', conflict, name: 'New World (1)' }];
          x.badge = { state: 'conflict', text: 'Conflict – click to choose' };
        }
        if (cmd === 'resolve') { state.pending = []; x.badge = { state: 'synced', text: 'Synced (preview)' }; }
        if (['set_app_sync', 'set_app_launch', 'sync_now', 'resolve'].includes(cmd)) (listeners.changed || []).forEach((f) => f({}));
        if (cmd === 'install_app') {
          let done = 0;
          const total = 34.2e6;
          const t = setInterval(() => {
            done = Math.min(total, done + 2.1e6);
            (listeners.download || []).forEach((f) => f({ payload: { id: 'minecraft-horizon', name: horizon.name, version: horizon.version, icon: horizon.icon, phase: 'downloading', done, total, speed: 12.3e6 } }));
            if (done >= total) clearInterval(t);
          }, 300);
          return null;
        }
        if (cmd === 'older_versions') return [];
        return null;
      },
    },
    event: { listen: async (name, f) => { (listeners[name] = listeners[name] || []).push(f); } },
  };
})();
