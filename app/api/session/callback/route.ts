import { cookies } from "next/headers";
import { NextResponse } from "next/server";
import { describeFailure } from "../../../../lib/log";
import { SESSION, OLD_SESSION, setupAvailable, siteUrl, TOKEN } from "../../../../lib/setup";
import { endpoints, endSession, PENDING, publicOrigin, signInSettings, UNFINISHED } from "../../../../lib/sign-in";

/** Back from the account service. The database checks who it was and, for the admin only, gives this browser its own session. */
export async function GET(request: Request) {
  const settings = signInSettings(), origin = publicOrigin(request), asked = new URL(request.url).searchParams;
  const secure = origin.startsWith("https:");
  const go = (path: string) => {
    const answer = NextResponse.redirect(`${origin}${path}`);
    answer.cookies.set(PENDING, "", { path: "/api/session", maxAge: 0, httpOnly: true, sameSite: "lax", secure });
    answer.headers.set("cache-control", "no-store");
    return answer;
  };
  if (!settings || !setupAvailable()) return go("/sign-in?problem=off");
  const [state, verifier, timeZone] = ((await cookies()).get(PENDING)?.value ?? "").split("~"), code = asked.get("code");
  // Also where the account service sends the browser after signing out, with nothing to report.
  if (!["code", "state", "error"].some((name) => asked.has(name))) return go(state === UNFINISHED ? "/sign-in?problem=ended" : "/sign-in");
  if (!state || !verifier || asked.get("state") !== state || (asked.get("iss") ?? settings.issuer) !== settings.issuer) return go("/sign-in?problem=expired");
  if (!code) return go("/sign-in?problem=cancelled");
  const failed = (what: string, problem = "service") => { console.error(`[navi] sign-in failed: ${what}`); return go(`/sign-in?problem=${problem}`); };
  try {
    const exchanged = await fetch((await endpoints(settings.issuer)).token_endpoint, {
      method: "POST", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(15_000), headers: { "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
      body: String(new URLSearchParams({ grant_type: "authorization_code", code, code_verifier: verifier, client_id: settings.client, redirect_uri: `${origin}/api/session/callback` })),
    });
    const { id_token: idToken } = exchanged.ok ? ((await exchanged.json()) as { id_token?: string }) : {};
    if (!idToken) return failed(`the account service answered ${exchanged.status}`);
    const answer = await fetch(`${siteUrl()}/session`, { method: "POST", redirect: "error", cache: "no-store", signal: AbortSignal.timeout(20_000), headers: { "content-type": "application/json" }, body: JSON.stringify({ idToken, timeZone }) });
    if (answer.status === 403) return go("/sign-in?problem=account");
    if (answer.status === 503) return failed("the database answered 503", "off");
    const { token = "", expiresAt = 0 } = answer.ok ? ((await answer.json()) as { token?: string; expiresAt?: number }) : {};
    if (!TOKEN.test(token)) return failed(`the database answered ${answer.status}`);
    const done = go("/");
    const before = (await cookies()).get(SESSION)?.value;
    if (before) await endSession(before); // nothing could cancel it once its cookie is gone
    done.cookies.set(SESSION, token, { httpOnly: true, sameSite: "lax", secure, path: "/", maxAge: Math.floor((expiresAt - Date.now()) / 1000) });
    done.cookies.delete(OLD_SESSION);
    return done;
  } catch (cause) { return failed(describeFailure(cause)); }
}
