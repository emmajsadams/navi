import { expect, test } from "./fixtures";
test("install manifest links to real correctly sized icons", async ({
  page,
  request,
}) => {
  await page.goto("/");
  const href = await page.locator('link[rel="manifest"]').getAttribute("href");
  expect(href).toBeTruthy();
  const response = await request.get(href!);
  expect(response.ok()).toBe(true);
  const manifest = await response.json();
  expect(manifest).toMatchObject({
    name: "Navi",
    short_name: "Navi",
    start_url: "/",
    scope: "/",
    display: "standalone",
  });
  expect(manifest.icons.map((icon: { sizes: string }) => icon.sizes)).toEqual(
    expect.arrayContaining(["192x192", "512x512"]),
  );
  for (const icon of manifest.icons) {
    const result = await request.get(icon.src);
    expect(result.headers()["content-type"]).toContain("image/png");
    const dimensions = await page.evaluate(async (src) => {
      const image = new Image();
      image.src = src;
      await image.decode();
      return `${image.naturalWidth}x${image.naturalHeight}`;
    }, icon.src);
    expect(dimensions).toBe(icon.sizes);
  }
});
test("the tab icon and Apple icon are linked and load", async ({ page, request }) => {
  await page.goto("/");
  for (const [rel, size] of [["icon", 64], ["apple-touch-icon", 180]] as const) {
    const href = await page.locator(`link[rel="${rel}"]`).getAttribute("href", { timeout: 5000 });
    expect((await request.get(href!)).headers()["content-type"]).toContain("image/png");
    expect(await page.evaluate(async (src) => { const image = new Image(); image.src = src; await image.decode(); return image.naturalWidth; }, href!)).toBe(size);
  }
});
