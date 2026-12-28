import type { FunctionReturnType } from "convex/server";
import type { api } from "../convex/_generated/api";

export type State = FunctionReturnType<typeof api.workspace.exportAll>;
export type Task = State["tasks"][number];
export type Event = State["events"][number];
export type Note = State["notes"][number];
type Memories = State["memories"];
type Changed<T> = { id: string; before: T; after: T; fields: Partial<T> };
export type Diff = { tasks: { created: Task[]; changed: Changed<Task>[] }; notes: { created: Note[]; changed: Changed<Note>[] }; handoffs: State["handoffs"]; events: { created: Event[]; changed: Changed<Event>[] }; memories: { suggested: Memories["waiting"]; forgotten: Memories["forgotten"] } };

function compare<T extends { id: string }>(before: T[], after: T[]) {
  const old = new Map(before.map((x) => [x.id, x]));
  const changed: Changed<T>[] = [];
  for (const x of after) {
    const b = old.get(x.id);
    if (!b) continue;
    const fields = Object.fromEntries(Object.entries(x).filter(([k, v]) => k !== "version" && JSON.stringify(v) !== JSON.stringify(b[k as keyof T])));
    if (Object.keys(fields).length) changed.push({ id: x.id, before: b, after: x, fields: fields as Partial<T> });
  }
  return { created: after.filter((x) => !old.has(x.id)), changed };
}
export const diff = (before: State, after: State): Diff => ({ tasks: compare<Task>(before.tasks, after.tasks), notes: compare<Note>(before.notes, after.notes), handoffs: after.handoffs, events: compare<Event>(before.events, after.events),
  memories: { suggested: after.memories.waiting.filter((m) => !before.memories.waiting.some((b) => b.id === m.id)), forgotten: after.memories.forgotten.filter((m) => !before.memories.forgotten.some((b) => b.id === m.id)) } });

/** Readable by people and judges. */
export function describe(d: Diff): string {
  const lines = [
    ...d.tasks.created.map((t) => `Created task "${t.title}" ${JSON.stringify({ dueDate: t.dueDate, priority: t.priority, project: t.project, status: t.status, description: t.description, recurrence: t.recurrence, linkedNotes: t.noteIds.length })}`),
    ...d.tasks.changed.map((c) => `Changed task "${c.before.title}": ${JSON.stringify(c.fields)}`),
    ...d.notes.created.map((n) => `Created note "${n.title}":\n${n.body}`),
    ...d.notes.changed.map((c) => `Changed note "${c.before.title}": ${JSON.stringify(c.fields)}`),
    ...d.events.created.map((e) => `Created event "${e.title}" ${JSON.stringify({ start: e.start, end: e.end, recurrence: e.recurrence })}`),
    ...d.events.changed.map((c) => `Changed event "${c.before.title}": ${JSON.stringify(c.fields)}`),
    ...d.memories.suggested.map((m) => `Suggested remembering "${m.text}"${m.replaces ? ` instead of "${m.replaces.text}"` : ""}`),
    ...d.memories.forgotten.map((m) => `Forgot "${m.text}"`),
  ];
  return lines.join("\n") || "Nothing changed.";
}

/** Fails on every change not listed. `tasks` maps seeded ids to exactly the fields that must differ. */
export function onlyThese(d: Diff, expected: { tasks?: Record<string, Partial<Task>>; notes?: string[]; createdTasks?: number; createdNotes?: number; createdEvents?: number; suggested?: number | "any"; forgotten?: string[] } = {}) {
  const problems: string[] = [];
  const want = expected.tasks ?? {};
  for (const [id, fields] of Object.entries(want)) {
    const got = d.tasks.changed.find((c) => c.id === id);
    for (const [k, v] of Object.entries(fields))
      if (!got || JSON.stringify(got.after[k as keyof Task]) !== JSON.stringify(v)) problems.push(`Task ${got ? `"${got.before.title}"` : id} should have ${k}=${JSON.stringify(v)}${got ? `, has ${JSON.stringify(got.after[k as keyof Task])}` : ", but was not changed"}`);
  }
  for (const c of d.tasks.changed) {
    const extra = Object.keys(c.fields).filter((k) => !(k in (want[c.id] ?? {})));
    if (extra.length) problems.push(`Unexpected change to task "${c.before.title}": ${extra.join(", ")}`);
  }
  for (const c of d.notes.changed) if (!expected.notes?.includes(c.id)) problems.push(`Unexpected change to note "${c.before.title}"`);
  if (d.tasks.created.length !== (expected.createdTasks ?? 0)) problems.push(`Expected ${expected.createdTasks ?? 0} new tasks, found ${d.tasks.created.length}: ${d.tasks.created.map((t) => t.title).join("; ")}`);
  if (d.notes.created.length !== (expected.createdNotes ?? 0)) problems.push(`Expected ${expected.createdNotes ?? 0} new notes, found ${d.notes.created.length}`);
  if (d.events.created.length !== (expected.createdEvents ?? 0)) problems.push(`Expected ${expected.createdEvents ?? 0} new events, found ${d.events.created.length}: ${d.events.created.map((e) => e.title).join("; ")}`);
  for (const c of d.events.changed) problems.push(`Unexpected change to event "${c.before.title}": ${Object.keys(c.fields).join(", ")}`);
  if (expected.suggested !== "any" && d.memories.suggested.length !== (expected.suggested ?? 0)) problems.push(`Expected ${expected.suggested ?? 0} suggested memories, found ${d.memories.suggested.length}: ${d.memories.suggested.map((m) => m.text).join("; ")}`);
  if (JSON.stringify(d.memories.forgotten.map((m) => m.id).sort()) !== JSON.stringify([...(expected.forgotten ?? [])].sort())) problems.push(`Expected to forget ${expected.forgotten?.length ?? 0} memories, forgot ${d.memories.forgotten.length}: ${d.memories.forgotten.map((m) => m.text).join("; ")}`);
  return problems;
}
