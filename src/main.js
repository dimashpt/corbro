const {
  app, BrowserWindow, WebContentsView, ipcMain, screen, Tray, Menu,
  globalShortcut, shell, nativeImage, nativeTheme, dialog, Notification, session,
  desktopCapturer, webContents,
} = require('electron');
const fs = require('fs');
const path = require('path');

const SIDEBAR_MIN = 32, SIDEBAR_MAX = 96;
const TRIGGER = 6;      // px square at the screen corner that opens the panel
const HIDE_DELAY = 350; // ms the cursor may stay outside before hiding
const POLL_MS = 60;
const ANIM_MS = 200;
const EDGE_MARGIN = 10; // grace px around the panel so edge-resizing doesn't close it
const DEFAULT_W = 900, DEFAULT_H = 600;
const MIN_W = 360, MIN_H = 280;

const PROFILE_COLORS = ['#4f6bff', '#e5484d', '#30a46c', '#f5a524', '#a855f7', '#06b6d4', '#ec4899', '#84cc16'];
const partitionOf = (profileId) => `persist:profile-${profileId}`;

const DEFAULT_CONFIG = {
  corner: 'bottom-right', // top|bottom + left|right
  width: null,  // null = DEFAULT_W x DEFAULT_H until the user resizes
  height: null,
  appearance: 'system', // system | light | dark
  sidebarWidth: 44,
  showTray: true,
  shortcut: '',
  profiles: [],   // { id, name, color }: owns the browser session (cookies, logins) shared by its spaces
  services: [],   // spaces: { id, name, url, profileId }
  active: null,
  permissions: {}, // profileId -> origin -> permission key -> 'allow' | 'deny'
};

// Chrome UA: many sites reject Electron's default UA.
const UA = `Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${process.versions.chrome} Safari/537.36`;

// Keep the data folder from before the rename (sessions, config).
app.setName('Corbro');
app.setPath('userData', path.join(app.getPath('appData'), 'corbro'));

process.on('uncaughtException', (err) => {
  try { fs.appendFileSync(path.join(app.getPath('userData'), 'error.log'), `${new Date().toISOString()} ${err.stack}\n`); } catch {}
  console.error(err);
});

let win, tray, shellView, modalView;
let rest = null;        // panel rectangle when fully shown
let shownDisplay = null;
let userResizing = false;
let progress = 0;       // slide progress, 0 = hidden, 1 = shown
let layout = { w: 0, h: 0, ox: 0, oy: 0 };
let config;
let pinned = false;
let shown = false;
let modalOpen = false;
let dialogOpen = false;
let outsideSince = 0;
let armed = true; // corner must be left once before it can re-open the panel
const spaces = new Map(); // space id -> { tabs: [{ id, view, title, icon, home }], active: tab id }
let nextTab = 1;
let popups = 0; // open OAuth/popup windows; they keep the panel from hiding
const TAB_H = 30;
const owner = new Map(); // webContents id -> service id
const unread = new Set(); // service ids with a notification the user has not seen
// Harmless permissions are granted silently. The ones below ask the user once per profile and
// origin, and the answer is kept in config.permissions (revocable in Settings). The rest are denied.
const AUTO_ALLOW = ['clipboard-sanitized-write', 'fullscreen', 'mediaKeySystem', 'pointerLock', 'keyboardLock', 'speaker-selection', 'display-capture'];
const ASKABLE = ['notifications', 'media', 'geolocation', 'clipboard-read', 'midi', 'midiSysex', 'idle-detection'];
const PERM_LABEL = {
  notifications: 'show notifications', camera: 'use your camera', microphone: 'use your microphone',
  geolocation: 'know your location', 'clipboard-read': 'read text and images from your clipboard',
  midi: 'use your MIDI devices', midiSysex: 'use your MIDI devices', 'idle-detection': 'know when you are idle',
};
const originOf = (u) => { try { const o = new URL(u).origin; return o === 'null' ? null : o; } catch { return null; } };
const sessionProfile = new WeakMap(); // electron Session -> profile id

const configPath = () => path.join(app.getPath('userData'), 'config.json');
function loadConfig() {
  try { config = { ...DEFAULT_CONFIG, ...JSON.parse(fs.readFileSync(configPath(), 'utf8')) }; }
  catch { config = structuredClone(DEFAULT_CONFIG); }
  if (config.width === 900 && config.height === 600) config.width = config.height = null; // old default
  config.profiles = Array.isArray(config.profiles) ? config.profiles : [];
  if (!config.permissions || typeof config.permissions !== 'object') config.permissions = {};
  config.services = (config.services ?? []).filter((s) => config.profiles.some((p) => p.id === s.profileId));
  if (!config.services.some((s) => s.id === config.active)) config.active = config.services[0]?.id ?? null;
  if (typeof config.shortcut !== 'string') config.shortcut = '';
}
const saveConfig = () => fs.writeFileSync(configPath(), JSON.stringify(config, null, 2));

const display = () => screen.getDisplayNearestPoint(screen.getCursorScreenPoint());
const isRight = () => config.corner.endsWith('right');
const isBottom = () => config.corner.startsWith('bottom');

function panelBounds(d) {
  const { x, y, width, height } = d.workArea;
  const w = Math.min(config.width ?? DEFAULT_W, width);
  const h = Math.min(config.height ?? DEFAULT_H, height);
  return {
    x: isRight() ? x + width - w : x,
    y: isBottom() ? y + height - h : y,
    width: w, height: h,
  };
}

function inCorner(p, d) {
  const b = d.bounds;
  const nearX = isRight() ? p.x >= b.x + b.width - TRIGGER : p.x <= b.x + TRIGGER - 1;
  const nearY = isBottom() ? p.y >= b.y + b.height - TRIGGER : p.y <= b.y + TRIGGER - 1;
  return nearX && nearY;
}

