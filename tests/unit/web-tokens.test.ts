import { convexTest } from "convex-test";
import { afterEach, beforeAll, beforeEach, expect, test, vi } from "vitest";
import { GET as openMcp, POST as postMcp } from "../../app/api/mcp/route";
import { internal } from "../../convex/_generated/api";
import schema from "../../convex/schema";
import { sha256 } from "../../lib/token";
import { fakeIssuer } from "../support/issuer";

// Access tokens made on the Settings page (#48).
const modules = import.meta.glob("../../convex/**/*.ts");
const ISSUER = "https://accounts.test", DAY = 86_400_000;
let db: ReturnType<typeof convexTest>, idp: Awaited<ReturnType<typeof fakeIssuer>>, browser: string, made = 0;
beforeAll(async () => { idp = await fakeIssuer(ISSUER); });
beforeEach(async () => {
  vi.useFakeTimers({ now: Date.now(), toFake: ["Date"] });
  db = convexTest(schema, modules);
  for (const [name, value] of Object.entries({ NAVI_ADMIN_EMAIL: "owner@example.com", NAVI_SIGN_IN_ISSUER: ISSUER, NAVI_SIGN_IN_CLIENT: "navi-client", CONVEX_SITE_URL: "https://db.test", NAVI_WEB_ORIGIN: "https://navi.test", NAVI_SITE_URL: "https://db.test" })) vi.stubEnv(name, value);
  vi.stubGlobal("fetch", vi.fn(async (url: string | URL | Request) => {
    if (String(url) === `${ISSUER}/.well-known/jwks.json`) return Response.json(idp.jwks);
    throw new Error(`Unexpected request to ${String(url)}`);
  }));
  browser = await signIn();
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllEnvs(); vi.unstubAllGlobals(); });
const signIn = async (claims: object = {}) => (await (await db.fetch("/session", { method: "POST", body: JSON.stringify({ idToken: await idp.idToken(claims), timeZone: "Europe/Paris" }) })).json()).token as string;
const app = async (fn: string, args: object = {}, token = browser) => {
  const answer = await db.fetch("/app", { method: "POST", headers: { authorization: `Bearer ${token}` }, body: JSON.stringify({ fn, args }) });
  return { status: answer.status, ...((await answer.json()) as object) } as { status: number; value: { id: string; name: string; readOnly: boolean; kind: string; here: boolean; createdAt: number; expiresAt: number | null; lastUsedAt: number | null }[]; error?: string };
};
const secret = () => `navi_${String(++made).padStart(43, "x")}`;
const create = async (args: object = {}, token = browser) => { const mine = secret(); return { mine, ...(await app("createToken", { hash: await sha256(mine), name: `laptop ${made}`, readOnly: false, days: 90, ...args }, token)) }; };
const check = async (token: string) => db.mutation(internal.tokens.authenticate, { hash: await sha256(token) });
const tools = (token: string) => db.fetch("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "application/json, text/event-stream" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }) });

test("a token made in Settings works for MCP, is listed without its hash, and stops at once when revoked", async () => {
  const { status, mine } = await create({ name: " Emma’s laptop " });
  expect(status).toBe(200);
  expect(await check(mine)).toMatchObject({ subject: "me", name: "Emma’s laptop", timeZone: "Europe/Paris", readOnly: false });
  expect((await tools(mine)).status).toBe(200);
  const { value } = await app("tokens");
  expect(value.map((t) => [t.name, t.kind, t.here])).toEqual([["Emma’s laptop", "token", false], ["web", "browser", true]]);
  expect(JSON.stringify(value)).not.toMatch(/[0-9a-f]{64}|navi_|example\.com/);
  expect((await app("revokeToken", { id: value[0].id })).status).toBe(200);
  expect((await tools(mine)).status).toBe(401);
  expect((await app("tokens")).value.map((t) => t.kind)).toEqual(["browser"]);
});
test("a token ends when it was set to, and can be made to last until revoked", async () => {
  const start = Date.now(), month = await create({ days: 30 }), forever = await create({ days: null });
  const { value } = await app("tokens");
  expect(value.find((t) => t.name === `laptop ${made}`)!.expiresAt).toBeNull();
  const ends = value.find((t) => t.name === `laptop ${made - 1}`)!.expiresAt!;
  expect(ends - start - 30 * DAY).toBeGreaterThanOrEqual(0);
  expect(ends - start - 30 * DAY).toBeLessThan(1000); // convex-test moves the clock on a little by itself
  vi.setSystemTime(ends - 1000);
  expect(await check(month.mine)).toMatchObject({ subject: "me" });
  vi.setSystemTime(ends);
  expect(await check(month.mine)).toBeNull();
  expect(await check(forever.mine)).toMatchObject({ subject: "me" });
  expect((await app("tokens")).value.map((t) => t.name)).not.toContain(`laptop ${made - 1}`);
});
test("only a browser signed in with the account can list, make or revoke tokens", async () => {
  const full = await create(), reader = await create({ readOnly: true }), device = secret();
  await db.mutation(internal.tokens.create, { hash: await sha256(device), subject: "me", name: "phone", timeZone: "UTC" });
  const before = (await app("tokens")).value;
  for (const token of [full.mine, reader.mine, device]) {
    expect((await app("tokens", {}, token)).status).toBe(403);
    expect((await create({}, token)).status).toBe(403);
    expect((await app("revokeToken", { id: before[0].id }, token)).status).toBe(403);
    // Naming another session in the request changes nothing.
    expect((await create({ session: before.find((t) => t.here)!.id }, token)).status).toBe(403);
  }
  expect((await app("tokens", {}, await idp.accessToken())).status).toBe(401);
  expect((await app("tokens")).value.map((t) => t.id)).toEqual(before.map((t) => t.id));
});
test("a session named in the request is never used instead of the caller's own", async () => {
  const other = await signIn();
  const { value } = await app("tokens", { session: "nonsense" }, other);
  expect(value.filter((t) => t.here)).toHaveLength(1);
});
test("a read-only token made here can look but not change anything", async () => {
  const { mine } = await create({ readOnly: true });
  expect(await check(mine)).toMatchObject({ readOnly: true });
  expect((await app("createTasks", { tasks: [{ title: "x" }] }, mine)).status).toBe(403);
});
test("bad requests make nothing, and say why", async () => {
  const taken = await create({ name: "laptop" });
  const refused: [string, object, RegExp][] = [
    ["blank", { name: "  " }, /blank/], ["too long", { name: "x".repeat(61) }, /60/], ["the same name twice", { name: "laptop" }, /already/], ["control characters", { name: "a\nb" }, /name/i], ["a name that is not text", { name: { a: 1 } }, /name/i], ["the name browser sessions use", { name: "Web" }, /another name/i],
    ["the token itself", { hash: secret() }, /hash/], ["a hash in a list", { hash: ["a".repeat(64)] }, /hash/], ["a token that exists", { hash: await sha256(taken.mine) }, /again/i], ["another length", { days: 5000 }, /days/i], ["no length", { days: undefined }, /days/i], ["half a day", { days: 0.5 }, /days/i],
  ];
  for (const [why, args, message] of refused) {
    const answer = await create(args);
    expect(answer.status, why).toBe(409); expect(answer.error, why).toMatch(message);
  }
  expect((await app("tokens")).value).toHaveLength(2);
  for (const id of ["nonsense", "", undefined, 7]) expect((await app("revokeToken", { id })).status).toBe(409);
});
test("a name can have joined emoji", async () => {
  expect((await create({ name: "Work 👩‍💻" })).status).toBe(200);
  expect((await create({ name: "\u200d" })).status).toBe(409);
});
test("there is a limit to how many tokens can work at once, and revoked ones do not count", async () => {
  for (let i = 0; i < 50; i++) expect((await create()).status).toBe(200);
  expect((await create()).error).toMatch(/50/);
  await app("revokeToken", { id: (await app("tokens")).value.find((t) => t.kind === "token")!.id });
  expect((await create()).status).toBe(200);
});
test("tokens made here stop with the account that made them, and stay stopped", async () => {
  const { mine } = await create();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "new@example.com");
  expect(await check(mine)).toBeNull();
  vi.stubEnv("NAVI_ADMIN_EMAIL", "owner@example.com");
  expect(await check(mine)).toBeNull();
  const second = await create();
  await signIn({ sub: "user_2" });
  expect(await check(second.mine)).toBeNull();
});
test("signing out leaves the tokens made in that browser working", async () => {
  const { mine } = await create();
  await db.fetch("/session", { method: "DELETE", headers: { authorization: `Bearer ${browser}` } });
  expect(await check(mine)).toMatchObject({ subject: "me" });
  await db.fetch("/session", { method: "DELETE", headers: { authorization: `Bearer ${mine}` } });
  expect(await check(mine)).toMatchObject({ subject: "me" });
});
test("another signed-in browser can be signed out from here", async () => {
  const other = await signIn(), { value } = await app("tokens");
  await app("revokeToken", { id: value.find((t) => t.kind === "browser" && !t.here)!.id });
  expect(await check(other)).toBeNull();
  expect(await check(browser)).toMatchObject({ subject: "me" });
});

