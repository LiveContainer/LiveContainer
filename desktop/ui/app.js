// Crow desktop UI: plain JS, no build step. Talks to src-tauri/src/main.rs.
'use strict';

const tauri = () => window.__TAURI__;
const invoke = (cmd, args) => tauri().core.invoke(cmd, args);
const $ = (s) => document.querySelector(s);
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const mb = (n) => (n / 1e6).toFixed(1) + ' MB';
const when = (t) => { const d = new Date(t); return isNaN(d) ? String(t || '') : d.toLocaleString(); };
const PLATFORM = { linux: 'Linux', windows: 'Windows', macos: 'macOS' };

let S = null;              // last state() from the backend
let route = { name: 'library' };
let dl = null;             // active install download event
let sp = null;             // active sync progress event
let older = {};            // appId -> older versions list
let worlds = {};           // appId -> read-only discovery result
let firstSync = null;      // preview awaiting explicit confirmation
let planning = false;

function toast(msg, err) {
  const t = $('#toast');
  t.textContent = msg;
  t.className = 'toast' + (err ? ' err' : '');
  t.hidden = false;
  clearTimeout(toast.h);
  toast.h = setTimeout(() => (t.hidden = true), err ? 6000 : 3000);
}

async function call(cmd, args) {
  try {
    return await invoke(cmd, args);
  } catch (e) {
    toast(String(e), true);
    throw e;
  }
}

async function refresh() {
  S = await invoke('state');
  render();
  if (route.name === 'app') await loadWorlds(route.id);
}

function go(name, id) {
  route = { name, id };
  $('#view').scrollTop = 0;
  render();
  if (name === 'app') loadWorlds(id);
}

async function loadWorlds(id) {
  if (!S.apps.find((x) => x.app.id === id)?.syncable) return;
  try { worlds[id] = await invoke('app_worlds', { id }); }
  catch (e) { worlds[id] = { error: String(e), worlds: [] }; }
  if (route.name === 'app' && route.id === id) render();
}

// Discover every target before starting any sync, including a sync requested from Play.
async function requestSync(id, stream = null, play = false) {
  if (planning || firstSync) return;
  planning = true;
  try {
    const targets = S.apps.filter((x) => x.syncable && x.sync.enabled && S.settings.sync.enabled && (!id || x.app.id === id));
    if (!targets.length) {
      if (play) return await call('play', { id });
      return toast('Enable sync for the app first', true);
    }
    const plans = [];
    for (const x of targets) {
      const result = await call('app_worlds', { id: x.app.id });
      worlds[x.app.id] = result;
      if (!result.checked) throw new Error(result.error || result.remoteError || 'Could not check the bucket. Try again before first sync.');
      for (const w of result.worlds.filter((w) => !stream || w.stream.key === stream)) {
        plans.push({ ...w, appId: x.app.id, appName: x.app.name });
      }
    }
    const preview = { targets: targets.map((x) => x.app.id), plans, stream, play, id };
    if (plans.some((w) => w.first)) { firstSync = preview; renderModal(); }
    else await executeSync(preview);
  } catch (e) { toast(String(e), true); }
  finally { planning = false; }
}

async function executeSync(preview) {
  for (const id of preview.targets) {
    const approve = preview.plans.filter((w) => w.appId === id && w.first).map((w) => w.stream.key);
    await call(preview.play ? 'play' : 'sync_now', { id, stream: preview.stream, approve });
  }
}

// ---------------------------------------------------------------- pieces

function icon(a, cls = 'app-icon') {
  return a.icon ? `<img class="${cls}" src="${esc(a.icon)}" alt="">` : `<div class="${cls}"></div>`;
}

