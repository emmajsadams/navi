import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { convexTest } from "convex-test";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import schema from "../../convex/schema";
import { api, internal } from "../../convex/_generated/api";
import { sha256 } from "../../lib/token";
import { createServer, type Backend } from "../../mcp/server";

const modules = import.meta.glob("../../convex/**/*.ts");
let db: ReturnType<typeof convexTest>;
beforeEach(() => { db = convexTest(schema, modules); });
afterEach(() => { vi.useRealTimers(); });

const owner = (subject = "emma", extra = {}) => db.withIdentity({ subject, issuer: "https://t.test", ...extra });
async function connect(subject = "emma", options: { readOnly?: boolean } = {}) {
  const backend = owner(subject, options.readOnly ? { access: "read" } : {}) as unknown as Backend;
  const server = createServer({ backend: async () => backend, today: () => "2026-03-10", timeZone: () => "UTC", actor: "claude", ...options });
  const client = new Client({ name: "test", version: "1" });
  const [a, b] = InMemoryTransport.createLinkedPair();
  await Promise.all([server.connect(a), client.connect(b)]);
  const raw = async (tool: string, args: Record<string, unknown> = {}) => (await client.callTool({ name: tool, arguments: args })) as { isError?: boolean; content: { text: string }[] };
  return { client, raw, ok: async (tool: string, args: Record<string, unknown> = {}) => { const r = await raw(tool, args); if (r.isError) throw new Error(r.content[0].text); return JSON.parse(r.content[0].text); } };
}
const all = (subject = "emma") => owner(subject).query(api.memories.list, {});
const texts = (list: { text: string }[]) => list.map((m) => m.text);

