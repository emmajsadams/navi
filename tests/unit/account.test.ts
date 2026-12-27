import { convexTest } from "convex-test";
import { afterEach, beforeAll, beforeEach, expect, test, vi } from "vitest";
import { POST as mcpRoute } from "../../app/api/mcp/route";
import { GET as callback } from "../../app/api/session/callback/route";
import { GET as start } from "../../app/api/session/start/route";
import { GET as metadata } from "../../app/.well-known/oauth-protected-resource/api/mcp/route";
import { internal } from "../../convex/_generated/api";
import schema from "../../convex/schema";
import { sha256 } from "../../lib/token";
import { fakeIssuer } from "../support/issuer";

// Next.js keeps the cookies of the current request to itself.
const sent = vi.hoisted(() => ({ cookie: "" }));
vi.mock("next/headers", () => ({ cookies: async () => ({ get: (name: string) => { const found = sent.cookie.split("; ").find((c) => c.startsWith(`${name}=`)); return found && { name, value: decodeURIComponent(found.slice(name.length + 1)) }; } }) }));
const modules = import.meta.glob("../../convex/**/*.ts");
const ISSUER = "https://accounts.test";
let db: ReturnType<typeof convexTest>, idp: Awaited<ReturnType<typeof fakeIssuer>>;
beforeAll(async () => { idp = await fakeIssuer(ISSUER); });
beforeEach(() => {
  db = convexTest(schema, modules);
  for (const [name, value] of Object.entries({ NAVI_ADMIN_EMAIL: "Owner@Example.com ", NAVI_SIGN_IN_ISSUER: ISSUER, NAVI_SIGN_IN_CLIENT: "navi-client", CONVEX_SITE_URL: "https://db.test", NAVI_WEB_ORIGIN: "https://navi.test", NAVI_SITE_URL: "https://db.test" })) vi.stubEnv(name, value);
  vi.stubGlobal("fetch", vi.fn(async (url: string | URL | Request) => {
    if (String(url) === `${ISSUER}/.well-known/openid-configuration`) return Response.json(idp.discovery);
    if (String(url) === `${ISSUER}/.well-known/jwks.json`) return Response.json(idp.jwks);
    throw new Error(`Unexpected request to ${String(url)}`);
  }));
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllEnvs(); vi.unstubAllGlobals(); });
const signIn = (idToken: string, timeZone = "Europe/Paris") => db.fetch("/session", { method: "POST", body: JSON.stringify({ idToken, timeZone }) });
const list = (token: string) => db.fetch("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "application/json, text/event-stream" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }) });
const check = async (token: string) => db.mutation(internal.tokens.authenticate, { hash: await sha256(token) });

test("the admin's account gets this browser a session as the owner, for 90 days", async () => {
  vi.useFakeTimers({ now: Date.now(), toFake: ["Date"] });
  const answer = await signIn(await idp.idToken());
  expect(answer.status).toBe(200);
  const { token } = await answer.json();
  expect(await check(token)).toMatchObject({ subject: "me", name: "web", timeZone: "Europe/Paris", readOnly: false });
  vi.setSystemTime(Date.now() + 90 * 86_400_000 + 1);
  expect(await check(token)).toBeNull();
});
test("nobody else gets in, and nothing is stored for them", async () => {
  const refused: [string, string, number][] = [
    ["another email", await idp.idToken({ email: "someone@example.com" }), 403], ["an unverified email", await idp.idToken({ email_verified: false }), 403],
    ["a verified claim that is only text", await idp.idToken({ email_verified: "true" }), 403], ["no email", await idp.idToken({ email: undefined }), 403],
    ["an address that only looks the same", await idp.idToken({ email: "o\u200bwner@example.com" }), 403], ["an address with a space", await idp.idToken({ email: "owner@example.com " }), 403],
    ["another app's token", await idp.idToken({ aud: "other" }), 401], ["another issuer", await idp.idToken({ iss: "https://evil.test" }), 401],
    ["an expired token", await idp.idToken({}, { expires: "-5m" }), 401], ["a forged token", await idp.idToken({}, { forged: true }), 401],
    ["a connector's token", await idp.idToken({}, { typ: "at+jwt" }), 401], ["nonsense", "a.b.c", 401],
  ];
  for (const [name, token, status] of refused) expect((await signIn(token)).status, name).toBe(status);
  expect(await db.run(async (ctx) => [...(await ctx.db.query("accessTokens").collect()), ...(await ctx.db.query("accounts").collect())])).toEqual([]);
});
test("a letter that only lower-cases to the admin's is another address", async () => {
  vi.stubEnv("NAVI_ADMIN_EMAIL", "kim@example.com");
  expect((await signIn(await idp.idToken({ email: "\u212Aim@example.com" }))).status).toBe(403);
  expect((await signIn(await idp.idToken({ email: "Kim@example.com" }))).status).toBe(200);
});
test("without an admin or an account service, nobody can sign in with an account", async () => {
  const good = await idp.idToken();
  for (const name of ["NAVI_ADMIN_EMAIL", "NAVI_SIGN_IN_ISSUER", "NAVI_SIGN_IN_CLIENT"]) for (const value of ["", "  ", undefined]) {
    const before = process.env[name]; vi.stubEnv(name, value);
    expect((await signIn(good)).status, `${name}=${value}`).toBe(503);
    vi.stubEnv(name, before);
  }
  vi.stubEnv("NAVI_ADMIN_EMAIL", "");
  expect((await signIn(await idp.idToken({ email: "" }))).status).toBe(503);
});
test("changing the admin ends the old admin's sessions and connectors, but not device tokens", async () => {
  const { token } = await (await signIn(await idp.idToken())).json(), device = `navi_${"a".repeat(43)}`, connector = await idp.accessToken();
  await db.mutation(internal.tokens.create, { hash: await sha256(device), subject: "me", name: "phone", timeZone: "UTC" });
  expect((await list(connector)).status).toBe(200);
  vi.stubEnv("NAVI_ADMIN_EMAIL", "new@example.com");
  expect(await check(token)).toBeNull();
  expect((await list(connector)).status).toBe(403);
  expect(await check(device)).toMatchObject({ subject: "me" });
});
test("changing the admin and back does not bring old sessions or connectors to life", async () => {
  const { token } = await (await signIn(await idp.idToken())).json(), connector = await idp.accessToken();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "new@example.com");
  await signIn(await idp.idToken({ sub: "user_2", email: "new@example.com" }));
  vi.stubEnv("NAVI_ADMIN_EMAIL", "owner@example.com");
  expect(await check(token)).toBeNull();
  expect((await list(connector)).status).toBe(403);
});
test("an old session or connector tried while the admin is someone else is ended for good", async () => {
  const { token } = await (await signIn(await idp.idToken())).json(), connector = await idp.accessToken();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "new@example.com");
  expect(await check(token)).toBeNull(); expect((await list(connector)).status).toBe(403);
  vi.stubEnv("NAVI_ADMIN_EMAIL", "owner@example.com");
  expect(await check(token)).toBeNull(); expect((await list(connector)).status).toBe(403);
});
test("a session tried on its own while the admin is someone else is ended for good", async () => {
  const { token } = await (await signIn(await idp.idToken())).json();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "new@example.com");
  expect(await check(token)).toBeNull();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "owner@example.com");
  expect(await check(token)).toBeNull();
});
test("only the account that signed in last can be the admin", async () => {
  const first = await (await signIn(await idp.idToken())).json(), again = await (await signIn(await idp.idToken())).json();
  for (const { token } of [first, again]) expect(await check(token)).toMatchObject({ subject: "me" });
  const other = await (await signIn(await idp.idToken({ sub: "user_2" }))).json();
  for (const { token } of [first, again]) expect(await check(token)).toBeNull();
  expect(await check(other.token)).toMatchObject({ subject: "me" });
  expect((await list(await idp.accessToken())).status).toBe(403);
  expect((await list(await idp.accessToken({ sub: "user_2" }))).status).toBe(200);
});
test("an account whose email is no longer the admin's loses its sessions and connectors when it next signs in", async () => {
  const { token } = await (await signIn(await idp.idToken())).json(), device = `navi_${"a".repeat(43)}`;
  await db.mutation(internal.tokens.create, { hash: await sha256(device), subject: "me", name: "phone", timeZone: "UTC" });
  expect((await signIn(await idp.idToken({ sub: "user_2", email: "someone@example.com" }))).status).toBe(403);
  expect(await check(token)).toMatchObject({ subject: "me" });
  expect((await signIn(await idp.idToken({ email: "moved@example.com" }))).status).toBe(403);
  expect(await check(token)).toBeNull();
  expect((await list(await idp.accessToken())).status).toBe(403);
  expect(await check(device)).toMatchObject({ subject: "me" });
});
test("a request with nothing usable in it is refused, not an error", async () => {
  for (const body of ["null", "", "[]", "7"]) expect((await db.fetch("/session", { method: "POST", body })).status, body).toBe(401);
});
test("turning the account service off stops connectors at once", async () => {
  await signIn(await idp.idToken());
  const connector = await idp.accessToken();
  expect((await list(connector)).status).toBe(200);
  vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect((await list(connector)).status).toBe(401);
});
test("one connector can be blocked at once, while the others keep working", async () => {
  await signIn(await idp.idToken());
  const claude = await idp.accessToken(), other = await idp.accessToken({ client_id: "https://other.example/client.json" }), unnamed = await idp.accessToken({ client_id: "abc123" });
  vi.stubEnv("NAVI_BLOCKED_CONNECTORS", "x.example, Claude.example,abc123");
  const refused = await list(claude);
  expect(refused.status).toBe(403);
  expect((await refused.json()).error.message).toContain("blocked");
  expect((await list(unnamed)).status).toBe(403);
  expect((await list(other)).status).toBe(200);
});
test("a slash at the end of the web address makes no difference", async () => {
  vi.stubEnv("NAVI_WEB_ORIGIN", "https://navi.test/");
  await signIn(await idp.idToken());
  expect((await list(await idp.accessToken({ aud: "https://navi.test/api/mcp" }))).status).toBe(200);
});
test("signing out cancels an account's session for good, and leaves a device token alone", async () => {
  const { token } = await (await signIn(await idp.idToken())).json(), device = `navi_${"a".repeat(43)}`;
  await db.mutation(internal.tokens.create, { hash: await sha256(device), subject: "me", name: "web", timeZone: "UTC" });
  for (const t of [token, device]) expect((await db.fetch("/session", { method: "DELETE", headers: { authorization: `Bearer ${t}` } })).status).toBe(200);
  expect(await check(token)).toBeNull();
  expect(await check(device)).toMatchObject({ subject: "me" });
});
test("a connector the admin approved can use MCP, once they have signed in to Navi", async () => {
  const token = await idp.accessToken();
  expect((await list(token)).status).toBe(403);
  await signIn(await idp.idToken());
  const answer = await list(token);
  expect(answer.status).toBe(200);
  expect((await answer.json()).result.tools.length).toBeGreaterThan(10);
  expect((await list(await idp.accessToken({ aud: ["https://navi.test/api/mcp"] }))).status).toBe(200);
  expect((await list(await idp.accessToken({ sub: "user_2" }))).status).toBe(403);
});
test("a connector's token must be made for Navi's MCP server, and works nowhere else", async () => {
  await signIn(await idp.idToken());
  const refused: [string, string][] = [
    ["for another server", await idp.accessToken({ aud: "https://other.test/mcp" })], ["for no server", await idp.accessToken({ aud: undefined })], ["the browser's own token", await idp.idToken({ aud: "https://db.test/mcp" })],
    ["another issuer", await idp.accessToken({ iss: "https://evil.test" })], ["expired", await idp.accessToken({}, { expires: "-5m" })], ["forged", await idp.accessToken({}, { forged: true })],
  ];
  for (const [name, token] of refused) expect((await list(token)).status, name).toBe(401);
  const headers = { authorization: `Bearer ${await idp.accessToken()}` };
  expect((await db.fetch("/app", { method: "POST", headers, body: JSON.stringify({ fn: "snapshot" }) })).status).toBe(401);
  expect((await db.fetch("/files", { method: "POST", headers, body: "x" })).status).toBe(401);
});
test("a connector is limited like any device", async () => {
  await signIn(await idp.idToken());
  vi.spyOn(Math, "random").mockReturnValue(0);
  const token = await idp.accessToken();
  await db.run(async (ctx) => { await ctx.db.insert("tokenUse", { token: `${ISSUER}|user_1`, shard: 0, minute: Math.floor(Date.now() / 60_000), used: 60 }); });
  expect((await list(token)).status).toBe(429);
  vi.restoreAllMocks();
});
test("a refused MCP client is told where to sign in", async () => {
  expect((await list("nope")).headers.get("www-authenticate")).toBe('Bearer resource_metadata="https://db.test/.well-known/oauth-protected-resource/mcp"');
  expect(await (await db.fetch("/.well-known/oauth-protected-resource/mcp")).json()).toMatchObject({ resource: "https://db.test/mcp", authorization_servers: [ISSUER], bearer_methods_supported: ["header"] });
  vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect((await list("nope")).headers.get("www-authenticate")).toBe("Bearer");
  expect((await db.fetch("/.well-known/oauth-protected-resource/mcp")).status).toBe(404);
});
test("the database itself accepts only identities Navi signed", async () => {
  vi.stubEnv("NAVI_JWKS", "data:,"); vi.stubEnv("CLERK_JWT_ISSUER_DOMAIN", ISSUER);
  const { default: config } = await import("../../convex/auth.config");
  expect(config.providers.map((p) => p.issuer)).toEqual(["https://mcp.navi.invalid"]);
});

