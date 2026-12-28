"use client";
import { Check, Copy, LogOut, Trash2 } from "lucide-react";
import { useCallback, useEffect, useState, useSyncExternalStore, type FormEvent } from "react";
import { BRAND } from "../lib/brand";
import { drafts } from "../lib/drafts";
import { CallError, useNavi } from "./provider";

type Feed = { id: string; name: string; includeTasks: boolean; createdAt: number; lastUsedAt: number | null };
const hex = (bytes: ArrayBuffer) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
const hashOf = async (secret: string) => hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(secret)));
const newSecret = () => btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(32)))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=/g, "");

export function CalendarLinks() {
  const { call, attempt } = useNavi();
  const [feeds, setFeeds] = useState<Feed[] | null>(null);
  const [tasks, setTasks] = useState(true);
  const [link, setLink] = useState<string | null>(null);
  const [copied, setCopied] = useState(false);
  const load = useCallback(() => call<Feed[]>("feeds").then(setFeeds, () => {}), [call]);
  useEffect(() => { void load(); }, [load]);
  async function create() {
    const secret = newSecret();
    // Only the hash is stored, so the link can be shown once and never again.
    const ok = await attempt(async () => call("createFeed", { hash: await hashOf(secret), name: BRAND, includeTasks: tasks }));
    if (ok) { setLink(`${location.origin}/feed/${secret}.ics`); setCopied(false); await load(); }
  }
  const local = typeof location !== "undefined" && ["localhost", "127.0.0.1"].includes(location.hostname);
  return <div className="links">
    {link ? <>
      <p>Copy this link now. It isn’t shown again.</p>
      <div className="copy"><input readOnly value={link} aria-label="Calendar link" onFocus={(e) => e.target.select()} /><button className="primary" onClick={() => navigator.clipboard.writeText(link).then(() => setCopied(true), () => {})}>{copied ? <Check size={16} /> : <Copy size={16} />}{copied ? "Copied" : "Copy"}</button></div>
      {local && <p className="hint bad">This link only works on this Mac. For your phone, open {BRAND} at its Tailscale address and make the link there.</p>}
      <ol>
        <li><strong>On a Mac:</strong> in Calendar, choose File, then New Calendar Subscription, and paste the link. Set Location to On My Mac and Auto-refresh to every 15 minutes.</li>
        <li><strong>On an iPhone:</strong> in Calendar, tap Calendars, Add Calendar, then Add Subscription Calendar, and paste the link.</li>
      </ol>
      <p className="hint">Don’t store it in iCloud: Apple’s servers can’t reach your tailnet, so it would never update. Each device needs Tailscale on to update. Anyone who has the link and can reach your tailnet can read this calendar, but can’t change it.</p>
    </> : <>
      <p>Make a private link that Apple Calendar can follow. Changes made here show up there; Apple Calendar can’t edit them.</p>
      <label className="switch"><input type="checkbox" checked={tasks} onChange={(e) => setTasks(e.target.checked)} />Also show tasks on the day they’re due</label>
      <button className="primary" onClick={() => void create()}>Make a link</button>
    </>}
    {!!feeds?.length && <><h3>Active links</h3><ul className="plain">{feeds.map((f) => <li key={f.id}><span>{f.includeTasks ? "Events and tasks" : "Events only"}<small>Made {new Date(f.createdAt).toLocaleDateString()}. {f.lastUsedAt ? `Last used ${new Date(f.lastUsedAt).toLocaleString()}` : "Not used yet"}</small></span>
      <button onClick={async () => { if (confirm("Turn off this link? Calendars using it will stop updating.") && (await attempt(() => call("revokeFeed", { id: f.id })))) void load(); }}><Trash2 size={15} />Turn off</button></li>)}</ul></>}
  </div>;
}