function statusPill(x) {
  if (dl && dl.id === x.app.id) return `<span class="pill blue">${x.status === 'updateAvailable' ? 'Updating' : 'Installing'} ${pct(dl)}</span>`;
  if (x.running) return '<span class="pill green">Running</span>';
  if (x.syncable && !x.app.desktop?.[S.platform] && !x.installed) return '<span class="pill dim">Installed outside Crow</span>';
  switch (x.status) {
    case 'installed': return '<span class="pill green">Installed</span>';
    case 'updateAvailable': return '<span class="pill blue">Update</span>';
    case 'notInstalled': return '<span class="pill dim">Not installed</span>';
    default: return `<span class="pill dim">Not on ${PLATFORM[S.platform] || S.platform}</span>`;
  }
}

function badgePill(x) {
  const b = x.badge;
  if (!b) return '';
  const color = { synced: 'green', syncing: 'blue', offline: 'amber', inUse: 'dim', conflict: 'red', error: 'red' }[b.state] || 'dim';
  return b.state === 'conflict'
    ? `<button class="pill ${color}" data-act="pending">${esc(b.text)}</button>`
    : `<span class="pill ${color}" title="Save sync">${esc(b.text)}</span>`;
}

function pct(e) {
  return e && e.total ? Math.floor((e.done / e.total) * 100) + '%' : '';
}

function mainButton(x, lg) {
  const id = esc(x.app.id);
  const cls = lg ? ' lg' : '';
  if (dl && dl.id === x.app.id) return `<button class="btn plain${cls}" disabled>${x.status === 'updateAvailable' ? 'Updating…' : 'Installing…'}</button>`;
  if (x.running) return `<button class="btn plain${cls}" disabled>Running</button>`;
  if (!x.app.desktop?.[S.platform] && !x.installed && x.syncable) {
    return x.sync.launch?.trim()
      ? `<button class="btn play${cls}" data-act="play" data-id="${id}">Play</button>`
      : `<button class="btn plain${cls}" data-act="openfolder" data-id="${id}">Open save folder</button>`;
  }
  switch (x.status) {
    case 'updateAvailable': return `<button class="btn install${cls}" data-act="install" data-id="${id}" ${S.download ? 'disabled' : ''}>Update</button>`;
    case 'installed': return `<button class="btn play${cls}" data-act="play" data-id="${id}">Play</button>`;
    case 'notInstalled': return `<button class="btn tinted${cls}" data-act="install" data-id="${id}" ${S.download ? 'disabled' : ''}>Install</button>`;
    default: return '';
  }
}

function card(x) {
  const v = x.status === 'updateAvailable' ? `${esc(x.installed.version)} → ${esc(x.app.version)}` : esc(x.installed ? x.installed.version : x.app.version);
  return `<div class="card app-card" data-open="${esc(x.app.id)}">
    ${icon(x.app)}
    <div class="app-meta">
      <div class="app-name">${esc(x.app.name)}</div>
      <div class="app-summary">${esc(x.app.summary)}</div>
      <div class="app-line">${statusPill(x)} ${badgePill(x)} <span>${v}</span></div>
    </div>
    ${mainButton(x)}
  </div>`;
}

function section(title, items) {
  if (!items.length) return '';
  return `<div class="section"><h2>${title}</h2><span class="count">${items.length}</span></div><div class="grid">${items.map(card).join('')}</div>`;
}

// ---------------------------------------------------------------- screens

function library() {
  const apps = S.apps;
  const by = (f) => apps.filter(f);
  const updates = by((x) => x.status === 'updateAvailable');
  const installed = by((x) => x.status === 'installed');
  const available = by((x) => x.status === 'notInstalled' || x.status === 'unavailable');
  const src = S.source === 'remote' ? '' : `<div class="card pad mt muted small">Showing the ${S.source === 'cache' ? 'saved' : 'built-in'} app list: ${esc(S.manifestError || '')} <button class="btn plain" data-act="reload">Retry</button></div>`;
  const body = apps.length
    ? section('Updates', updates) + section('Installed', installed) + section('Available', available)
    : '<div class="card empty">No apps yet. The list is loading, or the app list could not be read.</div>';
  return `<div class="page"><div class="section"><h1>Library</h1><button class="btn tinted" data-act="syncnow" ${S.settings.sync.enabled ? '' : 'disabled'}>Sync now</button></div><p class="sub">Your apps. Ready when you are.</p>${src}${body}</div>`;
}

