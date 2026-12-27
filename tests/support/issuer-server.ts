import { createHash, randomUUID } from "node:crypto";
import { createServer } from "node:http";
import { fakeIssuer } from "./issuer";

/** A pretend account service for browser tests: a page to pick an account, then a code that works once, with its proof. Like a real one, it remembers the browser until it is told to sign out. */
const issuer = "http://127.0.0.1:3103", idp = await fakeIssuer(issuer), codes = new Map<string, { email: string; challenge: string; redirect: string }>();
createServer(async (request, response) => {
  const url = new URL(request.url!, issuer), remembered = /pretend=([^;]+)/.exec(request.headers.cookie ?? "")?.[1], go = (to: string, email: string) => { response.writeHead(302, { location: to, "set-cookie": `pretend=${email}; Path=/oauth; HttpOnly${email ? "" : "; Max-Age=0"}` }); response.end(); };
  const send = (status: number, body: unknown, type = "application/json") => { response.writeHead(status, { "content-type": type }); response.end(type === "application/json" ? JSON.stringify(body) : String(body)); };
  if (url.pathname.endsWith("openid-configuration")) return send(200, idp.discovery);
  if (url.pathname.endsWith("jwks.json")) return send(200, idp.jwks);
  if (url.pathname === "/access-token") return send(200, { token: await idp.accessToken({ sub: url.searchParams.get("sub"), aud: url.searchParams.get("aud") }) });
  if (url.pathname === "/oauth/authorize") {
    const redirect = url.searchParams.get("redirect_uri")!, back = (query: Record<string, string>) => `${redirect}?${new URLSearchParams({ ...query, state: url.searchParams.get("state")!, iss: issuer })}`;
    const email = url.searchParams.get("pick") ?? (url.searchParams.get("prompt") === "login" ? undefined : remembered);
    if (email) { const code = randomUUID(); codes.set(code, { email, challenge: url.searchParams.get("code_challenge")!, redirect }); return go(back({ code }), email); }
    const links = ["owner@example.com", "someone@example.com"].map((pick) => `<p><a href="?${new URLSearchParams([...url.searchParams, ["pick", pick]]).toString().replace(/&/g, "&amp;")}">${pick}</a></p>`);
    return send(200, `<!doctype html><html lang="en"><link rel="icon" href="data:,"><title>Pretend accounts</title><h1>Choose an account</h1>${links.join("")}<p><a href="${back({ error: "access_denied" }).replace(/&/g, "&amp;")}">Cancel</a></p>`, "text/html");
  }
  if (url.pathname === "/oauth/end_session") {
    const back = url.searchParams.get("post_logout_redirect_uri");
    return url.searchParams.get("client_id") === "navi-client" && back === "http://127.0.0.1:3102/api/session/callback" ? go(back, "") : send(400, { error: "invalid_request" });
  }
  if (url.pathname === "/oauth/token") {
    let body = ""; for await (const part of request) body += part;
    const asked = new URLSearchParams(body), known = codes.get(asked.get("code")!);
    codes.delete(asked.get("code")!);
    if (!known || known.redirect !== asked.get("redirect_uri") || createHash("sha256").update(asked.get("code_verifier") ?? "").digest("base64url") !== known.challenge) return send(400, { error: "invalid_grant" });
    return send(200, { id_token: await idp.idToken({ email: known.email, sub: known.email }), token_type: "Bearer" });
  }
  send(404, {});
}).listen(3103, "127.0.0.1");
