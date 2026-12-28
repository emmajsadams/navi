import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import { ConvexHttpClient } from "convex/browser";
import { httpRouter } from "convex/server";
import { ConvexError } from "convex/values";
import { accounts, challenge, connectorFrom, issuerUrl, JWT, personFrom, resourceMetadata } from "../lib/account";
import { addDays, toICS } from "../lib/calendar";
import { dateIn, sha256, signOwner } from "../lib/token";
import { describeFailure } from "../lib/log";
import { createServer, type Backend } from "../mcp/server";
import { api, internal } from "./_generated/api";
import { MAX_FILE } from "./files";
import { httpAction, type ActionCtx } from "./_generated/server";
import type { Id } from "./_generated/dataModel";

const refuse = (status: number, message: string, headers: Record<string, string> = {}) =>
  new Response(JSON.stringify({ jsonrpc: "2.0", id: null, error: { code: -32000, message } }), { status, headers: { "content-type": "application/json", ...headers } });

async function authenticate(ctx: ActionCtx, request: Request) {
  const secret = /^Bearer ((?:navi|luma)_[A-Za-z0-9_-]{43})$/.exec(request.headers.get("authorization") ?? "")?.[1];
  return secret ? await ctx.runMutation(internal.tokens.authenticate, { hash: await sha256(secret) }) : null;
}
const BUSY = "Too many requests from this device. Wait a minute and try again", LATER = { "retry-after": "60" };
/** Claude, ChatGPT and others that the admin let in through their account, rather than with a device token. MCP only. */
async function connector(ctx: ActionCtx, request: Request) {
  const token = /^Bearer (.+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "", settings = accounts();
  if (!settings || !JWT.test(token)) return null;
  const web = issuerUrl(process.env.NAVI_WEB_ORIGIN);
  const found = await connectorFrom(token, settings, [`${process.env.CONVEX_SITE_URL}/mcp`, ...(web ? [`${web}/api/mcp`] : [])]);
  if (!found) return null;
  if (found.blocked) return "blocked" as const;
  const admin = await ctx.runMutation(internal.tokens.connector, { issuer: settings.issuer, subject: found.subject });
  return admin === "busy" ? admin : admin ? { ...admin, name: found.name } : ("stranger" as const);
}
/** Data calls go through the same verified-identity checks as everything else. */
async function connect(token: { subject: string; readOnly: boolean }) {
  const convex = new ConvexHttpClient(process.env.CONVEX_CLOUD_URL!, { logger: false });
  convex.setAuth(await signOwner(atob(process.env.NAVI_SIGNING_KEY!), token.subject, "5m", token.readOnly));
  return convex as unknown as Backend;
}

/** Stateless MCP over HTTP. The access token picks the owner. */
const METADATA = "/.well-known/oauth-protected-resource/mcp";
const mcp = httpAction(async (ctx, request) => {
  const token = (await authenticate(ctx, request)) ?? (await connector(ctx, request));
  if (!token) return refuse(401, "Missing, invalid or revoked Navi access token", { "www-authenticate": challenge(accounts() && `${process.env.CONVEX_SITE_URL}${METADATA}`) });
  if (token === "blocked") return refuse(403, "The owner blocked this connector in Navi");
  if (token === "stranger") return refuse(403, "This account can't use Navi. If it is yours, sign in to Navi in a browser once, then try again");
  if (token === "busy") return refuse(429, BUSY, LATER);
  if (request.method !== "POST") return refuse(405, "Use POST", { allow: "POST" });
  const body = await request.text();
  if (body.length > 2_000_000) return refuse(413, "Request too large");

  let client: Promise<Backend> | undefined;
  const server = createServer({ backend: () => (client ??= connect(token)), today: () => dateIn(token.timeZone), timeZone: () => token.timeZone, actor: token.name, readOnly: token.readOnly });
  const transport = new WebStandardStreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  await server.connect(transport);
  return transport.handleRequest(new Request(request.url, { method: "POST", headers: request.headers, body }));
});

const queries = { snapshot: api.web.snapshot, note: api.notes.get, notes: api.notes.find, events: api.events.find, event: api.events.get, feeds: api.feeds.list, memories: api.memories.list };
const mutations = {
  createTasks: api.tasks.create, updateTasks: api.tasks.update, createNote: api.notes.create, updateNote: api.notes.update, moveFolder: api.notes.moveFolder,
  createEvents: api.events.create, updateEvents: api.events.update, setTrashed: api.workspace.setTrashed, createFeed: api.feeds.create, revokeFeed: api.feeds.revoke, uploadUrl: api.files.uploadUrl, addFile: api.files.add,
  // Keeping a memory is only possible here, never over MCP, so that an AI can't approve what it suggested.
  addMemory: api.memories.add, keepMemory: api.memories.keep, updateMemory: api.memories.update, forgetMemory: api.memories.setForgotten, deleteMemory: api.memories.remove,
};
/** Access tokens on the Settings page. These need more than a working token: see tokens.ts. */
const tokenCalls = {
  tokens: (ctx: ActionCtx, session: Id<"accessTokens">) => ctx.runQuery(internal.tokens.mine, { session }),
  createToken: (ctx: ActionCtx, session: Id<"accessTokens">, { hash, name, readOnly, days }: Record<string, unknown>) => ctx.runMutation(internal.tokens.make, { session, hash, name, readOnly, days }),
  revokeToken: (ctx: ActionCtx, session: Id<"accessTokens">, { id }: Record<string, unknown>) => ctx.runMutation(internal.tokens.revokeMine, { session, id }),
};
const json = (status: number, body: unknown, headers: Record<string, string> = {}) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...headers } });
const READ_ONLY = "This device can only read Navi, so nothing was changed.";
const own = <T extends object>(from: T, key: unknown) => (typeof key === "string" && Object.hasOwn(from, key) ? from[key as keyof T] : undefined);

