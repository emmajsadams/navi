import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, expect, test, vi } from "vitest";
import { POST } from "../../app/api/mcp/route";
import { differences, newBackup, pruneBackups, readBackup, restoreBackup, type Backup } from "../../lib/backup";
import { appOrigins } from "../../lib/setup";
import { parseTokenOptions } from "../../lib/token-command";

afterEach(() => { vi.unstubAllEnvs(); vi.unstubAllGlobals(); });
const bearer = `Bearer navi_${"a".repeat(43)}`;
const request = (headers: Record<string, string> = {}, body = "{}") => new Request("https://navi.test/api/mcp", { method: "POST", headers: { "content-type": "application/json", accept: "application/json, text/event-stream", ...headers }, body });

test("/api/mcp passes the token and answer through, and nothing else about the caller", async () => {
  vi.stubEnv("NAVI_SITE_URL", "https://db.test");
  const backend = vi.fn(async (_url: string, _init: RequestInit) => new Response('{"ok":1}', { status: 200, headers: { "content-type": "application/json", "x-internal": "1" } }));
  vi.stubGlobal("fetch", backend);
  const answer = await POST(request({ authorization: bearer, cookie: "navi_session=x", "mcp-protocol-version": "2025-11-25" }, '{"a":1}'));
  expect(await answer.json()).toEqual({ ok: 1 });
  expect(answer.headers.get("x-internal")).toBeNull();
  expect(answer.headers.get("cache-control")).toBe("no-store");
  const [url, init] = backend.mock.calls[0], sent = new Headers(init.headers);
  expect(url).toBe("https://db.test/mcp");
  expect(sent.get("authorization")).toBe(bearer);
  expect(sent.get("mcp-protocol-version")).toBe("2025-11-25");
  expect(sent.get("cookie")).toBeNull();
});
test("/api/mcp refuses without a token or a backend, without calling anything", async () => {
  const backend = vi.fn(); vi.stubGlobal("fetch", backend);
  vi.stubEnv("NAVI_SITE_URL", "");
  expect((await POST(request({ authorization: bearer }))).status).toBe(503);
  vi.stubEnv("NAVI_SITE_URL", "https://db.test");
  const signedOut = await POST(request({ cookie: `navi_session=navi_${"a".repeat(43)}` }));
  expect(signedOut.status).toBe(401);
  expect(signedOut.headers.get("www-authenticate")).toContain("Bearer");
  expect(backend).not.toHaveBeenCalled();
});
test("the browser may upload only to this deployment's own database", () => {
  expect(appOrigins("https://some-name-1.convex.site")).toEqual(["https://some-name-1.convex.cloud"]);
  expect(appOrigins("https://some-name-1.eu-west-1.convex.site")).toEqual(["https://some-name-1.eu-west-1.convex.cloud"]);
  expect(appOrigins("http://127.0.0.1:3211")).toEqual([]);
  expect(appOrigins(undefined)).toEqual([]);
});
test("token options", () => {
  expect(parseTokenOptions(["phone"], 0)).toEqual({ name: "phone" });
  expect(parseTokenOptions(["phone", "--read-only", "--days", "2", "Europe/Paris"], 1000)).toEqual({ name: "phone", readOnly: true, expiresAt: 1000 + 2 * 86_400_000, timeZone: "Europe/Paris" });
  for (const bad of [[], ["no spaces"], ["a", "--days", "0"], ["a", "--days"], ["a", "--red-only"], ["a", "Not/AZone"]]) expect(() => parseTokenOptions(bad, 0), bad.join(" ")).toThrow();
});

function backup(tables: Record<string, object[]>, files: Record<string, string>) {
  const dir = mkdtempSync(join(tmpdir(), "navi-test-"));
  for (const [name, rows] of Object.entries(tables)) { mkdirSync(join(dir, name)); writeFileSync(join(dir, name, "documents.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n")); }
  mkdirSync(join(dir, "_storage"));
  writeFileSync(join(dir, "_storage/documents.jsonl"), Object.keys(files).map((id) => JSON.stringify({ _id: id })).join("\n"));
  for (const [id, bytes] of Object.entries(files)) writeFileSync(join(dir, "_storage", `${id}.png`), bytes);
  try { return readBackup(dir); } finally { rmSync(dir, { recursive: true }); }
}
const hash = (s: string) => createHash("sha256").update(s).digest("hex");
test("comparing backups finds missing, extra and changed rows and files", () => {
  const files = { f1: "picture" }, base = { tasks: [{ _id: "1", title: "a", n: 1 }, { _id: "2", title: "b" }], files: [{ _id: "x", storageId: "f1", hash: hash("picture") }] };
  expect(differences(backup(base, files), backup({ ...base, tasks: [{ title: "b", _id: "2" }, { n: 1, title: "a", _id: "1" }] }, files))).toEqual([]);
  expect(differences(backup(base, files), backup({ ...base, tasks: [base.tasks[0]] }, files))).toEqual(["tasks: 1 missing"]);
  expect(differences(backup(base, files), backup({ ...base, tasks: [base.tasks[0], { _id: "2", title: "B" }, { _id: "3" }] }, files))).toEqual(["tasks: 1 changed", "tasks: 1 extra"]);
  expect(differences(backup(base, files), backup(base, { f1: "damaged" }))).toEqual(["file contents: 1 changed", "files: 1 stored file does not match its checksum"]);
  expect(differences(backup(base, files), backup(base, {}))).toContain("file contents: 1 missing");
});
test("use counters on tokens are not a difference", () => {
  const row = { _id: "t", hash: "h", name: "phone" };
  expect(differences(backup({ accessTokens: [row] }, {}), backup({ accessTokens: [{ ...row, lastUsedAt: 5 }], tokenUse: [{ _id: "u", used: 3 }] }, {}))).toEqual([]);
});
test("a file whose contents are in neither backup is not a match", () => {
  const base = { tasks: [], files: [{ _id: "x", storageId: "f1", hash: hash("picture") }] };
  expect(differences(backup(base, {}), backup(base, {}))).toEqual(["files: 1 stored file has no contents"]);
});