type Token = { id: string; name: string; kind: "token" | "browser" | "app"; here: boolean; readOnly: boolean; createdAt: number; expiresAt: number | null; lastUsedAt: number | null };
const day = (at: number) => new Date(at).toLocaleDateString();
function CopyLine({ label, value, main }: { label: string; value: string; main?: boolean }) {
  const [copied, setCopied] = useState(false);
  return <label className="copy-line">{label}<span className="copy"><input readOnly value={value} aria-label={label} onFocus={(e) => e.target.select()} />
    <button type="button" className={main ? "primary" : undefined} aria-label={copied ? `${label} copied` : `Copy: ${label}`} onClick={() => navigator.clipboard.writeText(value).then(() => setCopied(true), () => {})}>{copied ? <Check size={16} /> : <Copy size={16} />}{copied ? "Copied" : "Copy"}</button></span></label>;
}
/** Moves to the new token, so a screen reader reads it out: it is shown only once. */
const focusOn = (panel: HTMLElement | null) => panel?.focus();
const APPS: Record<string, string> = { iphone: "iPhone app", mac: "Mac app" };
/** Lets apps in. Only a browser signed in with the account may use this; the database checks that. */
export function AccessTokens() {
  const { call, attempt } = useNavi();
  const [tokens, setTokens] = useState<Token[] | "refused" | "failed" | null>(null);
  const [name, setName] = useState(""), [readOnly, setReadOnly] = useState(false), [days, setDays] = useState("90");
  const [made, setMade] = useState<{ name: string; secret: string } | null>(null), [busy, setBusy] = useState(false);
  const load = useCallback(() => call<Token[]>("tokens").then(setTokens, (error) => setTokens((error as CallError).status === 403 ? "refused" : "failed")), [call]);
  useEffect(() => { void load(); }, [load]);
  async function create(event: FormEvent) {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    const secret = `navi_${newSecret()}`;
    // Only the hash is stored, so the token can be shown once and never again.
    if (await attempt(async () => call("createToken", { hash: await hashOf(secret), name, readOnly, days: days ? Number(days) : null }))) { setMade({ name: name.trim(), secret }); setName(""); }
    await load(); // also after a failure: the token may have been saved and only the answer lost
    setBusy(false);
  }
  const revoke = async (t: Token) => {
    if (confirm(t.kind === "browser" ? "Sign out this browser?" : t.kind === "app" ? `Sign out the ${APPS[t.name]}?` : `Revoke “${t.name}”? Anything using it stops working right away.`) && (await attempt(() => call("revokeToken", { id: t.id })))) { if (made?.name === t.name) setMade(null); void load(); }
  };
  const address = typeof location === "undefined" ? "" : `${location.origin}/api/mcp`;
  if (tokens === "refused") return <p>To see and make access tokens, sign out and sign in again with your account. This browser got in with an access token.</p>;
  const list = (kind: Token["kind"]) => (Array.isArray(tokens) ? tokens : []).filter((t) => t.kind === kind);
  return <div className="links">
    <p>Claude and ChatGPT apps don’t need a token: add the address below as a connector, then sign in when asked. Make a token for Claude Code, Codex and other apps that ask for one.</p>
    <CopyLine label="MCP address" value={address} />
    {made ? <div className="made" role="group" aria-label="New access token" tabIndex={-1} ref={focusOn}>
      <p><strong>Copy the token for {made.name} now.</strong> It isn’t shown again. Anyone who has it can use {BRAND} as you, so don’t share it.</p>
      <CopyLine label="Access token" value={made.secret} main />
      <CopyLine label="Command for Claude Code" value={`claude mcp add --scope user --transport http navi ${address} --header "Authorization: Bearer ${made.secret}"`} />
      <button onClick={() => setMade(null)}>Done</button>
    </div> : <form className="token-form" onSubmit={(e) => void create(e)}>
      <label>Name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={60} placeholder="Where you’ll use it, such as Laptop" autoComplete="off" /></label>
      <label>Access<select value={readOnly ? "read" : "full"} onChange={(e) => setReadOnly(e.target.value === "read")}><option value="full">Read and change</option><option value="read">Read only</option></select></label>
      <label>Works for<select value={days} onChange={(e) => setDays(e.target.value)}><option value="30">30 days</option><option value="90">90 days</option><option value="365">1 year</option><option value="">Until you revoke it</option></select></label>
      <button disabled={busy || !name.trim()}>Make a token</button>
    </form>}
    {tokens === "failed" && <div role="alert"><p>Your tokens couldn’t be loaded, so they aren’t shown here.</p><button onClick={() => void load()}>Try again</button></div>}
    {([["token", "Active tokens"], ["browser", "Signed-in browsers"], ["app", "Signed-in apps"]] as const).map(([kind, title]) => !!list(kind).length && <div key={kind}><h3>{title}</h3><ul className="plain">{list(kind).map((t) => <li key={t.id}>
      <span>{t.kind === "token" ? t.name : t.kind === "app" ? APPS[t.name] : t.here ? "This browser" : "Another browser"}<small>{t.kind === "token" && (t.readOnly ? "Read only. " : "Read and change. ")}{t.kind === "token" ? "Made" : "Signed in"} {day(t.createdAt)}. {t.lastUsedAt ? `Last used ${day(t.lastUsedAt)}` : "Not used yet"}. {t.expiresAt ? `Ends ${day(t.expiresAt)}` : "No end date"}.</small></span>
      {!t.here && <button aria-label={t.kind === "token" ? `Revoke ${t.name}` : `Sign out the ${t.kind === "app" ? APPS[t.name] : "browser"} signed in ${day(t.createdAt)}`} onClick={() => void revoke(t)}><Trash2 size={15} />{t.kind === "token" ? "Revoke" : "Sign out"}</button>}
    </li>)}</ul></div>)}
  </div>;
}

