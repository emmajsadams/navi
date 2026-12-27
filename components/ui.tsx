"use client";
import { X } from "lucide-react";
import { useEffect, useRef, useSyncExternalStore, type ReactNode } from "react";

// Everything outside an open dialog is behind it and can't be used, so messages have to be shown inside the top one.
let open: HTMLDialogElement[] = [];
const watchers = new Set<() => void>();
const setOpen = (next: HTMLDialogElement[]) => { open = next; watchers.forEach((w) => w()); };
export const useTopDialog = () => useSyncExternalStore((run) => { watchers.add(run); return () => { watchers.delete(run); }; }, () => open.at(-1) ?? null, () => null);

/** A native dialog: focus stays inside, and Escape asks to close. */
export function Dialog({ title, onClose, children, side = false }: { title: string; onClose: () => void; children: ReactNode; side?: boolean }) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const d = ref.current!, before = document.activeElement;
    if (!d.open) d.showModal();
    // React's autoFocus runs before the dialog is showing, when nothing in it can take focus yet.
    d.querySelector<HTMLElement>("[data-focus]")?.focus();
    setOpen([...open, d]);
    return () => {
      setOpen(open.filter((x) => x !== d)); d.close();
      if (before instanceof HTMLElement && before.isConnected && (!document.activeElement || document.activeElement === document.body)) before.focus({ preventScroll: true });
    };
  }, []);
  return <dialog ref={ref} className={side ? "dialog side" : "dialog"} aria-label={title}
    // Browsers let a page refuse only some Escapes before closing the dialog anyway, so take the key before they see it.
    onKeyDown={(e) => { if (e.key === "Escape" && !e.nativeEvent.isComposing) { e.preventDefault(); onClose(); } }} onCancel={(e) => { e.preventDefault(); onClose(); }}
    onMouseDown={(e) => { if (e.target === ref.current) onClose(); }}>
    <div className="dialog-body">
      <header><h2>{title}</h2><button className="icon" aria-label="Close" onClick={onClose}><X size={18} /></button></header>
      {children}
    </div>
  </dialog>;
}
export function Empty({ title, children }: { title: string; children?: ReactNode }) { return <div className="empty"><p className="empty-title">{title}</p>{children && <p>{children}</p>}</div>; }
/** Stands in for rows on their way. It stays invisible at first, so a quick answer never flashes it. */
export function Waiting({ rows = 5, silent = false }: { rows?: number; silent?: boolean }) {
  return <>{!silent && <p className="unseen" role="status">Loading…</p>}<div className="ghost" aria-hidden>{Array.from({ length: rows }, (_, i) => <i key={i} />)}</div></>;
}
/** The wires from the app icon (docs/design/icon-light.svg), without its sky. */
export function Mark({ size = 28 }: { size?: number }) {
  return <svg className="mark" width={size} height={size} viewBox="0 12 100 76" strokeWidth={5} aria-hidden>
    <path d="M4 28Q48 47 96 21M4 46Q50 66 96 39M4 64Q52 86 96 58" /><circle cx="66" cy="53.2" r="10" /></svg>;
}