function appPage(id) {
  const x = S.apps.find((a) => a.app.id === id);
  if (!x) return library();
  const a = x.app;
  const info = [
    ['Version', a.version],
    ['Installed', x.installed ? x.installed.version : '—'],
    ['Developer', a.developer || '—'],
    ['Available for', Object.keys(a.desktop || {}).map((p) => PLATFORM[p] || p).join(', ') || 'iOS only'],
  ];
  const what = a.changelog ? `<div class="card pad"><h3>What's new <small>${esc(a.version)}</small></h3><div class="pre">${esc(a.changelog)}</div></div>` : '';
  return `<div class="page">
    <div class="hero">
      ${a.icon ? `<img class="blur" src="${esc(a.icon)}" alt="">` : ''}
      <button class="back" data-go="library">‹ Library</button>
      <div class="who">${icon(a, 'app-icon big')}<div><h1>${esc(a.name)}</h1><div class="muted">${esc(a.developer)}</div></div></div>
    </div>
    <div class="actions">${mainButton(x, true)} ${statusPill(x)} ${badgePill(x)}</div>
    <div class="two">
      <div class="card info">${info.map(([k, v]) => `<div class="row"><span>${k}</span><span>${esc(v)}</span></div>`).join('')}</div>
      ${what}
    </div>
    ${a.description ? `<div class="card pad mt"><h3>About</h3><div class="pre">${esc(a.description)}</div></div>` : ''}
    ${x.syncable ? savesCard(x) : ''}
  </div>`;
}

function savesCard(x) {
  const id = esc(x.app.id);
  const ready = S.settings.sync.enabled && x.sync.enabled;
  const found = worlds[x.app.id];
  const status = { inSync: 'In sync', localChanges: 'Local changes', remoteChanges: 'Remote changes', conflict: 'Conflict', neverSynced: 'Never synced', inUse: 'In use', deletedHere: 'Deleted here', ignored: 'Not syncing', local: 'Sync off · status unchecked' };
  const detected = !found ? '<p class="muted">Looking for worlds…</p>'
    : found.error ? `<p class="muted">${esc(found.error)}</p>`
    : `${found.remoteError ? `<p class="muted">${esc(found.remoteError)} · Remote status unchecked</p>` : ''}${found.worlds.length ? found.worlds.map((w) => `<div class="rowline world"><div class="grow"><b>${esc(w.name)}</b><div class="muted small">${mb(w.size)} local · ${esc(when(w.modified) || 'No local copy')}${w.remoteSize != null ? ' · ' + mb(w.remoteSize) + ' remote snapshot' : ''}</div><span class="pill ${w.status === 'conflict' ? 'red' : w.status === 'inSync' ? 'green' : 'dim'}">${esc(status[w.status] || w.status)}</span></div><button class="btn plain" data-act="syncnow" data-id="${id}" data-key="${esc(w.stream.key)}" ${ready && w.status !== 'inUse' && w.status !== 'ignored' ? '' : 'disabled'}>Sync now</button></div>`).join('') : '<p class="muted">No worlds found</p>'}`;
  const list = older[x.app.id];
  const olderHtml = !list ? `<button class="btn plain" data-act="older" data-id="${id}">Older versions</button>`
    : list.length === 0 ? '<div class="muted small mt">No older versions are kept.</div>'
    : list.map((s) => s.pinned.map((p) => `<div class="rowline"><div class="grow"><b>${esc(s.name)}</b><div class="muted small">${esc(p.device)} · ${esc(when(p.createdAt))} · ${mb(p.size)} · ${esc(p.reason)}</div></div>
        <button class="btn plain" data-act="restore" data-id="${id}" data-stream='${esc(JSON.stringify(s.stream))}' data-rev="${esc(p.revision)}">Restore</button>
        <button class="btn plain" data-act="unpin" data-id="${id}" data-stream='${esc(JSON.stringify(s.stream))}' data-rev="${esc(p.revision)}">Delete</button></div>`).join('')).join('');
  return `<div class="card pad mt"><h3>Sync <small>${badgePill(x)}</small></h3>
    ${!S.settings.sync.enabled ? '<p class="muted">Enter bucket details and Test connection in <a href="#" data-go="settings">Settings</a>.</p>' : ''}
    <div class="rowline"><div class="grow">Enable sync<div class="muted small">Off by default. New worlds require confirmation before their first sync.</div></div>
      <label class="switch"><input type="checkbox" data-act="appsync" data-id="${id}" ${x.sync.enabled ? 'checked' : ''} ${S.settings.sync.enabled ? '' : 'disabled'} aria-label="Enable save sync"><span></span></label></div>
    <div class="field"><label for="save-path">Resolved save folder</label><div class="save-path">${esc(x.savePath)}</div></div>
    <div class="field"><label for="save-path">Folder override</label><input id="save-path" data-editpath="${id}" type="text" value="${esc(x.sync.path || '')}" placeholder="${esc(x.savePath)}" readonly spellcheck="false"></div>
    <div class="choices"><button class="btn plain" data-act="editpath">Edit</button><button class="btn plain" data-act="browsepath" data-id="${id}">Browse</button><button class="btn plain" data-act="savepath" data-id="${id}">Save folder</button></div>
    <p class="muted small">Use the default instance's saves folder. Leave the override empty for the automatic path, including HORIZON_HOME.</p>
    <div class="rowline"><div class="grow"><b>Detected worlds</b></div><button class="btn plain" data-act="worlds" data-id="${id}">Refresh</button><button class="btn tinted" data-act="syncnow" data-id="${id}" ${ready ? '' : 'disabled'}>Sync now</button></div>
    ${detected}
    <div class="field"><label for="launch-command">Launch command (optional)</label><input id="launch-command" type="text" value="${esc(x.sync.launch || '')}" placeholder='"/path/to/horizon-client" --args' spellcheck="false"></div>
    <p class="muted small">Path plus arguments; double-quote paths with spaces. Crow waits for this process to exit, then syncs. Leave empty to launch Horizon yourself.</p>
    <div class="choices"><button class="btn plain" data-act="savelaunch" data-id="${id}">Save launch command</button><button class="btn plain" data-act="openfolder" data-id="${id}">Open save folder</button></div>
    ${ready ? `<div class="mt">${olderHtml}</div>` : ''}
  </div>`;
}