// Children are laid out at the full panel size and offset inside the window. While
// the window is clipped by the slide animation they keep their size, so nothing reflows.
function layoutViews(l) {
  if (l) layout = l;
  else if (!anim) { const [w, h] = win.getContentSize(); layout = { w, h, ox: 0, oy: 0 }; }
  const { w, h, ox, oy } = layout;
  shellView.setBounds({ x: ox, y: oy, width: w, height: h });
  modalView.setBounds({ x: ox + (isRight() ? config.sidebarWidth : 0), y: oy, width: w - config.sidebarWidth, height: h });
  modalView.setVisible(modalOpen);
  const x = ox + (isRight() ? config.sidebarWidth : 0);
  for (const [id, sp] of spaces) {
    const top = sp.tabs.length > 1 ? TAB_H : 0; // the tab row only exists with 2+ tabs
    for (const t of sp.tabs) {
      t.view.setBounds({ x, y: oy + top, width: w - config.sidebarWidth, height: h - top });
      t.view.setVisible(id === config.active && t.id === sp.active);
    }
  }
}

const spaceOf = (id) => config.services.find((s) => s.id === id);
const activeTab = (spaceId = config.active) => {
  const sp = spaces.get(spaceId);
  return sp?.tabs.find((t) => t.id === sp.active);
};

function createTab(svc, url, home = false) {
  const sp = spaces.get(svc.id);
  const view = new WebContentsView({
    webPreferences: {
      partition: partitionOf(svc.profileId), sandbox: true, contextIsolation: true,
      preload: path.join(__dirname, 'service-preload.js'),
    },
  });
  const wc = view.webContents;
  const tab = { id: nextTab++, view, title: '', icon: '', home };
  wc.setUserAgent(UA);
  owner.set(wc.id, svc.id);
  wirePermissions(wc.session, svc.profileId);
  wireAdblock(wc.session);
  if (svc.adblock) ensureBlocker();
  wc.setWindowOpenHandler(({ url: target, disposition }) => {
    // window.open with window features is a popup (OAuth sign-in): it needs its opener, so keep it a window.
    if (disposition === 'new-window') {
      return { action: 'allow', overrideBrowserWindowOptions: { parent: win, autoHideMenuBar: true, backgroundColor: bgColor() } };
    }
    if (/^https?:/i.test(target)) createTab(svc, target);
    else shell.openExternal(target);
    return { action: 'deny' };
  });
  wc.on('did-create-window', (child) => {
    popups++;
    child.webContents.setUserAgent(UA);
    child.on('closed', () => { popups = Math.max(0, popups - 1); });
  });
  wc.on('page-title-updated', (_e, title) => { tab.title = title; push(); });
  wc.on('page-favicon-updated', (_e, icons) => {
    const icon = icons.find((u) => u.startsWith('https:')) ?? icons[0];
    if (!icon) return;
    tab.icon = icon;
    if (home && icon !== svc.icon) { svc.icon = icon; saveConfig(); }
    push();
  });
  wc.on('dom-ready', () => wc.setZoomFactor(svc.zoom ?? 1));
  wc.loadURL(url);
  win.contentView.addChildView(view);
  win.contentView.addChildView(modalView); // keep the modal above every tab
  sp.tabs.push(tab);
  sp.active = tab.id;
  layoutViews(); push();
  return tab;
}

function closeTab(spaceId, tabId) {
  const sp = spaces.get(spaceId);
  const i = sp?.tabs.findIndex((t) => t.id === tabId) ?? -1;
  if (i < 0 || sp.tabs[i].home) return; // the first tab is the space itself
  const [tab] = sp.tabs.splice(i, 1);
  if (sp.active === tabId) sp.active = (sp.tabs[i] ?? sp.tabs[i - 1]).id;
  win.contentView.removeChildView(tab.view);
  owner.delete(tab.view.webContents.id);
  tab.view.webContents.close();
  layoutViews(); push();
}

function stepTab(delta) {
  const sp = spaces.get(config.active);
  if (!sp || sp.tabs.length < 2) return;
  const i = sp.tabs.findIndex((t) => t.id === sp.active);
  sp.active = sp.tabs[(i + delta + sp.tabs.length) % sp.tabs.length].id;
  layoutViews(); push();
}

function createView(svc) {
  spaces.set(svc.id, { tabs: [], active: null });
  if (!svc.hibernated) createTab(svc, svc.url, true); // a hibernated space has no live pages
}

// Closing every page of a space frees its renderer processes; the space stays in the sidebar.
function hibernate(id) {
  const svc = spaceOf(id);
  if (!svc || svc.hibernated) return;
  destroyView(id);
  spaces.set(id, { tabs: [], active: null });
  svc.hibernated = true;
  if (config.active === id) config.active = config.services.find((x) => !x.hibernated)?.id ?? id;
  saveConfig(); layoutViews(); push();
}
function wake(id) {
  const svc = spaceOf(id);
  if (!svc?.hibernated) return;
  delete svc.hibernated;
  saveConfig();
  createView(svc);
}

function destroyView(id) {
  const sp = spaces.get(id);
  if (!sp) return;
  for (const t of sp.tabs) {
    win.contentView.removeChildView(t.view);
    owner.delete(t.view.webContents.id);
    t.view.webContents.close();
  }
  unread.delete(id);
  spaces.delete(id);
}

