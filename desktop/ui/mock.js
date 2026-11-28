// Sample backend for previewing the UI in a plain browser (open ui/index.html). Unused inside Crow.
'use strict';
(() => {
  const icon = 'https://raw.githubusercontent.com/Worrcc/crow-lc/main/assets/testapp-icon.png';
  const horizon = { id: 'minecraft-horizon', name: 'Minecraft Horizon', developer: 'Worrcc', summary: 'Minecraft 26.3, rewritten in Rust.', description: 'Rust rewrite of Minecraft Java 26.3.', version: '0.2.0.95', build: 95, changelog: 'Build 95.', icon: 'https://raw.githubusercontent.com/Worrcc/Horizon-iOS-worc/ios-95/ios/App/Icons/AppIcon-1024.png', desktop: { linux: {}, windows: {}, macos: {} }, saves: {} };
  const test = { id: 'crow-test-app', name: 'Crow Test App', developer: 'Worrcc', summary: 'A tiny test app for Crow.', description: 'Exists only to test Crow.', version: '1.0.1', build: 2, changelog: 'Test build 1.0.1 (2)', icon, desktop: { linux: {} }, saves: {} };
  const other = { id: 'ios-only', name: 'Sample Tracker', developer: 'Worrcc', summary: 'Small habits. Steady progress.', version: '1.4.2', build: 3, icon, desktop: {} };
  const conflict = { stream: 'w-189e1656179a6b48', name: 'New World (1)', remoteRevision: 'r2', this: { device: 'Linux PC', time: '2026-11-27T18:00:00Z', size: 60011520, build: '0.2.0.91' }, other: { device: "Worc's iPhone", time: '2026-11-27T18:04:11Z', size: 61833216, build: '0.2.0.95' } };
  const state = {
    platform: 'linux', source: 'remote', manifestError: null, hasKeys: true, download: null,
    settings: { manifestUrl: 'https://raw.githubusercontent.com/Worrcc/crow-lc/main/apps.json', sync: { endpoint: 'https://example.r2.cloudflarestorage.com', region: 'auto', bucket: 'crow-saves', prefix: '', deviceName: 'Linux PC', deviceId: 'x', enabled: true, apps: {} } },
    apps: [
      { app: horizon, status: 'updateAvailable', installed: { version: '0.2.0.91', build: 91 }, running: false, hasSaves: true, savePath: '/home/you/.local/share/horizon/saves', sync: { enabled: true }, badge: { state: 'conflict', text: 'Conflict – click to choose' } },
      { app: test, status: 'installed', installed: { version: '1.0.1', build: 2 }, running: false, hasSaves: true, savePath: '/home/you/crow-test-saves', sync: { enabled: true }, badge: { state: 'synced', text: 'Synced 18:04' } },
      { app: other, status: 'unavailable', installed: null, running: false, hasSaves: false, sync: {}, badge: null },
    ],
    history: [{ id: 'crow-test-app', name: 'Crow Test App', version: '1.0.1', at: '2026-11-27T09:32:00Z' }],
    pending: [{ appId: 'minecraft-horizon', appName: 'Minecraft Horizon', stream: { key: conflict.stream, folder: 'New World (1)' }, kind: 'conflict', conflict, name: 'New World (1)' }],
  };
  const listeners = {};
  window.__CROW_MOCK__ = {
    core: {
      invoke: async (cmd) => {
        if (cmd === 'state') return JSON.parse(JSON.stringify(state));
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