const file = { _id: "x", storageId: "f1", hash: hash("picture") }, whole = () => backup({ tasks: [{ _id: "1" }], files: [file] }, { f1: "picture" });
/** A database that holds one backup at a time. */
function database(now: Backup, wanted: Backup) {
  const done: string[] = [];
  let current = now;
  return { done, steps: {
    read: (path: string) => (path === "wanted.zip" ? wanted : current),
    save: async () => { done.push("save"); return "now.zip"; },
    replace: async () => { done.push("replace"); current = wanted; },
    revoke: async (rows: { hash: string; revokedAt: number }[]) => { done.push(`revoke ${rows.map((r) => r.hash).join()}`); current = { ...current, tables: new Map([...current.tables].map(([name, t]) => [name, new Map([...t].map(([id, row]) => { const r = JSON.parse(row), found = rows.find((x) => x.hash === r.hash); return [id, found && r.revokedAt === undefined ? JSON.stringify({ ...r, revokedAt: found.revokedAt }) : row]; }))])) }; },
  } };
}
test("restoring refuses a backup that is damaged, incomplete or not Navi's, before replacing anything", async () => {
  const bad = { incomplete: backup({ tasks: [], files: [file] }, {}), damaged: backup({ tasks: [], files: [file] }, { f1: "x" }), foreign: backup({ customers: [{ _id: "1" }] }, {}) };
  for (const [name, wanted] of Object.entries(bad)) {
    const { done, steps } = database(whole(), wanted);
    await expect(restoreBackup("wanted.zip", steps), name).rejects.toThrow(/Nothing was changed/);
    expect(done, name).toEqual([]);
  }
  const { done, steps } = database(whole(), whole());
  await restoreBackup("wanted.zip", steps);
  expect(done).toEqual(["save", "replace", "save"]);
});
test("restoring an older backup does not bring back tokens and calendar links revoked since", async () => {
  const row = (name: string, extra = {}) => ({ _id: name, hash: `h-${name}`, name, ...extra });
  const older = backup({ tasks: [], accessTokens: [row("lost"), row("phone"), row("old", { revokedAt: 1 })], calendarFeeds: [row("feed")] }, {});
  const now = backup({ tasks: [], accessTokens: [row("lost", { revokedAt: 5 }), row("phone"), row("old", { revokedAt: 1 })], calendarFeeds: [row("feed", { revokedAt: 6 })] }, {});
  const { done, steps } = database(now, older);
  await restoreBackup("wanted.zip", steps);
  expect(done).toEqual(["save", "replace", "revoke h-lost,h-feed", "save"]); // right after replacing, so they work for as short a time as possible
});
test("restoring the oldest of 30 backups leaves it there", async () => {
  const dir = mkdtempSync(join(tmpdir(), "navi-test-"));
  try {
    for (let i = 10; i < 40; i++) writeFileSync(join(dir, `navi-2026-01-01T00-00-${i}-000Z.zip`), "x".repeat(200));
    writeFileSync(join(dir, "other.zip"), "x");
    const oldest = join(dir, "navi-2026-01-01T00-00-10-000Z.zip"), save = () => newBackup(dir, async (path) => writeFileSync(path, "x".repeat(200)));
    await restoreBackup(oldest, { read: whole, save, replace: async () => { expect(existsSync(oldest)).toBe(true); }, revoke: async () => {} });
    expect(existsSync(oldest)).toBe(true);
    pruneBackups(dir);
    expect(readdirSync(dir).filter((f) => f.startsWith("navi-"))).toHaveLength(30);
    expect(existsSync(join(dir, "other.zip"))).toBe(true);
    await expect(newBackup(dir, async (path) => writeFileSync(path, ""))).rejects.toThrow(/empty/);
  } finally { rmSync(dir, { recursive: true }); }
});
