import { setupAvailable, TOKEN } from "../../../../lib/setup";
import { endSession, finishSignIn, NONCE, publicOrigin } from "../../../../lib/sign-in";

const json = (status: number, body: object) => Response.json(body, { status, headers: { "cache-control": "no-store" } });

/** The iPhone or Mac app finishing a sign-in it started. It holds the proof the code was made for, so a code seen by anyone else gets nothing. */
export async function POST(request: Request) {
  const text = await request.text();
  let asked: { code?: unknown; verifier?: unknown; timeZone?: unknown; device?: unknown } | null = null;
  try { asked = text.length < 10_000 ? JSON.parse(text) : null; } catch { /* refused below */ }
  const { code, verifier, timeZone, device } = asked ?? {};
  if (typeof code !== "string" || !code || code.length > 4000 || typeof verifier !== "string" || !NONCE.test(verifier)) return json(400, { problem: "expired" });
  if (device !== "iphone" && device !== "mac") return json(400, { problem: "expired" }); // anything else would become a browser's session, which may manage access tokens
  const done = await finishSignIn({ origin: publicOrigin(request), code, verifier, timeZone, device });
  return "problem" in done ? json({ expired: 400, account: 403, service: 502, off: 503 }[done.problem], done) : json(200, done);
}
/** Signs the app out. A token made for a device can be used elsewhere, so it stays valid. */
export async function DELETE(request: Request) {
  const token = /^Bearer (\S+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
  if (!TOKEN.test(token)) return json(401, { problem: "expired" });
  if (!setupAvailable()) return json(503, { problem: "off" });
  return (await endSession(token)) ? json(200, {}) : json(502, { problem: "service" });
}
