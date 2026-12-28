import { NextResponse } from "next/server";
import { setupAvailable } from "../../../../lib/setup";
import { APP, APP_PENDING, endpoints, NONCE, PENDING, publicOrigin, random, signInSettings, toApp } from "../../../../lib/sign-in";

/** Sends the browser to the account service. What comes back must match what is kept here, so a link from someone else cannot sign this browser in.
 *  The iPhone and Mac apps start here too, with `app` (the SHA-256 of a proof only they have) and `state`. The callback answers the app only in the browser that came through here. */
export async function GET(request: Request) {
  const settings = signInSettings(), origin = publicOrigin(request), asked = new URL(request.url).searchParams;
  const app = asked.get("app"), appsOwn = asked.get("state") ?? "";
  if (app !== null && !(NONCE.test(app) && NONCE.test(appsOwn))) return new Response("Bad request", { status: 400 });
  const failed = (problem: string) => (app === null ? NextResponse.redirect(`${origin}/sign-in?problem=${problem}`) : toApp({ problem }, appsOwn));
  if (!settings || !setupAvailable()) return failed("off");
  const verifier = random(), state = app === null ? random() : APP + random();
  let timeZone = "UTC";
  try { timeZone = new Intl.DateTimeFormat("en-US", { timeZone: asked.get("tz") ?? "UTC" }).resolvedOptions().timeZone; } catch { /* keep UTC */ }
  try {
    const to = new URL((await endpoints(settings.issuer)).authorization_endpoint);
    to.search = String(new URLSearchParams({
      client_id: settings.client, response_type: "code", redirect_uri: `${origin}/api/session/callback`, scope: "openid email", state, code_challenge_method: "S256",
      code_challenge: app ?? Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))).toString("base64url"),
      // Otherwise the wrong account would be used again without asking, or another app could open this and get a code from a browser that is signed in, unseen.
      ...(app !== null || asked.get("again") ? { prompt: "login" } : {}),
    }));
    const answer = NextResponse.redirect(to);
    const [name, value] = app === null ? [PENDING, [state, verifier, timeZone]] : [APP_PENDING, [state, appsOwn]];
    answer.cookies.set(name, value.join("~"), { httpOnly: true, sameSite: "lax", secure: origin.startsWith("https:"), path: "/api/session", maxAge: 600 });
    answer.headers.set("cache-control", "no-store");
    return answer;
  } catch { return failed("service"); }
}