function downloads() {
  const active = dl
    ? `<div class="card pad">
        <div style="display:flex;gap:14px;align-items:center">${icon(dl)}<div class="grow"><div class="app-name">${esc(dl.name)}</div><div class="muted">Version ${esc(dl.version)}</div></div></div>
        <div class="stats" style="margin:12px 0 8px"><span>${phaseText(dl)}</span><span style="color:var(--blue)">${pct(dl)}</span></div>
        <div class="progress ${dl.total ? '' : 'indet'}"><div style="width:${dl.total ? (dl.done / dl.total) * 100 : 0}%"></div></div>
        <div class="stats"><div><b>${mb(dl.speed || 0)}/s</b><div class="muted small">Download speed</div></div>
          <div style="text-align:right"><span>${mb(dl.done)}${dl.total ? ' / ' + mb(dl.total) : ''}</span><div class="muted small">${eta(dl)}</div></div></div>
        <button class="btn plain lg mt" style="width:100%" data-act="cancel">Cancel</button></div>`
    : '<div class="card empty">Nothing is downloading.</div>';
  const hist = S.history.length
    ? `<div class="card">${S.history.map((h) => {
        const a = (S.apps.find((x) => x.app.id === h.id) || {}).app || {};
        return `<div class="done-row">${a.icon ? `<img src="${esc(a.icon)}" alt="">` : '<img alt="">'}<div class="grow"><b style="color:#fff">${esc(h.name)}</b><div class="muted small">${esc(h.version)} · ${esc(when(h.at))}</div></div><span class="check">✓</span></div>`;
      }).join('')}</div>`
    : '<div class="card empty">Finished installs show up here.</div>';
  return `<div class="page"><h1>Downloads</h1><p class="sub">${dl ? '1 active · ' + mb(dl.speed || 0) + '/s' : 'No active downloads'}</p>
    <div class="section"><h2>Active</h2><span class="count">${dl ? 1 : 0}</span></div>${active}
    <div class="section"><h2>Recently completed</h2><span class="count">${S.history.length}</span></div>${hist}</div>`;
}

