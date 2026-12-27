import { createRemoteJWKSet, decodeProtectedHeader, jwtVerify, type JWTPayload } from "jose";

/** Signing in with an account, through an OpenID Connect service. One account is allowed: NAVI_ADMIN_EMAIL. Runs in the database. */
export type Accounts = { issuer: string; client: string; admin: string };
const setting = (name: string) => process.env[name]?.trim() ?? "";
/** The address without a path or a slash at the end. Plain HTTP only inside this machine, for tests. */
export function issuerUrl(value: string | undefined) {
  try {
    const url = new URL(value?.trim() ?? "");
    return url.protocol === "https:" || url.hostname === "127.0.0.1" ? url.origin : null;
  } catch { return null; }
}
export const adminEmail = () => process.env.NAVI_ADMIN_EMAIL?.trim().toLowerCase() || null;
/** Null unless everything is set, so a missing setting lets nobody in. */
export function accounts(): Accounts | null {
  const issuer = issuerUrl(process.env.NAVI_SIGN_IN_ISSUER), client = setting("NAVI_SIGN_IN_CLIENT"), admin = adminEmail();
  return issuer && client && admin ? { issuer, client, admin } : null;
}
const keys = new Map<string, ReturnType<typeof createRemoteJWKSet>>();
function keysOf(issuer: string) {
  let found = keys.get(issuer);
  if (!found) keys.set(issuer, (found = createRemoteJWKSet(new URL(`${issuer}/.well-known/jwks.json`))));
  return found;
}
async function verified(token: string, issuer: string, audience: string | string[], typ?: string): Promise<JWTPayload | null> {
  try { return (await jwtVerify(token, keysOf(issuer), { issuer, audience, typ, algorithms: ["RS256", "ES256"], requiredClaims: ["exp", "sub"] })).payload; }
  catch { return null; }
}
/** Who signed in to the web app. `allowed` only for the admin's own, confirmed email address. */
export async function personFrom(idToken: string, { issuer, client, admin }: Accounts) {
  // Connector tokens are signed by the same service but are not proof that someone is signing in here.
  try { if (/at\+jwt$/i.test(decodeProtectedHeader(idToken).typ ?? "")) return null; } catch { return null; }
  const claims = await verified(idToken, issuer, client);
  if (!claims) return null;
  // Plain characters only: some others turn into ordinary letters when lower-cased.
  const email = typeof claims.email === "string" && /^[\x21-\x7e]+$/.test(claims.email) ? claims.email.toLowerCase() : "";
  return { subject: claims.sub!, email, allowed: claims.email_verified === true && email === admin };
}
/** Which account a connector such as Claude acts for. Its token must have been made for one of these MCP addresses. */
export async function connectorFrom(token: string, { issuer }: Accounts, addresses: string[]) {
  const claims = await verified(token, issuer, addresses, "at+jwt");
  if (!claims) return null;
  const id = String(claims.client_id ?? "");
  let name = "connector";
  try { name = new URL(id).hostname; } catch { /* registered by id, not by address */ }
  // The account service cannot take back a token it has given out, so Navi keeps its own list.
  const blocked = setting("NAVI_BLOCKED_CONNECTORS").toLowerCase().split(",").map((s) => s.trim()).some((s) => s && (s === name || s === id.toLowerCase()));
  return { subject: claims.sub!, name, blocked };
}
export const JWT = /^[\w-]+\.[\w-]+\.[\w-]+$/;
/** Tells an MCP client where to sign in (RFC 9728). */
export const challenge = (metadata: string | null) => (metadata ? `Bearer resource_metadata="${metadata}"` : "Bearer");
export const resourceMetadata = (resource: string, issuer: string) => ({ resource, authorization_servers: [issuer], scopes_supported: ["openid", "email", "offline_access"], bearer_methods_supported: ["header"], resource_name: "Navi" });
