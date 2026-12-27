import { execFileSync } from "node:child_process";
import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { admin, agentFile, agentLabel, buildWeb, ensureBackend, localSite, moveFromLuma, root, setup, startBackend, startWeb, stopBackend, WEB_PORT, type Agent } from "../lib/local/runtime";
import { isOurs } from "../lib/token";
import { tokenCommand } from "../lib/token-command";

const PORT = 8447;
const backups = join(homedir(), "Library/Application Support/Navi/backups");
const [command, ...args] = process.argv.slice(2);
const sh = (file: string, ...a: string[]) => execFileSync(file, a, { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });

function tailnetOrigin() {
  const name = (JSON.parse(sh("tailscale", "status", "--json")) as { Self: { DNSName: string } }).Self.DNSName.replace(/\.$/, "");
  return `https://${name}:${PORT}`;
}
/** A second checkout runs a test database on other ports; it must not take over the services or the shared address. */
function mainCheckoutOnly() {
  if (localSite() !== "http://127.0.0.1:3211") throw new Error(`This checkout uses a test database (${localSite()}). Run this from the main one.`);
}
/** What Tailscale serves on Navi's port. */
function shared() {
  const serve = JSON.parse(sh("tailscale", "serve", "status", "--json")) as { Web?: Record<string, { Handlers: Record<string, { Proxy?: string }> }> };
  return Object.entries(serve.Web ?? {}).find(([host]) => host.endsWith(`:${PORT}`))?.[1].Handlers;
}
/** Where a browser should sign in: the shared address if there is one, otherwise only this Mac. */
function webOrigin() {
  try { if (shared()?.["/"]?.Proxy?.startsWith(`http://127.0.0.1:${WEB_PORT}`)) return tailnetOrigin(); } catch { /* no Tailscale */ }
  return `http://127.0.0.1:${WEB_PORT}`;
}
async function backup() {
  await ensureBackend();
  while (Number(await admin("run", "maintenance:purgeEvals", JSON.stringify({ olderThanMs: 86_400_000 }))) > 0);
  mkdirSync(backups, { recursive: true, mode: 0o700 });
  const file = join(backups, `navi-${new Date().toISOString().replace(/[:.]/g, "-")}.zip`);
  await admin("export", "--include-file-storage", "--path", file);
  chmodSync(file, 0o600);
  if (statSync(file).size < 100) throw new Error(`Backup looks empty: ${file}`);
  const all = readdirSync(backups).filter((f) => /^(navi|luma)-.*\.zip$/.test(f)).sort((a, b) => a.slice(5).localeCompare(b.slice(5))); // by date, whichever name the app had
  for (const old of all.slice(0, -30)) rmSync(join(backups, old));
  return file;
}
function installAgent(name: Agent, script: string, schedule: string) {
  const escape = (s: string) => s.replace(/&/g, "&amp;").replace(/</g, "&lt;");
  const node = sh("/usr/bin/which", "node").trim(); // the stable path, not a version-specific one
  const argv = [node, "--import", join(root, "node_modules/tsx/dist/loader.mjs"), join(root, "scripts/local.ts"), script];
  const log = escape(join(root, ".navi", `${name}.log`));
  writeFileSync(agentFile(name), `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${agentLabel(name)}</string>
<key>ProgramArguments</key><array>${argv.map((a) => `<string>${escape(a)}</string>`).join("")}</array>
<key>WorkingDirectory</key><string>${escape(root)}</string>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>${escape(join(node, ".."))}:/usr/local/bin:/usr/bin:/bin</string></dict>
<key>StandardOutPath</key><string>${log}</string><key>StandardErrorPath</key><string>${log}</string>
${schedule}
</dict></plist>\n`);
  const domain = `gui/${process.getuid!()}`;
  try { sh("launchctl", "bootout", `${domain}/${agentLabel(name)}`); } catch { /* not loaded yet */ }
  for (let i = 0; ; i++) {
    try { sh("launchctl", "bootstrap", domain, agentFile(name)); return; } catch (error) { if (i === 10) throw error; } // bootout finishes asynchronously
    execFileSync("sleep", ["0.5"]);
  }
}

