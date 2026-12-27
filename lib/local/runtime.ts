import { execFile, spawn, type SpawnOptions } from "node:child_process";
import { cpSync, existsSync, mkdirSync, openSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { exportJWK, exportPKCS8, generateKeyPair, importPKCS8, type JWK } from "jose";
import { signOwner } from "../token";

/** Local-only runtime: a loopback Convex backend plus a key pair that signs tokens for it. */
export const root = resolve(dirname(fileURLToPath(import.meta.url)), "../..");
const dir = join(root, ".navi");
const keyFile = join(dir, "signing-key.pem");
const run = promisify(execFile);
const convexBin = join(root, "node_modules/.bin/convex");
const env = { ...process.env, CONVEX_AGENT_MODE: "anonymous" };
const convex = (...args: string[]) => run(convexBin, args, { cwd: root, env, maxBuffer: 10_000_000 });

export function localUrl() {
  const file = join(root, ".env.local");
  const url = existsSync(file) ? /^NEXT_PUBLIC_CONVEX_URL=(\S+)/m.exec(readFileSync(file, "utf8"))?.[1] : undefined;
  if (!url) throw new Error("Navi is not set up on this machine. Run `pnpm navi:setup` in the navi repo.");
  // A locally signed token must never be offered to a remote deployment.
  if (!["127.0.0.1", "localhost"].includes(new URL(url).hostname)) throw new Error(`Refusing to use local auth with a non-local Convex URL: ${url}`);
  return url;
}
export async function localToken(subject: string) {
  if (!existsSync(keyFile)) throw new Error("Missing local signing key. Run `pnpm navi:setup` in the navi repo.");
  return signOwner(readFileSync(keyFile, "utf8"), subject);
}
const up = async (url: string) => fetch(`${url}/version`, { signal: AbortSignal.timeout(1000) }).then((r) => r.ok, () => false);

export type Agent = "backend" | "backup" | "web";
export const WEB_PORT = 3120;
export const agentLabel = (name: Agent) => `dev.navi.${name}`;
export const agentFile = (name: Agent) => join(homedir(), "Library/LaunchAgents", `${agentLabel(name)}.plist`);

const state = join(root, ".convex/local/default");
const config = () => JSON.parse(readFileSync(join(state, "config.json"), "utf8")) as { ports: { cloud: number; site: number }; backendVersion: string; deploymentName: string; instanceSecret: string; adminKey: string };
/** Where this checkout's backend answers /mcp, /app and /feed. */
export const localSite = () => `http://127.0.0.1:${config().ports.site}`;

/** Launched directly rather than through `convex dev`, which listens on every network interface. */
export function startBackend(options: SpawnOptions) {
  const c = config();
  const binary = join(homedir(), ".cache/convex/binaries", c.backendVersion, "convex-local-backend");
  if (!existsSync(binary)) throw new Error("The Convex local backend is missing. Run `pnpm navi:setup`.");
  return spawn(binary, [
    "--interface", "127.0.0.1", "--port", String(c.ports.cloud), "--site-proxy-port", String(c.ports.site),
    "--instance-name", c.deploymentName, "--instance-secret", c.instanceSecret, "--disable-beacon",
    "--local-storage", join(state, "convex_local_storage"), join(state, "convex_local_backend.sqlite3"),
  ], { cwd: state, ...options });
}

/** Runs the Convex CLI against the local backend, as its owner. */
export async function admin(...args: string[]) {
  const { adminKey } = config();
  const envFile = join(dir, "deploy.env");
  writeFileSync(envFile, `CONVEX_SELF_HOSTED_URL=${localUrl()}\nCONVEX_SELF_HOSTED_ADMIN_KEY="${adminKey}"\n`, { mode: 0o600 });
  return (await run(convexBin, [...args, "--env-file", envFile], { cwd: root, maxBuffer: 10_000_000 })).stdout.trim();
}

/** Starts the backend if needed. It is detached, so it outlives the harness that started it and others share it. */
export async function ensureBackend() {
  const url = localUrl();
  if (await up(url)) return url;
  // Only this checkout's own service: another worktree must not start, or wait for, the installed one.
  if (existsSync(agentFile("backend")) && readFileSync(agentFile("backend"), "utf8").includes(`<string>${root}</string>`)) {
    // launchd owns the backend; a second copy would fight it for the port and the database.
    await run("launchctl", ["kickstart", `gui/${process.getuid!()}/${agentLabel("backend")}`]).catch(() => {});
  } else {
    const log = openSync(join(dir, "backend.log"), "a", 0o600);
    startBackend({ detached: true, stdio: ["ignore", log, log] }).unref();
  }
  for (let i = 0; i < 60; i++) {
    await new Promise((done) => setTimeout(done, 500));
    if (await up(url)) return url;
  }
  throw new Error(`Navi's local backend did not start. See ${join(dir, "backend.log")}`);
}

/** Stops whichever copy of the backend holds this checkout's port, even one started from a folder that has since moved. */
export async function stopBackend() {
  const { cloud } = config().ports;
  const holder = async () => (await run("/usr/sbin/lsof", ["-nP", "-t", `-iTCP:${cloud}`, "-sTCP:LISTEN"]).catch(() => ({ stdout: "" }))).stdout.trim();
  for (let i = 0; i < 40; i++) {
    const pid = await holder();
    if (!pid) return;
    if (i === 0) {
      const command = (await run("/bin/ps", ["-o", "comm=", "-p", pid]).catch(() => ({ stdout: "" }))).stdout;
      if (!command.includes("convex-local-backend")) throw new Error(`Port ${cloud} is used by another program, so nothing was stopped.`);
      process.kill(Number(pid), "SIGTERM");
    }
    await new Promise((done) => setTimeout(done, 250));
  }
  throw new Error(`The backend on port ${cloud} did not stop.`);
}

const liveFile = join(dir, "web-live");
const servingFile = join(dir, "web-serving");
const live = () => (existsSync(liveFile) ? readFileSync(liveFile, "utf8").trim() : "");
/** Builds the web app, then copies it for the service to run, so neither a failed build nor later ones touch the running copy. */
export async function buildWeb() {
  await new Promise<void>((done, stop) => spawn(join(root, "node_modules/.bin/next"), ["build"], { cwd: root, stdio: "inherit" }).on("exit", (code) => (code === 0 ? done() : stop(new Error("The web app did not build. Whatever was running before still is.")))));
  // Beside .next, because its links to node_modules are relative.
  const serving = existsSync(servingFile) ? readFileSync(servingFile, "utf8").trim() : live(); // may be older than live, if an install stopped halfway
  const next = serving === ".next-live-a" ? ".next-live-b" : ".next-live-a";
  rmSync(join(root, next), { recursive: true, force: true });
  cpSync(join(root, ".next"), join(root, next), { recursive: true, verbatimSymlinks: true, filter: (from) => !/\.next\/(cache|dev)(\/|$)/.test(from) });
  writeFileSync(liveFile, next);
}
/** The built web app, on loopback only; Tailscale is what other devices reach. */
export function startWeb(options: SpawnOptions) {
  writeFileSync(servingFile, live());
  return spawn(join(root, "node_modules/.bin/next"), ["start", "--hostname", "127.0.0.1", "--port", String(WEB_PORT)],
    { cwd: root, ...options, env: { ...process.env, NAVI_SITE_URL: localSite(), NAVI_DIST: live() || ".next" } });
}

const jwksOf = (key: JWK) => `data:application/json;base64,${Buffer.from(JSON.stringify({ keys: [{ ...key, kid: "navi", alg: "ES256", use: "sig" }] })).toString("base64")}`;
export async function newKey() {
  const { privateKey, publicKey } = await generateKeyPair("ES256", { extractable: true });
  return { pem: await exportPKCS8(privateKey), jwks: jwksOf(await exportJWK(publicKey)) };
}
/** The public half of a stored key, ready for Convex. */
export async function jwksFrom(pem: string) {
  const { kty, crv, x, y } = await exportJWK(await importPKCS8(pem, "ES256", { extractable: true }));
  return jwksOf({ kty, crv, x, y });
}
/** Data, or a restored backup, from when this was Luma. Convex limits writes per second, so it waits and goes on. */
async function renameOwners() {
  for (let waits = 0; ;) {
    try { if (Number(await admin("run", "maintenance:renameOwners")) === 0) return; waits = 0; } catch (error) {
      if (!String((error as { stderr?: string }).stderr).includes("TooManyWrites") || ++waits > 30) throw error;
      await new Promise((done) => setTimeout(done, 1000));
    }
  }
}
const setKey = async (pem: string, jwks: string) => {
  await admin("env", "set", "NAVI_JWKS", jwks);
  await admin("env", "set", "NAVI_SIGNING_KEY", Buffer.from(pem).toString("base64"));
};
/** One time, for a checkout set up when this was Luma: keeps its key and database. Safe to run again if it stopped partway. */
export async function moveFromLuma(saveFirst: () => Promise<unknown>) {
  const old = join(root, ".luma"), oldKey = existsSync(join(old, "signing-key.pem")); // without a key it is only leftover logs
  if (oldKey && existsSync(dir)) throw new Error("There is both a Luma and a Navi setup here, so nothing was changed.");
  if (oldKey) renameSync(old, dir);
  if (!existsSync(keyFile)) throw new Error("There is no Luma setup here to move.");
  await ensureBackend();
  await saveFirst();
  const pem = readFileSync(keyFile, "utf8");
  await setKey(pem, await jwksFrom(pem));
  await setup();
  const set = await admin("env", "list");
  for (const name of ["LUMA_JWKS", "LUMA_SIGNING_KEY"]) if (set.includes(`${name}=`)) await admin("env", "remove", name);
}

export async function setup() {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  if (!existsSync(join(root, ".env.local"))) {
    // The first push fails because auth variables are not set yet; it still creates the deployment.
    // NAVI_PORT keeps a second checkout away from the ports of the one in use.
    const port = Number(process.env.NAVI_PORT ?? 3210);
    await convex("dev", "--once", "--typecheck", "disable", "--codegen", "disable", "--local-cloud-port", String(port), "--local-site-port", String(port + 1)).catch(() => {});
  }
  const url = await ensureBackend();
  if (!existsSync(keyFile)) {
    const { pem, jwks } = await newKey();
    await admin("env", "set", "CLERK_JWT_ISSUER_DOMAIN", "none");
    await setKey(pem, jwks);
    writeFileSync(keyFile, pem, { mode: 0o600 }); // last, so a failed setup can be rerun
  }
  await admin("dev", "--once", "--typecheck", "disable");
  for (let cursor: string | null = null; ;) {
    cursor = JSON.parse((await admin("run", "maintenance:fillNoteCards", JSON.stringify({ cursor }))) || "null") as string | null; // the CLI prints nothing for null
    if (cursor === null) break;
  }
  await renameOwners();
  return url;
}
