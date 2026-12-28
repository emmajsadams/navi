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
/** Two copies would mean forgetting one leaves AI clients reading the other. */
async function onlyOne(ctx: QueryCtx, owner: string, fact: string, except: Memory["_id"]) {
  if ((await current(ctx, owner)).some((m) => m.kept && m._id !== except && same(m.text, fact))) fail("Navi already remembers this");
}
const WAITING_FULL = `${MAX_WAITING} suggestions are already waiting for the user in Navi`;
async function room(ctx: QueryCtx, owner: string) {
  if ((await current(ctx, owner)).filter((m) => m.kept).length >= MAX_KEPT) fail(`Navi keeps at most ${MAX_KEPT} memories, because every AI reads all of them. Forget one first`);
}
const view = (m: Memory) => ({ id: m._id, text: m.text, quote: m.quote ?? null, from: m.from, mayChange: m.mayChange, checkAgain: needsCheck(m), createdAt: new Date(m._creationTime).toISOString(), confirmedAt: new Date(m.confirmedAt).toISOString(), version: m.version });

/** Newest first, and all of them, so none is out of the owner's reach. Each was discarded or forgotten one at a time, so there are never very many. */
const forgottenOnes = (ctx: QueryCtx, owner: string) => ctx.db.query("memories").withIndex("by_owner", (q) => q.eq("owner", owner).gt("forgottenAt", 0)).order("desc").collect();

/** For Navi's own apps, never for AI clients. A read-only device sees what an AI would: it can't answer what is waiting. */
export async function lists(ctx: QueryCtx, owner: string) {
  const now = await current(ctx, owner), kept = now.filter((m) => m.kept);
  if ((await ctx.auth.getUserIdentity())?.access === "read") return { waiting: [], kept: kept.map(view), forgotten: [] };
  const forgotten = await forgottenOnes(ctx, owner);
  return {
    waiting: now.filter((m) => !m.kept).map((m) => { const old = kept.find((k) => k._id === m.replaces); return { ...view(m), replaces: old ? { id: old._id, text: old.text } : null }; }),
    kept: kept.map(view), forgotten: forgotten.map((m) => ({ ...view(m), wasKept: m.kept })),
  };
}
export const list = query({ args: {}, handler: async (ctx) => lists(ctx, await requireOwner(ctx)) });

/** What AI clients read. */
export async function known(ctx: QueryCtx, owner: string) {
  return (await current(ctx, owner)).filter((m) => m.kept).map((m) => ({ id: m._id, fact: m.text, lastConfirmed: new Date(m.confirmedAt).toISOString().slice(0, 10), ...(needsCheck(m) ? { mayBeOutdated: true } : {}) }));
}
export const forClients = query({ args: {}, handler: async (ctx) => ({ aboutUser: await known(ctx, await requireOwner(ctx)) }) });

export const suggest = mutation({
  args: { text: v.string(), quote: v.optional(v.string()), mayChange: v.optional(v.boolean()), replaces: v.optional(v.string()), actor: v.string() },
  handler: async (ctx, args) => {
    const owner = await requireOwner(ctx), fact = oneLine(args.text);
    const replaces = args.replaces ? (await ownedKept(ctx, owner, args.replaces))._id : undefined;
    const now = await current(ctx, owner), already = now.find((m) => same(m.text, fact));
    // Someone suggested the same words without saying what they replace. The version changes, so a Keep pressed before seeing this is refused.
    const link = already && !already.kept && replaces && !now.some((m) => m.kept && m._id === already.replaces);
    if (link) {
      await ctx.db.patch(already._id, { replaces, updatedAt: Date.now(), version: already.version + 1 });
      await note(ctx, owner, args.actor, "suggested", already._id);
    }
    if (already) return { id: already._id, status: already.kept ? ("kept" as const) : ("waiting" as const), oldFactStays: !!replaces && !link && replaces !== already._id && replaces !== already.replaces };
    const refused = (await forgottenOnes(ctx, owner)).find((m) => !m.kept && same(m.text, fact));
    if (refused) return { id: refused._id, status: "refused" as const, oldFactStays: false };
    if (now.filter((m) => !m.kept).length >= MAX_WAITING) fail(`${WAITING_FULL}. Nothing was added; ask them to go through those first`);
    const id = await ctx.db.insert("memories", { owner, text: fact, quote: args.quote ? oneLine(args.quote, "Quote", 500) : undefined, mayChange: args.mayChange ?? false, replaces, from: args.actor.slice(0, 100), kept: false, confirmedAt: Date.now(), updatedAt: Date.now(), version: 1 });
    await note(ctx, owner, args.actor, "suggested", id);
    return { id, status: "waiting" as const, oldFactStays: false };
  },
});

