import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

type Row = Record<string, unknown> & { _id: string };
export type Backup = { tables: Map<string, Map<string, string>>; contents: Map<string, string>; damaged: number };

const sorted = (value: unknown): unknown => Array.isArray(value) ? value.map(sorted) : value && typeof value === "object" ? Object.fromEntries(Object.entries(value).sort(([a], [b]) => (a < b ? -1 : 1)).map(([k, v]) => [k, sorted(v)])) : value;
/** Counters that move on every request, including the ones made while checking a move. */
const MOVING: Record<string, string[]> = { accessTokens: ["lastUsedAt"], calendarFeeds: ["lastUsedAt"] };
const rows = (file: string) => existsSync(file) ? readFileSync(file, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line) as Row) : [];
const sha256 = (bytes: Buffer) => createHash("sha256").update(bytes).digest("hex");

/** Reads a Convex export, zipped or unpacked. */
export function readBackup(path: string): Backup {
  const dir = statSync(path).isFile() ? mkdtempSync(join(tmpdir(), "navi-backup-")) : path;
  try {
    if (dir !== path) { if (process.platform === "darwin") execFileSync("/usr/bin/ditto", ["-x", "-k", path, dir]); else execFileSync("unzip", ["-qq", path, "-d", dir]); }
    const tables = new Map<string, Map<string, string>>(), contents = new Map<string, string>(), expected = new Map<string, string>();
    for (const name of readdirSync(dir)) {
      if (name.startsWith("_") || name === "tokenUse" || !existsSync(join(dir, name, "documents.jsonl"))) continue;
      const found = rows(join(dir, name, "documents.jsonl"));
      if (name === "files") for (const row of found) expected.set(String(row.storageId), String(row.hash));
      tables.set(name, new Map(found.map((row) => [row._id, JSON.stringify(sorted(Object.fromEntries(Object.entries(row).filter(([k]) => !MOVING[name]?.includes(k)))))])));
    }
    // Stored files are named after their id, with an extension.
    const storage = join(dir, "_storage");
    if (existsSync(storage)) for (const file of readdirSync(storage)) if (file !== "documents.jsonl") contents.set(file.split(".")[0], sha256(readFileSync(join(storage, file))));
    return { tables, contents, damaged: [...expected].filter(([id, hash]) => contents.has(id) && contents.get(id) !== hash).length };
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
  return found;
}
