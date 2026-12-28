import { convexTest } from "convex-test";
import { beforeEach, expect, test } from "vitest";
import { api, internal } from "../../convex/_generated/api";
import schema from "../../convex/schema";
import { sha256 } from "../../lib/token";

const modules = import.meta.glob("../../convex/**/*.ts");
let db: ReturnType<typeof convexTest>;
beforeEach(() => { db = convexTest(schema, modules); });
const as = (subject: string) => db.withIdentity({ subject, issuer: "https://t.test" });
const note = (who: ReturnType<typeof as>, title: string, folder?: string, body = "") => who.mutation(api.notes.create, { title, body, folder });

test("a folder moves with everything in it, in the trash too, and nothing else does", async () => {
  const me = as("a"), other = as("b");
  const [top, deep, near] = [await note(me, "Top", "Work"), await note(me, "Deep", " Work / Navi/ "), await note(me, "Near", "Workshop")];
  const gone = await note(me, "Gone", "Work/Old"), theirs = await note(other, "Theirs", "Work");
  await me.mutation(api.workspace.setTrashed, { type: "note", id: gone.id, trashed: true });
  await expect(me.mutation(api.notes.moveFolder, { from: "Work", to: "Work/Inner" })).rejects.toThrow("into itself");
  expect(await me.mutation(api.notes.moveFolder, { from: "Work", to: "Jobs/2026" })).toEqual({ moved: 3, more: false });
  const folder = async (who: typeof me, id: string) => (await who.query(api.notes.get, { id })).folder;
  expect([await folder(me, top.id), await folder(me, deep.id), await folder(me, near.id), await folder(other, theirs.id)]).toEqual(["Jobs/2026", "Jobs/2026/Navi", "Workshop", "Work"]);
  expect((await me.query(api.notes.find, { trashed: true })).notes[0].folder).toBe("Jobs/2026/Old");
  expect((await me.query(api.notes.get, { id: top.id })).updatedAt).toBe(top.updatedAt); // filing a note is not editing it
  await me.mutation(api.notes.moveFolder, { from: "Jobs/2026", to: null });
  expect([await folder(me, top.id), await folder(me, deep.id)]).toEqual([null, "Navi"]);
});
test("a big folder moves in steps until nothing is left", async () => {
  const me = as("a");
  for (let i = 0; i < 5; i++) await note(me, `N${i}`, "Big", "x".repeat(480_000));
  let calls = 0, moved = 0, more = true;
  let after: number | undefined;
  while (more) { const r = await me.mutation(api.notes.moveFolder, { from: "Big", to: "Small", after }); moved += r.moved; more = r.more; after = r.after; calls++; }
  expect([moved, calls > 1]).toEqual([5, true]);
  expect((await me.query(api.notes.find, { folder: "Small" })).total).toBe(5);
});
test("notes know what links to them, but not from another owner or the trash", async () => {
  const me = as("a"), target = await note(me, "Target");
  const from = await note(me, "From", undefined, `See [Target](/notes?id=${target.id}) twice: /notes?id=${target.id}`);
  await note(as("b"), "Stranger", undefined, `/notes?id=${target.id}`);
  const linked = async () => (await me.query(api.notes.get, { id: target.id })).linkedFrom;
  expect(await linked()).toEqual([{ id: from.id, title: "From" }]);
  await me.mutation(api.workspace.setTrashed, { type: "note", id: from.id, trashed: true });
  expect(await linked()).toEqual([]);
});
test("files are kept once and belong to one owner", async () => {
  const me = as("a"), other = as("b"), hash = await sha256("pixels");
  const store = () => db.run((ctx) => ctx.storage.store(new Blob(["pixels"])));
  const first = await me.mutation(api.files.add, { storageId: await store(), name: "a\nb.png", type: "image/png", hash });
  expect(first).toMatchObject({ name: "a b.png", type: "image/png" });
  const again = await store();
  expect((await me.mutation(api.files.add, { storageId: again, name: "copy.png", type: "image/png", hash })).id).toBe(first.id);
  expect(await db.run((ctx) => ctx.storage.get(again))).toBeNull();
  expect(await other.query(api.files.get, { id: first.id })).toBeNull();
  expect(await other.query(api.files.byHash, { hash })).toBeNull();
  const { storageId } = (await me.query(api.files.get, { id: first.id }))!;
  await expect(other.mutation(api.files.add, { storageId, name: "mine", type: "image/png", hash })).rejects.toThrow("Not found");
  expect((await me.mutation(api.files.add, { storageId: await db.run((ctx) => ctx.storage.store(new Blob(["<script>"]))), name: "x", type: "text/html; charset=x", hash: await sha256("<script>") })).type).toBe("application/octet-stream");
  await expect(db.query(api.files.get, { id: first.id })).rejects.toThrow("Unauthenticated");
});
test("a big folder keeps a subfolder that has its own name", async () => {
  const me = as("a");
  for (let i = 0; i < 6; i++) await note(me, `N${i}`, i % 2 ? "A/A" : "A/A/A", "x".repeat(480_000));
  for (let more = true, after: number | undefined; more;) { const r = await me.mutation(api.notes.moveFolder, { from: "A/A", to: "A", after }); more = r.more; after = r.after; }
  expect((await me.query(api.notes.find, {})).notes.map((n) => n.folder).sort()).toEqual(["A", "A", "A", "A/A", "A/A", "A/A"]);
});
test("setup tidies folder names saved before they were checked", async () => {
  const me = as("a"), { id } = await note(me, "Old", "Work");
  await db.run(async (ctx) => { await ctx.db.patch(ctx.db.normalizeId("notes", id)!, { folder: "/Work // Old " }); });
  await db.mutation(internal.maintenance.fillNoteCards, {});
  expect((await me.query(api.notes.find, { folder: "Work/Old" })).total).toBe(1);
});
test("odd file names are kept usable", async () => {
  const me = as("a"), add = async (name: string, hash: string) => (await me.mutation(api.files.add, { storageId: await db.run((ctx) => ctx.storage.store(new Blob([hash]))), name, type: "text/plain", hash: await sha256(hash) })).name;
  expect(await add("  \n", "c")).toBe("file");
  expect(await add("a".repeat(199) + "😀.txt", "d")).toBe("a".repeat(199));
});
test("large eval notes are cleared in several calls, and nobody else's are touched", async () => {
  const evals = db.withIdentity({ subject: "eval-1", issuer: "https://mcp.navi.invalid" }), me = as("a");
  await note(me, "Mine");
  for (let i = 0; i < 12; i++) await note(evals, `N${i}`, undefined, "x".repeat(480_000));
  let calls = 0;
  while (await db.mutation(internal.maintenance.purgeEvals, { olderThanMs: -1000 })) calls++;
  expect(calls).toBeGreaterThan(1);
  expect((await db.run((ctx) => ctx.db.query("notes").collect())).map((n) => n.title)).toEqual(["Mine"]);
});
test("data saved when the app was called Luma moves to its owner's new id, and nobody else's does", async () => {
  const before = db.withIdentity({ subject: "me", issuer: "https://mcp.luma.invalid" }), now = db.withIdentity({ subject: "me", issuer: "https://mcp.navi.invalid" }), other = as("b");
  const ids: string[] = [];
  for (let i = 0; i < 12; i++) ids.push((await note(before, `Old ${i}`, "Kept")).id);
  const theirs = await note(other, "Theirs");
  expect((await now.query(api.notes.find, {})).notes).toHaveLength(0);
  while ((await db.mutation(internal.maintenance.renameOwners, {})) > 0);
  expect((await now.query(api.notes.find, {})).notes.map((n) => n.id).sort()).toEqual(ids.sort());
  expect((await now.query(api.notes.get, { id: ids[0] })).folder).toBe("Kept");
  expect((await before.query(api.notes.find, {})).notes).toHaveLength(0);
  expect((await other.query(api.notes.get, { id: theirs.id })).title).toBe("Theirs");
});
test("every table with an owner is moved to the new id, in as many steps as it takes", async () => {
  const from = "https://mcp.luma.invalid|me", owned = Object.entries(schema.tables).filter(([, t]) => "owner" in (t.validator as unknown as { fields: object }).fields).map(([name]) => name);
  expect(owned).toHaveLength(9);
  await db.run(async (ctx) => {
    const base = { owner: from, title: "T", updatedAt: 1, version: 1 }, storageId = await ctx.storage.store(new Blob(["x"]));
    const noteId = await ctx.db.insert("notes", { ...base, body: "", tags: [], searchText: "" });
    for (let i = 0; i < 120; i++) {
      await ctx.db.insert("tasks", { ...base, description: "", status: "todo", priority: 4, labels: [], noteIds: [], searchText: "" });
      await ctx.db.insert("events", { ...base, description: "", location: "", allDay: true, start: "2026-01-01", end: "2026-01-01", timeZone: "UTC" });
      await ctx.db.insert("activity", { owner: from, actor: "a", action: "b", itemId: "c", title: "d" });
    }
    await ctx.db.insert("noteCards", { ...base, noteId, tags: [], preview: "" });
    await ctx.db.insert("files", { owner: from, storageId, name: "f", type: "t", size: 1, hash: "h" });
    await ctx.db.insert("memories", { owner: from, text: "t", from: "you", mayChange: false, kept: true, confirmedAt: 1, updatedAt: 1, version: 1 });
    await ctx.db.insert("calendarFeeds", { hash: "h", owner: from, name: "n", includeTasks: true });
    await ctx.db.insert("handoffs", { owner: from, goal: "g", summary: "s", decisions: [], nextSteps: [], openQuestions: [], taskIds: [], noteIds: [], from: "x", status: "open" });
  });
  while ((await db.mutation(internal.maintenance.renameOwners, {})) > 0);
  for (const table of owned) {
    const owners = await db.run(async (ctx) => (await ctx.db.query(table as "notes").collect()).map((r) => r.owner));
    expect([table, owners.length > 0, new Set(owners)]).toEqual([table, true, new Set(["https://mcp.navi.invalid|me"])]);
  }
});
