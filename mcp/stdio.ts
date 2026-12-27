import { appendFileSync } from "node:fs";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import { localClient, localDate } from "../lib/local/client";
import { ensureBackend } from "../lib/local/runtime";
import { createServer, type Backend } from "./server";

// NAVI_OWNER, NAVI_TODAY and NAVI_CALL_LOG exist for evals: a throwaway owner, a fixed date, and a tool-call record.
const { NAVI_OWNER = "me", NAVI_TODAY, NAVI_CALL_LOG, NAVI_ACTOR } = process.env;
let connect: (() => Promise<Backend>) | undefined;
const server = createServer({
  // Connect on first use so the handshake is instant even when the backend has to start.
  backend: async () => {
    const url = await ensureBackend();
    return (connect ??= localClient(url, NAVI_OWNER) as () => Promise<Backend>)();
  },
  today: () => NAVI_TODAY ?? localDate(),
  timeZone: () => Intl.DateTimeFormat().resolvedOptions().timeZone,
  actor: NAVI_ACTOR,
  onCall: NAVI_CALL_LOG ? (call) => appendFileSync(NAVI_CALL_LOG, `${JSON.stringify(call)}\n`) : undefined,
});
await server.connect(new StdioServerTransport());
