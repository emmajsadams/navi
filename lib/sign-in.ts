import { issuerUrl } from "./account";

/** The web app's half of signing in with an account. Server-only. The database decides who is allowed. */
export const PENDING = "navi_sign_in";
export function signInSettings() {
  const issuer = issuerUrl(process.env.NAVI_SIGN_IN_ISSUER), client = process.env.NAVI_SIGN_IN_CLIENT?.trim();
  return issuer && client ? { issuer, client } : null;
}
/** The address people see, which a proxy in front may have changed. */
export function publicOrigin(request: Request) {
  const url = new URL(request.url), host = request.headers.get("x-forwarded-host") ?? request.headers.get("host") ?? url.host;
  return new URL(`${request.headers.get("x-forwarded-proto") ?? url.protocol.slice(0, -1)}://${host}`).origin;
}
export async function endpoints(issuer: string) {
  const found = (await (await fetch(`${issuer}/.well-known/openid-configuration`, { redirect: "error", signal: AbortSignal.timeout(10_000) })).json()) as { issuer: string; authorization_endpoint: string; token_endpoint: string };
  // The sign-in code is sent here, so it must be the same service.
  if (found.issuer !== issuer || [found.authorization_endpoint, found.token_endpoint].some((e) => new URL(e).origin !== issuer)) throw new Error("Unexpected sign-in service");
  return found;
}
export const random = () => Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
export const metadataUrl = (request: Request) => (signInSettings() ? `${publicOrigin(request)}/.well-known/oauth-protected-resource/api/mcp` : null);
