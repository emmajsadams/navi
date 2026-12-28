# Navi

A cozy sci-fi home for one person's tasks, notes and calendar, which all of their AI assistants can use too.

- **Apps** for the web, iPhone, Apple Watch and Mac, with reminders on the Apple ones
- **AI clients** such as Claude Code and Codex read and change the same data over MCP, and can hand work to each other
- **Runs on your own Mac**, reached from your other devices over Tailscale. A [hosted version](docs/hosting.md) at [navi.emmajsadams.com](https://navi.emmajsadams.com) is being built.

The web app is Next.js, the database and MCP server are Convex, and the Apple apps are SwiftUI.

## Run it

Use macOS, Node.js 22.13+ and pnpm 9.15.0.

```sh
pnpm install --frozen-lockfile
pnpm navi:setup     # creates the local database
pnpm navi:install   # builds the web app; runs both from login, with nightly backups
pnpm navi:share     # optional: reach it from your other devices over Tailscale
pnpm navi:token web laptop   # prints a link that signs a browser in
```

- Web app and Apple Calendar feed: [docs/web.md](docs/web.md)
- Claude Code, Codex and other AI clients over MCP: [docs/mcp.md](docs/mcp.md), tested by [`pnpm evals`](docs/evals.md)
- iPhone app: [docs/ios.md](docs/ios.md)
- Apple Watch app: [docs/watch.md](docs/watch.md)
- Mac app: [docs/mac.md](docs/mac.md)
- Hosted version, and signing in to it: [docs/hosting.md](docs/hosting.md), [docs/authentication-setup.md](docs/authentication-setup.md)
- How it should look: [docs/design.md](docs/design.md)

This was called Luma until December 2026. To move a checkout set up before then, run `pnpm navi:from-luma`, move the folder if you want to, then run `pnpm navi:install`. It makes a backup first and keeps your data, backups and signed-in devices. AI clients that start the MCP server from this folder must be [added again](docs/mcp.md) and restarted.

## Quality checks

```sh
pnpm lint
pnpm typecheck
pnpm test
pnpm exec playwright install chromium
NAVI_PORT=3310 pnpm navi:setup   # a throwaway database for browser tests; use a checkout you don't run Navi from
pnpm build
pnpm test:e2e
```

Playwright starts two production servers: port 3100 without a backend, and port 3101 against the throwaway one. Projects cover desktop Chromium and mobile Chromium with the iPhone 13 viewport and touch profile (not Safari). Each test signs in as its own new owner. Reports and screenshots go to the ignored `playwright-report/` and `test-results/` directories.

CI runs all of this on every pull request. The iPhone, Watch and Mac apps are tested on a Mac with `scripts/apple-tests.sh` instead, because GitHub has too few Mac machines ([docs/ios.md](docs/ios.md#tests)).

## Dependencies and security

GitHub scans the code, its packages and every push for problems. Dependabot opens upgrades, and minor package upgrades merge themselves once the tests pass. See [docs/dependencies.md](docs/dependencies.md).

## Install metadata

`/manifest.webmanifest` declares standalone display, scope, theme colors, 192/512 PNG icons, and a maskable icon. An Apple touch icon is included. Regenerate icons with `node scripts/generate-icons.mjs`.

On HTTPS (or localhost), use your browser’s Install app/Add to Home Screen action if supported. Native install UI varies by browser and has not been automated. Navi does **not** provide a service worker or offline caching, and makes no offline-availability promise.

## Toolchain notes

TypeScript 5.9 and ESLint 9 are pinned to the compatibility ranges of Next.js’s lint plugins. ESLint 9 currently emits an upstream end-of-support notice during installation; updating to ESLint 10 requires compatible upstream plugins. The lockfile records exact dependency resolution.
