// Draws every app icon from docs/design/*.svg. Run after changing them: node scripts/generate-icons.mjs
import { chromium } from "@playwright/test";
import { readFileSync } from "node:fs";
const browser = await chromium.launch();
async function draw(name, size, path) {
  const page = await browser.newPage({ viewport: { width: size, height: size } });
  await page.setContent(`<style>body{margin:0}svg{display:block;width:100vw;height:100vh}</style>${readFileSync(`docs/design/icon-${name}.svg`, "utf8")}`);
  await page.screenshot({ path });
  await page.close();
}
await draw("light", 192, "public/icons/navi-192.png");
await draw("light", 512, "public/icons/navi-512.png");
await draw("light", 512, "public/icons/navi-maskable-512.png"); // the lit point sits inside the safe zone
await draw("light", 180, "app/apple-icon.png");
await draw("light", 64, "app/icon.png"); // browser tabs
await draw("light", 1024, "ios/Navi/Assets.xcassets/AppIcon.appiconset/icon.png");
await draw("dark", 1024, "ios/Navi/Assets.xcassets/AppIcon.appiconset/icon-dark.png");
await browser.close();
