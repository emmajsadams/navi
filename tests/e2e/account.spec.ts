import AxeBuilder from "@axe-core/playwright";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { admin } from "../../lib/local/runtime";
import { sha256 } from "../../lib/token";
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
  await page.getByRole("button", { name: "Sign out", exact: true }).click();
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

test("the owner makes a read-only token in Settings, an app uses it, and revoking stops it", async ({ page, request }) => {
  const project = test.info().project.name, name = `Laptop ${project} ${Date.now()}`;
  const mcp = (token: string, tool: string, args: object = {}) => request.post("/api/mcp", { headers: { authorization: `Bearer ${token}`, accept: "application/json, text/event-stream" }, data: { jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: tool, arguments: args } } });
  await page.goto("/sign-in");
  await page.getByRole("link", { name: "Sign in" }).click();
  await page.getByRole("link", { name: "owner@example.com" }).click();
  await expect(page.locator(".today-head")).toBeVisible();
  await page.goto("/settings");
  await expect(page.getByText("This browser", { exact: true }).last()).toBeVisible();
  await expect(page.getByLabel("MCP address", { exact: true }).first()).toHaveValue("http://127.0.0.1:3102/api/mcp");
  await page.getByLabel("Name").fill(name);
  await page.getByRole("combobox", { name: "Access" }).selectOption("read");
  await page.getByRole("combobox", { name: "Works for" }).selectOption("30");
  await fits(page);
  await page.screenshot({ path: `test-results/token-form-${project}.png`, fullPage: true });
  const sent = page.waitForRequest((r) => r.url().endsWith("/api/navi") && (r.postData() ?? "").includes("createToken"));
  await page.getByRole("button", { name: "Make a token" }).click();
  const token = await page.getByRole("textbox", { name: "Access token" }).inputValue();
  expect(token).toMatch(/^navi_[A-Za-z0-9_-]{43}$/);
  expect((await sent).postData()).not.toContain(token);
  await expect(page.getByRole("textbox", { name: "Command for Claude Code" })).toHaveValue(new RegExp(token));
  await expect(page.getByRole("group", { name: "New access token" })).toBeFocused(); // so a screen reader reads it out
  await fits(page);
  await page.screenshot({ path: `test-results/token-made-${project}.png`, fullPage: true, mask: [page.getByRole("textbox", { name: "Access token" }), page.getByRole("textbox", { name: "Command for Claude Code" })] });

  expect((await (await mcp(token, "get_overview")).json()).result.isError).toBeFalsy();
  expect(JSON.stringify(await (await mcp(token, "create_tasks", { tasks: [{ title: "Not allowed" }] })).json())).toMatch(/only read|not found/i);
  // Shown once: it is gone after a reload, and the list never has it.
  await page.reload();
  await expect(page.getByText(name)).toBeVisible();
  expect(await page.content()).not.toContain(token);
  page.on("dialog", (d) => void d.accept());
  await page.getByRole("button", { name: `Revoke ${name}` }).click();
  await expect(page.getByText(name)).toHaveCount(0);
  expect((await mcp(token, "get_overview")).status()).toBe(401);
});
test.describe("when the server has trouble", () => {
  test.use({ expectedError: /50[02]/ });
  test("the token list says it could not load, and a token whose answer got lost is still listed", async ({ page }) => {
    const name = `Lost ${test.info().project.name} ${Date.now()}`;
    let failing = true;
    await page.route("**/api/navi", async (route) => {
      const { fn } = route.request().postDataJSON() as { fn: string };
      if (fn === "tokens" && failing) return route.fulfill({ status: 500, json: { error: "Something went wrong" } });
      if (fn === "createToken") { await route.fetch(); return route.fulfill({ status: 502, json: { error: "Navi can’t be reached" } }); }
      return route.continue();
    });
    await page.goto("/sign-in");
    await page.getByRole("link", { name: "Sign in" }).click();
    await page.getByRole("link", { name: "owner@example.com" }).click();
    await expect(page.locator(".today-head")).toBeVisible();
    await page.goto("/settings");
    await expect(page.getByText("Your tokens couldn’t be loaded")).toBeVisible();
    await fits(page);
    failing = false;
    await page.getByRole("button", { name: "Try again" }).click();
    await expect(page.getByRole("heading", { name: "Signed-in browsers" })).toBeVisible();
    await expect(page.getByText("Your tokens couldn’t be loaded")).toHaveCount(0);
    await page.getByLabel("Name").fill(name);
    await page.getByRole("button", { name: "Make a token" }).click();
    page.on("dialog", (d) => void d.accept());
    await page.getByRole("button", { name: `Revoke ${name}` }).click();
    await expect(page.getByRole("button", { name: `Revoke ${name}` })).toHaveCount(0);
  });
});
test.describe("signed in with a token", () => {
  test.use({ expectedError: /403/ });
  test("a browser that got in with a token cannot make more", async ({ page }) => {
    const token = `navi_${randomBytes(32).toString("base64url")}`, name = `e2e ${randomUUID()}`;
    await admin("run", "tokens:create", JSON.stringify({ hash: await sha256(token), subject: `eval-${randomUUID()}`, name, timeZone: "America/Los_Angeles" }));
    await page.goto(`/sign-in#${token}`);
    await page.getByRole("button", { name: "Sign in" }).click();
    await expect(page.locator(".today-head")).toBeVisible();
    await page.goto("/settings");
    await expect(page.getByText("sign in again with your account")).toBeVisible();
    await expect(page.getByRole("button", { name: "Make a token" })).toHaveCount(0);
    await admin("run", "tokens:revoke", JSON.stringify({ name }));
  });
});
test.describe("the MCP address in a browser", () => {
  test.use({ expectedError: /401/ });
  test("says what it is for", async ({ page }) => {
    expect((await page.goto("/api/mcp"))!.status()).toBe(401);
    await expect(page.getByText("This address is for apps, not for a browser.")).toBeVisible();
    await page.screenshot({ path: `test-results/mcp-address-${test.info().project.name}.png` });
  });
});
