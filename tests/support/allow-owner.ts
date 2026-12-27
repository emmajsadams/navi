import { admin, localSite } from "../../lib/local/runtime";

/** Runs once, before every browser test. Doing it in a test made two of them write at once, which the database refuses. */
export default async function allowOwner() {
  // This changes who may sign in to the backend it finds, so it must never find the one in daily use.
  if (localSite() !== "http://127.0.0.1:3311") throw new Error("Browser tests need a throwaway backend. In a separate checkout, run: NAVI_PORT=3310 pnpm navi:setup");
  for (const [name, value] of [["NAVI_ADMIN_EMAIL", "owner@example.com"], ["NAVI_SIGN_IN_ISSUER", "http://127.0.0.1:3103"], ["NAVI_SIGN_IN_CLIENT", "navi-client"], ["NAVI_WEB_ORIGIN", "http://127.0.0.1:3102"]]) await admin("env", "set", name, value);
}
