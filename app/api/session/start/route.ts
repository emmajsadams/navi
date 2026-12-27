import { NextResponse } from "next/server";
import { setupAvailable } from "../../../../lib/setup";
import { endpoints, PENDING, publicOrigin, random, signInSettings } from "../../../../lib/sign-in";

/** Sends the browser to the account service. What comes back must match what is kept here, so a link from someone else cannot sign this browser in. */
export async function GET(request: Request) {
  const settings = signInSettings(), origin = publicOrigin(request), asked = new URL(request.url).searchParams;
  if (!settings || !setupAvailable()) return NextResponse.redirect(`${origin}/sign-in?problem=off`);
  const state = random(), verifier = random();
  let timeZone = "UTC";
  try { timeZone = new Intl.DateTimeFormat("en-US", { timeZone: asked.get("tz") ?? "UTC" }).resolvedOptions().timeZone; } catch { /* keep UTC */ }
  try {
    const to = new URL((await endpoints(settings.issuer)).authorization_endpoint);
    to.search = String(new URLSearchParams({
      client_id: settings.client, response_type: "code", redirect_uri: `${origin}/api/session/callback`, scope: "openid email", state, code_challenge_method: "S256",
      code_challenge: Buffer.from(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(verifier))).toString("base64url"),
      ...(asked.get("again") ? { prompt: "login" } : {}), // otherwise the wrong account would be used again without asking
    }));
    const answer = NextResponse.redirect(to);
    answer.cookies.set(PENDING, [state, verifier, timeZone].join("~"), { httpOnly: true, sameSite: "lax", secure: origin.startsWith("https:"), path: "/api/session", maxAge: 600 });
    answer.headers.set("cache-control", "no-store");
    return answer;
  } catch { return NextResponse.redirect(`${origin}/sign-in?problem=service`); }
}
