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
// tests/e2e/app.spec.ts keeps one through the same address.
test("the address Navi's own apps use offers only what is listed; MCP on the same token can't keep a memory", async () => {
  const token = `navi_${"a".repeat(43)}`;
  await db.mutation(internal.tokens.create, { hash: await sha256(token), subject: "me", name: "phone", timeZone: "UTC" });
  const mcp = await db.fetch("/mcp", { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json", accept: "application/json, text/event-stream" }, body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "keepMemory", arguments: { id: "x" } } }) });
  expect(await mcp.text()).toMatch(/not found/i);
  const app = await db.fetch("/app", { method: "POST", headers: { authorization: `Bearer ${token}` }, body: JSON.stringify({ fn: "suggest", args: {} }) });
  expect(app.status).toBe(400);
});
test("a read-only device sees only what is kept", async () => {
  const me = owner(), reader = owner("emma", { access: "read" });
  await me.mutation(api.memories.add, { text: "Is vegetarian" });
  await me.mutation(api.memories.suggest, { text: "Plays chess", actor: "a" });
  await me.mutation(api.memories.setForgotten, { id: (await me.mutation(api.memories.add, { text: "Has a dog" })).id, forgotten: true });
  for (const answer of [await reader.query(api.memories.list, {}), (await reader.query(api.web.snapshot, {}))!.memories, (await reader.query(api.workspace.exportAll, {})).memories])
    expect(answer).toMatchObject({ waiting: [], kept: [{ text: "Is vegetarian" }], forgotten: [] });
});
test("the same fact is never kept twice", async () => {
  const ai = await connect(), me = owner();
  // Suggested, then typed by hand: that keeps the suggestion.
  const veg = await ai.ok("remember", { fact: "Is vegetarian" });
  expect((await me.mutation(api.memories.add, { text: "is vegetarian." })).id).toBe(veg.id);
  expect(await all()).toMatchObject({ waiting: [], kept: [{ from: "claude" }] });
  // Forgotten, suggested again and kept: the old one can't come back beside it.
  const dog = await me.mutation(api.memories.add, { text: "Has a dog" });
  await me.mutation(api.memories.setForgotten, { id: dog.id, forgotten: true });
  const again = await ai.ok("remember", { fact: "Has a dog" });
  await expect(me.mutation(api.memories.setForgotten, { id: dog.id, forgotten: false })).rejects.toThrow("already waiting");
  await me.mutation(api.memories.keep, { id: again.id });
  await expect(me.mutation(api.memories.setForgotten, { id: dog.id, forgotten: false })).rejects.toThrow("already remembers");
  // Edited into one that is already there.
  const coffee = await me.mutation(api.memories.add, { text: "Likes coffee" }), tea = await ai.ok("remember", { fact: "Likes tea" });
  await expect(me.mutation(api.memories.update, { id: coffee.id, text: "Has a dog" })).rejects.toThrow("already remembers");
  await expect(me.mutation(api.memories.update, { id: tea.id, text: "Has a dog", keep: true })).rejects.toThrow("already remembers");
  await me.mutation(api.memories.update, { id: coffee.id, text: "Likes tea" });
  await expect(me.mutation(api.memories.keep, { id: tea.id })).rejects.toThrow("already remembers");
  expect(texts((await all()).kept).sort()).toEqual(["Has a dog", "Is vegetarian", "Likes tea"]);
});
test("a replacement is not lost when two suggestions overlap", async () => {
  const me = owner(), york = await me.mutation(api.memories.add, { text: "Lives in York" });
  const ai = await connect(), leeds = await ai.ok("remember", { fact: "Lives in Leeds" });
  expect(leeds).toMatchObject({ next: expect.stringContaining("call remember again"), keptFacts: [{ id: york.id, fact: "Lives in York" }] });
  const linked = await ai.ok("remember", { fact: "Lives in Leeds", replaces: york.id });
  expect(linked).toMatchObject({ id: leeds.id, status: "waiting" });
  expect(linked).not.toHaveProperty("keptFacts");
  const bath = await ai.ok("remember", { fact: "Lives in Bath", replaces: york.id });
  await me.mutation(api.memories.keep, { id: leeds.id });
  expect(texts((await all()).kept)).toEqual(["Lives in Leeds"]);
  expect((await all()).waiting).toMatchObject([{ id: bath.id, replaces: { text: "Lives in Leeds" } }]);
  await me.mutation(api.memories.keep, { id: bath.id });
  expect(texts((await all()).kept)).toEqual(["Lives in Bath"]);
});
test("every forgotten memory can be found, and restoring respects the limit on waiting", async () => {
  const me = owner(), ai = await connect(), ids: string[] = [];
  for (let i = 0; i < 105; i++) { const { id } = await ai.ok("remember", { fact: `Old ${i}` }); await me.mutation(api.memories.setForgotten, { id, forgotten: true }); ids.push(id); }
  expect((await all()).forgotten).toHaveLength(105);
  for (let i = 0; i < 30; i++) await ai.ok("remember", { fact: `New ${i}` });
  await expect(me.mutation(api.memories.setForgotten, { id: ids[0], forgotten: false })).rejects.toThrow("already waiting");
});
test("clients are told when a fact was last confirmed, not since when it is true", async () => {
  await owner().mutation(api.memories.add, { text: "Lives in York" });
  const [fact] = (await (await connect()).ok("get_memory")).aboutUser;
  expect(fact.lastConfirmed).toMatch(/^\d{4}-\d\d-\d\d$/);
  expect(fact).not.toHaveProperty("since");
});
test("a fact typed by hand never hides another one, unless the owner said it replaces it", async () => {
  const me = owner(), ai = await connect(), nuts = await me.mutation(api.memories.add, { text: "Allergic to nuts" });
  await ai.ok("remember", { fact: "Is vegetarian", replaces: nuts.id }); // wrong
  await me.mutation(api.memories.add, { text: "Is vegetarian" });
  expect(texts((await all()).kept).sort()).toEqual(["Allergic to nuts", "Is vegetarian"]);
  expect((await all()).waiting).toEqual([]);
  await me.mutation(api.memories.add, { text: "Allergic to peanuts only", replaces: nuts.id });
  expect(texts((await all()).kept).sort()).toEqual(["Allergic to peanuts only", "Is vegetarian"]);
  await expect(owner("b").mutation(api.memories.add, { text: "x", replaces: nuts.id })).rejects.toThrow("Not found");
});
test("a client hears when the fact it wanted replaced is still kept", async () => {
  const me = owner(), ai = await connect(), york = await me.mutation(api.memories.add, { text: "Lives in York" }), leeds = await me.mutation(api.memories.add, { text: "Lives in Leeds" });
  const kept = await ai.ok("remember", { fact: "Lives in Leeds", replaces: york.id });
  expect(kept).toMatchObject({ status: "kept", next: expect.stringContaining("still kept") });
  expect((await ai.ok("remember", { fact: "Lives in Leeds", replaces: leeds.id })).next).not.toContain("still kept");
  await ai.ok("remember", { fact: "Lives in Bath", replaces: york.id });
  expect((await ai.ok("remember", { fact: "Lives in Bath", replaces: leeds.id })).next).toContain("still kept");
  expect((await ai.ok("remember", { fact: "Lives in Bath", replaces: york.id })).next).not.toContain("still kept");
});
test("a discarded suggestion that is restored replaces what took the old fact's place", async () => {
  const me = owner(), ai = await connect(), york = await me.mutation(api.memories.add, { text: "Lives in York" });
  const bath = await ai.ok("remember", { fact: "Lives in Bath", replaces: york.id }), leeds = await ai.ok("remember", { fact: "Lives in Leeds", replaces: york.id });
  const discarded = await me.mutation(api.memories.setForgotten, { id: bath.id, forgotten: true });
  await me.mutation(api.memories.keep, { id: leeds.id });
  await me.mutation(api.memories.setForgotten, { id: bath.id, forgotten: false, expectedVersion: discarded.version }); // Undo still works
  expect((await all()).waiting).toMatchObject([{ replaces: { text: "Lives in Leeds" } }]);
  await me.mutation(api.memories.keep, { id: bath.id });
  expect(texts((await all()).kept)).toEqual(["Lives in Bath"]);
});
test("restoring a suggestion says what keeping it would replace", async () => {
  const me = owner(), ai = await connect(), york = await me.mutation(api.memories.add, { text: "Lives in York" });
  const { id } = await ai.ok("remember", { fact: "Lives in Leeds", replaces: york.id });
  await me.mutation(api.memories.setForgotten, { id, forgotten: true });
  expect(await me.mutation(api.memories.setForgotten, { id, forgotten: false })).toMatchObject({ replaces: { id: york.id, text: "Lives in York" } });
  await me.mutation(api.memories.setForgotten, { id: york.id, forgotten: true });
  expect(await me.mutation(api.memories.setForgotten, { id: york.id, forgotten: false })).toMatchObject({ replaces: null });
});
test("a Keep pressed before seeing that the old fact is back is refused", async () => {
  const me = owner(), ai = await connect(), york = await me.mutation(api.memories.add, { text: "Lives in York" });
  const { id } = await ai.ok("remember", { fact: "Lives in Leeds", replaces: york.id });
  await me.mutation(api.memories.setForgotten, { id: york.id, forgotten: true });
  const seen = (await all()).waiting[0];
  expect(seen.replaces).toBeNull();
  await me.mutation(api.memories.setForgotten, { id: york.id, forgotten: false });
  await expect(me.mutation(api.memories.keep, { id, expectedVersion: seen.version })).rejects.toThrow("Conflict");
  const now = (await all()).waiting[0];
  expect(now.replaces).toMatchObject({ text: "Lives in York" });
  await me.mutation(api.memories.keep, { id, expectedVersion: now.version });
  expect(texts((await all()).kept)).toEqual(["Lives in Leeds"]);
});
