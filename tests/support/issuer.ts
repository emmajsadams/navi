import { exportJWK, generateKeyPair, SignJWT } from "jose";

/** A stand-in for the account service: signs what it would sign. */
export async function fakeIssuer(issuer: string) {
  const { privateKey, publicKey } = await generateKeyPair("RS256"), other = await generateKeyPair("RS256");
  const jwks = { keys: [{ ...(await exportJWK(publicKey)), kid: "k", alg: "RS256", use: "sig" }] };
  type Options = { typ?: string; expires?: string; forged?: boolean };
  const sign = (claims: Record<string, unknown>, { typ = "JWT", expires = "5m", forged }: Options = {}) =>
    new SignJWT({ iss: issuer, ...claims }).setProtectedHeader({ alg: "RS256", kid: "k", typ }).setIssuedAt().setExpirationTime(expires).sign(forged ? other.privateKey : privateKey);
  return {
    issuer, jwks,
    idToken: (claims: object = {}, options?: Options) => sign({ aud: "navi-client", sub: "user_1", email: "owner@example.com", email_verified: true, ...claims }, options),
    accessToken: (claims: object = {}, options?: Options) => sign({ aud: "https://db.test/mcp", sub: "user_1", client_id: "https://claude.example/client.json", scope: "openid email", ...claims }, { typ: "at+jwt", ...options }),
    discovery: { issuer, authorization_endpoint: `${issuer}/oauth/authorize`, token_endpoint: `${issuer}/oauth/token`, jwks_uri: `${issuer}/.well-known/jwks.json`, end_session_endpoint: `${issuer}/oauth/end_session` },
  };
}
