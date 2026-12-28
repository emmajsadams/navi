import { execFileSync, spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, afterEach, beforeAll, expect, test, vi } from "vitest";
import { POST } from "../../app/api/mcp/route";
import { differences, newBackup, pruneBackups, readBackup, restoreBackup } from "../../lib/backup";
import { appOrigins } from "../../lib/setup";
import { parseTokenOptions } from "../../lib/token-command";

vi.setConfig({ testTimeout: 60_000 }); // these zip and unzip for real, which is slow on a busy machine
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
test("an app's session moving its end with use is not a difference, but any other end is", () => {
  const at = (row: object, expiresAt: number) => backup({ accessTokens: [{ _id: "t", hash: "h", ...row, expiresAt }] }, {});
  for (const name of ["iphone", "mac"]) expect(differences(at({ name, account: "a@example.com" }, 1), at({ name, account: "a@example.com" }, 2)), name).toEqual([]);
  for (const row of [{ name: "web", account: "a@example.com" }, { name: "mac" }]) expect(differences(at(row, 1), at(row, 2)), JSON.stringify(row)).toEqual(["accessTokens: 1 changed"]);
});
test("a file whose contents are in neither backup is not a match", () => {
  const base = { tasks: [], files: [{ _id: "x", storageId: "f1", hash: hash("picture") }] };
  expect(differences(backup(base, {}), backup(base, {}))).toEqual(["files: 1 stored file has no contents"]);
});

