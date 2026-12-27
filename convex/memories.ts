import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { mutation, query, type MutationCtx, type QueryCtx } from "./_generated/server";
import { checkVersion, fail, log, requireOwner, text } from "./model";

/** Facts about the owner that AI clients read at the start of a conversation. Clients can only suggest one: nothing here reaches them until the owner keeps it in one of Navi's own apps. */
type Memory = Doc<"memories">;
const MAX_KEPT = 60, MAX_WAITING = 30, MAX_TEXT = 300; // all of it is read in every conversation, so it has to stay small
const CHECK_AFTER = 182 * 86_400_000;

// One line, so a fact can't pass itself off as a heading or a separate instruction.
const oneLine = (value: string, name = "Memory", max = MAX_TEXT) => text(value.replace(/\s+/g, " "), name, max);
const same = (a: string, b: string) => { const plain = (s: string) => s.toLowerCase().replace(/[.!\s]+$/, ""); return plain(a) === plain(b); };
const needsCheck = (m: Memory) => m.kept && m.mayChange && Date.now() - m.confirmedAt > CHECK_AFTER;
/** The change history outlives a deleted memory, so it never holds the text. */
const note = (ctx: MutationCtx, owner: string, actor: string | undefined, action: string, id: Memory["_id"]) => log(ctx, owner, actor, `memory.${action}`, { _id: id, title: "A memory" });

const current = (ctx: QueryCtx, owner: string) => ctx.db.query("memories").withIndex("by_owner", (q) => q.eq("owner", owner).eq("forgottenAt", undefined)).collect();
async function owned(ctx: QueryCtx, owner: string, id: string) {
  const known = ctx.db.normalizeId("memories", id), memory = known && (await ctx.db.get(known));
  return memory && memory.owner === owner ? memory : fail(`Not found: no memory with id "${id}"`);
}
async function ownedKept(ctx: QueryCtx, owner: string, id: string) {
  const memory = await owned(ctx, owner, id);
  return memory.kept && memory.forgottenAt === undefined ? memory : fail(`Not found: no memory with id "${id}"`);
}
async function room(ctx: QueryCtx, owner: string) {
  if ((await current(ctx, owner)).filter((m) => m.kept).length >= MAX_KEPT) fail(`Navi keeps at most ${MAX_KEPT} memories, because every AI reads all of them. Forget one first`);
}
const view = (m: Memory) => ({ id: m._id, text: m.text, quote: m.quote ?? null, from: m.from, mayChange: m.mayChange, checkAgain: needsCheck(m), createdAt: new Date(m._creationTime).toISOString(), confirmedAt: new Date(m.confirmedAt).toISOString(), version: m.version });

/** For Navi's own apps, never for AI clients. */
export async function lists(ctx: QueryCtx, owner: string) {
  const now = await current(ctx, owner), kept = now.filter((m) => m.kept);
  const forgotten = await ctx.db.query("memories").withIndex("by_owner", (q) => q.eq("owner", owner).gt("forgottenAt", 0)).order("desc").take(100);
  return {
    waiting: now.filter((m) => !m.kept).map((m) => { const old = kept.find((k) => k._id === m.replaces); return { ...view(m), replaces: old ? { id: old._id, text: old.text } : null }; }),
    kept: kept.map(view), forgotten: forgotten.map((m) => ({ ...view(m), wasKept: m.kept })),
  };
}
export const list = query({ args: {}, handler: async (ctx) => lists(ctx, await requireOwner(ctx)) });

/** What AI clients read. */
export async function known(ctx: QueryCtx, owner: string) {
  return (await current(ctx, owner)).filter((m) => m.kept).map((m) => ({ id: m._id, fact: m.text, since: new Date(m.confirmedAt).toISOString().slice(0, 10), ...(needsCheck(m) ? { mayBeOutdated: true } : {}) }));
}
export const forClients = query({ args: {}, handler: async (ctx) => ({ aboutUser: await known(ctx, await requireOwner(ctx)) }) });

