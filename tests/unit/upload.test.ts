import { createHash } from "node:crypto";
import { afterEach, expect, test, vi } from "vitest";
import { sendFile } from "../../lib/upload";
afterEach(() => vi.unstubAllGlobals());
const stored = { id: "f", name: "a.bin", type: "application/octet-stream" };
const file = (size: number) => new File([new Uint8Array(size)], "a.bin");
function setup(url: string) {
  const web = vi.fn(async (to: string, _init: RequestInit) => Response.json(to === "/api/files" ? { value: stored } : { storageId: "s1" }));
  const call = vi.fn(async (fn: string, _args?: object) => (fn === "uploadUrl" ? url : stored));
  vi.stubGlobal("fetch", web);
  return { web, call, send: (size: number) => sendFile(file(size), call as never) };
}
test("small files go through the app", async () => {
  const { web, call, send } = setup("https://x.convex.cloud/up");
  expect(await send(10)).toEqual(stored);
  expect(web.mock.calls.map((c) => c[0])).toEqual(["/api/files"]);
  expect(call).not.toHaveBeenCalled();
});
test("large files skip the app on a hosted database, and are recorded with their checksum", async () => {
  const { web, call, send } = setup("https://x.convex.cloud/up");
  expect(await send(5_000_000)).toEqual(stored);
  expect(web.mock.calls.map((c) => c[0])).toEqual(["https://x.convex.cloud/up"]);
  expect(call).toHaveBeenLastCalledWith("addFile", { storageId: "s1", name: "a.bin", type: "application/octet-stream", hash: createHash("sha256").update(Buffer.alloc(5_000_000)).digest("hex") });
});
test("on this Mac, where other devices cannot reach storage, large files still go through the app", async () => {
  const { web, send } = setup("http://127.0.0.1:3210/up");
  await send(5_000_000);
  expect(web.mock.calls.map((c) => c[0])).toEqual(["/api/files"]);
});
test("files over the limit are refused before anything is sent", async () => {
  const { web, call, send } = setup("https://x.convex.cloud/up");
  await expect(send(20_000_001)).rejects.toThrow("20 MB");
  expect(web).not.toHaveBeenCalled(); expect(call).not.toHaveBeenCalled();
});
