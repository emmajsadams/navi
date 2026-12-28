import { v } from "convex/values";
import { adminEmail } from "../lib/account";
import type { Doc, Id } from "./_generated/dataModel";
import { internalMutation, internalQuery, type MutationCtx, type QueryCtx } from "./_generated/server";
import { fail, text } from "./model";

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
/** Whose account a browser session or a token made in Settings depends on. Null for tokens made with the command. */
const accountOf = (token: Doc<"accessTokens">) => token.account ?? token.madeBy ?? null;
/** About 960 requests a minute for one token, counted in 16 parts. Far above normal use. It slows a runaway client but does not stop one: at this rate the month's allowance lasts hours, and refused requests count too. */
const SHARDS = 16, PER_SHARD = 60;
async function withinLimit(ctx: MutationCtx, token: string) {
  const minute = Math.floor(Date.now() / 60_000), shard = Math.floor(Math.random() * SHARDS);
  const count = await ctx.db.query("tokenUse").withIndex("by_token", (q) => q.eq("token", token).eq("shard", shard)).unique();
  const used = count?.minute === minute ? count.used : 0;
  if (used >= PER_SHARD) return false;
  if (count) await ctx.db.patch(count._id, { minute, used: used + 1 });
  else await ctx.db.insert("tokenUse", { token, shard, minute, used: 1 });
  return true;
}
const SESSION = 90 * 86_400_000;
export const authenticate = internalMutation({
  args: { hash: v.string() },
  handler: async (ctx, { hash }) => {
    const token = await ctx.db.query("accessTokens").withIndex("by_hash", (q) => q.eq("hash", hash)).unique();
    if (!token || token.revokedAt !== undefined) return null;
    const now = Date.now();
    if (token.expiresAt !== undefined && token.expiresAt <= now) return null;
    if (accountOf(token) !== null && accountOf(token) !== adminEmail()) {
      if (adminEmail()) await ctx.db.patch(token._id, { revokedAt: now }); // or it would work again if the setting were changed back
      return null;
    }
    if (!(await withinLimit(ctx, token._id))) return "busy" as const;
    // Navi's own apps stay signed in while they are used. A browser may be a shared one, so its session ends on the day it was given.
    const renew = token.account !== undefined && token.name !== "web";
    if (now - (token.lastUsedAt ?? 0) > 3600_000) await ctx.db.patch(token._id, { lastUsedAt: now, ...(renew ? { expiresAt: now + SESSION } : {}) });
    return { id: token._id, subject: token.subject, name: token.name, timeZone: token.timeZone, readOnly: token.readOnly ?? false };
  },
});
/** Forgets an account that is no longer the admin's: its connectors stop, and so do the browsers and apps it signed in and the tokens it made there. */
async function forget(ctx: MutationCtx, account: Doc<"accounts">) {
  await ctx.db.delete(account._id);
  for (const t of await ctx.db.query("accessTokens").collect()) if (accountOf(t) === account.email && t.revokedAt === undefined) await ctx.db.patch(t._id, { revokedAt: Date.now() });
}
/** The admin signed in with their account, which http.ts has checked. Gives that browser or app its own token. Only the account that did this last counts as the admin. */
export const signedIn = internalMutation({
  args: { hash: v.string(), issuer: v.string(), subject: v.string(), email: v.string(), timeZone: v.string(), name: v.string() },
  handler: async (ctx, { hash, timeZone, name, ...person }) => {
    if (person.email !== adminEmail()) throw new Error("Not the admin");
    let known: Doc<"accounts"> | undefined;
    for (const account of await ctx.db.query("accounts").collect()) {
      if (account.issuer === person.issuer && account.subject === person.subject && account.email === person.email) known = account;
      else await forget(ctx, account);
    }
    if (known) await ctx.db.patch(known._id, { timeZone, signedInAt: Date.now() });
    else await ctx.db.insert("accounts", { ...person, timeZone, signedInAt: Date.now() });
    const expiresAt = Date.now() + SESSION;
    await ctx.db.insert("accessTokens", { hash, subject: "me", name, timeZone, expiresAt, account: person.email });
    return expiresAt;
  },
});
/** The account service vouched for someone who is not the admin. If they were before, their email has changed since. */
export const refused = internalMutation({ args: { issuer: v.string(), subject: v.string() }, handler: async (ctx, { issuer, subject }) => {
  const account = await ctx.db.query("accounts").withIndex("by_subject", (q) => q.eq("issuer", issuer).eq("subject", subject)).unique();
  if (account) await forget(ctx, account);
  return null;
}});
/** Ends a session made by signing in with an account. A token made for a device can be used elsewhere, so it is left alone. */
export const signOut = internalMutation({ args: { hash: v.string() }, handler: async (ctx, { hash }) => {
  const token = await ctx.db.query("accessTokens").withIndex("by_hash", (q) => q.eq("hash", hash)).unique();
  if (token && token.account !== undefined && token.revokedAt === undefined) await ctx.db.patch(token._id, { revokedAt: Date.now() });
  return null;
}});
/** Whether a connector's account is the admin, as last seen when they signed in. */
export const connector = internalMutation({ args: { issuer: v.string(), subject: v.string() }, handler: async (ctx, { issuer, subject }) => {
  const account = await ctx.db.query("accounts").withIndex("by_subject", (q) => q.eq("issuer", issuer).eq("subject", subject)).unique();
  if (!account) return null;
  if (account.email !== adminEmail()) { if (adminEmail()) await forget(ctx, account); return null; }
  return (await withinLimit(ctx, `${issuer}|${subject}`)) ? { subject: "me", timeZone: account.timeZone, readOnly: false } : ("busy" as const);
}});
export const list = internalQuery({ args: {}, handler: async (ctx) =>
  (await ctx.db.query("accessTokens").collect()).map((t) => ({ name: t.name, subject: t.subject, timeZone: t.timeZone, access: t.readOnly ? "read" : "full", expires: t.expiresAt ? new Date(t.expiresAt).toISOString() : null, created: new Date(t._creationTime).toISOString(), lastUsed: t.lastUsedAt ? new Date(t.lastUsedAt).toISOString() : null, revoked: t.revokedAt !== undefined })) });
