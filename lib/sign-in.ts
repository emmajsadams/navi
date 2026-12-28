import { NextResponse } from "next/server";
import { issuerUrl } from "./account";
import { describeFailure } from "./log";
import { siteUrl, TOKEN } from "./setup";

/** The web app's half of signing in with an account. Server-only. The database decides who is allowed. */
export const PENDING = "navi_sign_in";
/** Kept in PENDING while the account service signs out, if Navi's own part failed. It has no verifier, so it cannot finish a sign-in. */
export const UNFINISHED = "unfinished";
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
  const found = (await (await fetch(`${issuer}/.well-known/openid-configuration`, { redirect: "error", signal: AbortSignal.timeout(10_000) })).json()) as { issuer: string; authorization_endpoint: string; token_endpoint: string; end_session_endpoint?: string };
  // The sign-in code is sent here, so it must be the same service.
  if (found.issuer !== issuer || [found.authorization_endpoint, found.token_endpoint].some((e) => new URL(e).origin !== issuer)) throw new Error("Unexpected sign-in service");
  return found;
}
/** What `random` makes, and what an app must send: 32 random bytes, or the SHA-256 of a proof. */
export const NONCE = /^[A-Za-z0-9_-]{43}$/;
/** Starts the state of a sign-in begun by the iPhone or Mac app. A browser's own state never has a dot. */
export const APP = "app.";
/** Kept in the sheet while the app's sign-in runs: the state sent to the account service, and the one the app sent.
 *  Without it, another app could skip /start, which always asks who it is, and get a code from a browser that is still signed in. */
export const APP_PENDING = "navi_app_sign_in";
/** Back to the app, from Apple's sign-in sheet. Never with a token: other apps can ask to open these addresses too. */
export const toApp = (result: { code: string } | { problem: string }, state?: string) =>
  new NextResponse(null, { status: 302, headers: { location: `navi://signed-in?${new URLSearchParams({ ...result, ...(state ? { state } : {}) })}`, "cache-control": "no-store" } });

export type Problem = "expired" | "account" | "service" | "off";
/** Swaps the one-time code for a Navi session. The account service checks the proof, and the database checks who it was. */
export async function finishSignIn({ origin, code, verifier, timeZone, device }: { origin: string; code: string; verifier: string; timeZone: unknown; device?: unknown }): Promise<{ token: string; expiresAt: number } | { problem: Problem }> {
  const settings = signInSettings();
  if (!settings || !siteUrl()) return { problem: "off" };
  const failed = (what: string, problem: Problem = "service") => { console.error(`[navi] sign-in failed: ${what}`); return { problem }; };
  try {
    const exchanged = await fetch((await endpoints(settings.issuer)).token_endpoint, {
      method: "POST", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(15_000), headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
      body: String(new URLSearchParams({ grant_type: "authorization_code", code, code_verifier: verifier, client_id: settings.client, redirect_uri: `${origin}/api/session/callback` })),
    });
    const { id_token: idToken, error } = ((await exchanged.json().catch(() => null)) ?? {}) as { id_token?: string; error?: string };
    if (!exchanged.ok || !idToken) return failed(`the account service answered ${exchanged.status}`, error === "invalid_grant" ? "expired" : "service");
    const answer = await fetch(`${siteUrl()}/session`, { method: "POST", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(20_000), headers: { "content-type": "application/json" }, body: JSON.stringify({ idToken, timeZone, device }) });
    if (answer.status === 403) return { problem: "account" };
    if (answer.status === 503) return failed("the database answered 503", "off");
    const { token = "", expiresAt = 0 } = answer.ok ? ((await answer.json()) as { token?: string; expiresAt?: number }) : {};
    return TOKEN.test(token) ? { token, expiresAt } : failed(`the database answered ${answer.status}`);
  } catch (cause) { return failed(describeFailure(cause)); }
}
/** Says that signing out failed, in the log only. */
export const signOutFailed = (cause: unknown) => { console.error(`[navi] sign-out failed: ${typeof cause === "number" ? `status ${cause}` : describeFailure(cause)}`); return false; };
/** Cancels a session made by signing in with an account. A token made for a device stays valid. False if it could not. */
export async function endSession(token: string) {
  const site = siteUrl();
  if (!site || !TOKEN.test(token)) return true;
  return fetch(`${site}/session`, { method: "DELETE", headers: { authorization: `Bearer ${token}` }, redirect: "error", signal: AbortSignal.timeout(5_000) }).then((r) => r.ok || signOutFailed(r.status), signOutFailed);
}
/** Where to send the browser to sign out of the account service too. Without this, the next person to press Sign in there would be let in. Null if the service does not offer it. */
export async function signOutAddress(settings: { issuer: string; client: string }, origin: string) {
  const { end_session_endpoint: end } = await endpoints(settings.issuer);
  if (!end || new URL(end).origin !== settings.issuer) return null;
  const to = new URL(end);
  to.search = String(new URLSearchParams({ client_id: settings.client, post_logout_redirect_uri: `${origin}/api/session/callback` }));
  return to.href;
}
export const random = () => Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString("base64url");
export const metadataUrl = (request: Request) => (signInSettings() ? `${publicOrigin(request)}/.well-known/oauth-protected-resource/api/mcp` : null);