function eta(e) {
  if (!e.total || !e.speed) return '';
  const s = Math.max(1, Math.round((e.total - e.done) / e.speed));
  return s < 60 ? `About ${s} second${s === 1 ? '' : 's'} remaining` : `About ${Math.round(s / 60)} min remaining`;
}

function phaseText(e) {
  return { downloading: 'Downloading', verifying: 'Verifying…', installing: 'Installing…' }[e.phase] || 'Starting…';
}

function settings() {
  const s = S.settings, y = s.sync;
  const f = (k, label, v, type = 'text', ph = '') => `<div class="field"><label for="f-${k}">${label}</label><input id="f-${k}" type="${type}" value="${esc(v)}" placeholder="${esc(ph)}" spellcheck="false" autocomplete="off"></div>`;
  const apps = S.apps.filter((x) => x.syncable);
  return `<div class="page"><h1>Settings</h1><p class="sub">Crow for ${PLATFORM[S.platform] || S.platform}</p>
    <div class="section"><h2>Library source</h2></div>
    <div class="card pad">${f('manifestUrl', 'App list URL', s.manifestUrl, 'url')}
      <div class="muted small">Loaded from: ${esc({ remote: 'the URL', cache: 'saved copy', bundled: 'built-in copy' }[S.source] || '…')}${S.manifestError ? ' (' + esc(S.manifestError) + ')' : ''}</div>
      <div class="choices mt"><button class="btn plain" data-act="reload">Reload</button><button class="btn install" data-act="save">Save</button></div></div>

    <div class="section"><h2>Save sync</h2><span class="count">${y.enabled ? '<span class="pill green">On</span>' : '<span class="pill dim">Off</span>'}</span></div>
    <div class="card pad">
      <div class="muted small" style="margin-bottom:8px">An S3-compatible bucket (Cloudflare R2 recommended). Setup guide: docs/SYNC_SETUP.md in the Crow repository.</div>
      ${f('endpoint', 'Endpoint', y.endpoint, 'url', 'https://<account>.r2.cloudflarestorage.com')}
      ${f('region', 'Region', y.region, 'text', 'auto')}
      ${f('bucket', 'Bucket', y.bucket, 'text', 'crow-saves')}
      ${f('prefix', 'Prefix (optional)', y.prefix)}
      ${f('deviceName', 'Device name', y.deviceName)}
      <div class="choices mt"><button class="btn install" data-act="save">Save</button></div>
      <div class="rowline mt"></div>
      ${f('accessKeyId', 'Access key ID', '', 'password', S.hasKeys ? 'Saved in the OS keyring' : '')}
      ${f('secret', 'Secret access key', '', 'password', S.hasKeys ? 'Saved in the OS keyring' : '')}
      <div class="choices mt"><button class="btn plain" data-act="keys">Save keys</button><button class="btn tinted" data-act="test">Test connection</button></div>
      <div id="testResult" class="muted small mt"></div>
    </div>
    ${y.enabled && apps.length ? `<div class="section"><h2>Synced apps</h2><span class="count">${apps.length}</span></div><div class="card pad">
      ${apps.map((x) => `<div class="rowline"><div class="grow"><b style="color:#fff">${esc(x.app.name)}</b> ${badgePill(x)}
          <input type="text" class="mt" data-path="${esc(x.app.id)}" value="${esc(x.sync.path || '')}" placeholder="${esc(x.savePath || '')}" title="Save folder on this computer" spellcheck="false"></div>
          <label class="switch"><input type="checkbox" data-act="appsync" data-id="${esc(x.app.id)}" ${x.sync.enabled ? 'checked' : ''} aria-label="Sync ${esc(x.app.name)}"><span></span></label></div>`).join('')}
      <div class="choices mt"><button class="btn tinted" data-act="syncnow">Sync now</button></div></div>` : ''}
  </div>`;
}