// The web app's side.
const at = (path: string, cookie = "") => { sent.cookie = cookie; return new Request(`https://navi.test${path}`, { headers: { host: "navi.test", "x-forwarded-proto": "https" } }); };
const cookiesOf = (r: Response) => r.headers.getSetCookie();
test("/api/mcp passes a connector's token on, and points to its own address", async () => {
  const backend = vi.fn(async (_url: string, _init: RequestInit) => new Response("{}", { status: 401, headers: { "www-authenticate": 'Bearer resource_metadata="https://db.test/x"' } }));
  vi.stubGlobal("fetch", backend);
  const post = (token: string) => mcpRoute(new Request("https://navi.test/api/mcp", { method: "POST", headers: { host: "navi.test", "x-forwarded-proto": "https", authorization: `Bearer ${token}` }, body: "{}" }));
  const own = 'Bearer resource_metadata="https://navi.test/.well-known/oauth-protected-resource/api/mcp"';
  expect((await post(await idp.accessToken())).headers.get("www-authenticate")).toBe(own);
  expect(backend).toHaveBeenCalledTimes(1);
  expect((await post("nope")).headers.get("www-authenticate")).toBe(own);
  expect(backend).toHaveBeenCalledTimes(1);
  expect(await (await metadata(at("/.well-known/oauth-protected-resource/api/mcp"))).json()).toMatchObject({ resource: "https://navi.test/api/mcp", authorization_servers: [ISSUER] });
});
test("signing in goes to the account service and back, with a one-time proof", async () => {
  const away = await start(at("/api/session/start?tz=Europe/Paris")), to = new URL(away.headers.get("location")!);
  expect(to.origin + to.pathname).toBe(`${ISSUER}/oauth/authorize`);
  expect(Object.fromEntries(to.searchParams)).toMatchObject({ client_id: "navi-client", response_type: "code", redirect_uri: "https://navi.test/api/session/callback", scope: "openid email", code_challenge_method: "S256" });
  const [kept] = cookiesOf(away);
  expect(kept).toMatch(/HttpOnly/i); expect(kept).toMatch(/Secure/i); expect(kept).toMatch(/SameSite=lax/i);
  const cookie = kept.split(";")[0], state = to.searchParams.get("state")!, session = `navi_${"b".repeat(43)}`, posts: [string, string][] = [];
  vi.stubGlobal("fetch", vi.fn(async (url: string, init?: RequestInit) => {
    if (url.endsWith("openid-configuration")) return Response.json(idp.discovery);
    posts.push([url, String(init?.body)]);
    return Response.json(url === `${ISSUER}/oauth/token` ? { id_token: "id-token" } : { token: session, expiresAt: Date.now() + 90 * 86_400_000 });
  }));
  // Someone else's link, a changed state, or an answer from another service must not even be exchanged.
  for (const [query, c] of [[`code=c&state=${state}`, ""], [`code=c&state=other`, cookie], [`code=c&state=${state}&iss=https://evil.test`, cookie], [`error=access_denied&state=${state}`, cookie]] as const) {
    const answer = await callback(at(`/api/session/callback?${query}`, c));
    expect(answer.headers.get("location")).toMatch(/^https:\/\/navi\.test\/sign-in\?problem=/);
    expect(cookiesOf(answer).join()).not.toContain("navi_session=navi_");
  }
  expect(posts).toEqual([]);
  const back = await callback(at(`/api/session/callback?code=c&state=${state}&iss=${ISSUER}`, cookie));
  expect(back.headers.get("location")).toBe("https://navi.test/");
  const sent = new URLSearchParams(posts[0][1]), hash = Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(sent.get("code_verifier")!))).toString("base64url");
  expect(hash).toBe(to.searchParams.get("code_challenge"));
  expect(posts[1]).toEqual(["https://db.test/session", JSON.stringify({ idToken: "id-token", timeZone: "Europe/Paris" })]);
  const session_ = cookiesOf(back).find((c) => c.startsWith("navi_session="))!;
  expect(session_).toContain(session); expect(session_).toMatch(/HttpOnly/i); expect(session_).toMatch(/Secure/i);
  expect(cookiesOf(back).find((c) => c.startsWith("navi_sign_in="))).toMatch(/Max-Age=0/i);
});
test("the wrong account is told so, and can choose another", async () => {
  const away = await start(at("/api/session/start?again=1")), to = new URL(away.headers.get("location")!);
  expect(to.searchParams.get("prompt")).toBe("login");
  vi.stubGlobal("fetch", vi.fn(async (url: string) => url.endsWith("openid-configuration") ? Response.json(idp.discovery) : url.endsWith("/oauth/token") ? Response.json({ id_token: "x" }) : Response.json({ error: "no" }, { status: 403 })));
  const answer = await callback(at(`/api/session/callback?code=c&state=${to.searchParams.get("state")}`, cookiesOf(away)[0].split(";")[0]));
  expect(answer.headers.get("location")).toBe("https://navi.test/sign-in?problem=account");
});
test("without settings, account sign-in is off", async () => {
  vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect((await start(at("/api/session/start"))).headers.get("location")).toBe("https://navi.test/sign-in?problem=off");
  expect((await metadata(at("/.well-known/oauth-protected-resource/api/mcp"))).status).toBe(404);
});
