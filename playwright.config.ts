import { defineConfig, devices } from "@playwright/test";
export default defineConfig({
  testDir: "./tests/e2e",
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  globalSetup: "./tests/support/allow-owner.ts",
  retries: process.env.CI ? 2 : 0,
  reporter: [["list"], ["html", { open: "never" }]],
  use: {
    baseURL: "http://127.0.0.1:3100",
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
  },
  projects: [
    { name: "desktop", use: { ...devices["Desktop Chrome"] } },
    {
      name: "mobile",
      use: { ...devices["iPhone 13"], defaultBrowserType: "chromium" },
    },
  ],
  // One copy without a backend, one using this checkout's own test database (NAVI_PORT=3310 pnpm navi:setup), and the same with account sign-in,
  // against a pretend account service. That database is told to trust the pretend service while the tests run.
  webServer: [
    { command: "pnpm start --hostname 127.0.0.1 --port 3100", url: "http://127.0.0.1:3100", env: { NAVI_SITE_URL: "" }, reuseExistingServer: false },
    { command: "pnpm start --hostname 127.0.0.1 --port 3101", url: "http://127.0.0.1:3101/sign-in", env: { NAVI_SITE_URL: "http://127.0.0.1:3311" }, reuseExistingServer: false },
    { command: "pnpm exec tsx tests/support/issuer-server.ts", url: "http://127.0.0.1:3103/.well-known/openid-configuration", reuseExistingServer: false },
    { command: "pnpm start --hostname 127.0.0.1 --port 3102", url: "http://127.0.0.1:3102/sign-in", env: { NAVI_SITE_URL: "http://127.0.0.1:3311", NAVI_SIGN_IN_ISSUER: "http://127.0.0.1:3103", NAVI_SIGN_IN_CLIENT: "navi-client" }, reuseExistingServer: false },
  ],
});
