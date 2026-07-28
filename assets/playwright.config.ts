import {defineConfig} from "@playwright/test";

const baseURL =
  process.env.PLAYWRIGHT_BASE_URL ?? "http://127.0.0.1:4000";

export default defineConfig({
  testDir: "./e2e",
  outputDir: "../.playwright/results",
  fullyParallel: false,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 1 : 0,
  workers: 1,
  timeout: 60_000,
  expect: {
    timeout: 15_000,
  },
  reporter: [
    ["list"],
    ["html", {open: "never", outputFolder: "../.playwright/report"}],
  ],
  use: {
    baseURL,
    ignoreHTTPSErrors: true,
    screenshot: "only-on-failure",
    trace: "retain-on-failure",
    video: "retain-on-failure",
    launchOptions: {
      args: ["--enable-unsafe-swiftshader", "--use-angle=swiftshader"],
    },
  },
  webServer:
    process.env.PLAYWRIGHT_SKIP_WEBSERVER === "1"
      ? undefined
      : {
          command: "cd .. && mix phx.server",
          url: `${baseURL}/healthz`,
          reuseExistingServer: true,
          timeout: 120_000,
        },
  projects: [
    {
      name: "desktop-chromium",
      use: {
        browserName: "chromium",
        viewport: {width: 1440, height: 900},
      },
    },
    {
      name: "tablet-chromium",
      use: {
        browserName: "chromium",
        viewport: {width: 1024, height: 768},
        deviceScaleFactor: 1,
        hasTouch: true,
        isMobile: true,
      },
    },
  ],
});