/** `replaces` is a fact the owner was shown this would hide. One that only an AI named is ignored, because typing a fact shouldn't hide another. */
export const add = mutation({ args: { text: v.string(), mayChange: v.optional(v.boolean()), replaces: v.optional(v.string()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), fact = oneLine(args.text), replaces = args.replaces ? (await ownedKept(ctx, owner, args.replaces))._id : undefined;
  const suggested = (await current(ctx, owner)).find((m) => !m.kept && same(m.text, fact));
  const id = suggested?._id ?? (await ctx.db.insert("memories", { owner, text: fact, mayChange: false, from: "you", kept: false, confirmedAt: Date.now(), updatedAt: Date.now(), version: 0 }));
  return save(ctx, owner, args.actor, { ...(await ctx.db.get(id))!, replaces }, { mayChange: args.mayChange, keep: true });
}});

/** Changes a memory. Keeping a suggestion hides the fact it replaces. */
async function save(ctx: MutationCtx, owner: string, actor: string | undefined, memory: Memory, to: { text?: string; mayChange?: boolean; keep: boolean }) {
  if (memory.forgottenAt !== undefined) fail("This memory was forgotten. Restore it first");
  const fact = to.text === undefined ? memory.text : oneLine(to.text), keeps = to.keep && !memory.kept;
  if (keeps && memory.replaces) {
    const old = await ctx.db.get(memory.replaces);
    if (old && old.owner === owner && old.forgottenAt === undefined) {
      await ctx.db.patch(old._id, { forgottenAt: Date.now(), updatedAt: Date.now(), version: old.version + 1 });
      await note(ctx, owner, actor, "replaced", old._id);
    }
    // Any other suggestion to replace the old fact now replaces this one, or both would end up kept. A discarded one may be restored, and shows this then.
    for (const m of [...(await current(ctx, owner)), ...(await forgottenOnes(ctx, owner))]) if (!m.kept && m._id !== memory._id && m.replaces === memory.replaces)
      await ctx.db.patch(m._id, { replaces: memory._id, ...(m.forgottenAt === undefined ? { updatedAt: Date.now(), version: m.version + 1 } : {}) });
  }
  if (keeps) await room(ctx, owner);
  if (keeps || (memory.kept && !same(fact, memory.text))) await onlyOne(ctx, owner, fact, memory._id);
  await ctx.db.patch(memory._id, { text: fact, mayChange: to.mayChange ?? memory.mayChange, ...(keeps ? { kept: true, replaces: undefined } : {}), confirmedAt: Date.now(), updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, actor, keeps ? "kept" : to.text === undefined && to.mayChange === undefined ? "confirmed" : "edited", memory._id);
  return view((await ctx.db.get(memory._id))!);
}

/** For a memory already kept, says it is still true. */
export const keep = mutation({ args: { id: v.string(), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  return save(ctx, owner, args.actor, memory, { keep: true });
}});

/** `keep` also keeps a suggestion, so an edited one is never left half done. */
export const update = mutation({ args: { id: v.string(), text: v.optional(v.string()), mayChange: v.optional(v.boolean()), keep: v.optional(v.boolean()), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  return save(ctx, owner, args.actor, memory, { text: args.text ?? memory.text, mayChange: args.mayChange, keep: args.keep === true });
}});

/** Forgetting a suggestion turns it down; restoring it puts it back to waiting. */
export const setForgotten = mutation({ args: { id: v.string(), forgotten: v.boolean(), expectedVersion: v.optional(v.number()), actor: v.optional(v.string()) }, handler: async (ctx, args) => {
  const owner = await requireOwner(ctx), memory = await owned(ctx, owner, args.id);
  checkVersion(memory, args.expectedVersion);
  if ((memory.forgottenAt !== undefined) === args.forgotten) fail(args.forgotten ? "This memory was already forgotten" : "This memory was already restored");
  if (!args.forgotten) {
    const now = await current(ctx, owner), already = now.find((m) => same(m.text, memory.text));
    if (already) fail(already.kept ? "Navi already remembers this" : "The same fact is already waiting for you");
    if (memory.kept) {
      await room(ctx, owner);
      // These would hide it again. The version changes, so a Keep pressed before seeing that is refused.
      for (const m of now) if (!m.kept && m.replaces === memory._id) await ctx.db.patch(m._id, { updatedAt: Date.now(), version: m.version + 1 });
    }
    else if (now.filter((m) => !m.kept).length >= MAX_WAITING) fail(`${WAITING_FULL}. Go through those first`);
  }
  await ctx.db.patch(memory._id, { forgottenAt: args.forgotten ? Date.now() : undefined, updatedAt: Date.now(), version: memory.version + 1 });
  await note(ctx, owner, args.actor, args.forgotten ? (memory.kept ? "forgotten" : "refused") : "restored", memory._id);
  // What keeping it would hide, so an app can say so even before it loads the lists again.
  const old = !memory.kept && memory.replaces ? await ctx.db.get(memory.replaces) : null;
  return { ...view((await ctx.db.get(memory._id))!), replaces: old && old.owner === owner && old.kept && old.forgottenAt === undefined ? { id: old._id, text: old.text } : null };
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
