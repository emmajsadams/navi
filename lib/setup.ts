/** Where the Navi backend's HTTP endpoint is. Server-only. Without it the app shows a setup message and no data. */
export function siteUrl() {
  const value = process.env.NAVI_SITE_URL?.trim();
  if (!value) return null;
  try {
    const url = new URL(value);
    // Access tokens travel over this link, so plain HTTP is only allowed inside this machine.
    return url.protocol === "https:" || ["127.0.0.1", "localhost"].includes(url.hostname) ? url.origin : null;
  } catch { return null; }
}
/** Where a page may send large files directly: this deployment's own storage, or nowhere for a database on this machine. */
export function appOrigins(site: string | undefined) {
  const name = /^https:\/\/([a-z0-9.-]+)\.convex\.site\/?$/.exec(site?.trim() ?? "")?.[1];
  return name ? [`https://${name}.convex.cloud`] : [];
}
export const setupAvailable = () => siteUrl() !== null;
export const SESSION = "navi_session";
export const OLD_SESSION = "luma_session"; // before the app was renamed
/** Tokens made before the app was renamed start with luma_ and still work. */
export const TOKEN = /^(?:navi|luma)_[A-Za-z0-9_-]{43}$/;

/** Another website must not be able to act through a signed-in browser. */
export function sameOrigin(request: Request, type = "application/json") {
  const origin = request.headers.get("origin"), host = request.headers.get("x-forwarded-host") ?? request.headers.get("host");
  try { return !!origin && new URL(origin).host === host && (request.headers.get("content-type") ?? "").startsWith(type); } catch { return false; }
}
export const callBackend = (token: string, body: string) =>
  fetch(`${siteUrl()}/app`, { method: "POST", headers: { authorization: `Bearer ${token}`, "content-type": "application/json" }, body, cache: "no-store", redirect: "error", signal: AbortSignal.timeout(20_000) });