if (command === "setup") console.log(`Navi is ready at ${await setup()}`);
else if (command === "from-luma") {
  const domain = `gui/${process.getuid!()}`, main = localSite() === "http://127.0.0.1:3211";
  // First the old services, but only if they are this checkout's, so nothing runs the old code or writes to the old folders.
  for (const name of ["web", "backup", "backend"]) {
    const file = join(homedir(), "Library/LaunchAgents", `dev.luma.${name}.plist`);
    if (!existsSync(file) || !readFileSync(file, "utf8").includes(`<string>${root}</string>`)) continue;
    try { sh("launchctl", "bootout", `${domain}/dev.luma.${name}`); } catch { /* not loaded */ }
    rmSync(file);
  }
  const before = join(homedir(), "Library/Application Support/Luma/backups");
  if (main && existsSync(before)) {
    mkdirSync(backups, { recursive: true, mode: 0o700 });
    const old = readdirSync(before).filter((f) => f.endsWith(".zip") && !existsSync(join(backups, f)));
    for (const f of old) renameSync(join(before, f), join(backups, f));
    console.log(`Moved ${old.length} backups to ${backups}`);
  }
  await stopBackend();
  await moveFromLuma(async () => { if (main) console.log(`Backed up to ${await backup()}`); });
  await stopBackend(); // so the folder can be moved, and the service can take over
  console.log("Moved to Navi. Now run `pnpm navi:install` if this checkout runs the services.");
} else if (command === "up") console.log(`Navi backend is running at ${await ensureBackend()}`);
else if (command === "serve" || command === "web") {
  // Foreground, for launchd: pass signals down and exit when the child does.
  const child = (command === "web" ? startWeb : startBackend)({ stdio: "inherit" });
  for (const signal of ["SIGTERM", "SIGINT"] as const) process.on(signal, () => child.kill(signal));
  child.on("exit", (code) => process.exit(code ?? 1));
} else if (command === "backup") console.log(`Backed up to ${await backup()}`);
else if (command === "install") {
  mainCheckoutOnly();
  await buildWeb(); // first, so a failed build leaves the running services alone
  try { sh("launchctl", "bootout", `gui/${process.getuid!()}/${agentLabel("backend")}`); } catch { /* not loaded */ }
  await stopBackend();
  installAgent("backend", "serve", "<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>");
  installAgent("backup", "backup", "<key>StartCalendarInterval</key><dict><key>Hour</key><integer>3</integer><key>Minute</key><integer>30</integer></dict>");
  const backend = await ensureBackend();
  installAgent("web", "web", "<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>");
  const web = `http://127.0.0.1:${WEB_PORT}`;
  for (let i = 0; !(await fetch(`${web}/sign-in`).then((r) => r.ok, () => false)); i++) {
    if (i === 40) throw new Error(`The web app did not start. See ${join(root, ".navi/web.log")}`);
    await new Promise((done) => setTimeout(done, 500));
  }
  console.log(`Backend starts at login and restarts if it stops: ${backend}\nSo does the web app: ${web}\nBackups run nightly at 3:30 into ${backups}`);
} else if (command === "share") {
  mainCheckoutOnly();
  const web = `http://127.0.0.1:${WEB_PORT}`;
  if (!isOurs(shared(), [localSite(), web])) throw new Error(`Tailscale port ${PORT} already serves something else; nothing was changed`);
  sh("tailscale", "serve", "--bg", `--https=${PORT}`, "--set-path=/mcp", `${localSite()}/mcp`);
  sh("tailscale", "serve", "--bg", `--https=${PORT}`, web);
  console.log(`Your tailnet can reach Navi at ${tailnetOrigin()} and its MCP server at ${tailnetOrigin()}/mcp`);
} else if (command === "token") {
  await ensureBackend();
  let web = "";
  if (args[0] === "web") web = webOrigin();
  try { await tokenCommand(args, admin, { web: () => web, mcp: () => `${tailnetOrigin()}/mcp`, command: "pnpm navi:token",
    needs: web.startsWith("http:") ? ". It only works on this Mac; for other devices, run pnpm navi:share first" : ", with Tailscale on" }); }
  catch (error) { console.error((error as Error).message); process.exitCode = 1; }
} else { console.error("Usage: local.ts setup|from-luma|up|serve|web|install|share|backup|token"); process.exitCode = 1; }