function state() {
  const sp = spaces.get(config.active);
  const tabs = (sp?.tabs ?? []).map((t) => ({ id: t.id, title: t.title, icon: t.icon, home: t.home, active: t.id === sp.active }));
  return { tabs, profiles: config.profiles, unread: [...unread], services: config.services.map((s) => ({ ...s, icon: s.customIcon || s.icon })), active: config.active, pinned, corner: config.corner, appearance: config.appearance, sidebarWidth: config.sidebarWidth, showTray: config.showTray, shortcut: config.shortcut,
    permissions: Object.entries(config.permissions).flatMap(([pid, byOrigin]) => { const p = config.profiles.find((x) => x.id === pid); return p ? Object.entries(byOrigin).flatMap(([origin, rec]) => Object.entries(rec).map(([key, value]) => ({ profileId: pid, profile: p.name, origin, key, value }))) : []; }),
    openAtLogin: app.getLoginItemSettings().openAtLogin, loginSupported: app.isPackaged };
}
const push = () => { for (const v of [shellView, modalView]) v.webContents.send('state', state()); };

let anim = null;
let quitting = false;
const overlaps = (a, b) => a.x < b.x + b.width && a.x + a.width > b.x && a.y < b.y + b.height && a.y + a.height > b.y;

// The panel is a virtual rectangle V that slides diagonally in from its screen corner.
// The window is V clipped to the display's work area, so it never has to sit off-screen
// (macOS refuses that and leaves a sliver visible).
function frame(p) {
  const c = shownDisplay.workArea, r = rest;
  const vx = isRight() ? r.x + (1 - p) * r.width : r.x - (1 - p) * r.width;
  const vy = isBottom() ? r.y + (1 - p) * r.height : r.y - (1 - p) * r.height;
  const x0 = Math.max(vx, c.x), y0 = Math.max(vy, c.y);
  const x1 = Math.min(vx + r.width, c.x + c.width), y1 = Math.min(vy + r.height, c.y + c.height);
  const rect = {
    x: Math.round(x0), y: Math.round(y0),
    width: Math.max(1, Math.round(x1 - x0)), height: Math.max(1, Math.round(y1 - y0)),
  };
  win.setBounds(rect);
  layoutViews({ w: r.width, h: r.height, ox: Math.round(vx) - rect.x, oy: Math.round(vy) - rect.y });
  progress = p;
}

function animate(to, done) {
  if (anim) clearInterval(anim);
  const from = progress, t0 = Date.now();
  win.setMinimumSize(1, 1);
  anim = setInterval(() => {
    const t = Math.min(1, (Date.now() - t0) / ANIM_MS);
    const e = 1 - Math.pow(1 - t, 3);
    frame(from + (to - from) * e);
    if (t >= 1) {
      clearInterval(anim); anim = null;
      win.setMinimumSize(MIN_W, MIN_H);
      done?.();
    }
  }, 16);
}

// ---- Ad blocking ---------------------------------------------------------------------------
// One shared filter engine (community filter lists). It is applied per space: a space with `adblock`
// set gets network blocking, cosmetic filters and scriptlets; the others are untouched.
const { parse: parseUrl } = require('tldts-experimental');
let blocker = null, blockerLoading = false;
const adblockOn = (wcId) => !!wcId && !!blocker && config.services.find((s) => s.id === owner.get(wcId))?.adblock === true;
async function ensureBlocker() {
  if (blocker || blockerLoading) return;
  blockerLoading = true;
  try {
    const { ElectronBlocker } = require('@ghostery/adblocker-electron');
    const cache = path.join(app.getPath('userData'), 'adblock-engine.bin');
    blocker = await ElectronBlocker.fromPrebuiltAdsAndTracking(fetch, {
      path: cache, read: fs.promises.readFile, write: fs.promises.writeFile,
    });
    for (const v of spaces.values()) for (const t of v.tabs) if (adblockOn(t.view.webContents.id)) t.view.webContents.reloadIgnoringCache();
  } catch (err) {
    try { fs.appendFileSync(path.join(app.getPath('userData'), 'error.log'), `${new Date().toISOString()} adblock: ${err?.stack ?? err}\n`); } catch {}
  } finally { blockerLoading = false; }
}
let cosmeticsHandled = false;
const adblockWired = new WeakSet();
function wireAdblock(ses) {
  if (adblockWired.has(ses)) return;
  adblockWired.add(ses);
  // A site's own API and event calls (same site, xhr/ping/other) are never blocked: apps often wait
  // for their own telemetry ping before they continue, and blocking it stalls them. Third-party
  // requests, scripts, images and frames still go through the filters.
  const firstPartyCall = (d) => {
    if (!['xhr', 'ping', 'other'].includes(d.resourceType)) return false;
    const page = webContents.fromId(d.webContentsId)?.getURL();
    const a = page && parseUrl(page).domain, b = parseUrl(d.url).domain;
    return !!a && a === b;
  };
  ses.webRequest.onBeforeRequest({ urls: ['<all_urls>'] }, (d, cb) => (adblockOn(d.webContentsId) && !firstPartyCall(d) ? blocker.onBeforeRequest(d, cb) : cb({})));
  ses.webRequest.onHeadersReceived({ urls: ['<all_urls>'] }, (d, cb) => (adblockOn(d.webContentsId) ? blocker.onHeadersReceived(d, cb) : cb({})));
  try { ses.registerPreloadScript({ type: 'frame', filePath: require.resolve('@ghostery/adblocker-electron-preload') }); } catch {}
  if (!cosmeticsHandled) {
    cosmeticsHandled = true;
    ipcMain.handle('@ghostery/adblocker/inject-cosmetic-filters', (e, url, msg) => (adblockOn(e.sender.id) ? blocker.onInjectCosmeticFilters(e, url, msg) : undefined));
    ipcMain.handle('@ghostery/adblocker/is-mutation-observer-enabled', (e) => (adblockOn(e.sender.id) ? blocker.onIsMutationObserverEnabled(e) : false));
  }
}

