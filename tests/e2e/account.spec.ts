import { createHash, randomBytes } from "node:crypto";
import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "./fixtures";

test.use({ baseURL: "http://127.0.0.1:3102", timezoneId: "America/Los_Angeles" });
const fits = async (page: import("@playwright/test").Page) => {
  expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
  expect((await new AxeBuilder({ page }).analyze()).violations.map((v) => v.id)).toEqual([]);
};

test("the owner signs in with their account, a connector then works, and signing out ends the session for good", async ({ page, request, context }) => {
  await page.goto("/tasks");
  await expect(page).toHaveURL(/\/sign-in$/);
  await fits(page);
  await page.screenshot({ path: `test-results/account-sign-in-${test.info().project.name}.png`, fullPage: true });
  await page.getByRole("link", { name: "Sign in" }).click();
  await page.getByRole("link", { name: "owner@example.com" }).click();
  await expect(page.locator(".today-head")).toBeVisible();
  await expect(page).toHaveURL("http://127.0.0.1:3102/");
  expect(await page.evaluate(() => document.cookie)).toBe("");

  const where = (await request.post("/api/mcp", { data: {} })).headers()["www-authenticate"], about = await (await request.get(/"(.+)"/.exec(where)![1])).json();
  expect(about).toMatchObject({ resource: "http://127.0.0.1:3102/api/mcp", authorization_servers: ["http://127.0.0.1:3103"] });
  const { token } = await (await request.get(`http://127.0.0.1:3103/access-token?${new URLSearchParams({ sub: "owner@example.com", aud: about.resource })}`)).json();
  const call = await request.post("/api/mcp", { headers: { authorization: `Bearer ${token}`, accept: "application/json, text/event-stream" }, data: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "get_overview", arguments: {} } } });
  expect(call.status()).toBe(200);
  expect((await call.json()).result.isError).toBeFalsy();

  const session = (await context.cookies()).find((c) => c.name === "navi_session")!;
  expect(session).toMatchObject({ httpOnly: true, sameSite: "Lax" });
  await page.goto("/settings");
  await fits(page);
  await page.screenshot({ path: `test-results/account-settings-${test.info().project.name}.png`, fullPage: true });
  await page.getByRole("button", { name: "Sign out" }).click();
  await expect(page).toHaveURL("http://127.0.0.1:3102/sign-in");
  expect((await context.cookies()).map((c) => c.name)).toEqual([]);
  expect((await fetch("http://127.0.0.1:3311/app", { method: "POST", headers: { authorization: `Bearer ${session.value}` }, body: JSON.stringify({ fn: "snapshot" }) })).status).toBe(401);
  // The next person at this browser is asked who they are, not let in as the owner.
  await page.getByRole("link", { name: "Sign in" }).click();
  await expect(page.getByRole("heading", { name: "Choose an account" })).toBeVisible();
});
test("any other account is refused and can be changed, and cancelling is not an error page", async ({ page, context }) => {
  await page.goto("/sign-in");
  await page.getByRole("link", { name: "Sign in" }).click();
  await page.getByRole("link", { name: "someone@example.com" }).click();
  await expect(page.getByRole("alert").filter({ hasText: "can’t use Navi" })).toBeVisible();
  await fits(page);
  await page.screenshot({ path: `test-results/account-refused-${test.info().project.name}.png`, fullPage: true });
  expect((await context.cookies()).filter((c) => c.name === "navi_session")).toEqual([]);
  await page.getByRole("link", { name: "Use another account" }).click();
  await expect(page).toHaveURL(/prompt=login/);
  await page.getByRole("link", { name: "Cancel" }).click();
  await expect(page.getByText("Sign-in was cancelled.")).toBeVisible();
  await page.getByText("Use an access token instead").click();
  await expect(page.getByLabel("Or paste an access token")).toBeVisible();
});
test("the iPhone app's sign-in: the page hands back a code, and only the app can use it", async ({ request }) => {
  const random = () => randomBytes(32).toString("base64url"), verifier = random(), state = random();
  const next = async (url: string) => (await request.get(url, { maxRedirects: 0 })).headers().location;
  const app = createHash("sha256").update(verifier).digest("base64url");
  const back = await next(`${await next(`/api/session/start?${new URLSearchParams({ app, state })}`)}&pick=owner@example.com`);
  const answer = new URL(await next(back));
  expect([answer.protocol, answer.host, answer.searchParams.get("state")]).toEqual(["navi:", "signed-in", state]);
  const finish = (proof: string, code = answer.searchParams.get("code")!) => request.post("/api/session/app", { data: { code, verifier: proof, timeZone: "America/Los_Angeles", device: "iphone" } });
  const done = await finish(verifier);
  expect(done.status()).toBe(200);
  expect((await finish(verifier)).status(), "a code works once").toBe(400);
  const headers = { authorization: `Bearer ${(await done.json()).token}`, accept: "application/json, text/event-stream" };
  const tasks = () => request.post("/api/mcp", { headers, data: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "find_tasks", arguments: {} } } });
  expect((await (await tasks()).json()).result.isError).toBeFalsy();
  expect((await request.delete("/api/session/app", { headers })).status()).toBe(200);
  expect((await tasks()).status()).toBe(401);

  const other = new URL(await next(await next(`${await next(`/api/session/start?${new URLSearchParams({ app, state })}`)}&pick=owner@example.com`)));
  expect((await finish(random(), other.searchParams.get("code")!)).status(), "without the app's proof").toBe(400);
});
