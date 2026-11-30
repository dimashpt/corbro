// Runs inside every space. Replaces the page's Notification API so notifications
// become native macOS ones owned by corbro, and clicks come back to the page.
const { ipcRenderer, webFrame } = require('electron');

// Page -> preload over DOM events (no globals exposed on window for pages to detect).
window.addEventListener('corbro-notify', (ev) => {
  const p = ev.detail || {};
  ipcRenderer.send('notify', { id: Number(p.id) || 0, title: String(p.title ?? ''), body: String(p.body ?? ''), tag: String(p.tag ?? '') });
});
// Notification permission is decided by the main process (prompt + stored per profile and origin).
let initialPermission = 'default';
try { initialPermission = ipcRenderer.sendSync('notif-state'); } catch {}
const safeState = (s) => (s === 'granted' || s === 'denied' ? s : 'default');
window.addEventListener('corbro-perm-req', (ev) => {
  const id = Number(ev.detail) || 0;
  ipcRenderer.invoke('notif-request').then((state) => {
    webFrame.executeJavaScript(`window.dispatchEvent(new CustomEvent('corbro-perm-res', { detail: { id: ${id}, state: '${safeState(state)}' } }))`).catch(() => {});
  }).catch(() => {});
});
ipcRenderer.on('notify-click', (_e, id) => {
  // Two-finger horizontal swipe = back/forward, like Safari/Chrome on a trackpad. Skipped when
// the element under the cursor can scroll sideways itself.
let swipeX = 0, swipeTimer = 0, swipeLock = 0;
const scrollsX = (el) => {
  for (; el && el !== document.documentElement; el = el.parentElement) {
    const o = getComputedStyle(el).overflowX;
    if ((o === 'auto' || o === 'scroll') && el.scrollWidth > el.clientWidth) return true;
  }
  return false;
};
window.addEventListener('wheel', (e) => {
  if (e.ctrlKey || Math.abs(e.deltaX) <= Math.abs(e.deltaY) || scrollsX(e.target)) { swipeX = 0; return; }
  clearTimeout(swipeTimer);
  swipeTimer = setTimeout(() => { swipeX = 0; }, 200);
  swipeX += e.deltaX;
  if (Math.abs(swipeX) > 120 && Date.now() > swipeLock) {
    swipeLock = Date.now() + 900;
    ipcRenderer.send('nav', swipeX < 0 ? 'back' : 'forward');
    swipeX = 0;
  }
}, { passive: true });

webFrame.executeJavaScript(`window.dispatchEvent(new CustomEvent('corbro-click', { detail: ${Number(id)} }))`);
});

