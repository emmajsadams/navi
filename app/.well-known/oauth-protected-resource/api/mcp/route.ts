import { resourceMetadata } from "../../../../../lib/account";
import { setupAvailable } from "../../../../../lib/setup";
import { publicOrigin, signInSettings } from "../../../../../lib/sign-in";

/** Tells Claude, ChatGPT and other MCP clients where to ask for access to /api/mcp. */
export async function GET(request: Request) {
  const settings = signInSettings();
  if (!settings || !setupAvailable()) return Response.json({ error: "Not found" }, { status: 404 });
  return Response.json(resourceMetadata(`${publicOrigin(request)}/api/mcp`, settings.issuer), { headers: { "cache-control": "public, max-age=300", "access-control-allow-origin": "*" } });
}