export const revoke = internalMutation({ args: { name: v.string() }, handler: async (ctx, { name }) => {
  const live = (await ctx.db.query("accessTokens").collect()).filter((t) => t.name === name && t.revokedAt === undefined);
  for (const t of live) await ctx.db.patch(t._id, { revokedAt: Date.now() });
  return live.length;
}});

// Access tokens on the Settings page. http.ts passes the caller's own token id as `session`, never one from the request.
const working = (t: Doc<"accessTokens">, now = Date.now()) => t.revokedAt === undefined && (t.expiresAt === undefined || t.expiresAt > now);
/** Only a browser signed in with the admin's account. Any other token is refused, also a signed-in app's, so a stolen one cannot make more. */
async function manager(ctx: QueryCtx, id: Id<"accessTokens">) {
  const session = await ctx.db.get(id);
  return session && session.name === "web" && session.account !== undefined && session.account === adminEmail() && working(session) ? session : null;
}
export const mine = internalQuery({ args: { session: v.id("accessTokens") }, handler: async (ctx, { session }) => {
  if (!(await manager(ctx, session))) return null;
  return (await ctx.db.query("accessTokens").order("desc").collect()).filter((t) => working(t)).map((t) => ({
    id: t._id, name: t.name, kind: t.account === undefined ? ("token" as const) : t.name === "web" ? ("browser" as const) : ("app" as const), here: t._id === session, readOnly: t.readOnly ?? false, createdAt: t._creationTime, expiresAt: t.expiresAt ?? null, lastUsedAt: t.lastUsedAt ?? null,
  })).sort((a, b) => Number(a.kind !== "token") - Number(b.kind !== "token"));
}});
const MOST = 50;
/** The hidden joiner inside emoji such as 👩‍💻. */
const JOINED = /(?<=\p{Extended_Pictographic}[\u{FE0F}\u{1F3FB}-\u{1F3FF}]?)\u200D(?=\p{Extended_Pictographic})/gu;
export const make = internalMutation({
  args: { session: v.id("accessTokens"), hash: v.optional(v.any()), name: v.optional(v.any()), readOnly: v.optional(v.any()), days: v.optional(v.any()) },
  handler: async (ctx, args) => {
    const session = await manager(ctx, args.session);
    if (!session) return null;
    if (typeof args.hash !== "string" || !/^[0-9a-f]{64}$/.test(args.hash)) fail("hash must be SHA-256 hex; never send the token itself");
    const name = text(typeof args.name === "string" ? args.name : "", "Name", 60);
    if (/\p{C}/u.test(name.replace(JOINED, ""))) fail("Name can’t have line breaks or hidden characters");
    if (name.toLowerCase() === "web") fail("Choose another name. “web” means your signed-in browsers");
    if (["iphone", "mac"].includes(name.toLowerCase())) fail(`Choose another name. “${name}” means Navi’s own app there`);
    if (typeof args.readOnly !== "boolean") fail("Choose what this token can do");
    if (args.days !== null && !(Number.isInteger(args.days) && args.days >= 1 && args.days <= 365)) fail("A token can last 1 to 365 days, or until you revoke it");
    if (await ctx.db.query("accessTokens").withIndex("by_hash", (q) => q.eq("hash", args.hash)).first()) fail("Something went wrong. Try again");
    const tokens = (await ctx.db.query("accessTokens").collect()).filter((t) => t.account === undefined && working(t));
    if (tokens.some((t) => t.name === name)) fail(`There is already a token named ${name}`);
    if (tokens.length >= MOST) fail(`You can have at most ${MOST} tokens. Revoke one first`);
    await ctx.db.insert("accessTokens", { hash: args.hash, subject: session.subject, name, timeZone: session.timeZone, madeBy: session.account, ...(args.readOnly ? { readOnly: true } : {}), ...(args.days === null ? {} : { expiresAt: Date.now() + args.days * 86_400_000 }) });
    return true;
  },
});
export const revokeMine = internalMutation({ args: { session: v.id("accessTokens"), id: v.optional(v.any()) }, handler: async (ctx, { session, id }) => {
  if (!(await manager(ctx, session))) return null;
  const found = ctx.db.normalizeId("accessTokens", String(id)), token = found && (await ctx.db.get(found));
  if (!token) return fail("Not found: no such token");
  if (token.revokedAt === undefined) await ctx.db.patch(token._id, { revokedAt: Date.now() });
  return true;
}});