// ---------------------------------------------------------------- bar and dialogs

function renderBar() {
  const bar = $('#bar');
  const e = dl || sp;
  if (!e) { bar.hidden = true; return; }
  bar.hidden = false;
  if (dl) {
    const p = dl.total ? (dl.done / dl.total) * 100 : 0;
    const s = dl.phase === 'downloading' ? `Downloading - ${mb(dl.done)}${dl.total ? ' of ' + mb(dl.total) : ''} - ${mb(dl.speed || 0)}/s` : phaseText(dl);
    bar.innerHTML = `<div class="line" style="width:${p}%"></div>${icon(dl, '')}<div class="grow"><div class="t" data-go="downloads">${esc(dl.name)} ›</div><div class="s">${s}</div></div><span class="pct">${pct(dl)}</span><button class="x" data-act="cancel" aria-label="Cancel download">✕</button>`;
  } else {
    const x = S && S.apps.find((a) => a.app.id === sp.id);
    const p = sp.total ? (sp.done / sp.total) * 100 : 0;
    const s = sp.total ? `${esc(sp.phase)} saves - ${mb(sp.done)} of ${mb(sp.total)}` : `${esc(sp.phase)} saves…`;
    bar.innerHTML = `<div class="line" style="width:${p}%"></div>${x ? icon(x.app, '') : ''}<div class="grow"><div class="t">${esc(x ? x.app.name : 'Save sync')}</div><div class="s">${s}</div></div><span class="pct">${pct(sp)}</span>`;
  }
}

function renderModal() {
  const m = $('#modal');
  if (firstSync) {
    const action = (w) => w.first || ({ localChanges: 'push', remoteChanges: 'pull', conflict: 'conflict', inUse: 'skip (in use)', inSync: 'in sync', deletedHere: 'ask before download', ignored: 'skip' }[w.status] || w.status);
    const upload = firstSync.plans.filter((w) => action(w) === 'push').reduce((n, w) => n + w.size, 0);
    const download = firstSync.plans.filter((w) => action(w) === 'pull').reduce((n, w) => n + (w.remoteSize || 0), 0);
    m.innerHTML = `<div class="card dialog" role="dialog" aria-modal="true" aria-labelledby="first-title"><h2 id="first-title">Confirm first sync</h2><p>Review the saves before syncing. Nothing has been uploaded or downloaded.</p>
      ${firstSync.plans.map((w) => `<div class="rowline"><div class="grow"><b>${esc(w.appName)} · ${esc(w.name)}</b><div class="muted small">${esc(action(w))}${w.first === 'adopt' ? ' if identical; otherwise choose in the conflict dialog' : ''}${action(w) === 'push' ? ' · will upload ' + mb(w.size) + ' of world files' : action(w) === 'pull' ? ' · will download ' + mb(w.remoteSize || 0) : ' · no upload until a conflict choice, if needed'}</div></div></div>`).join('')}
      <p><b>Total upload: ${mb(upload)} (${upload.toLocaleString()} bytes of world files, plus ZIP headers).</b><br>Total download: ${mb(download)} (${download.toLocaleString()} bytes).</p>
      <p class="muted small">Adopt compares matching saves without uploading. Conflicts wait for your choice. Pulls keep a local safety backup. Open worlds are skipped. Future changes sync automatically while enabled.</p>
      <div class="choices"><button class="btn plain" data-act="cancel-first">Cancel</button><button class="btn install" data-act="confirm-first">Confirm and ${firstSync.play ? 'Play' : 'sync'}</button></div></div>`;
    m.hidden = false;
    return;
  }
  if (!route.modal || !S.pending.length) { m.hidden = true; route.modal = false; return; }
  const p = S.pending[0];
  const side = (t, s) => `<div class="side"><b>${t}</b>${esc(s.device)}<div class="muted small">${esc(when(s.time))} · ${mb(s.size)}${s.build ? ' · build ' + esc(s.build) : ''}</div></div>`;
  const data = `data-app="${esc(p.appId)}" data-stream='${esc(JSON.stringify(p.stream))}' data-rev="${esc(p.conflict ? p.conflict.remoteRevision : '')}"`;
  m.innerHTML = p.kind === 'conflict'
    ? `<div class="card dialog" role="dialog" aria-modal="true"><h2>Which save do you want?</h2>
        <div class="muted">${esc(p.appName)} · ${esc(p.name)} changed on both devices.</div>
        <div class="sides">${side('This device', p.conflict.this)}${side('Other device', p.conflict.other)}</div>
        <div class="muted small">Nothing changes until you choose. The version you do not keep stays under Older versions.</div>
        <div class="choices mt"><button class="btn plain" data-act="later">Later</button>
          ${p.stream.key !== 'main' ? `<button class="btn plain" data-act="resolve" data-choice="keepBoth" ${data}>Keep both</button>` : ''}
          <button class="btn tinted" data-act="resolve" data-choice="keepOther" ${data}>Keep other device</button>
          <button class="btn install" data-act="resolve" data-choice="keepThis" ${data}>Keep this device</button></div></div>`
    : `<div class="card dialog" role="dialog" aria-modal="true"><h2>Deleted here</h2>
        <div class="muted">${esc(p.appName)} · ${esc(p.name)} is gone on this computer but still synced.</div>
        <div class="choices mt"><button class="btn plain" data-act="later">Later</button>
          <button class="btn plain" data-act="resolve" data-choice="stopSyncing" ${data}>Stop syncing it</button>
          <button class="btn install" data-act="resolve" data-choice="downloadAgain" ${data}>Download again</button></div></div>`;
  m.hidden = false;
}

