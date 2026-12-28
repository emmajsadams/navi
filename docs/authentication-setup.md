# Authentication

Navi has one owner. Every way in ends as an identity Navi signs with its own key. Convex verifies it, and every query and mutation takes the owner from it, never from the request.

- **Account:** the hosted web app, the iPhone app, and MCP clients such as Claude and ChatGPT. Described below.
- **Device token** from Settings or `pnpm navi:token`, checked by hash on every request. See [mcp.md](mcp.md) and [web.md](web.md).
- **Local MCP (stdio):** signs short-lived tokens with `.navi/signing-key.pem`. See [mcp.md](mcp.md).
- **Calendar feed:** its own read-only secret link. See [web.md](web.md).

## Signing in with an account

One account is allowed: the one whose confirmed email address is `NAVI_ADMIN_EMAIL`. Anyone else can make an account with the sign-in service, but Navi refuses it. If any setting below is missing, nobody gets in this way. Local installs leave them unset.

| Setting | Convex | Vercel | Value |
|---|---|---|---|
| `NAVI_ADMIN_EMAIL` | yes | no | the allowed email address; never put it in the repository |
| `NAVI_SIGN_IN_ISSUER` | yes | yes | address of the sign-in service |
| `NAVI_SIGN_IN_CLIENT` | yes | yes | public id of Navi's application there |
| `NAVI_WEB_ORIGIN` | yes | no | address of the web app |
| `NAVI_BLOCKED_CONNECTORS` | optional | no | connectors to refuse |

Navi uses Clerk. Another OpenID Connect service would work if its address has no path, its keys are at `/.well-known/jwks.json`, and its other addresses are on the same host. None of its code runs in Navi's pages, and Navi holds no secret for it. After a sign-in the browser gets Navi's own session, a cookie that page scripts cannot read, for 90 days. **Sign out** ends that session in the database and signs the browser out of the service, however it got into Navi, so the next person there is asked who they are. If either part fails, the sign-in page says so. If Navi's part failed, `pnpm navi:hosted token prod revoke web` ends every browser session.

Only the account that signed in last counts as the admin. Signing in with a second account that has the same address ends the first one's sessions and connectors.

- **Changing `NAVI_ADMIN_EMAIL`** stops the old account's sessions and connectors from their next request. Sign in as the new admin straight away: until then, changing the setting back would let unused ones work again.
- **Changing the email address of an account in Clerk** is noticed only when that account next signs in. To shut it out at once, change `NAVI_ADMIN_EMAIL` too.
- **Tokens made in Settings** belong to the account that made them and stop with its sessions. Signing out does not stop them.
- **Tokens made with the command** are separate and keep working through all of this. Revoke them yourself.

Only a browser signed in with the account can see, make or revoke tokens in Settings. A device token cannot, even in a browser, so a stolen one cannot make more.

## The iPhone and Mac apps

The apps use the website's sign-in, so Clerk needs no extra setup and the apps contain none of its code.

1. The app makes a random proof and a random `state`, keeps both, and opens `/api/session/start?app=<SHA-256 of the proof>&state=<state>` in Apple's sign-in sheet. On an iPhone the sheet is private: it doesn't know who is signed in to Safari, and forgets everything when it closes. On a Mac it is the default browser, which does the same only if it has private windows for this. Either way the sign-in service asks who it is.
2. The website sends the sheet to the sign-in service, which always asks who it is. A short-lived cookie marks that this sheet came this way.
3. `/api/session/callback` hands the one-time code to the app as `navi://signed-in?code=…&state=…`. It never puts a token in an address. Without the cookie it refuses, so another app can't go to the sign-in service directly and skip being asked.
4. The app checks the `state`, then sends the code and its proof to `POST /api/session/app`. The sign-in service refuses the code without the proof. The database checks the account as it does for a browser and gives the app its own token.

The session is named `iphone` or `mac`. Each use moves its end to 90 days later; a browser's session ends on the day it was given, because a browser may be shared. **Sign out** calls `DELETE /api/session/app`. If that fails, the app forgets the token anyway and says the session is still open. `pnpm navi:hosted token prod revoke iphone` or `… revoke mac` ends it.

## Connectors

Add `https://<database>.convex.site/mcp`, or `/api/mcp` on the web app, in Claude or ChatGPT. The client finds the sign-in service by itself and asks you to sign in. Its token must be made for that exact address, and the account must have signed in to the web app once before. A connector has full access.

To stop one connector at once, add its host, such as `claude.ai`, to `NAVI_BLOCKED_CONNECTORS` in Convex (separate several with commas). The host is the name shown in the change history. Clerk cannot do this: it has no way to take back an access token, which lasts up to a day. To stop all of them at once, remove `NAVI_SIGN_IN_ISSUER` from Convex; browsers that are signed in stay signed in. They work again if you put it back, so block the ones you no longer want first.

## Setting up Clerk

1. Create an OAuth application: public, PKCE required, scopes `openid email`, consent screen off. Its redirect address is `https://<web app>/api/session/callback`. Its client id is `NAVI_SIGN_IN_CLIENT`.
2. In a folder outside this repository, run `npx clerk agents mcp configure https://<database>.convex.site/mcp`. It registers the address and lets clients such as Claude introduce themselves.
3. Turn on sign-out: `npx clerk api /instance/oauth_application_settings -X PATCH -d '{"oidc_sign_out_enabled": true}'`. Without it, **Sign out** warns that the browser may still remember the account.
4. Set the variables above, then publish the database code and redeploy the web app.

A Clerk production instance needs a domain you own.
