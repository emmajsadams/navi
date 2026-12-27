"use client";
import { Check, Pencil, Plus, RotateCcw, Trash2 } from "lucide-react";
import { useState } from "react";
import type { Memory as Fact } from "../lib/view";
import { useNavi } from "./provider";
import { Loading } from "./tasks";
import { Dialog, Empty } from "./ui";

/** Only a suggestion says what it replaces. */
type Memory = Fact & { replaces?: { id: string; text: string } | null };
const day = (at: string) => new Date(at).toLocaleDateString(undefined, { month: "short", day: "numeric", year: "numeric" });
const source = (m: Memory) => (m.from === "you" ? `Added by you, ${day(m.createdAt)}` : `From ${m.from}, ${day(m.createdAt)}`);

export function MemoryPage() {
  const { data, call, attempt, toast } = useNavi();
  const [editing, setEditing] = useState<Memory | "new" | null>(null), [working, setWorking] = useState<string | null>(null);
  if (!data) return <Loading title="Memory" line />;
  const { waiting, kept, forgotten } = data.memories;
  const change = async (m: Memory, fn: string, args: object = {}) => {
    setWorking(m.id);
    const ok = await attempt(() => call(fn, { id: m.id, expectedVersion: m.version, ...args }));
    setWorking(null);
    return ok;
  };
  const forget = async (m: Memory, said: string) => {
    let after: Memory | undefined;
    setWorking(m.id);
    if (await attempt(async () => { after = await call<Memory>("forgetMemory", { id: m.id, forgotten: true, expectedVersion: m.version }); }))
      toast(`${said}: ${m.text}`, { action: { label: "Undo", run: () => void attempt(() => call("forgetMemory", { id: m.id, forgotten: false, expectedVersion: after!.version })) } });
    setWorking(null);
  };
  return <>
    <header className="page-head"><h1>Memory</h1><button className={waiting.length ? "" : "primary"} onClick={() => setEditing("new")}><Plus size={17} />Add memory</button></header>
    <p className="quiet memory-intro">Short facts every AI you connect should know about you. For anything longer, make a note.</p>
    {!!waiting.length && <section className="group memories"><h2>Waiting for you <small>{waiting.length}</small></h2>
      <p className="hint">No AI sees these until you keep them.</p>
      <ul>{waiting.map((m) => <li key={m.id}>
        <div><p>{m.text}</p>{m.replaces && <p className="hint">Replaces “{m.replaces.text}”</p>}<small>{source(m)}{m.quote && <>, quoting you: “{m.quote}”</>}</small></div>
        <div className="memory-actions">
          <button className={m === waiting[0] ? "primary small" : "small"} disabled={working === m.id} aria-label={`Keep: ${m.text}`} onClick={async () => { if (await change(m, "keepMemory")) toast(`Kept: ${m.text}`); }}>Keep</button>
          <button className="small" disabled={working === m.id} aria-label={`Edit: ${m.text}`} onClick={() => setEditing(m)}>Edit</button>
          <button className="small" disabled={working === m.id} aria-label={`Discard: ${m.text}`} onClick={() => void forget(m, "Discarded")}>Discard</button>
        </div></li>)}</ul></section>}
    <section className="group memories"><h2>About you {!!kept.length && <small>{kept.length}</small>}</h2>
      {!kept.length && <Empty title="Nothing remembered yet">Add a fact, or tell an AI connected to Navi something about yourself.</Empty>}
      {!!kept.length && <ul>{kept.map((m) => <li key={m.id}>
        <div><p>{m.text}</p><small>{source(m)}{m.checkAgain && `. Last confirmed ${day(m.confirmedAt)}`}</small></div>
        <div className="memory-actions">
          {m.checkAgain && <button className="small" disabled={working === m.id} aria-label={`Still true: ${m.text}`} onClick={() => void change(m, "keepMemory")}><Check size={15} />Still true</button>}
          <button className="icon" disabled={working === m.id} aria-label={`Edit: ${m.text}`} title="Edit" onClick={() => setEditing(m)}><Pencil size={16} /></button>
          <button className="icon" disabled={working === m.id} aria-label={`Forget: ${m.text}`} title="Forget" onClick={() => void forget(m, "Forgotten")}><Trash2 size={16} /></button>
        </div></li>)}</ul>}</section>
    {!!forgotten.length && <details className="forgotten"><summary>Forgotten ({forgotten.length})</summary>
      <ul className="plain">{forgotten.map((m) => <li key={m.id}><span>{m.text}<small>{m.wasKept ? "No AI sees this" : "You discarded this suggestion"}</small></span>
        <div className="memory-actions"><button className="small" aria-label={`Restore: ${m.text}`} onClick={() => void change(m, "forgetMemory", { forgotten: false })}><RotateCcw size={15} />Restore</button>
          <button className="small" aria-label={`Delete for good: ${m.text}`} onClick={() => { if (confirm("Delete this memory for good? It can’t be restored. Backups made earlier keep it until they are replaced.")) void attempt(() => call("deleteMemory", { id: m.id })); }}>Delete for good</button></div></li>)}</ul></details>}
    {editing && <MemoryDialog memory={editing === "new" ? null : editing} waiting={editing !== "new" && waiting.some((m) => m.id === editing.id)} onClose={() => setEditing(null)} />}
  </>;
}

