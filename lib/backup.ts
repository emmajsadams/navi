import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

type Row = Record<string, unknown> & { _id: string };
export type Backup = { tables: Map<string, Map<string, string>>; contents: Map<string, string>; damaged: number; absent: number };

const sorted = (value: unknown): unknown => Array.isArray(value) ? value.map(sorted) : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => [k, sorted(v)])) : value;
/** Counters that move on every request, including the ones made while checking a move. */
const MOVING: Record<string, string[]> = { accessTokens: ["lastUsedAt"], calendarFeeds: ["lastUsedAt"] };
/** An app's session also moves its end each time it is used (convex/tokens.ts). A browser's session and a device token keep theirs. */
const moves = (table: string, row: Row, field: string) => MOVING[table]?.includes(field) || (table === "accessTokens" && field === "expiresAt" && row.account !== undefined && row.name !== "web");
const readRows = (file: string) => existsSync(file) ? readFileSync(file, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line) as Row) : [];
const sha256 = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

/** Reads a Convex export, zipped or unpacked. */
export function readBackup(path: string): Backup {
  const dir = statSync(path).isFile() ? mkdtempSync(join(tmpdir(), "navi-backup-")) : path;
  try {
    if (dir !== path) execFileSync("unzip", ["-qq", path, "-d", dir], { stdio: "pipe" }); // not ditto, which cannot read the zips Convex makes
    const tables = new Map<string, Map<string, string>>(), contents = new Map<string, string>(), expected = new Map<string, string>();
    for (const name of readdirSync(dir)) {
      if (name.startsWith("_") || name === "tokenUse" || !existsSync(join(dir, name, "documents.jsonl"))) continue;
      const found = readRows(join(dir, name, "documents.jsonl"));
      if (name === "files") for (const row of found) expected.set(String(row.storageId), String(row.hash));
      tables.set(name, new Map(found.map((row) => [row._id, JSON.stringify(sorted(Object.fromEntries(Object.entries(row).filter(([k]) => !moves(name, row, k)))))])));
    }
    // Stored files are named after their id, with an extension.
    const storage = join(dir, "_storage");
    if (existsSync(storage)) for (const file of readdirSync(storage)) if (file !== "documents.jsonl") contents.set(file.split(".")[0], sha256(readFileSync(join(storage, file))));
    return { tables, contents, damaged: [...expected].filter(([id, hash]) => contents.has(id) && contents.get(id) !== hash).length, absent: [...expected.keys()].filter((id) => !contents.has(id)).length };
  } finally { if (dir !== path) rmSync(dir, { recursive: true, force: true }); }
}

/** What is different in `after`, as counts only: rows can be private. Empty means a complete, exact copy. */
export function differences(before: Backup, after: Backup) {
  const found: string[] = [];
  const compare = (name: string, a: Map<string, string>, b: Map<string, string>) => {
    const missing = [...a.keys()].filter((k) => !b.has(k)).length, extra = [...b.keys()].filter((k) => !a.has(k)).length, changed = [...a].filter(([k, v]) => b.has(k) && b.get(k) !== v).length;
    for (const [n, what] of [[missing, "missing"], [changed, "changed"], [extra, "extra"]] as const) if (n) found.push(`${name}: ${n} ${what}`);
  };
  for (const name of [...new Set([...before.tables.keys(), ...after.tables.keys()])].sort()) compare(name, before.tables.get(name) ?? new Map(), after.tables.get(name) ?? new Map());
  compare("file contents", before.contents, after.contents);
  if (after.damaged) found.push(`files: ${after.damaged} stored file${after.damaged === 1 ? " does" : "s do"} not match ${after.damaged === 1 ? "its checksum" : "their checksums"}`);
  // The same file can be missing from both, which is not a complete copy either.
  const absent = Math.max(before.absent, after.absent);
  if (absent) found.push(`files: ${absent} stored file${absent === 1 ? " has" : "s have"} no contents`);
  return found;
}

/** Downloads a backup into `dir`. Deletes nothing, so a restore cannot lose the backup it is reading. */
export async function newBackup(dir: string, download: (path: string) => Promise<unknown>) {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = join(dir, `navi-${new Date().toISOString().replace(/[:.]/g, "-")}.zip`);
  await download(file);
  chmodSync(file, 0o600);
  if (statSync(file).size < 100) throw new Error(`Backup looks empty: ${file}`);
  return file;
}
/** Keeps the newest 30. */
export function pruneBackups(dir: string) {
  for (const old of readdirSync(dir).filter((f) => /^navi-.*\.zip$/.test(f)).sort().slice(0, -30)) rmSync(join(dir, old));
}

