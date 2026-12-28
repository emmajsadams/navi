import { convexTest } from "convex-test";
import { afterEach, beforeAll, beforeEach, expect, test, vi } from "vitest";
import { DELETE as leave, POST as finish } from "../../app/api/session/app/route";
import { GET as callback } from "../../app/api/session/callback/route";
import { GET as start } from "../../app/api/session/start/route";
import { internal } from "../../convex/_generated/api";
import schema from "../../convex/schema";
import { sha256 } from "../../lib/token";
import { fakeIssuer } from "../support/issuer";

// The iPhone and Mac apps signing in with the account. The database is the real code; the account service is pretend, and checks the proof as a real one does.
const jar = vi.hoisted(() => new Map<string, string>());
vi.mock("next/headers", () => ({ cookies: async () => ({ get: (name: string) => (jar.has(name) ? { name, value: jar.get(name)! } : undefined) }) }));
const modules = import.meta.glob("../../convex/**/*.ts");
const ISSUER = "https://accounts.test", DAY = 86_400_000;
const base64url = (bytes: ArrayBuffer | Uint8Array) => Buffer.from(bytes as Uint8Array).toString("base64url");
const verifier = "v".repeat(43), state = "s".repeat(43);
let challenge: string, db: ReturnType<typeof convexTest>, idp: Awaited<ReturnType<typeof fakeIssuer>>;
let codes: Map<string, { challenge: string; claims: object }>, down: "" | "accounts" | "database";
beforeAll(async () => { idp = await fakeIssuer(ISSUER); challenge = base64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))); });
beforeEach(() => {
  db = convexTest(schema, modules); codes = new Map(); down = ""; jar.clear();
  for (const [name, value] of Object.entries({ NAVI_ADMIN_EMAIL: "owner@example.com", NAVI_SIGN_IN_ISSUER: ISSUER, NAVI_SIGN_IN_CLIENT: "navi-client", CONVEX_SITE_URL: "https://db.test", NAVI_WEB_ORIGIN: "https://navi.test", NAVI_SITE_URL: "https://db.test" })) vi.stubEnv(name, value);
  vi.spyOn(console, "error").mockImplementation(() => {});
  vi.stubGlobal("fetch", vi.fn(async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    if (new URL(url).origin === ISSUER && down === "accounts") throw new TypeError("fetch failed");
    if (url === `${ISSUER}/.well-known/openid-configuration`) return Response.json(idp.discovery);
    if (url === `${ISSUER}/.well-known/jwks.json`) return Response.json(idp.jwks);
    if (url === `${ISSUER}/oauth/token`) {
      const asked = new URLSearchParams(String(init?.body)), known = codes.get(asked.get("code")!);
      codes.delete(asked.get("code")!);
      const proof = base64url(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(asked.get("code_verifier") ?? "")));
      if (!known || proof !== known.challenge || asked.get("redirect_uri") !== "https://navi.test/api/session/callback") return Response.json({ error: "invalid_grant" }, { status: 400 });
      return Response.json({ id_token: await idp.idToken(known.claims) });
    }
    if (url === "https://db.test/session") { if (down === "database") throw new TypeError("fetch failed"); return db.fetch("/session", init); }
    throw new Error(`Unexpected request to ${url}`);
  }));
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllEnvs(); vi.unstubAllGlobals(); vi.restoreAllMocks(); });
const at = (path: string, init: RequestInit = {}) => new Request(`https://navi.test${path}`, { ...init, headers: { host: "navi.test", "x-forwarded-proto": "https", ...init.headers } });
const send = (body: unknown) => finish(at("/api/session/app", { method: "POST", headers: { "content-type": "application/json" }, body: typeof body === "string" ? body : JSON.stringify(body) }));
const check = async (token: string) => db.mutation(internal.tokens.authenticate, { hash: await sha256(token) });
const tokens = () => db.run((ctx) => ctx.db.query("accessTokens").collect());
/** Keeps cookies between pages, as Apple's sheet does. */
const keep = (answer: Response) => { for (const line of answer.headers.getSetCookie()) { const [, name, value] = /^([^=]+)=([^;]*)/.exec(line)!; if (/Max-Age=0/i.test(line)) jar.delete(name); else jar.set(name, decodeURIComponent(value)); } return answer; };
const begin = async () => keep(await start(at(`/api/session/start?app=${challenge}&state=${state}`)));
const backWith = async (query: Record<string, string>) => keep(await callback(at(`/api/session/callback?${new URLSearchParams(query)}`)));
const stateAt = (away: Response) => new URL(away.headers.get("location")!).searchParams.get("state")!;
/** What the account service does once the person has signed in: a code that works once, for whoever has the proof. */
const approve = (away: Response, claims: object = {}) => {
  const to = new URL(away.headers.get("location")!), code = `code-${codes.size}`;
  codes.set(code, { challenge: to.searchParams.get("code_challenge")!, claims });
  return { code, state: to.searchParams.get("state")! };
};
const codeFor = async (claims: object = {}) => approve(await begin(), claims).code;

