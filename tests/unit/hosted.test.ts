import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, expect, test, vi } from "vitest";
import { POST } from "../../app/api/mcp/route";
import { differences, readBackup } from "../../lib/backup";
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