// ---- Permissions and screen sharing -------------------------------------------------------
const promptQueue = [];   // { kind, spaceId, data, check?, resolve }
let currentPrompt = null; // the prompt on screen; closing the modal dismisses it
const wired = new WeakSet();

const permKeys = (perm, details = {}) => {
  if (perm === 'media') {
    const types = details.mediaTypes ?? (details.mediaType ? [details.mediaType] : []);
    const keys = [];
    if (types.includes('video')) keys.push('camera');
    if (types.includes('audio')) keys.push('microphone');
    return keys.length ? keys : ['camera', 'microphone'];
  }
  return ASKABLE.includes(perm) ? [perm] : null;
};
function decision(profileId, origin, keys) {
  const rec = config.permissions[profileId]?.[origin] ?? {};
  if (keys.some((k) => rec[k] === 'deny')) return 'deny';
  if (keys.every((k) => rec[k] === 'allow')) return 'allow';
  return null;
}
function remember(profileId, origin, keys, value) {
  const byOrigin = (config.permissions[profileId] ??= {});
  const rec = (byOrigin[origin] ??= {});
  for (const k of keys) rec[k] = value;
  saveConfig(); push();
}
function enqueue(item) {
  return new Promise((resolve) => { promptQueue.push({ ...item, resolve }); presentNext(); });
}
// Asks the user (or answers from the stored decision). Resolves 'allow', 'deny', or null if dismissed.
function ask({ profileId, origin, keys, spaceId }) {
  const known = decision(profileId, origin, keys);
  if (known) return Promise.resolve(known);
  const svc = config.services.find((s) => s.id === spaceId);
  const profile = config.profiles.find((p) => p.id === profileId);
  const labels = [...new Set(keys.map((k) => PERM_LABEL[k]))];
  return enqueue({
    kind: 'permission', spaceId,
    data: { origin, what: labels.join(' and '), space: svc?.name ?? '', profile: profile?.name ?? '' },
    check: () => decision(profileId, origin, keys),
  }).then((ans) => { if (ans === 'allow' || ans === 'deny') remember(profileId, origin, keys, ans); return ans; });
}
// Shows the next prompt once the panel is visible on the space that asked.
function presentNext() {
  if (currentPrompt || modalOpen || !shown || !win) return;
  for (let i = 0; i < promptQueue.length; i++) {
    const item = promptQueue[i];
    if (item.spaceId !== config.active) continue;
    promptQueue.splice(i, 1);
    const known = item.check?.();
    if (known) { item.resolve(known); i = -1; continue; }
    currentPrompt = item;
    openModal(item.kind, item.data);
    return;
  }
}
function answerPrompt(ans) {
  const p = currentPrompt;
  if (!p) return;
  currentPrompt = null;
  p.resolve(ans);
  closeModal();
}

async function pickScreen(request, callback, profileId) {
  const done = (streams) => { try { callback(streams); } catch {} };
  const origin = originOf(request.frame?.url) ?? '';
  try {
    const access = process.platform === 'darwin' ? systemPreferencesStatus() : 'granted';
    // Without Screen Recording access this rejects (and triggers the macOS prompt); the picker then explains.
    const sources = await desktopCapturer.getSources({ types: ['screen', 'window'], thumbnailSize: { width: 360, height: 225 } }).catch(() => []);
    const list = sources.filter((s) => !(s.name === 'Corbro' && s.id.startsWith('window:')));
    if (!list.length && access === 'granted') return done(null);
    const svc = config.services.find((s) => s.id === config.active);
    const ans = await enqueue({
      kind: 'screen', spaceId: config.active,
      data: { origin, space: svc?.name ?? '', access, sources: list.map((s) => ({ id: s.id, name: s.name, thumb: s.thumbnail.toDataURL(), screen: s.id.startsWith('screen:') })) },
    });
    const chosen = list.find((s) => s.id === ans);
    if (!chosen) return done(null);
    done({ video: chosen, ...(request.audioRequested ? { audio: 'loopback' } : {}) });
  } catch (err) {
    try { fs.appendFileSync(path.join(app.getPath('userData'), 'error.log'), `${new Date().toISOString()} screen share: ${err?.stack ?? err}\n`); } catch {}
    done(null);
  }
}
const SCREEN_SETTINGS_URL = 'x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture';
const systemPreferencesStatus = () => require('electron').systemPreferences.getMediaAccessStatus('screen');

function wirePermissions(ses, profileId) {
  if (wired.has(ses)) return;
  wired.add(ses);
  sessionProfile.set(ses, profileId);
  ses.setPermissionRequestHandler((wc, perm, cb, details) => {
    if (AUTO_ALLOW.includes(perm)) return cb(true);
    const keys = permKeys(perm, details);
    const origin = originOf(details?.requestingUrl || wc.getURL());
    if (!keys || !origin) return cb(false);
    ask({ profileId, origin, keys, spaceId: owner.get(wc.id) ?? config.active }).then((a) => cb(a === 'allow'), () => cb(false));
  });
  ses.setPermissionCheckHandler((_wc, perm, requestingOrigin, details) => {
    if (AUTO_ALLOW.includes(perm)) return true;
    const keys = permKeys(perm, details);
    const origin = originOf(requestingOrigin);
    return !!keys && !!origin && decision(profileId, origin, keys) === 'allow';
  });
  ses.setDisplayMediaRequestHandler((request, callback) => pickScreen(request, callback, profileId));
}