const file = { _id: "x", storageId: "f1", hash: hash("picture") };
/** A real zip, laid out like Convex's. */
function zipped(tables: Record<string, object[]>, files: Record<string, string> = {}) {
  const dir = mkdtempSync(join(tmpdir(), "navi-test-")), path = join(work, `${randomUUID()}.zip`);
  for (const [name, rows] of Object.entries(tables)) { mkdirSync(join(dir, name)); writeFileSync(join(dir, name, "documents.jsonl"), rows.map((r) => JSON.stringify(r) + "\n").join("")); }
  mkdirSync(join(dir, "_storage")); writeFileSync(join(dir, "_storage/documents.jsonl"), "");
  for (const [id, bytes] of Object.entries(files)) writeFileSync(join(dir, "_storage", `${id}.png`), bytes);
  execFileSync("zip", ["-qr", path, "."], { cwd: dir }); rmSync(dir, { recursive: true });
  return path;
}
let work = "";
beforeAll(() => { work = mkdtempSync(join(tmpdir(), "navi-test-")); });
afterAll(() => rmSync(work, { recursive: true }));
/** A database that holds one backup at a time. */
function database(current: string) {
  const db = { current, done: [] as string[], broken: "", dir: mkdtempSync(join(work, "db-")) };
  const steps = {
    save: async () => { db.done.push("save"); const path = join(db.dir, `${randomUUID()}.zip`); copyFileSync(db.current, path); return path; },
    replace: async (path: string) => {
      db.done.push("replace");
      if (db.broken === "before") throw new Error("offline");
      const kept = join(work, `${randomUUID()}.zip`); copyFileSync(path, kept); db.current = kept;
      if (db.broken === "after") throw new Error("offline");
    },
    say: (line: string) => { db.done.push(line.startsWith("Backed up") ? "say" : line); },
  };
  return { db, steps };
}
const live = (path: string) => ["accessTokens", "calendarFeeds"].flatMap((t) => [...(readBackup(path).tables.get(t)?.values() ?? [])].map((r) => JSON.parse(r)).filter((r) => r.revokedAt === undefined).map((r) => r.name as string));
test("restoring refuses a backup that is damaged, incomplete or not Navi's, before replacing anything", async () => {
  const bad = { incomplete: zipped({ tasks: [], files: [file] }), damaged: zipped({ tasks: [], files: [file] }, { f1: "x" }), foreign: zipped({ customers: [{ _id: "1" }] }) };
  for (const [name, wanted] of Object.entries(bad)) {
    const { db, steps } = database(zipped({ tasks: [] }));
    await expect(restoreBackup(wanted, steps), name).rejects.toThrow(/Nothing was changed/);
    expect(db.done, name).toEqual([]);
  }
  const { db, steps } = database(zipped({ tasks: [] })), wanted = zipped({ tasks: [{ _id: "1", title: "a" }], files: [file] }, { f1: "picture" });
  expect(await restoreBackup(wanted, steps)).toMatchObject({ revoked: 0 });
  expect(db.done).toEqual(["save", "say", "replace", "save"]); // says where the way back is before it is needed
  expect(differences(readBackup(wanted), readBackup(db.current))).toEqual([]);
});
const row = (name: string, extra = {}) => ({ _id: name, hash: `h-${name}`, name, ...extra });
const older = () => zipped({ tasks: [{ _id: "1", title: "a" }], accessTokens: [row("lost"), row("phone"), row("old", { revokedAt: 1 })], calendarFeeds: [row("feed"), row("kept")], files: [file] }, { f1: "picture" });
const now = () => zipped({ tasks: [], accessTokens: [row("lost", { revokedAt: 5 }), row("phone"), row("old", { revokedAt: 1 })], calendarFeeds: [row("feed", { revokedAt: 6 }), row("kept")] });
test("restoring an older backup does not bring back tokens and calendar links revoked since", async () => {
  const { db, steps } = database(now()), wanted = older();
  let first: string[] = [];
  const replace = async (path: string) => { first = live(path); await steps.replace(path); };
  expect(await restoreBackup(wanted, { ...steps, replace })).toMatchObject({ revoked: 2 });
  expect(first).toEqual(["phone", "kept"]); // already revoked in what is sent, so they never work, not even for a moment
  expect(live(db.current)).toEqual(["phone", "kept"]);
  expect(readBackup(db.current)).toMatchObject({ absent: 0, damaged: 0 });
  expect(live(wanted)).toEqual(["lost", "phone", "feed", "kept"]); // the backup itself is not changed
});
test("only the revocations are added; everything else stays exactly as Convex wrote it", async () => {
  // Convex tells whole numbers apart by ".0" and refuses the backup without it.
  const line = '{"_id":"lost","hash":"h-lost","lastUsedAt":1798355314311.0,"name":"lost"}', dir = mkdtempSync(join(tmpdir(), "navi-test-")), wanted = join(work, "exact.zip");
  mkdirSync(join(dir, "tasks")); writeFileSync(join(dir, "tasks/documents.jsonl"), ""); mkdirSync(join(dir, "accessTokens")); writeFileSync(join(dir, "accessTokens/documents.jsonl"), `${line}\n${line.replaceAll("lost", "phone")}\n`);
  execFileSync("zip", ["-qr", wanted, "."], { cwd: dir }); rmSync(dir, { recursive: true });
  const { db, steps } = database(now());
  await restoreBackup(wanted, steps);
  expect(execFileSync("unzip", ["-p", db.current, "accessTokens/documents.jsonl"], { encoding: "utf8" })).toBe(`${line.slice(0, -1)},"revokedAt":5.0}\n${line.replaceAll("lost", "phone")}\n`);
});
test("restoring again after a failure still does not bring them back", async () => {
  for (const broken of ["before", "after"]) {
    const { db, steps } = database(now()), wanted = older();
    db.broken = broken;
    await expect(restoreBackup(wanted, steps), broken).rejects.toThrow(/offline[^]*What was there before is in .*\.zip/);
    expect(live(db.current), broken).toEqual(["phone", "kept"]);
    db.broken = "";
    await restoreBackup(wanted, steps);
    expect(live(db.current), broken).toEqual(["phone", "kept"]);
  }
});
test("trying one backup after another does not bring back what was revoked before the first", async () => {
  const { db, steps } = database(now()), beforeAnyToken = zipped({ tasks: [{ _id: "1", title: "a" }] });
  await restoreBackup(beforeAnyToken, steps);
  expect(live(db.current)).toEqual([]); // nothing in the database remembers the revocations now
  expect(await restoreBackup(older(), steps)).toMatchObject({ revoked: 2 });
  expect(live(db.current)).toEqual(["phone", "kept"]);
});
test("a damaged list of revocations stops a restore before anything changes", async () => {
  const { db, steps } = database(now());
  for (const bad of ["{", '{"h-lost":"x"}']) {
    writeFileSync(join(db.dir, "revoked.json"), bad);
    await expect(restoreBackup(older(), steps), bad).rejects.toThrow(/revoked\.json[^]*Nothing was changed/);
  }
  await expect(restoreBackup(older(), { ...steps, save: async () => { throw new Error("offline"); } })).rejects.toThrow(/offline[^]*Nothing was changed/);
  expect(db.done).not.toContain("replace");
});
test("stopping a restore partway leaves no copy of the data in the temporary folder", async () => {
  const temp = mkdtempSync(join(tmpdir(), "navi-test-")), dir = mkdtempSync(join(tmpdir(), "navi-test-")), current = now(), wanted = older();
  try {
    const script = `import { copyFileSync, readdirSync } from "node:fs"; import { restoreBackup } from ${JSON.stringify(join(process.cwd(), "lib/backup.ts"))};
      let n = 0; const save = async () => { const to = ${JSON.stringify(dir)} + "/navi-" + n++ + ".zip"; copyFileSync(${JSON.stringify(current)}, to); return to; };
      restoreBackup(${JSON.stringify(wanted)}, { save, say: () => {}, replace: () => { console.log("importing " + readdirSync(process.env.TMPDIR).filter((f) => f.startsWith("navi-")).length); return new Promise(() => setInterval(() => {}, 1000)); } });`;
    const file = join(dir, "stop.mts"); writeFileSync(file, script);
    for (const signal of ["SIGHUP", "SIGINT", "SIGTERM"] as const) {
      const child = spawn(process.execPath, ["--import", "tsx", file], { cwd: process.cwd(), env: { ...process.env, TMPDIR: temp }, stdio: ["ignore", "pipe", "pipe"] });
      let said = ""; child.stderr.on("data", (d) => { said += d; });
      const ended = new Promise<number | null>((done) => child.on("exit", (code) => done(code)));
      expect(String(await new Promise((done) => child.stdout.once("data", done))), signal).toContain("importing 1");
      child.kill(signal);
      expect(await ended, signal).toBe({ SIGHUP: 129, SIGINT: 130, SIGTERM: 143 }[signal]);
      expect(said, signal).toMatch(/may still be importing.*What was there before is in .*\.zip/);
      expect(readdirSync(temp).filter((f) => f.startsWith("navi-")), signal).toEqual([]);
    }
  } finally { rmSync(temp, { recursive: true }); rmSync(dir, { recursive: true }); }
});
test("restoring the oldest of 30 backups leaves it there", async () => {
  const dir = mkdtempSync(join(tmpdir(), "navi-test-")), whole = zipped({ tasks: [{ _id: "1" }] });
  try {
    for (let i = 10; i < 40; i++) copyFileSync(whole, join(dir, `navi-2026-01-01T00-00-${i}-000Z.zip`));
    writeFileSync(join(dir, "other.zip"), "x");
    const oldest = join(dir, "navi-2026-01-01T00-00-10-000Z.zip"), save = () => newBackup(dir, async (path) => copyFileSync(whole, path));
    await restoreBackup(oldest, { save, replace: async () => { expect(existsSync(oldest)).toBe(true); }, say: () => {} });
    expect(existsSync(oldest)).toBe(true);
    pruneBackups(dir);
    expect(readdirSync(dir).filter((f) => f.startsWith("navi-"))).toHaveLength(30);
    expect(existsSync(join(dir, "other.zip"))).toBe(true);
    await expect(newBackup(dir, async (path) => writeFileSync(path, ""))).rejects.toThrow(/empty/);
  } finally { rmSync(dir, { recursive: true }); }
});
