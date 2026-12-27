import { challenge, JWT } from "../../../lib/account";
import { siteUrl, TOKEN } from "../../../lib/setup";
import { metadataUrl } from "../../../lib/sign-in";

/** MCP on the app's own address. The backend checks the token and does the work; browser cookies are never used here. */
const refuse = (status: number, message: string, headers: Record<string, string> = {}) =>
  Response.json({ jsonrpc: "2.0", id: null, error: { code: -32000, message } }, { status, headers: { "cache-control": "no-store", ...headers } });
const PASSED = ["authorization", "content-type", "accept", "mcp-protocol-version"];
const RETURNED = ["content-type", "allow", "retry-after"];

async function handle(request: Request) {
  const site = siteUrl();
  if (!site) return refuse(503, "Setup unavailable");
  const token = /^Bearer (.+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
  const signIn = { "www-authenticate": challenge(metadataUrl(request)) }; // this address, not the database's
  if (!TOKEN.test(token) && !JWT.test(token)) return refuse(401, "Missing or invalid Navi access token", signIn);
  if (request.method !== "POST") return refuse(405, "Use POST", { allow: "POST" });
  const only = (from: Headers, names: string[]) => Object.fromEntries(names.flatMap((n) => (from.get(n) ? [[n, from.get(n)!]] : [])));
  try {
    const answer = await fetch(`${site}/mcp`, { method: "POST", headers: only(request.headers, PASSED), body: await request.text(), cache: "no-store", redirect: "error", signal: AbortSignal.timeout(60_000) });
    return new Response(answer.body, { status: answer.status, headers: { ...only(answer.headers, RETURNED), ...(answer.status === 401 ? signIn : {}), "cache-control": "no-store" } });
  } catch { return refuse(502, "Can't reach Navi's database"); }
}
export { handle as GET, handle as POST, handle as DELETE };