// What a page sees as Notification.permission, from the stored decision for its origin.
const notifState = (wc, url) => {
  const sid = owner.get(wc.id);
  const profileId = config.services.find((s) => s.id === sid)?.profileId ?? sessionProfile.get(wc.session);
  const origin = originOf(url);
  const d = profileId && origin ? decision(profileId, origin, ['notifications']) : null;
  return { profileId, origin, state: d === 'allow' ? 'granted' : d === 'deny' ? 'denied' : 'default' };
};
ipcMain.on('notif-state', (e) => { e.returnValue = notifState(e.sender, e.senderFrame?.url || e.sender.getURL()).state; });
ipcMain.handle('notif-request', async (e) => {
  const url = e.senderFrame?.url || e.sender.getURL();
  const cur = notifState(e.sender, url);
  if (!cur.profileId || !cur.origin) return 'denied';
  const a = await ask({ profileId: cur.profileId, origin: cur.origin, keys: ['notifications'], spaceId: owner.get(e.sender.id) ?? config.active });
  return a === 'allow' ? 'granted' : a === 'deny' ? 'denied' : 'default';
});
ipcMain.on('prompt-answer', (_e, ans) => {
  const p = currentPrompt;
  if (!p) return;
  if (p.kind === 'permission' && ans !== 'allow' && ans !== 'deny') return;
  if (p.kind === 'screen' && !p.data.sources.some((s) => s.id === ans)) return;
  answerPrompt(ans);
});
ipcMain.on('open-screen-settings', () => shell.openExternal(SCREEN_SETTINGS_URL));
ipcMain.on('perm-reset', (_e, { profileId, origin, key } = {}) => {
  const rec = config.permissions[profileId]?.[origin];
  if (!rec || !(key in rec)) return;
  delete rec[key];
  if (!Object.keys(rec).length) delete config.permissions[profileId][origin];
  saveConfig(); push();
});

function openModal(kind, data) {
  modalOpen = true;
  layoutViews();
  modalView.webContents.send('modal-show', { kind, data });
  modalView.webContents.focus();
}
function closeModal() {
  if (currentPrompt) { const p = currentPrompt; currentPrompt = null; p.resolve(null); } // dismissed
  if (!modalOpen) return;
  modalOpen = false;
  layoutViews();
  setTimeout(presentNext, 0);
}

function show() {
  if (shown) return;
  shown = true;
  armed = false;
  outsideSince = 0;
  shownDisplay = display();
  rest = panelBounds(shownDisplay);
  win.setMinimumSize(1, 1);
  unread.delete(config.active);
  if (!win.isVisible()) { progress = 0; frame(0); win.show(); }
  animate(1, presentNext);
}

function hide() {
  if (!shown) return;
  shown = false;
  closeModal();
  animate(0, () => { if (!shown) win.hide(); });
}

const toggle = () => (shown ? hide() : show());

function poll() {
  if (!win || win.isDestroyed()) return;
  const p = screen.getCursorScreenPoint();
  if (!shown) {
    const hit = inCorner(p, display());
    if (!hit) armed = true;
    else if (armed) show();
    return;
  }
  if (pinned || dialogOpen || popups > 0 || currentPrompt) { outsideSince = 0; return; }
  const b = rest, m = EDGE_MARGIN;
  // The corner itself counts as inside: with a Dock/menu bar the panel stops short of the screen edge.
  const inside = inCorner(p, shownDisplay) || p.x >= b.x - m && p.x <= b.x + b.width + m && p.y >= b.y - m && p.y <= b.y + b.height + m;
  if (inside) { outsideSince = 0; return; }
  outsideSince ||= Date.now();
  if (Date.now() - outsideSince > HIDE_DELAY) { outsideSince = 0; hide(); }
}

const bgColor = () => (nativeTheme.shouldUseDarkColors ? '#14151a' : '#f6f6f8');

function createWindow() {
  win = new BrowserWindow({
    ...panelBounds(screen.getPrimaryDisplay()),
    minWidth: MIN_W, minHeight: MIN_H,
    show: false, frame: false, resizable: true, movable: false,
    skipTaskbar: true, hasShadow: true, fullscreenable: false,
    alwaysOnTop: true, backgroundColor: bgColor(),
  });
  // 'pop-up-menu' (101) sits above apps and full-screen spaces but below the system drag image (500);
  // 'screen-saver' (1000) would cover the dragged file and break drag and drop.
  win.setAlwaysOnTop(true, 'pop-up-menu');
  win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
  shellView = new WebContentsView({
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true },
  });
  win.contentView.addChildView(shellView);
  modalView = new WebContentsView({
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true },
  });
  modalView.setBackgroundColor('#00000000');
  modalView.webContents.setVisualZoomLevelLimits(1, 1);
  modalView.webContents.loadFile(path.join(__dirname, 'modal.html'));
  win.contentView.addChildView(modalView);
  shellView.webContents.setVisualZoomLevelLimits(1, 1);
  shellView.webContents.loadFile(path.join(__dirname, 'shell.html'));
  // Cmd+W / close must not destroy the panel; the poll and animation timers depend on it.
  win.on('close', (e) => { if (!quitting) { e.preventDefault(); hide(); } });
  // Only a user drag may redefine the rest rectangle; programmatic animation resizes must not.
  // Three-finger swipe (System Settings > Trackpad > "Swipe between pages").
  win.on('swipe', (_e, dir) => {
    const wc = activeTab()?.view.webContents;
    if (!wc) return;
    if (dir === 'left' && wc.navigationHistory.canGoBack()) wc.navigationHistory.goBack();
    else if (dir === 'right' && wc.navigationHistory.canGoForward()) wc.navigationHistory.goForward();
  });
  win.on('will-resize', () => { userResizing = true; });
  win.on('resize', () => { if (userResizing && !anim) { rest = win.getBounds(); layoutViews(); } });
  nativeTheme.on('updated', () => win.setBackgroundColor(bgColor()));
  win.on('resized', () => {
    userResizing = false;
    if (anim) return;
    const { width, height } = win.getBounds();
    config.width = width; config.height = height; saveConfig();
  });
  shellView.webContents.once('did-finish-load', () => {
    config.services.forEach(createView);
    layoutViews();
    push();
  });
}

