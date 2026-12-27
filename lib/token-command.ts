import { randomBytes } from "node:crypto";
import qr from "qrcode-terminal";
import { pairingLink, sha256, signInLink } from "./token";

export type TokenOptions = { name: string; readOnly?: true; expiresAt?: number; timeZone?: string };
/** `<device-name> [--read-only] [--days N] [time-zone]` */
export function parseTokenOptions(args: string[], now = Date.now()): TokenOptions {
  const [name, ...rest] = args, options: TokenOptions = { name };
  if (!/^[\w.-]{1,60}$/.test(name ?? "")) throw new Error("Give the device a name of letters, digits, dots and dashes.");
  while (rest.length) {
    const next = rest.shift()!;
    if (next === "--read-only") options.readOnly = true;
    else if (next === "--days") {
      const days = rest.shift() ?? "";
      if (!/^[1-9]\d{0,3}$/.test(days)) throw new Error("--days needs a whole number from 1 to 9999.");
      options.expiresAt = now + Number(days) * 86_400_000;
    } else if (next.startsWith("--")) throw new Error(`Unknown option ${next}`);
    else { new Intl.DateTimeFormat("en-US", { timeZone: next }); options.timeZone = next; } // throws on an unknown zone
  }
  return options;
}
/** Where a new token will be used. Read before the token exists, so a failure leaves none behind. */
export type Place = { web: () => string; mcp: () => string; needs: string; command: string };
type Admin = (...args: string[]) => Promise<string>;

export async function tokenCommand([action, ...args]: string[], admin: Admin, place: Place) {
  if (action === "list") return console.log(await admin("run", "tokens:list"));
  if (action === "revoke" && args[0]) return console.log(`Revoked ${await admin("run", "tokens:revoke", JSON.stringify({ name: args[0] }))} token(s) named ${args[0]}`);
  if (!["create", "pair", "web"].includes(action)) throw new Error(`Usage: ${place.command} create|pair|web <device-name> [--read-only] [--days N] [time-zone] | list | revoke <device-name>`);
  const { name, timeZone = Intl.DateTimeFormat().resolvedOptions().timeZone, ...limits } = parseTokenOptions(args);
  const web = action === "web" ? place.web() : "", url = action === "web" ? "" : place.mcp();
  const secret = `navi_${randomBytes(32).toString("base64url")}`;
  await admin("run", "tokens:create", JSON.stringify({ hash: await sha256(secret), subject: "me", name, timeZone, ...limits }));
  const access = `It gives ${limits.readOnly ? "read-only" : "full"} access to Navi${limits.expiresAt ? ` until ${new Date(limits.expiresAt).toLocaleDateString()}` : ""}`;
  if (action === "pair") qr.generate(pairingLink(url, secret), { small: true }, (code) => console.log(`Scan this with the iPhone's Camera${place.needs}. ${access}, so don't share or screenshot it.\n\n${code}\nIf it was seen by anyone else: ${place.command} revoke ${name}`));
  else if (action === "web") console.log(`Open this once in the browser you want to sign in${place.needs}. ${access}, so don't share it.\n\n  ${signInLink(web, secret)}\n\nTo cancel it: ${place.command} revoke ${name}`);
  else console.log(`Token for ${name}. ${access}. It is shown only once:\n\n  ${secret}\n\nOn that device, for Claude Code:\n  claude mcp add --scope user --transport http navi ${url} --header "Authorization: Bearer ${secret}"\n\nFor Codex, set NAVI_TOKEN to the token in your shell profile, then:\n  codex mcp add navi --url ${url} --bearer-token-env-var NAVI_TOKEN`);
}
