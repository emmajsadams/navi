# Authentication

Navi has one owner. Every way in ends as an identity Navi signs with its own key. Convex verifies it, and every query and mutation takes the owner from it, never from the request.

- **Account:** the hosted web app, and MCP clients such as Claude and ChatGPT. Described below.
- **Device token** from `pnpm navi:token`, checked by hash on every request. See [mcp.md](mcp.md) and [web.md](web.md).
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

The service can be any that supports OpenID Connect; Navi uses Clerk. None of its code runs in Navi's pages, and Navi holds no secret for it. After a sign-in the browser gets Navi's own session, a cookie that page scripts cannot read, for 90 days. **Sign out** ends that session in the database.

Changing `NAVI_ADMIN_EMAIL` ends the old account's sessions and connectors from their next request. Device tokens keep working; revoke those separately.

## Connectors

Add `https://<database>.convex.site/mcp`, or `/api/mcp` on the web app, in Claude or ChatGPT. The client finds the sign-in service by itself and asks you to sign in. Its token must be made for that exact address, and the account must have signed in to the web app once before. A connector has full access.

## Setting up Clerk

1. Create an OAuth application: public, PKCE required, scopes `openid email`, consent screen off. Its redirect address is `https://<web app>/api/session/callback`. Its client id is `NAVI_SIGN_IN_CLIENT`.
2. In a folder outside this repository, run `npx clerk agents mcp configure https://<database>.convex.site/mcp`. It registers the address and lets clients such as Claude introduce themselves.
3. Set the variables above, then publish the database code and redeploy the web app.

A Clerk production instance needs a domain you own.