function render() {
  if (!S) return;
  document.querySelectorAll('[data-go]').forEach((b) => b.classList.toggle('on', b.dataset.go === route.name && !b.classList.contains('back')));
  // keep typed values in Settings while background events re-render
  if (['settings', 'app'].includes(route.name) && document.activeElement && document.activeElement.tagName === 'INPUT') { renderBar(); renderModal(); return; }
  $('#view').innerHTML = route.name === 'app' ? appPage(route.id) : route.name === 'downloads' ? downloads() : route.name === 'settings' ? settings() : library();
  renderBar();
  renderModal();
}

// ---------------------------------------------------------------- events

const val = (id) => ($('#f-' + id) || {}).value || '';

document.addEventListener('click', async (ev) => {
  const g = ev.target.closest('[data-go]');
  if (g) { ev.preventDefault(); go(g.dataset.go); return; }
  const b = ev.target.closest('[data-act]');
  const open = ev.target.closest('[data-open]');
  if (!b && open) { go('app', open.dataset.open); return; }
  if (!b || b.type === 'checkbox') return;
  ev.stopPropagation();
  const id = b.dataset.id;
  const act = b.dataset.act;
  if (act === 'install') await call('install_app', { id });
  else if (act === 'play') await requestSync(id, null, true);
  else if (act === 'cancel') await call('cancel_download');
  else if (act === 'reload') { await call('reload'); toast('App list reloaded'); }
  else if (act === 'save') {
    await call('save_settings', { s: { manifestUrl: val('manifestUrl') || S.settings.manifestUrl, endpoint: val('endpoint'), region: val('region'), bucket: val('bucket'), prefix: val('prefix'), deviceName: val('deviceName') } });
    document.activeElement.blur();
    toast('Saved');
  } else if (act === 'keys') {
    if (!val('accessKeyId') || !val('secret')) return toast('Enter both the access key ID and the secret', true);
    await call('set_keys', { accessKeyId: val('accessKeyId'), secret: val('secret') });
    document.activeElement.blur();
    toast('Keys saved in the OS keyring. Run Test connection next.');
  } else if (act === 'test') {
    const r = $('#testResult');
    r.textContent = 'Testing…';
    try { r.textContent = await invoke('test_connection'); } catch (e) { r.textContent = String(e); }
  } else if (act === 'syncnow') await requestSync(id || null, b.dataset.key || null);
  else if (act === 'confirm-first') {
    const preview = firstSync;
    firstSync = null;
    renderModal();
    await executeSync(preview);
  } else if (act === 'cancel-first') { firstSync = null; renderModal(); }
  else if (act === 'openfolder') await call('open_save_folder', { id });
  else if (act === 'worlds') await loadWorlds(id);
  else if (act === 'editpath') { $('#save-path').readOnly = false; $('#save-path').focus(); }
  else if (act === 'browsepath' || act === 'savepath') {
    const path = act === 'browsepath' ? await call('browse_save_folder') : $('#save-path').value.trim();
    if (path === null) return;
    const x = S.apps.find((x) => x.app.id === id);
    await call('set_app_sync', { id, enabled: x.sync.enabled, path: path || null });
    await refresh();
  } else if (act === 'savelaunch') {
    await call('set_app_launch', { id, launch: $('#launch-command').value });
    toast('Launch command saved');
    await refresh();
  }
  else if (act === 'pending') { route.modal = true; renderModal(); }
  else if (act === 'later') { route.modal = false; renderModal(); }
  else if (act === 'resolve') {
    $('#modal').hidden = true;
    route.modal = false;
    await call('resolve', { appId: b.dataset.app, stream: JSON.parse(b.dataset.stream), choice: b.dataset.choice, remoteRevision: b.dataset.rev || null });
  } else if (act === 'older') { older[id] = await call('older_versions', { appId: id }); render(); }
  else if (act === 'restore' || act === 'unpin') {
    if (act === 'unpin' && !confirm('Delete this older version from the bucket? This cannot be undone.')) return;
    await call(act, { appId: id, stream: JSON.parse(b.dataset.stream), revision: b.dataset.rev });
    older[id] = await call('older_versions', { appId: id });
    render();
    toast(act === 'restore' ? 'Restored' : 'Deleted');
  }
});

