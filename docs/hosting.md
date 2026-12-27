# Hosted Navi

**Status:** being built ([#5](https://github.com/emmajsadams/navi/issues/5)). The hosted development database holds made-up data only. The hosted production database is empty. Navi in daily use still runs on the owner's Mac ([mcp.md](mcp.md)). Real data moves only after the owner says yes.

| Part | Where |
|---|---|
| Web app, and MCP at `/api/mcp` | Vercel, deployed from `main` |
| Database, files and the MCP server itself | Convex, one development and one production database |

You sign in with [the one allowed account](authentication-setup.md). A pull request's preview uses the development database. The production site is <https://navi.emmajsadams.com>. It has no `NAVI_SITE_URL` yet, so it says setup is unavailable.

## Commands

    pnpm navi:hosted deploy dev                   # publish the code in convex/; makes a signing key the first time
    pnpm navi:hosted token dev create laptop      # or pair, web, list, revoke, as in mcp.md
    pnpm navi:hosted backup dev                   # download everything, including files, to this Mac
    pnpm navi:hosted restore dev FILE.zip --replace-everything
    pnpm navi:hosted compare BEFORE.zip AFTER.zip

Use `prod` for production. Merging to `main` publishes the web app but not the database code, so run `deploy` first when both change. `deploy dev` refuses to run in a checkout that has a local database, because the Convex command would disconnect it.

`restore` backs up what is there, replaces everything, downloads it again and checks every row and file. It refuses a backup with missing or damaged files before touching anything. Tokens and calendar links that were revoked before the restore are revoked in the data it sends, so they stay cancelled even if it fails partway or you try several backups in turn. The list is `revoked.json`, next to the backups; keep it with them. Do not revoke anything while a restore is running. The list only knows this database: when moving from another one, make the backup after your last revocation there. A backup also holds which account last signed in as the admin. If you have changed accounts since it was made, sign in to the web app right after restoring it, or the earlier account's connectors work again. A backup holds token hashes, so devices stay signed in after a move and only need the new address.

## Tokens

Each device has its own token, and only its hash is stored. On a public address a stolen token works from anywhere, so give each one as little as it needs. These also work with `pnpm navi:token`:

- `--read-only`: can look but not change anything. The database itself refuses changes, whatever the device calls.
- `--days 30`: stops working after that.

Revoking works from the next request. A token gets about 960 requests a minute, then an answer to try again in a minute. That slows a runaway device down but does not protect the monthly allowance below, so revoke its token.

## Limits

- **Convex Free** allows 1,000,000 calls a month and then stops, without a bill. A hosted page checks for changes every 15 seconds instead of 3, because each check is 3 calls. Anyone can send junk requests that use this up; that would stop Navi until the next month, but would not reveal anything.
- **Vercel** refuses requests over 4.5 MB, so larger files go from the browser straight to Convex. The page may send only to its own database's address.
- **Logs** hold the kind of error and a request id, not what was being saved. Convex shows its own errors to people who can open its dashboard, and those can quote a value. A calendar link is itself the secret, so it shows up in both hosts' request logs.

## Not done yet

- The production database and site have no [account sign-in](authentication-setup.md) settings yet.
- Claude Code has connected to the development database. Claude on a phone and ChatGPT have not been tried.
- Nightly backups of the hosted database.
