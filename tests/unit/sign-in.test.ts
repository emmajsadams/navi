import { afterEach, expect, test, vi } from "vitest";
import { GET } from "../../app/api/session/callback/route";
import { DELETE, POST } from "../../app/api/session/route";

const jar = vi.hoisted(() => new Map<string, string>());
vi.mock("next/headers", () => ({ cookies: async () => ({ get: (name: string) => (jar.has(name) ? { name, value: jar.get(name) } : undefined), set: (name: string, value: string) => void jar.set(name, value), delete: (name: string) => void jar.delete(name) }) }));
afterEach(() => { jar.clear(); vi.unstubAllEnvs(); vi.unstubAllGlobals(); vi.restoreAllMocks(); });
/** Vercel's request comes from another copy of the class, so it cannot be passed to `new Request()`: that turned every sign-in there into a blank page. */
const fromVercel = (query: string) => ({ url: `https://navi.test/api/session/callback?${query}`, method: "GET", headers: new Headers({ host: "navi.test", "x-forwarded-proto": "https" }) }) as unknown as Request;
const ISSUER = "https://accounts.test", token = `navi_${"a".repeat(43)}`;
function setUp() {
  vi.stubEnv("NAVI_SITE_URL", "https://db.test"); vi.stubEnv("NAVI_SIGN_IN_ISSUER", ISSUER); vi.stubEnv("NAVI_SIGN_IN_CLIENT", "navi-client");
  const calls = vi.fn(async (url: string, _init?: RequestInit) => Response.json(url.endsWith("openid-configuration") ? { issuer: ISSUER, authorization_endpoint: `${ISSUER}/authorize`, token_endpoint: `${ISSUER}/token` } : url.endsWith("/token") ? { id_token: "a.b.c" } : { token, expiresAt: Date.now() + 90 * 86_400_000 }));
  vi.stubGlobal("fetch", calls);
  return calls;
}

test("coming back from the account service signs this browser in, on Vercel too", async () => {
  const calls = setUp();
  jar.set("navi_sign_in", "state~verifier~America/Los_Angeles");
  const answer = await GET(fromVercel(`code=c&state=state&iss=${encodeURIComponent(ISSUER)}`));
  expect(answer.headers.get("location")).toBe("https://navi.test/");
  expect(answer.headers.getSetCookie().find((c) => c.startsWith("navi_session="))).toMatch(new RegExp(`^navi_session=${token};.*Secure; HttpOnly; SameSite=lax`));
  expect(new URLSearchParams(String(calls.mock.calls[1][1]!.body)).get("code_verifier")).toBe("verifier");
  expect(JSON.parse(String(calls.mock.calls[2][1]!.body))).toEqual({ idToken: "a.b.c", timeZone: "America/Los_Angeles" });
});
test("an answer this browser did not ask for is refused without calling anyone", async () => {
  const calls = setUp();
  expect((await GET(fromVercel("code=c&state=state"))).headers.get("location")).toBe("https://navi.test/sign-in?problem=expired");
  jar.set("navi_sign_in", "other~verifier~UTC");
  expect((await GET(fromVercel("code=c&state=state"))).headers.get("location")).toBe("https://navi.test/sign-in?problem=expired");
  expect(calls).not.toHaveBeenCalled();
});
test("a failed sign-in says why, and leaves a trace without private details", async () => {
  const log = vi.spyOn(console, "error").mockImplementation(() => {});
  for (const [status, problem] of [[403, "account"], [503, "off"], [500, "service"]] as const) {
    const calls = setUp(), before = calls.getMockImplementation()!;
    calls.mockImplementation(async (url, init) => (url === "https://db.test/session" ? Response.json({ error: "owner@example.com" }, { status }) : before(url, init)));
    jar.set("navi_sign_in", "state~verifier~UTC");
    expect((await GET(fromVercel("code=c&state=state"))).headers.get("location")).toBe(`https://navi.test/sign-in?problem=${problem}`);
  }
  expect(log.mock.calls.flat().join("\n")).toMatch(/503[^]*500/);
  setUp().mockRejectedValue(new TypeError("owner@example.com"));
  jar.set("navi_sign_in", "state~verifier~UTC");
  expect((await GET(fromVercel("code=c&state=state"))).headers.get("location")).toBe("https://navi.test/sign-in?problem=service");
  expect(log.mock.lastCall!.join()).toContain("TypeError");
  expect(log.mock.calls.flat().join()).not.toContain("example.com");
});

