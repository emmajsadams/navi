"use client";
import { useEffect, useState, type FormEvent } from "react";
import { BRAND } from "../lib/brand";
import { Mark } from "./ui";

const PROBLEMS: Record<string, string> = {
  account: `That account can’t use ${BRAND}. Sign in with the owner’s account.`,
  cancelled: "Sign-in was cancelled.",
  expired: "That sign-in took too long or was started somewhere else. Try again.",
  service: "Signing in didn’t work. Try again in a minute.",
  ended: "You’re signed out here, but Navi couldn’t cancel this browser’s old access. It stops within 90 days.",
  remembered: "You’re signed out here, but this browser may still remember your account. Anyone using it could sign in as you.",
  both: "You’re signed out here, but Navi couldn’t cancel this browser’s old access, and this browser may still remember your account. Anyone using it could sign in as you.",
  off: "Signing in with an account isn’t set up here.",
};
export function SignIn({ account, problem: failed }: { account: boolean; problem: string }) {
  const [token, setToken] = useState("");
  const [fromLink, setFromLink] = useState(false);
  const [problem, setProblem] = useState(Object.hasOwn(PROBLEMS, failed) ? PROBLEMS[failed] : "");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    const read = () => {
      // The token arrives after the #, which browsers never send to a server. Clear it from the address bar and history.
      const found = /^#((?:navi|luma)_[\w-]{43})$/.exec(location.hash)?.[1];
      if (found) { history.replaceState(null, "", "/sign-in"); setToken(found); setFromLink(true); }
    };
    read();
    // Opening the link in a tab already on this page changes only the part after the #.
    window.addEventListener("hashchange", read);
    return () => window.removeEventListener("hashchange", read);
  }, []);
  async function signIn(event: FormEvent) {
    event.preventDefault(); setBusy(true); setProblem("");
    try {
      const answer = await fetch("/api/session", { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ token: token.trim() }) });
      if (answer.ok) return location.assign("/");
      setProblem(((await answer.json()) as { error: string }).error);
    } catch { setProblem(`Can’t reach ${BRAND}.`); }
    setBusy(false);
  }
  return <main id="main" className="sign-in"><Mark size={72} />
    <h1>{BRAND}</h1>
    {account && !fromLink && <div className="account">
      {problem && <p className="hint bad" role="alert">{problem}</p>}
      {/* A link, because the page's security rules stop a form from leading to another site. */}
      <a className="button primary" href="/api/session/start" onClick={(e) => { e.preventDefault(); location.assign(`/api/session/start?${new URLSearchParams({ tz: Intl.DateTimeFormat().resolvedOptions().timeZone, ...(failed === "account" ? { again: "1" } : {}) })}`); }}>{failed === "account" ? "Use another account" : "Sign in"}</a>
    </div>}
    {account && !fromLink ? <details><summary>Use an access token instead</summary>{form()}</details> : form()}
  </main>;
  function form() { return <form onSubmit={signIn}>
      {fromLink ? <p>This link signs this browser in. Continue if it’s your device.</p> : <>
        <p>On the Mac that runs {BRAND}, run <code>pnpm navi:token web laptop</code> and open the link it prints here.</p>
        <label>Or paste an access token<input type="password" autoComplete="off" value={token} onChange={(e) => setToken(e.target.value)} required /></label></>}
      {problem && (!account || fromLink) && <p className="hint bad" role="alert">{problem}</p>}
      <button className={account && !fromLink ? "" : "primary"} disabled={busy || !token.trim()}>{busy ? "Signing in…" : account && !fromLink ? "Use this token" : "Sign in"}</button>
    </form>; }
}