function MemoryDialog({ memory, waiting, onClose }: { memory: Memory | null; waiting: boolean; onClose: () => void }) {
  const { data, call, attempt } = useNavi();
  const [text, setText] = useState(memory?.text ?? ""), [mayChange, setMayChange] = useState(memory?.mayChange ?? false), [saving, setSaving] = useState(false);
  const [version, setVersion] = useState(memory?.version); // the one this edit replaces
  const latest: Memory | null | undefined = memory && data && [...data.memories.waiting, ...data.memories.kept].find((m) => m.id === memory.id);
  const gone = memory && data && !latest ? (data.memories.forgotten.some((m) => m.id === memory.id) ? "forgotten" : "deleted") : null;
  const newer = latest && version !== undefined && latest.version > version ? latest : null;
  // The fact that saving this will hide, always shown before it happens.
  const named = (latest ?? memory)?.replaces, old = named && data?.memories.kept.find((m) => m.id === named.id);
  const changed = text !== (memory?.text ?? "") || mayChange !== (memory?.mayChange ?? false);
  const close = () => { if (!changed || confirm("Close without saving?")) onClose(); };
  async function save() {
    setSaving(true);
    const ok = await attempt(() => memory && !gone ? call("updateMemory", { id: memory.id, text, mayChange, keep: true, expectedVersion: version }) : call("addMemory", { text, mayChange, ...(old ? { replaces: old.id } : {}) }));
    setSaving(false);
    if (ok) onClose();
  }
  return <Dialog title={memory ? "Edit memory" : "Add memory"} onClose={close}>
    <form className="form" onSubmit={(e) => { e.preventDefault(); void save(); }}>
      <label className="wide">Fact<textarea data-focus rows={3} maxLength={300} required value={text} placeholder="Such as: Is vegetarian" onChange={(e) => setText(e.target.value)} /></label>
      <label className="wide switch"><input type="checkbox" checked={mayChange} onChange={(e) => setMayChange(e.target.checked)} />This can change, so check with me after six months</label>
      {old && !newer && <p className="wide hint">Replaces “{old.text}”</p>}
      {newer && <p className="wide memory-newer" role="status">This was changed somewhere else. {newer.text === memory!.text ? old && `Keeping it now replaces “${old.text}”.` : `It now says “${newer.text}”.`}<button type="button" className="small" onClick={() => setVersion(newer.version)}>{newer.text === memory!.text ? "Continue" : "Replace it with mine"}</button></p>}
      {gone && <p className="wide memory-newer" role="status">This was {gone} somewhere else. You can still save your text as a new memory.</p>}
      <footer className="wide"><button type="button" onClick={close}>Cancel</button><button className="primary" disabled={saving || !!newer || !text.trim()}>{gone ? "Save as new" : waiting ? "Save and keep" : "Save"}</button></footer>
    </form>
  </Dialog>;
}