const themeWatchers = new Set<() => void>();
const onTheme = (watch: () => void) => { themeWatchers.add(watch); return () => { themeWatchers.delete(watch); }; };
const currentTheme = () => document.documentElement.dataset.theme ?? "auto";
function chooseTheme(next: string) {
  if (next === "auto") { delete document.documentElement.dataset.theme; localStorage.removeItem("theme"); } else { document.documentElement.dataset.theme = next; localStorage.setItem("theme", next); }
  themeWatchers.forEach((watch) => watch());
}

export function SettingsPage({ account }: { account: boolean }) {
  const { attempt } = useNavi();
  const theme = useSyncExternalStore(onTheme, currentTheme, () => "auto");
  return <>
    <header className="page-head"><h1>Settings</h1></header>
    <section className="card"><h2>Appearance</h2><div className="segmented" role="group" aria-label="Appearance">{[["auto", "Match device"], ["light", "Light"], ["dark", "Dark"]].map(([value, label]) => <button key={value} aria-pressed={theme === value} onClick={() => chooseTheme(value)}>{label}</button>)}</div></section>
    <section className="card"><h2>Apple Calendar</h2><CalendarLinks /></section>
    {account && <section className="card"><h2>Access tokens</h2><AccessTokens /></section>}
    <section className="card"><h2>This browser</h2><p>Signing out removes this browser’s access{account && " and signs it out of your account"}. If you signed in with a link, its token still works until you {account ? "revoke it above, from a browser signed in with your account" : <>run <code>pnpm navi:token revoke</code> on the Mac that runs {BRAND}</>}.</p>
      <button onClick={() => void attempt(async () => { if (drafts.any() && !confirm("Some note text isn’t saved yet. Sign out and discard it?")) return; const r = await fetch("/api/session", { method: "DELETE", headers: { "content-type": "application/json" } }); if (!r.ok) throw new Error("Couldn’t sign out."); const { next } = (await r.json()) as { next: string }; drafts.clear(); location.assign(next); })}><LogOut size={16} />Sign out</button></section>
  </>;
}