/** What the web app's server calls. Same tokens as MCP; only the functions above can be reached. */
const web = httpAction(async (ctx, request) => {
  const token = await authenticate(ctx, request);
  if (!token) return json(401, { error: "Signed out" });
  if (token === "busy") return json(429, { error: `${BUSY}.` }, LATER);
  const text = await request.text();
  if (text.length > 2_000_000) return json(413, { error: "Too large to save" });
  let call: { fn?: unknown; args?: unknown };
  try { call = JSON.parse(text); } catch { return json(400, { error: "Bad request" }); }
  const query = own(queries, call?.fn), mutation = own(mutations, call?.fn), tokenCall = own(tokenCalls, call?.fn);
  if (!query && !mutation && !tokenCall) return json(400, { error: "Unknown function" });
  if (mutation && token.readOnly) return json(403, { error: READ_ONLY });
  const args = { ...(call.args as object) } as Record<string, unknown>;
  if (mutation && !/Feed$|File$|^uploadUrl$/.test(call.fn as string)) args.actor = token.name;
  if (call.fn === "updateTasks") args.today = dateIn(token.timeZone);
  try {
    if (tokenCall) {
      const value = await tokenCall(ctx, token.id, args);
      return value === null ? json(403, { error: "To manage access tokens, sign in to Navi with your account." }) : json(200, { value });
    }
    const db = await connect(token);
    return json(200, { value: query ? await db.query(query, args as never) : await db.mutation(mutation!, args as never) });
  } catch (cause) {
    if (cause instanceof ConvexError) return json(409, { error: String(cause.data) });
    console.error(`[navi] web ${String(call.fn)} failed: ${describeFailure(cause)}`);
    return json(500, { error: "Navi could not complete this. It may not have been saved." });
  }
});

/** Images and files in notes. The same tokens as everything else; the owner is checked by the functions called. */
const upload = httpAction(async (ctx, request) => {
  const token = await authenticate(ctx, request);
  if (!token) return json(401, { error: "Signed out" });
  if (token === "busy") return json(429, { error: `${BUSY}.` }, LATER);
  if (token.readOnly) return json(403, { error: READ_ONLY });
  const bytes = await request.arrayBuffer();
  if (!bytes.byteLength) return json(400, { error: "This file is empty" });
  if (bytes.byteLength > MAX_FILE) return json(413, { error: "Files can be at most 20 MB" });
  const type = request.headers.get("content-type") ?? "application/octet-stream";
  let name = "file";
  try { name = decodeURIComponent(request.headers.get("x-file-name") ?? "file"); } catch { /* keep the default */ }
  const hash = [...new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))].map((b) => b.toString(16).padStart(2, "0")).join("");
  const db = await connect(token), known = await db.query(api.files.byHash, { hash });
  if (known) return json(200, { value: known });
  const storageId = await ctx.storage.store(new Blob([bytes], { type }));
  try { return json(200, { value: await db.mutation(api.files.add, { storageId, name, type, hash }) }); }
  catch (cause) { await ctx.storage.delete(storageId); console.error(`[navi] upload failed: ${describeFailure(cause)}`); return json(500, { error: "Navi could not keep this file." }); }
});
const download = httpAction(async (ctx, request) => {
  const token = await authenticate(ctx, request);
  if (!token) return new Response("Signed out", { status: 401 });
  if (token === "busy") return new Response(BUSY, { status: 429, headers: LATER });
  const file = await (await connect(token)).query(api.files.get, { id: new URL(request.url).pathname.split("/").pop()! });
  const blob = file && (await ctx.storage.get(file.storageId));
  if (!blob) return new Response("Not found", { status: 404 });
  return new Response(blob, { headers: { "content-type": file.type, "x-file-name": encodeURIComponent(file.name), "cache-control": "private, no-store" } });
});