document.addEventListener('change', async (ev) => {
  const c = ev.target;
  if (c.dataset.act === 'appsync') {
    const x = S.apps.find((x) => x.app.id === c.dataset.id);
    try {
      await call('set_app_sync', { id: c.dataset.id, enabled: c.checked, path: x.sync.path || null });
    } catch (_) { c.checked = x.sync.enabled; }
    c.blur();
    await refresh();
  } else if (c.dataset.path !== undefined) {
    const x = S.apps.find((a) => a.app.id === c.dataset.path);
    await call('set_app_sync', { id: c.dataset.path, enabled: x.sync.enabled, path: c.value || null });
  }
});

document.addEventListener('keydown', (ev) => {
  if (ev.key === 'Escape' && firstSync) { firstSync = null; renderModal(); return; }
  if (ev.key === 'Escape' && route.modal) { route.modal = false; renderModal(); }
});

async function start() {
  await tauri().event.listen('changed', refresh);
  await tauri().event.listen('error', (e) => toast(e.payload, true));
  await tauri().event.listen('download', (e) => {
    const p = e.payload;
    if (p.finished) {
      dl = null;
      if (p.error && p.error !== 'cancelled') toast(p.error, true);
      else if (!p.error) toast('Installed');
    } else dl = p;
    route.name === 'downloads' || route.name === 'library' || route.name === 'app' ? render() : renderBar();
  });
  await tauri().event.listen('sync-progress', (e) => {
    sp = e.payload.finished ? null : e.payload;
    renderBar();
  });
  await refresh();
  // a conflict found at startup opens the dialog once
  if (S.pending.length) { route.modal = true; renderModal(); }
}

if (tauri()) start();
else {
  // Browser preview without Tauri: sample data from ui/mock.js.
  const m = document.createElement('script');
  m.src = 'mock.js';
  m.onload = () => { window.__TAURI__ = window.__CROW_MOCK__; start(); };
  document.head.appendChild(m);
}
