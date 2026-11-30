# Contributing to Corbro

Thanks for helping. Corbro is a small macOS Electron app, so the process is light.

## Before you start

- Open an issue for anything bigger than a small fix, so we can agree on the approach first.
- Corbro targets **macOS only**. Changes that add other platforms are out of scope.
- Check the [known limitations](README.md#known-limitations) first; passkeys, for example, cannot be fixed without an Apple developer identity.

## Set up

Requirements: macOS 13+, Node.js 20+, npm, `rsvg-convert` (`brew install librsvg`).

```bash
git clone https://github.com/<you>/corbro.git
cd corbro
npm install
npm run app     # build dist/Corbro.app and launch it
```

Stop a running instance with `pkill -f Corbro.app` before relaunching. Check `~/Library/Application Support/corbro/error.log` if the app disappears. Config lives in `~/Library/Application Support/corbro/config.json`.

## Making changes

1. Fork the repo and create a branch from `main` (`feat/...`, `fix/...`).
2. Keep changes focused; one concern per pull request.
3. Run `node --check src/*.js` and try the change in the built app. There is no automated test suite yet, so describe in the PR how you verified it. For UI changes, include a screenshot or short recording.
4. Follow the existing style: plain JavaScript, 2-space indent, single quotes, no build step, no UI framework. Comments explain *why*, not *what*.
5. Do not use emoji in the UI or in icons. Icons are inline SVG.

### Things that are easy to break

- **Window layering.** The window level must stay below the macOS drag-image level, or file drags become invisible.
- **Slide animation.** Children keep their full size and are offset; only user drags update the resting rectangle.
- **`service-preload.js`.** It injects code into pages as a template string; avoid regex backslash escapes in it, since a syntax error silently disables every patch. Patches that wrap browser objects must keep them valid (for example, wrap `PermissionStatus` with a `Proxy`, never `Object.create`).
- **Privacy.** Pages must not be able to detect Corbro through new globals.

## Commit messages

Use [Conventional Commits](https://www.conventionalcommits.org/): `feat:`, `fix:`, `docs:`, `refactor:`, `chore:`.

## Pull requests

- Describe what changed, why, and how you tested it.
- Keep the diff free of unrelated formatting changes.
- Be ready to rebase onto `main`.

## Releasing (maintainers)

1. Bump `version` in `package.json` and commit.
2. `npm run package` produces `dist/Corbro-<version>-arm64.dmg`.
3. Tag and publish:
   ```bash
   git tag v<version> && git push origin v<version>
   gh release create v<version> dist/Corbro-<version>-arm64.dmg --generate-notes
   ```

## Reporting bugs

Open an issue with your macOS version, what you did, what you expected and what happened. Attach relevant lines from `error.log`. Do not paste cookies, tokens or `config.json` contents you consider private.

## License

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