function updateTray() {
  if (!config.showTray) { tray?.destroy(); tray = null; return; }
  if (tray) return;
  const icon = nativeImage.createFromPath(path.join(__dirname, '..', 'assets', 'trayTemplate.png'));
  icon.setTemplateImage(true);
  tray = new Tray(icon);
  tray.setToolTip('Corbro');
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: 'Show / Hide', click: toggle },
    { label: 'Settings…', click: () => { show(); openModal('settings'); } },
    { type: 'separator' },
    { label: 'Quit', role: 'quit' },
  ]));
}

// Zoom applies to every tab of the active space, never to the sidebar.
function zoomActive(delta) {
  const svc = spaceOf(config.active);
  const sp = spaces.get(config.active);
  if (!svc || !sp) return;
  const z = delta === 0 ? 1 : Math.min(3, Math.max(0.3, Math.round(((svc.zoom ?? 1) + delta) * 10) / 10));
  svc.zoom = z;
  for (const t of sp.tabs) t.view.webContents.setZoomFactor(z);
  saveConfig();
}

const newTab = () => { const svc = spaceOf(config.active); if (svc) createTab(svc, svc.url); };
const closeActiveTab = () => {
  const t = activeTab();
  if (t && !t.home) closeTab(config.active, t.id); else hide();
};

function buildMenu() {
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { role: 'appMenu' },
    { role: 'editMenu' },
    { label: 'View', submenu: [
      { label: 'Back', accelerator: 'CmdOrCtrl+[', click: () => { const h = activeTab()?.view.webContents.navigationHistory; if (h?.canGoBack()) h.goBack(); } },
      { label: 'Forward', accelerator: 'CmdOrCtrl+]', click: () => { const h = activeTab()?.view.webContents.navigationHistory; if (h?.canGoForward()) h.goForward(); } },
      { label: 'Reload Tab', accelerator: 'CmdOrCtrl+R', click: () => activeTab()?.view.webContents.reload() },
      { type: 'separator' },
      { label: 'Zoom In', accelerator: 'CmdOrCtrl+=', click: () => zoomActive(0.1) },
      { label: 'Zoom In', accelerator: 'CmdOrCtrl+Plus', visible: false, click: () => zoomActive(0.1) },
      { label: 'Zoom Out', accelerator: 'CmdOrCtrl+-', click: () => zoomActive(-0.1) },
      { label: 'Actual Size', accelerator: 'CmdOrCtrl+0', click: () => zoomActive(0) },
    ] },
    { label: 'Tab', submenu: [
      { label: 'New Tab', accelerator: 'CmdOrCtrl+T', click: newTab },
      { label: 'Close Tab', accelerator: 'CmdOrCtrl+W', click: closeActiveTab },
      { label: 'Next Tab', accelerator: 'CmdOrCtrl+Shift+]', click: () => stepTab(1) },
      { label: 'Previous Tab', accelerator: 'CmdOrCtrl+Shift+[', click: () => stepTab(-1) },
    ] },
  ]));
}

ipcMain.handle('state', () => state());
ipcMain.on('appearance', (_e, v) => {
  if (!['system', 'light', 'dark'].includes(v)) return;
  config.appearance = v; saveConfig();
  nativeTheme.themeSource = v; push();
});
ipcMain.on('sidebar', (_e, w) => {
  config.sidebarWidth = Math.min(SIDEBAR_MAX, Math.max(SIDEBAR_MIN, Math.round(Number(w) || 44)));
  saveConfig(); layoutViews(); push();
});
ipcMain.on('show-tray', (_e, on) => { config.showTray = !!on; saveConfig(); updateTray(); push(); });
ipcMain.handle('shortcut', (_e, next) => {
  const accel = String(next ?? '').trim();
  globalShortcut.unregisterAll();
  if (!accel) {
    config.shortcut = ''; saveConfig(); push();
    return { ok: true };
  }
  let registered = false;
  try { registered = globalShortcut.register(accel, toggle); } catch {}
  if (!registered) {
    if (config.shortcut) { try { globalShortcut.register(config.shortcut, toggle); } catch {} }
    return { error: 'Could not register shortcut (invalid or already in use)' };
  }
  config.shortcut = accel; saveConfig(); push();
  return { ok: true };
});
let macosNotify = null;
let macosNotifyReady = false;
if (process.platform === 'darwin') {
  try { macosNotify = require(path.join(__dirname, '..', 'native', 'macos_notify.node')); } catch {}
}
const notifCallbacks = new Map();
const iconCache = new Map(); // spaceId -> { url, buf }
let notifSeq = 0;

function ensureMacosNotify() {
  if (!macosNotify) return false;
  if (!macosNotifyReady) {
    macosNotifyReady = macosNotify.init((notifId) => {
      const fn = notifCallbacks.get(notifId);
      if (fn) { notifCallbacks.delete(notifId); fn(); }
    });
  }
  return macosNotifyReady;
}

function toPngBuffer(raw) {
  if (!raw || !raw.length) return null;
  const img = nativeImage.createFromBuffer(raw);
  return img.isEmpty() ? raw : img.resize({ width: 128, height: 128 }).toPNG();
}