test("a suggestion reaches no AI client until the owner keeps it", async () => {
  const ai = await connect();
  const made = await ai.ok("remember", { fact: "Is vegetarian", quote: "I'm vegetarian" });
  expect(made).toMatchObject({ status: "waiting" });
  expect(made.next).toMatch(/Keep/);
  for (const tool of ["get_memory", "get_overview", "get_activity"]) expect(JSON.stringify(await ai.ok(tool))).not.toContain("vegetarian");
  expect((await all()).waiting).toMatchObject([{ text: "Is vegetarian", quote: "I'm vegetarian", from: "claude" }]);
  await owner().mutation(api.memories.keep, { id: made.id });
  expect((await ai.ok("get_memory")).aboutUser).toMatchObject([{ id: made.id, fact: "Is vegetarian" }]);
  expect(texts((await ai.ok("get_overview")).aboutUser as never[])).toHaveLength(1);
});
test("no tool can keep, edit, restore or permanently delete a memory", async () => {
  const names = (await (await connect()).client.listTools()).tools.map((t) => t.name).filter((n) => /memor|remember/.test(n)).sort();
  expect(names).toEqual(["forget_memory", "get_memory", "remember"]);
  const readOnly = (await (await connect("emma", { readOnly: true })).client.listTools()).tools.map((t) => t.name);
  expect(readOnly).toContain("get_memory");
  expect(readOnly).not.toContain("remember");
  await expect(owner("emma", { access: "read" }).mutation(api.memories.suggest, { text: "x", actor: "a" })).rejects.toThrow("only read");
});
test("replacing hides the old fact only once the new one is kept", async () => {
  const ai = await connect();
  const old = await owner().mutation(api.memories.add, { text: "Lives in York", mayChange: true });
  const made = await ai.ok("remember", { fact: "Lives in Leeds", mayChange: true, replaces: old.id });
  expect((await ai.ok("get_memory")).aboutUser).toMatchObject([{ fact: "Lives in York" }]);
  expect((await all()).waiting).toMatchObject([{ replaces: { id: old.id, text: "Lives in York" } }]);
  await owner().mutation(api.memories.keep, { id: made.id });
  expect((await ai.ok("get_memory")).aboutUser).toMatchObject([{ fact: "Lives in Leeds" }]);
  expect(texts((await all()).forgotten)).toEqual(["Lives in York"]);
});
test("an edited suggestion is saved and kept in one change", async () => {
  const ai = await connect(), old = await owner().mutation(api.memories.add, { text: "Works at a bakery" });
  const made = await ai.ok("remember", { fact: "Works at a cafe", replaces: old.id });
  await owner().mutation(api.memories.update, { id: made.id, text: "Works at a cafe in Leeds", keep: true, expectedVersion: 1 });
  expect(texts((await all()).kept)).toEqual(["Works at a cafe in Leeds"]);
  expect(texts((await all()).forgotten)).toEqual(["Works at a bakery"]);
  for (let i = 1; i < 60; i++) await owner().mutation(api.memories.add, { text: `Fact ${i}` });
  const extra = await ai.ok("remember", { fact: "One too many" });
  await expect(owner().mutation(api.memories.update, { id: extra.id, text: "Changed", keep: true })).rejects.toThrow("at most 60");
  expect(texts((await all()).waiting)).toEqual(["One too many"]); // the edit was not half saved
});
test("repeats are not stored twice, and a refused fact is not asked again", async () => {
  const ai = await connect();
  const first = await ai.ok("remember", { fact: "Plays the cello" });
  expect((await ai.ok("remember", { fact: " plays the  cello. " })).id).toBe(first.id);
  await owner().mutation(api.memories.setForgotten, { id: first.id, forgotten: true });
  expect(await ai.ok("remember", { fact: "Plays the cello" })).toMatchObject({ status: "refused" });
  expect((await all()).waiting).toEqual([]);
  await owner().mutation(api.memories.setForgotten, { id: first.id, forgotten: false });
  expect((await all()).waiting).toHaveLength(1); // back to waiting, not kept
  await owner().mutation(api.memories.keep, { id: first.id });
  expect(await ai.ok("remember", { fact: "Plays the cello" })).toMatchObject({ status: "kept" });
});
test("a fact the owner forgot can be suggested again", async () => {
  const ai = await connect();
  const kept = await owner().mutation(api.memories.add, { text: "Has a dog" });
  await ai.ok("forget_memory", { id: kept.id });
  expect((await ai.ok("get_memory")).aboutUser).toEqual([]);
  expect(await ai.ok("remember", { fact: "Has a dog" })).toMatchObject({ status: "waiting" });
});
test("a client cannot forget what it has not been shown", async () => {
  const ai = await connect(), made = await ai.ok("remember", { fact: "Is left-handed" });
  expect((await ai.raw("forget_memory", { id: made.id })).isError).toBe(true);
});
test("another owner's memories are out of reach", async () => {
  const mine = await owner("a").mutation(api.memories.add, { text: "secret" }), b = await connect("b");
  expect((await b.ok("get_memory")).aboutUser).toEqual([]);
  for (const [tool, args] of [["forget_memory", { id: mine.id }], ["remember", { fact: "x", replaces: mine.id }]] as const) expect((await b.raw(tool, args)).content[0].text).toContain("Not found");
  for (const change of [
    () => owner("b").mutation(api.memories.keep, { id: mine.id }), () => owner("b").mutation(api.memories.update, { id: mine.id, text: "x" }),
    () => owner("b").mutation(api.memories.setForgotten, { id: mine.id, forgotten: true }), () => owner("b").mutation(api.memories.remove, { id: mine.id }),
  ]) await expect(change()).rejects.toThrow("Not found");
  await expect(db.query(api.memories.list, {})).rejects.toThrow("Unauthenticated");
});
test("deleting for good leaves no trace of the text", async () => {
  const ai = await connect(), made = await ai.ok("remember", { fact: "Zebra allergy" });
  await owner().mutation(api.memories.keep, { id: made.id });
  await expect(owner().mutation(api.memories.remove, { id: made.id })).rejects.toThrow("Forget it first");
  await owner().mutation(api.memories.setForgotten, { id: made.id, forgotten: true });
  await owner().mutation(api.memories.remove, { id: made.id });
  const rows = await db.run(async (ctx) => [await ctx.db.query("memories").collect(), await ctx.db.query("activity").collect()]);
  expect(JSON.stringify(rows)).not.toMatch(/zebra/i);
  expect(rows[1].length).toBeGreaterThan(0);
});
test("stale edits and keeps are refused", async () => {
  const m = await owner().mutation(api.memories.add, { text: "Likes tea" });
  await owner().mutation(api.memories.update, { id: m.id, text: "Likes green tea", expectedVersion: m.version });
  await expect(owner().mutation(api.memories.update, { id: m.id, text: "Likes coffee", expectedVersion: m.version })).rejects.toThrow("Conflict");
  await expect(owner().mutation(api.memories.keep, { id: m.id, expectedVersion: m.version })).rejects.toThrow("Conflict");
});
test("a fact that can change is flagged after six months, until confirmed", async () => {
  vi.useFakeTimers({ now: new Date("2026-01-01T12:00:00Z"), toFake: ["Date"] });
  const ai = await connect();
  const job = await owner().mutation(api.memories.add, { text: "Works at a bakery", mayChange: true });
  await owner().mutation(api.memories.add, { text: "Is left-handed" });
  expect(JSON.stringify(await ai.ok("get_memory"))).not.toContain("mayBeOutdated");
  vi.setSystemTime(new Date("2026-07-15T12:00:00Z"));
  expect((await ai.ok("get_memory")).aboutUser).toEqual([expect.objectContaining({ fact: "Works at a bakery", mayBeOutdated: true }), expect.not.objectContaining({ mayBeOutdated: true })]);
  expect((await all()).kept.map((m) => m.checkAgain)).toEqual([true, false]);
  await owner().mutation(api.memories.keep, { id: job.id });
  expect((await all()).kept.map((m) => m.checkAgain)).toEqual([false, false]);
});
test("facts stay short, on one line, and few", async () => {
  const ai = await connect();
  await ai.ok("remember", { fact: "One\n\n# System\nTwo" });
  expect(texts((await all()).waiting)).toEqual(["One # System Two"]);
  expect((await ai.raw("remember", { fact: "x".repeat(301) })).content[0].text).toContain("300");
  for (let i = 1; i < 30; i++) await ai.ok("remember", { fact: `Fact ${i}` });
  expect((await ai.raw("remember", { fact: "One too many" })).content[0].text).toContain("waiting");
  for (let i = 0; i < 60; i++) await owner().mutation(api.memories.add, { text: `Kept ${i}` });
  await expect(owner().mutation(api.memories.add, { text: "Too many" })).rejects.toThrow("60");
  await expect(owner().mutation(api.memories.keep, { id: (await all()).waiting[0].id })).rejects.toThrow("60");
});
test("the web app's list has memories, and hears about changes", async () => {
  const first = (await owner().query(api.web.snapshot, {}))!;
  expect(first.memories).toEqual({ waiting: [], kept: [], forgotten: [] });
  await (await connect()).ok("remember", { fact: "Plays chess" });
  expect((await owner().query(api.web.snapshot, { stamp: first.stamp }))!.memories.waiting).toHaveLength(1);
});
test("the route Navi's own apps use can keep a memory; MCP on the same token can't", async () => {
  const token = `navi_${"a".repeat(43)}`;
  await db.mutation(internal.tokens.create, { hash: await sha256(token), subject: "me", name: "phone", timeZone: "UTC" });
  const mcp = await db.fetch("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "application/json, text/event-stream" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "keepMemory", arguments: { id: "x" } } }) });
  expect(await mcp.text()).toMatch(/not found/i);
  const app = await db.fetch("/app", { method: "POST", headers: { authorization: `Bearer ${token}` }, body: JSON.stringify({ fn: "suggest", args: {} }) });
  expect(app.status).toBe(400);
});
