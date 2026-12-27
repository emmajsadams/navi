import { afterEach, expect, test, vi } from "vitest";
import { GET } from "../../app/api/session/callback/route";

const jar = vi.hoisted(() => new Map<string, string>());
vi.mock("next/headers", () => ({ cookies: async () => ({ get: (name: string) => (jar.has(name) ? { name, value: jar.get(name) } : undefined) }) }));
afterEach(() => { jar.clear(); vi.unstubAllEnvs(); vi.unstubAllGlobals(); });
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