async function spaceIconBuffer(svc) {
  const url = svc?.customIcon || svc?.icon || '';
  if (!url) return null;
  const cached = iconCache.get(svc.id);
  if (cached && cached.url === url) return cached.buf;

  let buf = null;
  try {
    if (url.startsWith('data:')) {
      const img = nativeImage.createFromDataURL(url);
      if (!img.isEmpty()) {
        buf = img.resize({ width: 128, height: 128 }).toPNG();
      } else {
        const comma = url.indexOf(',');
        if (comma !== -1 && url.slice(0, comma).includes(';base64')) {
          buf = Buffer.from(url.slice(comma + 1), 'base64');
        }
      }
    } else if (/^https?:\/\//i.test(url)) {
      const ses = session.fromPartition(partitionOf(svc.profileId));
      const res = await ses.fetch(url, { signal: AbortSignal.timeout(3000) });
      if (res.ok) {
        buf = toPngBuffer(Buffer.from(await res.arrayBuffer()));
      }
    }
  } catch {}

  if (buf) iconCache.set(svc.id, { url, buf });
  return buf;
}

function activateSpaceFromNotif(spaceId, onClick) {
  if (spaceId) { config.active = spaceId; unread.delete(spaceId); saveConfig(); }
  show(); layoutViews(); push();
  onClick?.();
}

async function notify(title, body, spaceId, onClick, { senderName, subtitle } = {}) {
  if (spaceId && ensureMacosNotify()) {
    const svc = config.services.find((s) => s.id === spaceId);
    const iconData = await spaceIconBuffer(svc);
    const notifId = `corbro-msg-${++notifSeq}`;
    notifCallbacks.set(notifId, () => activateSpaceFromNotif(spaceId, onClick));
    if (notifCallbacks.size > 100) {
      notifCallbacks.delete(notifCallbacks.keys().next().value);
    }
    const ok = macosNotify.send({
      id: notifId,
      senderName: senderName || svc?.name || title,
      subtitle: subtitle ?? '',
      body,
      conversationId: spaceId,
      silent: true,
      iconData,
    });
    if (ok) return;
    notifCallbacks.delete(notifId);
  }
  if (!Notification.isSupported()) return;
  const n = new Notification({ title, body });
  n.on('click', () => activateSpaceFromNotif(spaceId, onClick));
  n.show();
}
ipcMain.on('notify', (e, p = {}) => {
  const id = owner.get(e.sender.id);
  const svc = config.services.find((s) => s.id === id);
  if (!svc) return;
  if (notifState(e.sender, e.senderFrame?.url || e.sender.getURL()).state !== 'granted') return;
  const rawTitle = String(p.title ?? '').slice(0, 200);
  const rawBody = String(p.body ?? '').slice(0, 500);
  const fullTitle = rawTitle ? `${svc.name}: ${rawTitle}` : svc.name;
  notify(fullTitle, rawBody, id,
    () => p.id && e.sender.send('notify-click', p.id),
    { senderName: svc.name, subtitle: rawTitle });
  if (!(shown && config.active === id)) { unread.add(id); push(); }
});
ipcMain.on('test-notification', () => notify('Corbro', 'Notifications are working.', null));
ipcMain.on('open-at-login', (_e, on) => {
  if (!app.isPackaged) return; // the dev binary would register as "Electron"
  app.setLoginItemSettings({ openAtLogin: !!on });
  push();
});
ipcMain.on('quit', () => app.quit());
ipcMain.on('corner', (_e, corner) => {
  if (!['top-left', 'top-right', 'bottom-left', 'bottom-right'].includes(corner)) return;
  config.corner = corner; saveConfig();
  armed = false;
  if (shown && !anim) { shownDisplay = display(); rest = panelBounds(shownDisplay); win.setBounds(rest); progress = 1; }
  layoutViews(); push();
});
ipcMain.on('select', (_e, id) => { wake(id); config.active = id; unread.delete(id); saveConfig(); layoutViews(); push(); presentNext(); });
ipcMain.on('pin', () => { pinned = !pinned; push(); });
ipcMain.on('modal-open', (_e, kind, data) => { if (!['settings', 'form', 'confirm', 'edit'].includes(kind)) return;
  if (kind === 'edit') {
    const s = config.services.find((x) => x.id === data?.id);
    if (!s) return;
    data = { id: s.id, name: s.name, customIcon: s.customIcon ?? '', icon: s.icon ?? '', profileId: s.profileId, adblock: s.adblock === true };
  }
  openModal(kind, data); });
ipcMain.on('modal-close', closeModal);

function resolveProfile(profileId, newName) {
  const existing = config.profiles.find((p) => p.id === profileId);
  if (existing) return existing;
  const name = String(newName ?? '').trim().slice(0, 40);
  if (!name) return null;
  const p = { id: `p${Date.now()}`, name, color: PROFILE_COLORS[config.profiles.length % PROFILE_COLORS.length] };
  config.profiles.push(p);
  return p;
}