const mcpRequest = (accept: string, extra: RequestInit = {}) => new Request("https://navi.test/api/mcp", { ...extra, headers: { host: "navi.test", "x-forwarded-proto": "https", accept, ...extra.headers } });
const PAGE = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8";
test("/api/mcp opened in a browser says what it is for", async () => {
  const answer = await openMcp(mcpRequest(PAGE)), said = await answer.text();
  expect(answer.status).toBe(401);
  expect(answer.headers.get("content-type")).toMatch(/^text\/plain/);
  expect(answer.headers.get("www-authenticate")).toContain("https://navi.test/.well-known/oauth-protected-resource/api/mcp");
  for (const part of ["https://navi.test/api/mcp", "Claude", "ChatGPT", "https://navi.test/settings"]) expect(said).toContain(part);
  vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect(await (await openMcp(mcpRequest(PAGE))).text()).toContain("pnpm navi:token");
});
test("/api/mcp still answers apps the way MCP expects", async () => {
  const answers = [await openMcp(mcpRequest("text/event-stream")), await openMcp(mcpRequest("*/*")), await openMcp(mcpRequest(PAGE, { headers: { authorization: "Bearer nope" } })), await postMcp(mcpRequest(PAGE, { method: "POST", body: "{}" }))];
  for (const answer of answers) {
    expect(answer.status).toBe(401);
    expect(answer.headers.get("www-authenticate")).toContain("resource_metadata");
    expect((await answer.json()).error.code).toBe(-32000);
  }
});
test("a signed-in phone or Mac app is listed as an app, can be signed out from a browser, and cannot make or see tokens itself", async () => {
  const phone = (await (await db.fetch("/session", { method: "POST", body: JSON.stringify({ idToken: await idp.idToken(), timeZone: "Europe/Paris", device: "iphone" }) })).json()).token as string;
  expect((await app("tokens", {}, phone)).status).toBe(403);
  expect((await create({}, phone)).status).toBe(403);
  const { value } = await app("tokens"), listed = value.find((t) => t.name === "iphone")!;
  expect(listed.kind).toBe("app");
  expect((await app("revokeToken", { id: value.find((t) => t.here)!.id }, phone)).status).toBe(403);
  expect((await app("revokeToken", { id: listed.id })).status).toBe(200);
  expect(await check(phone)).toBeNull();
});
test("a token can't take the name of Navi's own apps, and using one never moves its end", async () => {
  for (const name of ["iPhone", "mac"]) expect((await create({ name })).status).toBe(409);
  const { mine } = await create({ days: 30 }), end = () => app("tokens").then(({ value }) => value.find((t) => t.name === `laptop ${made}`)!.expiresAt);
  const before = await end();
  vi.setSystemTime(Date.now() + 5 * DAY);
  expect(await check(mine)).toMatchObject({ subject: "me" });
  expect(await end()).toBe(before);
});
