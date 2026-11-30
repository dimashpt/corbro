<p align="center">
  <img src="assets/logo/corbro-horizontal.svg" alt="Corbro" height="72">
</p>

<p align="center">
  A hot-corner browser panel for macOS. Push your cursor into a screen corner and your web apps slide out.
</p>

---

**Corbro** is short for **cor**ner **bro**. It is a small macOS app that keeps your web apps (chat, mail, docs, music, anything with a URL) one gesture away. Move the cursor into a corner of the screen and a panel slides in diagonally from that corner. Move away and it slides back out.

## Features

- **Hot corner panel.** Slides in from any of the four corners, on whichever display the cursor is on. Resizable; the size is remembered.
- **Profiles, spaces and tabs.** A *profile* owns the browser session (cookies, logins, storage). A *space* is a web app that uses one profile. A space can hold several *tabs*. Spaces that share a profile share logins, so you sign in once.
- **Native notifications.** Web notifications become macOS notifications. Clicking one opens the right space. Unread spaces show a dot.
- **Pin or auto-hide.** Pin the panel to keep it open, or let it hide when the cursor leaves.
- **Trackpad gestures.** Two-finger and three-finger swipe for back and forward, plus `Cmd+[` and `Cmd+]`.
- **Per-space zoom**, custom space icons (URL or file), drag-and-drop file uploads, light/dark/system appearance, optional menu bar icon, open at login.
- **Ad blocking per space.** Tick *Block ads and trackers* when adding or editing a space. Corbro applies community filter lists (network blocking, cosmetic filters and scriptlets, via [Ghostery's adblocker](https://github.com/ghostery/adblocker)) to that space only. Lists are downloaded on first use and cached.
- **Drag to reorder** spaces; **change profile colors** in Settings.

## Install

1. Download `Corbro-<version>-arm64.dmg` from the [latest release](https://github.com/dimashpt/corbro/releases/latest).
2. Open the disk image and drag **Corbro** onto the **Applications** shortcut.
3. The app is not notarized (there is no paid Apple Developer account behind it). On first launch macOS will refuse to open it. Do one of these:
   - Right-click `Corbro.app`, choose **Open**, then **Open** again; or
   - run `xattr -dr com.apple.quarantine /Applications/Corbro.app` in Terminal.

Then move the cursor into the bottom-right corner (the default) to open the panel.

## Requirements

| | |
|---|---|
| **Run** | macOS 13 Ventura or later, Apple Silicon (arm64). Intel Macs need a build from source. |
| **Develop** | macOS, Node.js 20+ (22 or newer recommended), npm, `rsvg-convert` (`brew install librsvg`) and `iconutil` (ships with macOS) for icon generation. |

## Quick start

1. Open the panel and click **+** to add a space.
2. Enter a name and URL, then choose a profile or create one (the first one defaults to "Personal").
3. Add a second space on the same profile and it is already signed in.

Right-click a space for **Edit**, **Reload** and **Remove**. Use **Settings** (the sliders icon) for appearance, sidebar width, corner, menu bar icon, open at login and profile management.

## Profiles

- Deleting a profile erases its cookies and storage. It is blocked while spaces still use it.
- Changing a space's profile in **Edit Space** reloads it in the new session and closes its extra tabs.
- Removing a space keeps its profile and logins.

## Permissions and screen sharing

- **Prompts.** When a site asks for notifications, camera, microphone, location or clipboard read access, Corbro shows an Allow/Block prompt over the space. The answer is remembered per profile and site, and can be reset under **Settings > Site permissions**. Dismissing the prompt (Esc or the close button) denies the request once without remembering it.
- **Quiet defaults.** Harmless permissions (fullscreen, clipboard write, pointer lock, DRM) are granted silently. Everything else is denied.
- **Screen sharing.** `getDisplayMedia` (video calls, remote support, and so on) opens a picker with your screens and windows. The first time, macOS asks for Screen Recording access: allow Corbro in **System Settings > Privacy & Security > Screen & System Audio Recording**, then restart Corbro. The same applies to camera and microphone access.

## Keyboard shortcuts

| Shortcut | Action |
|---|---|
| `Cmd+T` / `Cmd+W` | New tab / close tab (hides the panel on the home tab) |
| `Cmd+Shift+]` / `Cmd+Shift+[` | Next / previous tab |
| `Cmd+[` / `Cmd+]` | Back / forward |
| `Cmd+R` | Reload tab |
| `Cmd+=` / `Cmd+-` / `Cmd+0` | Zoom the space (the sidebar is unaffected) |

## Development

```bash
git clone https://github.com/dimashpt/corbro.git
cd corbro
npm install
npm start            # run from source (notifications need the built app, see below)
npm run build:app    # build dist/Corbro.app
npm run app          # build and launch
npm run package      # build and produce dist/Corbro-<version>-arm64.dmg
```

macOS only shows an app in **System Settings > Notifications** when it has its own bundle id and signature. Use `npm run app` when working on anything notification related. Run the built app with `open -n dist/Corbro.app`. Errors are appended to `~/Library/Application Support/corbro/error.log`.

### Project layout

```
src/main.js            main process: window, slide animation, corner polling, spaces, tabs, IPC
src/shell.html         sidebar, tab strip, empty state
src/modal.html         overlay for Settings, Add/Edit/Remove Space
src/preload.js         contextBridge API (window.corbro) for shell and modal
src/service-preload.js runs inside every web app: notifications, gestures, compatibility patches
scripts/build-app.sh   builds a signed Corbro.app from the Electron binary
scripts/make-dmg.sh    packs the app into a .dmg with an Applications shortcut
assets/                app icon, menu bar icon, logo kit (see assets/logo/GUIDELINES.md)
```

### How it works

One frameless always-on-top window holds several `WebContentsView`s: the shell, one view per tab, and a transparent modal view that is always on top. The slide animation moves a virtual rectangle from the corner and clips it to the display, because macOS clamps windows that sit off screen. Each profile uses its own Electron session partition (`persist:profile-<id>`).

## Known limitations

- **DRM.** Corbro runs on [castLabs' Electron](https://github.com/castlabs/electron-releases), which includes Widevine, so streaming and other DRM-protected sites can play. The Widevine module is downloaded on first launch (internet needed). Sites that require hardware-backed or VMP-verified playback are not supported.
- **Passkeys and Touch ID sign-in do not work.** They need an Apple-signed app identity. Sites fall back to a password or another method.
- **Sign-in with large identity providers** works because Corbro presents Chrome-like client hints; this can break if a provider changes its checks.
- **Not notarized.** See [Install](#install).
- Intel builds are not published.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
