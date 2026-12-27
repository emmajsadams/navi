import { internalMutation, internalQuery } from "./_generated/server";
import { v } from "convex/values";

// Internal: reachable only from Navi's own server code and the deployment owner's CLI.
export const create = internalMutation({
  args: { hash: v.string(), subject: v.string(), name: v.string(), timeZone: v.string(), readOnly: v.optional(v.boolean()), expiresAt: v.optional(v.number()) },
  handler: async (ctx, args) => {
    if (!/^[0-9a-f]{64}$/.test(args.hash)) throw new Error("hash must be SHA-256 hex; never send the token itself");
    new Intl.DateTimeFormat("en-US", { timeZone: args.timeZone }); // throws on an unknown zone
    await ctx.db.insert("accessTokens", args);
    return null;
  },
});
/** About 960 requests a minute for one token, counted in 16 parts. Far above normal use. It slows a runaway client but does not stop one: at this rate the month's allowance lasts hours, and refused requests count too. */
const SHARDS = 16, PER_SHARD = 60;
export const authenticate = internalMutation({
  args: { hash: v.string() },
  handler: async (ctx, { hash }) => {
    const token = await ctx.db.query("accessTokens").withIndex("by_hash", (q) => q.eq("hash", hash)).unique();
    if (!token || token.revokedAt !== undefined) return null;
    const now = Date.now(), minute = Math.floor(now / 60_000);
    if (token.expiresAt !== undefined && token.expiresAt <= now) return null;
    const shard = Math.floor(Math.random() * SHARDS);
    const count = await ctx.db.query("tokenUse").withIndex("by_token", (q) => q.eq("token", token._id).eq("shard", shard)).unique();
    const used = count?.minute === minute ? count.used : 0;
    if (used >= PER_SHARD) return "busy" as const;
    if (count) await ctx.db.patch(count._id, { minute, used: used + 1 });
    else await ctx.db.insert("tokenUse", { token: token._id, shard, minute, used: 1 });
    if (now - (token.lastUsedAt ?? 0) > 3600_000) await ctx.db.patch(token._id, { lastUsedAt: now });
    return { subject: token.subject, name: token.name, timeZone: token.timeZone, readOnly: token.readOnly ?? false };
  },
});
export const list = internalQuery({ args: {}, handler: async (ctx) =>
  (await ctx.db.query("accessTokens").collect()).map((t) => ({ name: t.name, subject: t.subject, timeZone: t.timeZone, access: t.readOnly ? "read" : "full", expires: t.expiresAt ? new Date(t.expiresAt).toISOString() : null, created: new Date(t._creationTime).toISOString(), lastUsed: t.lastUsedAt ? new Date(t.lastUsedAt).toISOString() : null, revoked: t.revokedAt !== undefined })) });
export const revoke = internalMutation({ args: { name: v.string() }, handler: async (ctx, { name }) => {
  const live = (await ctx.db.query("accessTokens").collect()).filter((t) => t.name === name && t.revokedAt === undefined);
  for (const t of live) await ctx.db.patch(t._id, { revokedAt: Date.now() });
  return live.length;
}});
/** After an older backup is restored: tokens and calendar links revoked since it was made. */
export const revokeAgain = internalMutation({ args: { rows: v.array(v.object({ hash: v.string(), revokedAt: v.number() })) }, handler: async (ctx, { rows }) => {
  for (const { hash, revokedAt } of rows) for (const table of ["accessTokens", "calendarFeeds"] as const) {
    const row = await ctx.db.query(table).withIndex("by_hash", (q) => q.eq("hash", hash)).unique();
    if (row && row.revokedAt === undefined) await ctx.db.patch(row._id, { revokedAt });
  }
  return null;
}});
