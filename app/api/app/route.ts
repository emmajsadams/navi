import { callBackend, setupAvailable, TOKEN } from "../../../lib/setup";

/** For Navi's iPhone, Watch and Mac apps, which send their device token. It does what AI clients can't do over MCP, such as keeping a memory. Browser cookies are never used here. */
export async function POST(request: Request) {
  if (!setupAvailable()) return Response.json({ error: "Setup unavailable" }, { status: 503 });
  const token = /^Bearer (.+)$/.exec(request.headers.get("authorization") ?? "")?.[1] ?? "";
  if (!TOKEN.test(token)) return Response.json({ error: "Missing or invalid Navi access token" }, { status: 401 });
  try {
    const answer = await callBackend(token, await request.text());
    return new Response(await answer.text(), { status: answer.status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
  } catch { return Response.json({ error: "Can't reach Navi's database" }, { status: 502 }); }
}
