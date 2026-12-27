import { execFile, spawn } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readdirSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import { differences, readBackup } from "../lib/backup";
import { newKey, root } from "../lib/local/runtime";
import { tokenCommand } from "../lib/token-command";

/** Navi's hosted databases. Development only ever holds made-up data. */
const TARGETS = {
  dev: { name: "insightful-guineapig-472", web: process.env.NAVI_WEB_ORIGIN ?? "" },
  prod: { name: "quaint-tortoise-34", web: process.env.NAVI_WEB_ORIGIN ?? "https://luma-six-sigma.vercel.app" },
} as const;
const [command, target, ...args] = process.argv.slice(2);
const USAGE = `Usage: pnpm navi:hosted deploy|token|backup|restore dev|prod …
  deploy dev|prod                      set it up if needed, and publish the database code
  token dev|prod create|pair|web|list|revoke <device-name> [--read-only] [--days N]
  backup dev|prod                      download everything to this Mac
  restore dev|prod FILE.zip [--replace-everything]
  compare BEFORE.zip AFTER.zip         check that a move was complete`;

const bin = join(root, "node_modules/.bin/convex");
const run = promisify(execFile);
/** Publishing to dev makes the Convex CLI rewrite .env.local, which is how this checkout finds its local database. */
const local = join(root, ".env.local");
function select(name: keyof typeof TARGETS) {
  const dir = join(root, ".navi"), file = join(dir, `hosted-${name}.env`);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  writeFileSync(file, `CONVEX_DEPLOYMENT=${name}:${TARGETS[name].name}\n`, { mode: 0o600 });
  return file;
}
const hosted = async (name: keyof typeof TARGETS, ...a: string[]) => (await run(bin, [...a, "--deployment", TARGETS[name].name], { cwd: root, maxBuffer: 10_000_000 })).stdout.trim();
/** Secrets go in through stdin, so they never show up in the process list. */
const setSecret = (name: keyof typeof TARGETS, key: string, value: string) => new Promise<void>((done, stop) => {
  const child = spawn(bin, ["env", "set", key, "--deployment", TARGETS[name].name], { cwd: root, stdio: ["pipe", "ignore", "inherit"] });
  child.on("error", stop).on("exit", (code) => (code === 0 ? done() : stop(new Error(`Could not set ${key}`))));
  child.stdin.end(value);
});
async function backup(name: keyof typeof TARGETS) {
  const dir = join(homedir(), "Library/Application Support/Navi/backups", `hosted-${name}`);
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = join(dir, `navi-${new Date().toISOString().replace(/[:.]/g, "-")}.zip`);
  await hosted(name, "export", "--include-file-storage", "--path", file);
  chmodSync(file, 0o600);
  if (statSync(file).size < 100) throw new Error(`Backup looks empty: ${file}`);
  for (const old of readdirSync(dir).filter((f) => /^navi-.*\.zip$/.test(f)).sort().slice(0, -30)) rmSync(join(dir, old));
  return file;
}
const isTarget = (value: string | undefined): value is keyof typeof TARGETS => value === "dev" || value === "prod";

async function main() {
  if (command === "compare" && target && args[0]) {
    const before = readBackup(target), found = differences(before, readBackup(args[0]));
    if (found.length) { console.error(`Not the same:\n  ${found.join("\n  ")}`); process.exitCode = 1; }
    else console.log(`The same: ${[...before.tables].map(([name, rows]) => `${rows.size} ${name}`).join(", ")}, ${before.contents.size} stored files`);
    return;
  }
  if (!isTarget(target)) throw new Error(USAGE);
  if (command === "deploy") {
    if (target === "dev" && existsSync(local)) throw new Error("This checkout uses a local database, and publishing to dev would disconnect it. Nothing was changed. Use a separate checkout without .env.local.");
    const set = new Set((await hosted(target, "env", "list", "--names-only")).split("\n").map((line) => line.trim()));
    if (!set.has("NAVI_JWKS") || !set.has("NAVI_SIGNING_KEY")) {
      // The key exists only there. Losing it signs nobody out: devices keep their own tokens.
      const { pem, jwks } = await newKey();
      await setSecret(target, "NAVI_SIGNING_KEY", Buffer.from(pem).toString("base64"));
      await setSecret(target, "NAVI_JWKS", jwks);
    }
    if (!set.has("CLERK_JWT_ISSUER_DOMAIN")) await setSecret(target, "CLERK_JWT_ISSUER_DOMAIN", "none");
    const push = target === "dev" ? ["dev", "--once"] : ["deploy"];
    const env = { ...process.env };
    delete env.CONVEX_DEPLOY_KEY; // it would choose a different database
    try { await run(bin, [...push, "--typecheck", "disable", "--codegen", "disable", "--env-file", select(target)], { cwd: root, env, maxBuffer: 10_000_000 }); }
    finally { if (target === "dev") rmSync(local, { force: true }); }
    console.log(`Published to ${target}: https://${TARGETS[target].name}.convex.site`);
  } else if (command === "token") {
    const { web, name } = TARGETS[target];
    await tokenCommand(args, (...a) => hosted(target, ...a), {
      web: () => { if (!web) throw new Error("Set NAVI_WEB_ORIGIN to the address of the web app that uses this database."); return web; },
      mcp: () => (web ? `${web}/api/mcp` : `https://${name}.convex.site/mcp`), needs: "", command: `pnpm navi:hosted token ${target}`,
    });
  } else if (command === "backup") console.log(`Backed up to ${await backup(target)}`);
  else if (command === "restore" && args[0]) {
    if (args[1] !== "--replace-everything") throw new Error(`This replaces everything in ${target} with ${args[0]}. Add --replace-everything to go on. What is there now is backed up first.`);
    readBackup(args[0]); // readable, before anything is replaced
    console.log(`Backed up what was there to ${await backup(target)}`);
    await hosted(target, "import", "--replace-all", "--yes", args[0]);
    const after = await backup(target), found = differences(readBackup(args[0]), readBackup(after));
    if (found.length) throw new Error(`Restored, but not everything matches:\n  ${found.join("\n  ")}`);
    console.log("Restored, and every row and file matches.");
  } else throw new Error(USAGE);
}
main().catch((error: Error & { stderr?: string | Buffer }) => { console.error(String(error.stderr ?? "").trim() || error.message); process.exitCode = 1; });