/** A calendar file for Apple Calendar and others. They cannot send a token, so the secret is in the link; it can only read the calendar. */
const feed = httpAction(async (ctx, request) => {
  const missing = () => new Response("Not found", { status: 404 });
  const secret = /\/feed\/([A-Za-z0-9_-]{43})\.ics$/.exec(new URL(request.url).pathname)?.[1];
  const found = secret ? await ctx.runQuery(internal.feeds.read, { hash: await sha256(secret) }) : null;
  if (!found) return missing();
  await ctx.runMutation(internal.feeds.used, { id: found.id });
  const today = new Date().toISOString().slice(0, 10);
  return new Response(toICS(found.name, found.events, found.tasks, addDays(today, -365), addDays(today, 550)), {
    headers: { "content-type": "text/calendar; charset=utf-8", "cache-control": "private, no-store", "content-disposition": 'inline; filename="navi.ics"' },
  });
});

/** The web app's server calls this after someone signs in with an account, in a browser or in one of Navi's own apps, which say which `device` they are. */
const signIn = httpAction(async (ctx, request) => {
  const settings = accounts();
  if (!settings) return json(503, { error: "Signing in with an account is off" });
  const { idToken, timeZone, device } = ((await request.json().catch(() => null)) ?? {}) as { idToken?: unknown; timeZone?: unknown; device?: unknown };
  const person = typeof idToken === "string" && idToken.length < 10_000 ? await personFrom(idToken, settings) : null;
  if (!person) return json(401, { error: "That sign-in is not valid" });
  if (!person.allowed) await ctx.runMutation(internal.tokens.refused, { issuer: settings.issuer, subject: person.subject });
  if (!person.allowed) return json(403, { error: "This account can't use Navi" });
  let zone = "UTC";
  try { zone = new Intl.DateTimeFormat("en-US", { timeZone: String(timeZone) }).resolvedOptions().timeZone; } catch { /* keep UTC */ }
  const token = `navi_${btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "")}`;
  const expiresAt = await ctx.runMutation(internal.tokens.signedIn, { hash: await sha256(token), issuer: settings.issuer, subject: person.subject, email: person.email, timeZone: zone, name: device === "iphone" || device === "mac" ? device : "web" });
  return json(200, { token, expiresAt });
});
const signOut = httpAction(async (ctx, request) => {
  const secret = /^Bearer (navi_[A-Za-z0-9_-]{43})$/.exec(request.headers.get("authorization") ?? "")?.[1];
  if (secret) await ctx.runMutation(internal.tokens.signOut, { hash: await sha256(secret) });
  return json(200, { ok: true });
});
const metadata = httpAction(async () => {
  const settings = accounts();
  return settings ? json(200, resourceMetadata(`${process.env.CONVEX_SITE_URL}/mcp`, settings.issuer), { "access-control-allow-origin": "*" }) : json(404, { error: "Not found" });
});

const http = httpRouter();
http.route({ path: "/session", method: "POST", handler: signIn });
http.route({ path: "/session", method: "DELETE", handler: signOut });
http.route({ path: METADATA, method: "GET", handler: metadata });
for (const method of ["GET", "POST", "DELETE"] as const) http.route({ path: "/mcp", method, handler: mcp });
http.route({ path: "/app", method: "POST", handler: web });
http.route({ path: "/files", method: "POST", handler: upload });
http.route({ pathPrefix: "/files/", method: "GET", handler: download });
http.route({ pathPrefix: "/feed/", method: "GET", handler: feed });
export default http;