export const suggest = mutation({
  args: { text: v.string(), quote: v.optional(v.string()), mayChange: v.optional(v.boolean()), replaces: v.optional(v.string()), actor: v.string() },
  handler: async (ctx, args) => {
    const owner = await requireOwner(ctx), fact = oneLine(args.text);
    const replaces = args.replaces ? (await ownedKept(ctx, owner, args.replaces))._id : undefined;
    const now = await current(ctx, owner), already = now.find((m) => same(m.text, fact));
    if (already) return { id: already._id, status: already.kept ? ("kept" as const) : ("waiting" as const) };
    const refused = (await ctx.db.query("memories").withIndex("by_owner", (q) => q.eq("owner", owner).gt("forgottenAt", 0)).order("desc").take(500)).find((m) => !m.kept && same(m.text, fact));
    if (refused) return { id: refused._id, status: "refused" as const };
    if (now.filter((m) => !m.kept).length >= MAX_WAITING) fail(`${MAX_WAITING} suggestions are already waiting for the user in Navi. Nothing was added; ask them to go through those first`);
    const id = await ctx.db.insert("memories", { owner, text: fact, quote: args.quote ? oneLine(args.quote, "Quote", 500) : undefined, mayChange: args.mayChange ?? false, replaces, from: args.actor.slice(0, 100), kept: false, confirmedAt: Date.now(), updatedAt: Date.now(), version: 1 });
    await note(ctx, owner, args.actor, "suggested", id);
    return { id, status: "waiting" as const };
  },
});

export const add = mutation({ args: { text: v.string(), mayChange: v.optional(v.boolean()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), fact = oneLine(args.text);
  if ((await current(ctx, owner)).some((m) => m.kept && same(m.text, fact))) fail("Navi already remembers this");
  await room(ctx, owner);
  const id = await ctx.db.insert("memories", { owner, text: fact, mayChange: args.mayChange ?? false, from: "you", kept: true, confirmedAt: Date.now(), updatedAt: Date.now(), version: 1 });
  await note(ctx, owner, args.actor, "kept", id);
  return view((await ctx.db.get(id))!);
}});

/** Hides the fact this suggestion replaces and checks there is room for it. */
async function makeRoom(ctx: MutationCtx, owner: string, actor: string | undefined, memory: Memory) {
  if (memory.kept) return;
  const old = memory.replaces && (await ctx.db.get(memory.replaces));
  if (old && old.owner === owner && old.forgottenAt === undefined) {
    await ctx.db.patch(old._id, { forgottenAt: Date.now(), updatedAt: Date.now(), version: old.version + 1 });
    await note(ctx, owner, actor, "replaced", old._id);
  }
  await room(ctx, owner);
}

/** Keeps a suggestion, which hides the fact it replaces. For one already kept, says it is still true. */
export const keep = mutation({ args: { id: v.string(), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  if (memory.forgottenAt !== undefined) fail("This memory was forgotten. Restore it first");
  await makeRoom(ctx, owner, args.actor, memory);
  await ctx.db.patch(memory._id, { kept: true, replaces: undefined, confirmedAt: Date.now(), updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, args.actor, memory.kept ? "confirmed" : "kept", memory._id);
  return view((await ctx.db.get(memory._id))!);
}});

/** `keep` also keeps a suggestion, so an edited one is never left half done. */
export const update = mutation({ args: { id: v.string(), text: v.optional(v.string()), mayChange: v.optional(v.boolean()), keep: v.optional(v.boolean()), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  if (memory.forgottenAt !== undefined) fail("This memory was forgotten. Restore it first");
  const keeps = args.keep === true && !memory.kept;
  if (keeps) await makeRoom(ctx, owner, args.actor, memory);
  await ctx.db.patch(memory._id, { text: args.text === undefined ? memory.text : oneLine(args.text), mayChange: args.mayChange ?? memory.mayChange, ...(keeps ? { kept: true, replaces: undefined } : {}), confirmedAt: Date.now(), updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, args.actor, keeps ? "kept" : "edited", memory._id);
  return view((await ctx.db.get(memory._id))!);
}});

/** Forgetting a suggestion turns it down; restoring it puts it back to waiting. */
export const setForgotten = mutation({ args: { id: v.string(), forgotten: v.boolean(), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  if ((memory.forgottenAt !== undefined) === args.forgotten) fail(args.forgotten ? "This memory was already forgotten" : "This memory was already restored");
  if (!args.forgotten && memory.kept) await room(ctx, owner);
  await ctx.db.patch(memory._id, { forgottenAt: args.forgotten ? Date.now() : undefined, updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, args.actor, args.forgotten ? (memory.kept ? "forgotten" : "refused") : "restored", memory._id);
  return view((await ctx.db.get(memory._id))!);
}});

/** What an AI client may do when the user asks it to forget something. The owner can still restore it. */
export const forgetKept = mutation({ args: { id: v.string(), actor: v.string() }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await ownedKept(ctx, owner, args.id);
  await ctx.db.patch(memory._id, { forgottenAt: Date.now(), updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, args.actor, "forgotten", memory._id);
  return { id: memory._id, forgotten: memory.text };
}});

export const remove = mutation({ args: { id: v.string(), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  if (memory.forgottenAt === undefined) fail("Forget it first, then delete it for good");
  await ctx.db.delete(memory._id);
  await note(ctx, owner, args.actor, "deleted", memory._id);
  return { id: memory._id };
}});