test("the app signs in with its own proof, and only the code passes through the browser", async () => {
  const away = await begin(), to = new URL(away.headers.get("location")!);
  expect(to.origin + to.pathname).toBe(`${ISSUER}/oauth/authorize`);
  // Always asks who it is. Otherwise another app on the phone could get a code from a browser that is still signed in, with nobody noticing.
  expect(Object.fromEntries(to.searchParams)).toMatchObject({ code_challenge: challenge, code_challenge_method: "S256", redirect_uri: "https://navi.test/api/session/callback", prompt: "login" });
  const [kept, ...rest] = away.headers.getSetCookie();
  expect(rest).toEqual([]);
  for (const part of [/^navi_app_sign_in=/, /HttpOnly/i, /Secure/i, /SameSite=lax/i, /Path=\/api\/session/i, /Max-Age=600/i]) expect(kept).toMatch(part);
  expect(to.search, "the page can't tell anyone what the app will be asked for").not.toContain(state);

  const { code, state: sent } = approve(away);
  const back = await backWith({ code, state: sent, iss: ISSUER });
  expect(back.headers.get("location")).toBe(`navi://signed-in?code=${code}&state=${state}`);
  expect(back.headers.get("cache-control")).toBe("no-store");
  expect(jar.size, "the mark is used up").toBe(0);
  expect(codes.has(code), "the website leaves the code for the app to use").toBe(true);

  const answer = await send({ code, verifier, timeZone: "Europe/Paris", device: "iphone" });
  expect(answer.status).toBe(200);
  expect(answer.headers.get("cache-control")).toBe("no-store");
  const { token } = await answer.json();
  expect(await check(token)).toMatchObject({ subject: "me", name: "iphone", timeZone: "Europe/Paris", readOnly: false });
});
test("a code is worth nothing without the app's proof, or a second time", async () => {
  const refused = await send({ code: await codeFor(), verifier: "x".repeat(43), device: "iphone" });
  expect([refused.status, await refused.json()]).toEqual([400, { problem: "expired" }]);
  const code = await codeFor();
  expect((await send({ code, verifier, device: "iphone" })).status).toBe(200);
  expect((await send({ code, verifier, device: "iphone" })).status).toBe(400);
  expect(await tokens()).toHaveLength(1);
});
test("another account gets nothing", async () => {
  const answer = await send({ code: await codeFor({ sub: "user_2", email: "someone@example.com" }), verifier, device: "iphone" });
  expect([answer.status, await answer.json()]).toEqual([403, { problem: "account" }]);
  expect(await tokens()).toEqual([]);
});
test("a request that is not from the app is refused before anything is asked of the account service", async () => {
  for (const body of ["", "null", "[]", "7", {}, { code: "c" }, { verifier }, { code: 7, verifier }, { code: "c", verifier: "short" }, { code: "c".repeat(5000), verifier }]) expect((await send(body)).status, JSON.stringify(body)).toBe(400);
  for (const query of [`app=${challenge}`, `app=short&state=${state}`, `app=${challenge}&state=${encodeURIComponent("a&code=b")}`]) expect((await start(at(`/api/session/start?${query}`))).status, query).toBe(400);
  expect(fetch).not.toHaveBeenCalled();
});
test("the app hears what went wrong", async () => {
  const heard = async (query: Record<string, string>) => { const sent = stateAt(await begin()); return (await backWith({ state: sent, ...query })).headers.get("location"); };
  expect(await heard({ error: "access_denied" })).toBe(`navi://signed-in?problem=cancelled&state=${state}`);
  expect(await heard({ code: "c", iss: "https://evil.test" })).toBe(`navi://signed-in?problem=expired&state=${state}`);

  const code = await codeFor();
  down = "database";
  expect((await send({ code, verifier, device: "iphone" })).status).toBe(502);
  down = "accounts";
  const answer = await send({ code: "c", verifier, device: "iphone" });
  expect([answer.status, await answer.json()]).toEqual([502, { problem: "service" }]);
  expect((await start(at(`/api/session/start?app=${challenge}&state=${state}`))).headers.get("location")).toBe(`navi://signed-in?problem=service&state=${state}`);
  vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect((await start(at(`/api/session/start?app=${challenge}&state=${state}`))).headers.get("location")).toBe(`navi://signed-in?problem=off&state=${state}`);
  expect((await send({ code: "c", verifier, device: "iphone" })).status).toBe(503);
});
test("another app can't skip the page that asks who it is, and still get a code", async () => {
  const refused = "navi://signed-in?problem=expired";
  // It goes to the account service itself, without asking for a login. A browser that is still signed in there gets a code at once.
  for (const odd of [`app.${state}`, "app.", "app.short", `app.${state}&x=1`]) expect((await backWith({ code: "c", state: odd })).headers.get("location"), odd).toBe(refused);
  // Nor with a sign-in this app started: the mark in the browser is for that one only, and works once.
  const sent = stateAt(await begin());
  expect((await backWith({ code: "c", state: `app.${state}` })).headers.get("location")).toBe(refused);
  expect((await backWith({ code: "c", state: sent })).headers.get("location"), "someone else's answer doesn't use up the mark").toBe(`navi://signed-in?code=c&state=${state}`);
  expect((await backWith({ code: "c", state: sent })).headers.get("location")).toBe(refused);
  // Nor by using the mark a browser gets for its own sign-in, or the other way round.
  const browser = stateAt(keep(await start(at("/api/session/start"))));
  expect((await backWith({ code: "c", state: `app.${browser}` })).headers.get("location")).toBe(refused);
  jar.clear();
  const app = stateAt(await begin());
  expect((await backWith({ code: "c", state: app.slice(4) })).headers.get("location")).toBe("https://navi.test/sign-in?problem=expired");
});
test("an app sign-in that took too long goes back to the app, not to the website's own sign-in", async () => {
  const { code, state: sent } = approve(await begin());
  jar.clear(); // what the browser does after ten minutes
  const back = await backWith({ code, state: sent });
  expect(back.headers.get("location")).toBe("navi://signed-in?problem=expired");
  expect(back.headers.get("cache-control")).toBe("no-store");
});
test("only the iPhone and Mac apps get a session here, each under its own name", async () => {
  for (const device of ["mac", "iphone"]) {
    const { token } = await (await send({ code: await codeFor(), verifier, device })).json();
    expect(await check(token), device).toMatchObject({ name: device });
  }
  // A "web" session may manage access tokens, so this must never make one.
  for (const device of ["web", "claude.ai", "Mac", undefined, 7, ["mac"]]) expect((await send({ code: await codeFor(), verifier, device })).status, String(device)).toBe(400);
  expect(await tokens()).toHaveLength(2);
});
test("an app stays signed in while it is used, and not 90 days after that", async () => {
  vi.useFakeTimers({ now: Date.now(), toFake: ["Date"] });
  const { token } = await (await send({ code: await codeFor(), verifier, device: "iphone" })).json();
  for (let i = 0; i < 4; i++) { vi.setSystemTime(Date.now() + 80 * DAY); expect(await check(token), `after ${(i + 1) * 80} days`).not.toBeNull(); }
  vi.setSystemTime(Date.now() + 90 * DAY + 1);
  expect(await check(token)).toBeNull();
});
test("a browser and a device token keep the end they were given", async () => {
  vi.useFakeTimers({ now: Date.now(), toFake: ["Date"] });
  const { token: browser } = await (await db.fetch("/session", { method: "POST", body: JSON.stringify({ idToken: await idp.idToken() }) })).json(), device = `navi_${"a".repeat(43)}`;
  await db.mutation(internal.tokens.create, { hash: await sha256(device), subject: "me", name: "iphone", timeZone: "UTC", expiresAt: Date.now() + 90 * DAY });
  vi.setSystemTime(Date.now() + 80 * DAY);
  for (const token of [browser, device]) expect(await check(token)).not.toBeNull();
  vi.setSystemTime(Date.now() + 11 * DAY);
  for (const token of [browser, device]) expect(await check(token)).toBeNull();
});
test("signing out of the app ends its session, and says so if it could not", async () => {
  const { token } = await (await send({ code: await codeFor(), verifier, device: "iphone" })).json();
  const out = (authorization?: string) => leave(at("/api/session/app", { method: "DELETE", headers: authorization ? { authorization } : {} }));
  expect((await out()).status).toBe(401);
  expect((await out("Bearer nope")).status).toBe(401);
  down = "database";
  expect((await out(`Bearer ${token}`)).status).toBe(502);
  expect(await check(token)).not.toBeNull();
  down = "";
  expect((await out(`Bearer ${token}`)).status).toBe(200);
  expect(await check(token)).toBeNull();
  expect((await out(`Bearer ${token}`)).status, "already ended is fine").toBe(200);
});
