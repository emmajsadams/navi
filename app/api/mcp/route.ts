import { challenge, JWT } from "../../../lib/account";
import { siteUrl, TOKEN } from "../../../lib/setup";
import { BRAND } from "../../../lib/brand";
import { metadataUrl, publicOrigin, signInSettings } from "../../../lib/sign-in";

/** MCP on the app's own address. The backend checks the token and does the work; browser cookies are never used here. */
const refuse = (status: number, message: string, headers: Record<string, string> = {}) =>
  Response.json({ jsonrpc: "2.0", id: null, error: { code: -32000, message } }, { status, headers: { "cache-control": "no-store", ...headers } });
const PASSED = ["authorization", "content-type", "accept", "mcp-protocol-version"];
const RETURNED = ["content-type", "allow", "retry-after"];

/** Someone opened the address in a browser. Apps ask for something other than a page, and get the answer above. */
const looking = (request: Request) => request.method === "GET" && !request.headers.has("authorization") && (request.headers.get("accept") ?? "").includes("text/html");
function explain(request: Request, headers: Record<string, string>) {
  const web = publicOrigin(request), account = signInSettings() !== null;
  return new Response(`This address is for apps, not for a browser. It lets them use your tasks, notes and calendar in ${BRAND}.

  ${web}/api/mcp

${account ? `Claude or ChatGPT: add the address above as a connector, then sign in with your account when it asks. You don't need a token.

Claude Code, Codex and other apps that ask for a token: make one in Settings, under Access tokens.
${web}/settings` : `Apps need an access token. To make one, run this on the computer that runs ${BRAND}:
pnpm navi:token create NAME`}
`, { status: 401, headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store", ...headers } });
}

async function handle(request: Request) {
  const site = siteUrl();
  if (!site) return refuse(503, "Setup unavailable");
  const token = /^Bearer (.+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
  const signIn = { "www-authenticate": challenge(metadataUrl(request)) }; // this address, not the database's
  if (looking(request)) return explain(request, signIn);
  if (!TOKEN.test(token) && !JWT.test(token)) return refuse(401, "Missing or invalid Navi access token", signIn);
  if (request.method !== "POST") return refuse(405, "Use POST", { allow: "POST" });
  const only = (from: Headers, names: string[]) => Object.fromEntries(names.flatMap((n) => (from.get(n) ? [[n, from.get(n)!]] : [])));
  try {
    const answer = await fetch(`${site}/mcp`, { method: "POST", headers: only(request.headers, PASSED), body: await request.text(), cache: "no-store", redirect: "error", signal: AbortSignal.timeout(60_000) });
    return new Response(answer.body, { status: answer.status, headers: { ...only(answer.headers, RETURNED), ...(answer.status === 401 ? signIn : {}), "cache-control": "no-store" } });
  } catch { return refuse(502, "Can't reach Navi's database"); }
}
export { handle as GET, handle as POST, handle as DELETE };
