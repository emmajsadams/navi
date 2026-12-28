import { cookies } from "next/headers";
import { NextResponse } from "next/server";
import { SESSION, OLD_SESSION, setupAvailable } from "../../../../lib/setup";
import { APP, APP_PENDING, endSession, finishSignIn, PENDING, publicOrigin, signInSettings, toApp, UNFINISHED } from "../../../../lib/sign-in";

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
  // The app keeps its own state and proof, so it does the swap. This only hands it the code, and only in the browser where /start asked who it is.
  if (asked.get("state")?.startsWith(APP)) {
    const [sent, appsOwn] = ((await cookies()).get(APP_PENDING)?.value ?? "").split("~"), known = !!appsOwn && asked.get("state") === sent, code = asked.get("code");
    // Too late, or not asked for here. The app gets no code, and the mark stays for the sign-in it belongs to.
    if (!known) return toApp({ problem: "expired" });
    const answer = toApp(settings && (asked.get("iss") ?? settings.issuer) !== settings.issuer ? { problem: "expired" } : code ? { code } : { problem: "cancelled" }, appsOwn);
    answer.cookies.set(APP_PENDING, "", { path: "/api/session", maxAge: 0, httpOnly: true, sameSite: "lax", secure });
    return answer;
  }
  if (!settings || !setupAvailable()) return go("/sign-in?problem=off");
  const [state, verifier, timeZone] = ((await cookies()).get(PENDING)?.value ?? "").split("~"), code = asked.get("code");
  // Also where the account service sends the browser after signing out, with nothing to report.
  if (!["code", "state", "error"].some((name) => asked.has(name))) return go(state === UNFINISHED ? "/sign-in?problem=ended" : "/sign-in");
  if (!state || !verifier || asked.get("state") !== state || (asked.get("iss") ?? settings.issuer) !== settings.issuer) return go("/sign-in?problem=expired");
  if (!code) return go("/sign-in?problem=cancelled");
  const signedIn = await finishSignIn({ origin, code, verifier, timeZone });
  if ("problem" in signedIn) return go(`/sign-in?problem=${signedIn.problem}`);
  const done = go("/");
  const before = (await cookies()).get(SESSION)?.value;
  if (before) await endSession(before); // nothing could cancel it once its cookie is gone
  done.cookies.set(SESSION, signedIn.token, { httpOnly: true, sameSite: "lax", secure, path: "/", maxAge: Math.floor((signedIn.expiresAt - Date.now()) / 1000) });
  done.cookies.delete(OLD_SESSION);
  return done;
}
