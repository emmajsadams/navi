import type { AuthConfig } from "convex/server";
// Only identities Navi signs itself, with a key unique to each deployment. People and connectors that sign in with an account
// are checked in http.ts first; their own tokens are never accepted here, so another account at the same service gets nothing.
// Convex rejects a deploy if a variable read here is unset, so a missing key fails closed.
export default {
  providers: [{ type: "customJwt" as const, issuer: "https://mcp.navi.invalid", applicationID: "navi-mcp", algorithm: "ES256" as const, jwks: process.env.NAVI_JWKS! }],
} satisfies AuthConfig;
