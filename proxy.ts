import { NextResponse, type NextRequest } from "next/server";
import { SESSION, setupAvailable, TOKEN } from "./lib/setup";

const OLD_SESSION = "luma_session"; // before the app was renamed

/** Convenience only: every API call checks the token itself. */
export default function proxy(req: NextRequest) {
  const { pathname } = req.nextUrl;
  if (!setupAvailable()) return pathname.startsWith("/api") ? NextResponse.json({ error: "Setup unavailable" }, { status: 503 }) : NextResponse.next();
  if (pathname.startsWith("/api") || pathname.startsWith("/feed/") || pathname === "/sign-in" || req.cookies.has(SESSION)) return NextResponse.next();
  const old = req.cookies.get(OLD_SESSION)?.value;
  if (old && TOKEN.test(old)) {
    // Keep a browser that signed in under the old name signed in. The request is repeated with the new cookie.
    const again = NextResponse.redirect(req.nextUrl);
    again.cookies.set(SESSION, old, { httpOnly: true, sameSite: "lax", secure: (req.headers.get("x-forwarded-proto") ?? req.nextUrl.protocol).startsWith("https"), path: "/", maxAge: 60 * 60 * 24 * 365 });
    again.cookies.delete(OLD_SESSION);
    return again;
  }
  const url = req.nextUrl.clone();
  url.pathname = "/sign-in"; url.search = "";
  return NextResponse.redirect(url);
}
export const config = { matcher: ["/((?!_next|icons/|[^?]*\\.(?:png|ico|svg|webmanifest|css|js)$).*)", "/api/:path*"] };