const validIcon = (u) => typeof u === 'string' && u.length < 1.5e6 && (/^https:\/\//i.test(u) || /^data:image\//i.test(u));
ipcMain.on('edit-space', (_e, { id, name, customIcon, profileId, newProfileName, adblock } = {}) => {
  const s = config.services.find((x) => x.id === id);
  if (!s) return;
  const profile = resolveProfile(profileId, newProfileName) ?? config.profiles.find((p) => p.id === s.profileId);
  if (String(name ?? '').trim()) s.name = String(name).trim();
  if (validIcon(customIcon)) s.customIcon = customIcon; else delete s.customIcon;
  const blockChanged = (adblock === true) !== (s.adblock === true);
  if (adblock === true) s.adblock = true; else delete s.adblock;
  if (adblock === true) ensureBlocker();
  const moved = profile.id !== s.profileId;
  if (moved) { s.profileId = profile.id; destroyView(s.id); } // a space's tabs live in its profile's session
  saveConfig();
  if (moved) createView(s);
  else if (blockChanged) for (const t of spaces.get(s.id)?.tabs ?? []) t.view.webContents.reloadIgnoringCache();
  layoutViews(); push();
});
ipcMain.on('profile-rename', (_e, { id, name } = {}) => {
  const p = config.profiles.find((x) => x.id === id);
  const n = String(name ?? '').trim().slice(0, 40);
  if (p && n) { p.name = n; saveConfig(); push(); }
});
ipcMain.on('profile-color', (_e, { id, color } = {}) => {
  const p = config.profiles.find((x) => x.id === id);
  if (p && /^#[0-9a-fA-F]{6}$/.test(color)) { p.color = color; saveConfig(); push(); }
});
ipcMain.on('reorder-spaces', (_e, ids) => {
  if (!Array.isArray(ids)) return;
  const byId = new Map(config.services.map((s) => [s.id, s]));
  const next = ids.map((i) => byId.get(i)).filter(Boolean);
  if (next.length !== config.services.length || new Set(ids).size !== ids.length) return;
  config.services = next; saveConfig(); push();
});
ipcMain.handle('profile-delete', async (_e, id) => {
  const p = config.profiles.find((x) => x.id === id);
  if (!p) return { error: 'Profile not found' };
  if (config.services.some((s) => s.profileId === id)) return { error: 'Move or remove its spaces first' };
  const ses = session.fromPartition(partitionOf(id));
  await ses.clearStorageData();
  await ses.clearCache();
  config.profiles = config.profiles.filter((x) => x.id !== id);
  delete config.permissions[id];
  saveConfig(); push();
  return { ok: true };
});
ipcMain.handle('pick-icon', async () => {
  dialogOpen = true;
  try {
    const r = await dialog.showOpenDialog(win, {
      properties: ['openFile'],
      filters: [{ name: 'Images', extensions: ['png', 'jpg', 'jpeg', 'gif', 'webp', 'svg', 'ico'] }],
    });
    if (r.canceled || !r.filePaths[0]) return null;
    const file = r.filePaths[0];
    if (fs.statSync(file).size > 1_000_000) return { error: 'Image is larger than 1 MB' };
    const ext = path.extname(file).slice(1).toLowerCase();
    const mime = { svg: 'svg+xml', jpg: 'jpeg', ico: 'x-icon' }[ext] ?? ext;
    return { dataUrl: `data:image/${mime};base64,${fs.readFileSync(file).toString('base64')}` };
  } finally { dialogOpen = false; }
});
ipcMain.on('space-menu', (_e, id) => {
  const s = config.services.find((x) => x.id === id);
  if (!s) return;
  dialogOpen = true; // a native menu steals the cursor from the panel
  Menu.buildFromTemplate([
    { label: 'Edit…', click: () => openModal('edit', { id: s.id, name: s.name, customIcon: s.customIcon ?? '', icon: s.icon ?? '', profileId: s.profileId, adblock: s.adblock === true }) },
    s.hibernated
      ? { label: 'Wake up', click: () => { wake(id); layoutViews(); push(); } }
      : { label: 'Reload', click: () => activeTab(id)?.view.webContents.reload() },
    ...(s.hibernated ? [] : [{ label: 'Hibernate', click: () => hibernate(id) }]),
    { type: 'separator' },
    { label: 'Remove…', click: () => openModal('confirm', { id: s.id, name: s.name }) },
  ]).popup({ window: win, callback: () => { dialogOpen = false; } });
});
ipcMain.on('add', (_e, { name, url, profileId, newProfileName, adblock } = {}) => {
  url = String(url ?? '').trim();
  name = String(name ?? '').trim();
  if (!url) return;
  if (!/^https?:\/\//i.test(url)) url = `https://${url}`;
  let host;
  try { host = new URL(url).hostname; } catch { return; }
  const profile = resolveProfile(profileId, newProfileName);
  if (!profile) return;
  const svc = { id: `c${Date.now()}`, name: name || host, url, profileId: profile.id, ...(adblock === true ? { adblock: true } : {}) };
  config.services.push(svc);
  config.active = svc.id;
  saveConfig(); createView(svc); layoutViews(); push();
});
ipcMain.on('remove', (_e, id) => {
  config.services = config.services.filter((s) => s.id !== id);
  if (config.active === id) config.active = config.services[0]?.id ?? null;
  destroyView(id); saveConfig(); layoutViews(); push();
});
ipcMain.on('nav', (e, dir) => {
  const wc = e.sender;
  if (dir === 'back' && wc.navigationHistory.canGoBack()) wc.navigationHistory.goBack();
  else if (dir === 'forward' && wc.navigationHistory.canGoForward()) wc.navigationHistory.goForward();
});
ipcMain.on('reload', (_e, id) => activeTab(id)?.view.webContents.reload());
ipcMain.on('tab-select', (_e, id) => {
  const sp = spaces.get(config.active);
  if (sp?.tabs.some((t) => t.id === id)) { sp.active = id; layoutViews(); push(); }
});
ipcMain.on('tab-new', newTab);
ipcMain.on('tab-close', (_e, id) => closeTab(config.active, id));

app.dock?.hide();
app.whenReady().then(async () => {
  app.dock?.hide();
  // castLabs Electron: downloads and registers the Widevine CDM (DRM playback).
  // `components` only exists on that build, so stock Electron simply skips this.
  try { await require('electron').components?.whenReady(); } catch (err) { console.error('widevine', err); }
  app.dock?.hide();
  loadConfig();
  nativeTheme.themeSource = config.appearance;
  createWindow();
  updateTray();
  buildMenu();
  if (config.shortcut) { try { globalShortcut.register(config.shortcut, toggle); } catch {} }
  setInterval(poll, POLL_MS);
});
app.on('window-all-closed', (e) => e.preventDefault());
app.on('before-quit', () => { quitting = true; });
app.on('will-quit', () => globalShortcut.unregisterAll());
