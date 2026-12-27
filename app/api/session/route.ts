import { cookies } from "next/headers";
import { describeFailure } from "../../../lib/log";
import { ACCOUNT, PENDING, publicOrigin, signInSettings, signOutAddress, UNFINISHED } from "../../../lib/sign-in";
import { callBackend, OLD_SESSION, sameOrigin, SESSION, setupAvailable, siteUrl, TOKEN } from "../../../lib/setup";

/** Signs in by keeping the device's access token in a cookie that page scripts cannot read. */
export async function POST(request: Request) {
  if (!setupAvailable()) return Response.json({ error: "Setup unavailable" }, { status: 503 });
  if (!sameOrigin(request)) return Response.json({ error: "Refused" }, { status: 403 });
  const { token } = (await request.json().catch(() => ({}))) as { token?: unknown };
  if (typeof token !== "string" || !TOKEN.test(token)) return Response.json({ error: "That is not a Navi access token." }, { status: 400 });
  const answer = await callBackend(token, JSON.stringify({ fn: "feeds", args: {} })).catch(() => null);
  if (!answer) return Response.json({ error: "Can't reach Navi's database. It may be restarting." }, { status: 502 });
  if (!answer.ok) return Response.json({ error: answer.status === 401 ? "This token is wrong or was revoked." : "Navi could not check this token." }, { status: answer.status });
  (await cookies()).set(SESSION, token, { httpOnly: true, sameSite: "lax", secure: new URL(request.headers.get("origin")!).protocol === "https:", path: "/", maxAge: 60 * 60 * 24 * 365 });
  (await cookies()).delete(OLD_SESSION);
  (await cookies()).delete(ACCOUNT);
  return Response.json({ ok: true });
}
/** Signs out, and answers with where the browser should go `next`. */
export async function DELETE(request: Request) {
  if (!sameOrigin(request)) return Response.json({ error: "Refused" }, { status: 403 });
  const jar = await cookies(), token = jar.get(SESSION)?.value ?? "", site = siteUrl(), account = jar.get(ACCOUNT) !== undefined, settings = signInSettings();
  // Cancels a session made by signing in with an account. A token made for this device stays valid, as before. Signing out works even if this fails.
  const failed = (cause: unknown) => { console.error(`[navi] sign-out failed: ${typeof cause === "number" ? `status ${cause}` : describeFailure(cause)}`); return false; };
  const [ended, away] = await Promise.all([
    !site || !TOKEN.test(token) || fetch(`${site}/session`, { method: "DELETE", headers: { authorization: `Bearer ${token}` }, redirect: "error", signal: AbortSignal.timeout(5_000) }).then((r) => r.ok || failed(r.status), failed),
    account && settings ? signOutAddress(settings, publicOrigin(request)).catch((cause: unknown) => { failed(cause); return null; }) : null,
  ]);
  for (const name of [SESSION, OLD_SESSION, ACCOUNT]) jar.delete(name); // with the old one left, the next page would sign in again
  if (!account) return Response.json({ next: "/sign-in" });
  if (away && !ended) jar.set(PENDING, UNFINISHED, { httpOnly: true, sameSite: "lax", secure: publicOrigin(request).startsWith("https:"), path: "/api/session", maxAge: 600 });
  return Response.json({ next: away ?? `/sign-in?problem=${ended ? "remembered" : "ended"}` });
}
