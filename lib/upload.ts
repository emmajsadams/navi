export type Stored = { id: string; name: string; type: string };
type Call = <T>(fn: string, args?: object) => Promise<T>;
export const MAX_FILE = 20_000_000;
/** Vercel refuses requests over 4.5 MB before Navi sees them. */
const DIRECT = 4_000_000;

/** Stores a file for a note. Large ones go straight to the database's storage when it has an address of its own; on the owner's Mac everything goes through the app. */
export async function sendFile(file: File, call: Call): Promise<Stored> {
  if (file.size > MAX_FILE) throw new Error("Files can be at most 20 MB");
  const type = file.type || "application/octet-stream";
  const url = file.size > DIRECT ? await call<string>("uploadUrl") : "";
  if (url.startsWith("https://")) {
    const hash = [...new Uint8Array(await crypto.subtle.digest("SHA-256", await file.arrayBuffer()))].map((b) => b.toString(16).padStart(2, "0")).join("");
    const answer = await fetch(url, { method: "POST", headers: { "content-type": type }, body: file });
    if (!answer.ok) throw new Error("This file could not be added.");
    const { storageId } = (await answer.json()) as { storageId: string };
    return call<Stored>("addFile", { storageId, name: file.name, type, hash });
  }
  const answer = await fetch("/api/files", { method: "POST", headers: { "content-type": type, "x-file-name": encodeURIComponent(file.name) }, body: file });
  const { value, error } = (await answer.json().catch(() => ({}))) as { value?: Stored; error?: string };
  if (!value) throw new Error(error ?? "This file could not be added.");
  return value;
}