const signOut = async () => (await DELETE(new Request("https://navi.test/api/session", { method: "DELETE", headers: { host: "navi.test", "x-forwarded-proto": "https", origin: "https://navi.test", "content-type": "application/json" } }))).json();
const END = `${ISSUER}/oauth/end_session`;
function signedIn({ end = END, revoke = 200 } = {}) {
  const calls = setUp();
  calls.mockImplementation(async (url) => (url.endsWith("openid-configuration") ? Response.json({ issuer: ISSUER, authorization_endpoint: `${ISSUER}/authorize`, token_endpoint: `${ISSUER}/token`, end_session_endpoint: end }) : Response.json({}, { status: revoke })));
  jar.set("navi_session", token);
  return calls;
}
test("signing out also signs out of the account service, so the next person here is asked who they are", async () => {
  const calls = signedIn(), to = new URL((await signOut()).next);
  expect(to.origin + to.pathname).toBe(END);
  expect(Object.fromEntries(to.searchParams)).toEqual({ client_id: "navi-client", post_logout_redirect_uri: "https://navi.test/api/session/callback" });
  expect(calls.mock.calls.some(([url, init]) => url === "https://db.test/session" && init?.method === "DELETE")).toBe(true);
  expect([...jar.keys()]).toEqual([]);
  // The service sends the browser back with nothing to report.
  expect((await GET(fromVercel(""))).headers.get("location")).toBe("https://navi.test/sign-in");
});
test("signing out without account sign-in set up stays on Navi", async () => {
  const calls = signedIn(); vi.stubEnv("NAVI_SIGN_IN_ISSUER", "");
  expect(await signOut()).toEqual({ next: "/sign-in" });
  expect(calls.mock.calls.some(([url]) => url.startsWith(ISSUER))).toBe(false);
});
const ended = (calls: ReturnType<typeof setUp>) => calls.mock.calls.filter(([url, init]) => url === "https://db.test/session" && init?.method === "DELETE").map(([, init]) => (init!.headers as Record<string, string>).authorization);
const useToken = (value: string) => POST(new Request("https://navi.test/api/session", { method: "POST", headers: { host: "navi.test", "x-forwarded-proto": "https", origin: "https://navi.test", "content-type": "application/json" }, body: JSON.stringify({ token: value }) }));
test("switching to an access token cancels the session it replaces, and signing out still reaches the account service", async () => {
  const calls = signedIn(), device = `navi_${"d".repeat(43)}`;
  expect((await useToken(device)).status).toBe(200);
  expect(jar.get("navi_session")).toBe(device);
  expect(ended(calls)).toEqual([`Bearer ${token}`]);
  expect((await signOut()).next).toContain(END);
});
test("a token that is refused, or already in use, cancels nothing", async () => {
  let calls = signedIn(); await useToken(token);
  expect(ended(calls)).toEqual([]);
  calls = signedIn(); calls.mockResolvedValue(Response.json({}, { status: 401 }));
  expect((await useToken(`navi_${"d".repeat(43)}`)).status).toBe(401);
  expect(ended(calls)).toEqual([]); expect(jar.get("navi_session")).toBe(token);
});
test("signing in again cancels the session it replaces", async () => {
  const calls = setUp(), old = `navi_${"o".repeat(43)}`;
  jar.set("navi_sign_in", "state~verifier~UTC"); jar.set("navi_session", old);
  expect((await GET(fromVercel("code=c&state=state"))).headers.get("location")).toBe("https://navi.test/");
  expect(ended(calls)).toEqual([`Bearer ${old}`]);
});
test("signing out reports both problems when both parts fail", async () => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  signedIn({ end: "", revoke: 500 });
  expect((await signOut()).next).toBe("/sign-in?problem=both");
});
test("signing out says so when the account service still remembers this browser", async () => {
  for (const end of ["", "https://evil.test/end"]) { signedIn({ end }); expect((await signOut()).next).toBe("/sign-in?problem=remembered"); expect(jar.has("navi_session")).toBe(false); }
});
test("signing out says so when Navi could not cancel the session, after the account service is done", async () => {
  vi.spyOn(console, "error").mockImplementation(() => {});
  signedIn({ revoke: 500 });
  expect((await signOut()).next).toContain(END);
  expect(jar.has("navi_session")).toBe(false);
  // That note is not a sign-in in progress, so nobody can use it to finish one.
  expect((await GET(fromVercel(`code=c&state=${jar.get("navi_sign_in")}`))).headers.get("location")).toBe("https://navi.test/sign-in?problem=expired");
  expect((await GET(fromVercel(""))).headers.get("location")).toBe("https://navi.test/sign-in?problem=ended");
});