type Revoked = { hash: string; revokedAt: number };
type Secret = { hash: string; revokedAt?: number };
const SECRETS = ["accessTokens", "calendarFeeds"];
const secrets = (backup: Backup) => SECRETS.flatMap((name) => [...(backup.tables.get(name)?.values() ?? [])].map((row) => JSON.parse(row) as Secret));
/** A copy of the backup in which those are already revoked, so that they never work again, not even while a restore is running or after it fails. */
function revokeIn(path: string, rows: Revoked[], work: string) {
  const at = new Map(rows.map((r) => [r.hash, r.revokedAt])), dir = join(work, "unpacked"), copy = join(work, "navi.zip");
  execFileSync("unzip", ["-qq", path, "-d", dir], { stdio: "pipe" });
  for (const name of SECRETS) {
    const file = join(dir, name, "documents.jsonl");
    // Added to the text of the line: reading and writing it again would change numbers such as 5.0, which Convex then refuses.
    if (existsSync(file)) writeFileSync(file, readFileSync(file, "utf8").split("\n").map((line) => {
      const row = line ? (JSON.parse(line) as Secret) : null;
      return row && row.revokedAt === undefined && at.has(row.hash) ? `${line.trimEnd().slice(0, -1)},"revokedAt":${at.get(row.hash)!.toFixed(1)}}` : line;
    }).join("\n"));
  }
  execFileSync("zip", ["-qr1", copy, "."], { cwd: dir, stdio: "pipe" });
  rmSync(dir, { recursive: true, force: true });
  return copy;
}
/** Everything ever seen revoked, kept next to the backups. An older backup may not have these rows at all, so after restoring it the database no longer knows. */
function revocations(safety: string) {
  const file = join(dirname(safety), "revoked.json"), all = new Map<string, number>();
  try { if (existsSync(file)) for (const [hash, at] of Object.entries(JSON.parse(readFileSync(file, "utf8")) as Record<string, number>)) { if (!Number.isFinite(at)) throw new Error("not a time"); all.set(hash, at); } }
  catch { throw new Error(`Could not read ${file}, which lists what was revoked.`); }
  for (const { hash, revokedAt } of secrets(readBackup(safety))) if (revokedAt !== undefined) all.set(hash, revokedAt);
  writeFileSync(`${file}.new`, JSON.stringify(Object.fromEntries(all)), { mode: 0o600 });
  renameSync(`${file}.new`, file);
  return all;
}
const STOPS = ["SIGHUP", "SIGINT", "SIGTERM"] as const;
type Steps = { save: () => Promise<string>; replace: (path: string) => Promise<unknown>; say: (line: string) => void };
/** Replaces everything with a backup, and checks the result. Whatever was revoked before the restore stays revoked. */
export async function restoreBackup(path: string, { save, replace, say }: Steps) {
  const work = mkdtempSync(join(tmpdir(), "navi-restore-"));
  let way = "Nothing was changed.", started = false;
  const clean = () => rmSync(work, { recursive: true, force: true });
  // Being stopped skips `finally`, and the folder can hold a full copy of the data.
  const stop = (signal: NodeJS.Signals) => { clean(); console.error(`Stopped. ${started ? "The database may still be importing, so check it before trying again. " : ""}${way}`); process.exit({ SIGHUP: 129, SIGINT: 130 }[signal as string] ?? 143); };
  for (const signal of STOPS) process.once(signal, stop);
  try {
    const wanted = readBackup(path);
    if (!wanted.tables.has("tasks")) throw new Error("That is not a Navi backup.");
    if (wanted.absent || wanted.damaged) throw new Error(`That backup is not complete: ${wanted.absent} stored files have no contents and ${wanted.damaged} are damaged.`);
    const safety = await save();
    say(`Backed up what was there to ${safety}`);
    const revoked = revocations(safety);
    const rows = secrets(wanted).flatMap(({ hash, revokedAt }) => (revokedAt === undefined && revoked.has(hash) ? [{ hash, revokedAt: revoked.get(hash)! }] : []));
    const sent = rows.length ? revokeIn(path, rows, work) : path;
    started = true;
    way = `What was there before is in ${safety}`;
    await replace(sent);
    const found = differences(readBackup(sent), readBackup(await save()));
    if (found.length) throw new Error(`Restored, but not everything matches:\n  ${found.join("\n  ")}`);
    return { revoked: rows.length };
  } catch (cause) {
    const error = cause as Error & { stderr?: string | Buffer };
    throw new Error(`${String(error.stderr ?? "").trim() || error.message}\n${started ? "The restore did not finish, or could not be checked. " : ""}${way}`, { cause });
  } finally { for (const signal of STOPS) process.off(signal, stop); clean(); }
}