webFrame.executeJavaScript(`(() => {
  const send = (p) => window.dispatchEvent(new CustomEvent('corbro-notify', { detail: p }));
  try { delete window.XSLTProcessor; } catch (e) {} // removed in current Chrome
  let seq = 0;
  let permission = '${safeState(initialPermission)}'; // decided by the app; the user is asked on request
  const pendingPerm = new Map();
  let permSeq = 0;
  const live = new Map();
  const clean = (v, n) => String(v ?? '').slice(0, n);
  class CorbroNotification extends EventTarget {
    constructor(title, opts = {}) {
      super();
      this.title = clean(title, 200);
      this.body = clean(opts.body, 500);
      this.tag = clean(opts.tag, 100);
      this.onclick = null;
      this.onshow = null;
      this.onclose = null;
      this.onerror = null;
      this._id = ++seq;
      live.set(this._id, this);
      send({ id: this._id, title: this.title, body: this.body, tag: this.tag });
      queueMicrotask(() => { const e = new Event('show'); this.dispatchEvent(e); this.onshow && this.onshow(e); });
    }
    close() { live.delete(this._id); }
    static get permission() { return permission; }
    static requestPermission(cb) {
      return new Promise((resolve) => {
        const id = ++permSeq;
        pendingPerm.set(id, (s) => { permission = s; cb && cb(s); resolve(s); });
        window.dispatchEvent(new CustomEvent('corbro-perm-req', { detail: id }));
      });
    }
  }
  window.addEventListener('corbro-perm-res', (ev) => {
    const d = ev.detail || {};
    const f = pendingPerm.get(d.id);
    if (f) { pendingPerm.delete(d.id); f(d.state); }
  });
  window.addEventListener('corbro-click', (ev) => {
    const id = ev.detail;
    const n = live.get(id);
    if (!n) return;
    const e = new Event('click');
    n.dispatchEvent(e);
    n.onclick && n.onclick(e);
    window.focus();
  });
  Object.defineProperty(window, 'Notification', { value: CorbroNotification, writable: true, configurable: true });
  // Report the same client-hint brands as Chrome. Stock Electron omits "Google Chrome",
  // which is one of the signals sign-in pages use to refuse embedded browsers.
  const full = (navigator.userAgent.split('Chrome/')[1] || '').split(' ')[0];
  const major = full.split('.')[0];
  if (major && window.NavigatorUAData) {
    const brands = [{ brand: 'Chromium', version: major }, { brand: 'Google Chrome', version: major }, { brand: 'Not;A=Brand', version: '99' }];
    const fullList = [{ brand: 'Chromium', version: full }, { brand: 'Google Chrome', version: full }, { brand: 'Not;A=Brand', version: '99.0.0.0' }];
    const proto = NavigatorUAData.prototype;
    Object.defineProperty(proto, 'brands', { get: () => brands.map((b) => ({ ...b })), configurable: true });
    const origHigh = proto.getHighEntropyValues;
    proto.getHighEntropyValues = function (hints) {
      return origHigh.call(this, hints).then((v) => ({ ...v, brands: brands.map((b) => ({ ...b })), fullVersionList: fullList.map((b) => ({ ...b })) }));
    };
    proto.toJSON = function () { return { brands: brands.map((b) => ({ ...b })), mobile: this.mobile, platform: this.platform }; };
  }

  // Stock Electron leaves window.chrome empty; Chrome has app, csi and loadTimes. Sign-in
  // bot checks look at them. Values are plausible stand-ins, not real timings.
  if (window.chrome) {
    const c = window.chrome;
    const t0 = performance.timeOrigin / 1000;
    if (!c.app) c.app = { isInstalled: false, InstallState: { DISABLED: 'disabled', INSTALLED: 'installed', NOT_INSTALLED: 'not_installed' }, RunningState: { CANNOT_RUN: 'cannot_run', READY_TO_RUN: 'ready_to_run', RUNNING: 'running' }, getDetails() { return null; }, getIsInstalled() { return false; }, installState(cb) { cb && cb('not_installed'); }, runningState() { return 'cannot_run'; } };
    if (!c.csi) c.csi = () => ({ onloadT: Math.round(t0 * 1000 + performance.now()), startE: Math.round(t0 * 1000), pageT: performance.now(), tran: 15 });
    if (!c.loadTimes) c.loadTimes = () => ({ requestTime: t0, startLoadTime: t0, commitLoadTime: t0 + 0.05, finishDocumentLoadTime: t0 + 0.2, finishLoadTime: t0 + 0.3, firstPaintTime: t0 + 0.25, firstPaintAfterLoadTime: 0, navigationType: 'Other', wasFetchedViaSpdy: true, wasNpnNegotiated: true, npnNegotiatedProtocol: 'h2', wasAlternateProtocolAvailable: false, connectionInfo: 'h2' });
  }
  // permissions.query for notifications must agree with Notification.permission.
  if (navigator.permissions && navigator.permissions.query) {
    const origQuery = navigator.permissions.query.bind(navigator.permissions);
    navigator.permissions.query = (desc) => origQuery(desc).then((res) => (
      desc && desc.name === 'notifications'
        ? new Proxy(res, {
            get: (t, k) => {
              if (k === 'state') return permission === 'granted' ? 'granted' : permission === 'denied' ? 'denied' : 'prompt';
              const v = Reflect.get(t, k, t);
              return typeof v === 'function' ? v.bind(t) : v;
            },
            set: (t, k, v) => Reflect.set(t, k, v, t),
          })
        : res
    ));
  }

  // Passkeys cannot work here (no Apple-signed app identity), and Electron shows no sheet,
  // so sites would wait forever. Fail at once so they fall back to "try another way".
  const denied = () => Promise.reject(new DOMException('The operation either timed out or was not allowed.', 'NotAllowedError'));
  if (window.CredentialsContainer) {
    for (const name of ['get', 'create']) {
      const orig = CredentialsContainer.prototype[name];
      CredentialsContainer.prototype[name] = function (opts) {
        return opts && opts.publicKey ? denied() : orig.apply(this, arguments);
      };
    }
  }
  if (window.PublicKeyCredential) {
    PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable = () => Promise.resolve(false);
    PublicKeyCredential.isConditionalMediationAvailable = () => Promise.resolve(false);
  }
  // Chrome grants persistent storage to sites it trusts; Electron denies it, and some web apps
  // treat the denial as fatal ("Unexpected error occurred").
  if (navigator.storage) {
    navigator.storage.persist = () => Promise.resolve(true);
    navigator.storage.persisted = () => Promise.resolve(true);
  }
  if (window.ServiceWorkerRegistration) {
    ServiceWorkerRegistration.prototype.showNotification = function (title, opts = {}) {
      send({ id: 0, title: clean(title, 200), body: clean(opts.body, 500), tag: clean(opts.tag, 100) });
      return Promise.resolve();
    };
  }
})()`).catch(() => {});
