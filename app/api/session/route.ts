import { cookies } from "next/headers";
import { endSession, PENDING, publicOrigin, signInSettings, signOutAddress, signOutFailed, UNFINISHED } from "../../../lib/sign-in";
import { callBackend, OLD_SESSION, sameOrigin, SESSION, setupAvailable, TOKEN } from "../../../lib/setup";

/** Signs in by keeping the device's access token in a cookie that page scripts cannot read. */
export async function POST(request: Request) {
  if (!setupAvailable()) return Response.json({ error: "Setup unavailable" }, { status: 503 });
  if (!sameOrigin(request)) return Response.json({ error: "Refused" }, { status: 403 });
  const { token } = (await request.json().catch(() => ({}))) as { token?: unknown };
  if (typeof token !== "string" || !TOKEN.test(token)) return Response.json({ error: "That is not a Navi access token." }, { status: 400 });
  const answer = await callBackend(token, JSON.stringify({ fn: "feeds", args: {} })).catch(() => null);
  if (!answer) return Response.json({ error: "Can't reach Navi's database. It may be restarting." }, { status: 502 });
  if (!answer.ok) return Response.json({ error: answer.status === 401 ? "This token is wrong or was revoked." : "Navi could not check this token." }, { status: answer.status });
  const before = (await cookies()).get(SESSION)?.value;
  if (before && before !== token) await endSession(before); // nothing could cancel it once its cookie is gone
  (await cookies()).set(SESSION, token, { httpOnly: true, sameSite: "lax", secure: new URL(request.headers.get("origin")!).protocol === "https:", path: "/", maxAge: 60 * 60 * 24 * 365 });
  (await cookies()).delete(OLD_SESSION);
  return Response.json({ ok: true });
}
/** Signs out, and answers with where the browser should go `next`. */
export async function DELETE(request: Request) {
  if (!sameOrigin(request)) return Response.json({ error: "Refused" }, { status: 403 });
  const jar = await cookies(), settings = signInSettings();
  // The browser may be signed in to the account service however it got into Navi, for example from approving a connector. So this always signs out there too.
  const [ended, away] = await Promise.all([
    endSession(jar.get(SESSION)?.value ?? ""), // signing out works even if this fails
    settings && signOutAddress(settings, publicOrigin(request)).catch((cause: unknown) => { signOutFailed(cause); return null; }),
  ]);
  for (const name of [SESSION, OLD_SESSION]) jar.delete(name); // with the old one left, the next page would sign in again
  if (!settings) return Response.json({ next: "/sign-in" });
  if (away && !ended) jar.set(PENDING, UNFINISHED, { httpOnly: true, sameSite: "lax", secure: publicOrigin(request).startsWith("https:"), path: "/api/session", maxAge: 600 });
  return Response.json({ next: away ?? `/sign-in?problem=${ended ? "remembered" : "both"}` });
}
