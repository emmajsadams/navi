import { convexTest } from "convex-test";
import { decodeJwt } from "jose";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "../../convex/_generated/api";
import schema from "../../convex/schema";
import { describeFailure } from "../../lib/log";
import { newKey } from "../../lib/local/runtime";
import { sha256, signOwner } from "../../lib/token";

const modules = import.meta.glob("../../convex/**/*.ts");
const secret = `navi_${"a".repeat(43)}`;
let db: ReturnType<typeof convexTest>;
beforeEach(() => { db = convexTest(schema, modules); });
afterEach(() => { vi.useRealTimers(); vi.restoreAllMocks(); });
const make = async (extra: object = {}) => db.mutation(internal.tokens.create, { hash: await sha256(secret), subject: "me", name: "watch", timeZone: "UTC", ...extra });
const check = async () => db.mutation(internal.tokens.authenticate, { hash: await sha256(secret) });
const mcp = (body: object, token = secret) => db.fetch("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "application/json, text/event-stream" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, ...body }) });

test("a token without limits still has full access", async () => {
  await make();
  expect(await check()).toMatchObject({ subject: "me", name: "watch", readOnly: false });
});
test("an expired token stops working, on the moment it expires", async () => {
  vi.useFakeTimers({ now: 1_000_000 });
  await make({ expiresAt: 1_060_000 });
  expect(await check()).toMatchObject({ subject: "me" });
  vi.setSystemTime(1_060_000);
  expect(await check()).toBeNull();
  expect((await mcp({ method: "tools/list" })).status).toBe(401);
});
test("one token cannot make unlimited requests, and works again a minute later", async () => {
  vi.useFakeTimers({ now: 1_000_000 });
  await make();
  vi.spyOn(Math, "random").mockReturnValue(0); // always the same one of the 16 counters
  for (let i = 0; i < 60; i++) expect(await check()).toMatchObject({ subject: "me" });
  expect(await check()).toBe("busy");
  const refused = await mcp({ method: "tools/list" });
  expect(refused.status).toBe(429);
  expect(refused.headers.get("retry-after")).toBe("60");
  for (const [path, method] of [["/app", "POST"], ["/files", "POST"], ["/files/x", "GET"]] as const)
    expect((await db.fetch(path, { method, headers: { authorization: `Bearer ${secret}` }, body: method === "POST" ? "{}" : undefined })).status, path).toBe(429);
  vi.setSystemTime(1_060_001);
  expect(await check()).toMatchObject({ subject: "me" });
});
test("requests at the same moment rarely share a counter, so they do not hold each other up", async () => {
  await make();
  for (let i = 0; i < 200; i++) await check();
  const rows = await db.run((ctx) => ctx.db.query("tokenUse").collect());
  expect(rows.length).toBeGreaterThan(8);
  expect(rows.reduce((n, r) => n + r.used, 0)).toBe(200);
  const [token] = await db.run((ctx) => ctx.db.query("accessTokens").collect());
  expect(token).not.toHaveProperty("used"); // the row every request reads must not change on every request
});
test("a read-only token cannot change anything, even by calling the database directly", async () => {
  const reader = db.withIdentity({ subject: "me", issuer: "https://t.test", access: "read" }), owner = db.withIdentity({ subject: "me", issuer: "https://t.test" });
  const [task] = await owner.mutation(api.tasks.create, { tasks: [{ title: "Water plants" }] });
  const note = await owner.mutation(api.notes.create, { title: "n", body: "b" });
  expect((await reader.query(api.tasks.find, {})).total).toBe(1);
  const refused = /can only read/;
  await expect(reader.mutation(api.tasks.create, { tasks: [{ title: "x" }] })).rejects.toThrow(refused);
  await expect(reader.mutation(api.tasks.update, { today: "2026-01-01", updates: [{ id: task.id, title: "x" }] })).rejects.toThrow(refused);
  await expect(reader.mutation(api.notes.update, { id: note.id, append: "x" })).rejects.toThrow(refused);
  await expect(reader.mutation(api.workspace.setTrashed, { type: "task", id: task.id, trashed: true })).rejects.toThrow(refused);
  await expect(reader.mutation(api.feeds.create, { hash: "0".repeat(64), name: "f", includeTasks: true })).rejects.toThrow(refused);
  await expect(reader.mutation(api.files.uploadUrl, {})).rejects.toThrow(refused);
});
test("a read-only token is offered only the tools it can use, and cannot upload or save", async () => {
  await make({ readOnly: true });
  const { result } = await (await mcp({ method: "tools/list" })).json();
  const tools = result.tools as { name: string; annotations: { readOnlyHint: boolean } }[];
  expect(tools.map((t) => t.name)).toContain("find_tasks");
  expect(tools.every((t) => t.annotations.readOnlyHint)).toBe(true);
  const headers = { authorization: `Bearer ${secret}` };
  expect((await db.fetch("/files", { method: "POST", headers, body: "hello" })).status).toBe(403);
  expect((await db.fetch("/app", { method: "POST", headers, body: JSON.stringify({ fn: "createTasks", args: { tasks: [{ title: "x" }] } }) })).status).toBe(403);
});
test("the signed identity says when it may only read", async () => {
  const { pem } = await newKey();
  expect(decodeJwt(await signOwner(pem, "me", "5m", true)).access).toBe("read");
  expect(decodeJwt(await signOwner(pem, "me", "5m")).access).toBeUndefined();
});
test("logs name the failure without what was being saved", () => {
  const line = describeFailure(new Error('[Request ID: 0123abcd] Server Error\nArgumentValidationError: Object {title: "Call the clinic"} is invalid'));
  expect(line).toContain("0123abcd");
  expect(line).not.toContain("clinic");
  expect(describeFailure("Call the clinic")).not.toContain("clinic");
  expect(describeFailure(new TypeError("Call the clinic"))).toBe("TypeError");
});
