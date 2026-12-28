# Navi MCP server (local)

One store of memory, tasks, notes, events and handoffs that every AI client on this machine shares. It replaces the parts of Todoist and Notion listed under Scope, and the memory built into Claude and ChatGPT.

## Set up

    pnpm install
    pnpm navi:setup   # creates the local database and signing key; rerun after changing convex/

Then connect clients, replacing `/path/to/navi`:

    claude mcp add --scope user navi -- node --import /path/to/navi/node_modules/tsx/dist/loader.mjs /path/to/navi/mcp/stdio.ts
    codex mcp add navi -- node --import /path/to/navi/node_modules/tsx/dist/loader.mjs /path/to/navi/mcp/stdio.ts

Any client that runs stdio MCP servers can use the same command. The first tool call starts the backend if it is not running.

## Moving between clients

Say "hand this off" in one client, then "continue where I left off" in another. The first calls `save_handoff`; the second calls `get_handoff`, which also returns the current state of linked tasks.

## Memory

What every AI should know about you without being asked. The three things Navi keeps are easy to tell apart:

| | Is | Example |
|---|---|---|
| Memory | one short fact an AI should already know | "Vegetarian, but eats fish" |
| Note | something you go back and read | a recipe |
| Task | something to do | "Book the ferry" |

- `get_memory` returns everything you've kept. Clients are told to call it at the start of every conversation.
- `remember` **suggests** a fact, with your own words, the client and the date. It is not used until you press Keep in the Navi app. No tool can keep or edit a memory, so a web page or email that talks an AI into "remembering" something gets no further than the waiting list.
- `forget_memory` stops a fact being used at once. You can restore it in the app.

A fact that can change, such as a job, asks you to confirm it after six months, and until you do, clients are told it may be out of date. Navi keeps up to 60 facts of up to 300 characters each, because all of them are read in every conversation. The same fact is never kept twice. If you discard a suggestion, the same words aren't suggested again.

**Turn off the built-in memory** in each client, or it will keep its own, separate copy. Whether a client reads Navi at the start of every conversation is up to the client: the instructions ask, and nothing can force it. Claude Code and Codex are tested ([evals](evals.md)); the Claude and ChatGPT apps are not yet.

**What the waiting list can't stop:** a client that has both a device token and a shell, such as Claude Code, could call the app's own endpoint itself. There it can keep, edit, restore and delete facts, and read the ones that are waiting or forgotten. A `--read-only` token can do none of that: it sees only what you've kept. The waiting list stops mistakes and planted text in normal use, not a program running as you.

## Scope

Works: tasks with projects, labels, priorities, due dates, recurrence, subtasks, note links and reminders; Markdown notes with folders and tags; search; trash and restore; handoffs; a change history by client.

Notes can also link to each other, and hold pictures and files, which only the web app can open for now.

Not yet: sharing with other people, and databases. Events are Navi's own; it does not read your existing calendars. People use the same data in the [web app](web.md).

## Where data lives

Everything is on this machine, in the ignored `.convex/` folder. **Deleting that folder deletes your data.** The backend listens on 127.0.0.1 only. The MCP server signs short-lived tokens with `.navi/signing-key.pem`, and Convex checks ownership on every call. Anyone who can read your files can read your data.

Each deployment has its own signing key (`NAVI_JWKS`, `NAVI_SIGNING_KEY`).

## Run it as a service (macOS)

    pnpm navi:install     # start at login, restart if it stops, back up nightly at 3:30
    pnpm navi:backup      # back up now

Backups go to `~/Library/Application Support/Navi/backups`, and the newest 30 are kept. They are on the same disk, so they cover mistakes, not a dead drive; copy them elsewhere for that. To restore: `pnpm exec convex import --replace-all FILE.zip --env-file .navi/deploy.env`, which overwrites everything in Navi. Backups include pictures and files. Then run `pnpm navi:setup`; without it, notes from backups made before the web app existed stay missing from lists.

## Reaching it from other machines

    pnpm navi:share                  # tailnet only, HTTPS port 8447: the web app at / and MCP at /mcp
    pnpm navi:token create laptop    # prints the commands to run on that device
    pnpm navi:token list
    pnpm navi:token revoke laptop

On a hosted Navi you can also make tokens in **Settings → Access tokens**. Each device gets its own token, only its hash is stored, and the name shows up in the change history. A token has full access to your data unless you add `--read-only`, and works until revoked unless you add `--days 30`. A reminder (`remindAt`) is stored by Navi and shown by the [iPhone app](ios.md); without that app paired, nothing goes off.

The Claude and ChatGPT phone apps cannot connect: their connectors run on servers outside your tailnet. Use a [hosted Navi](hosting.md) for those, where they [sign in with an account](authentication-setup.md).

To stop sharing: `tailscale serve --https=8447 off`.

## Importing

    pnpm navi:import todoist --token-file FILE --skip-project "Getting Started 👋"
    pnpm navi:import notion EXPORT.zip

Both preview first; add `--apply` to write. Running one again adds only new items and never overwrites edits made in Navi. Todoist sections become labels. Completed tasks, comments and Todoist attachments are not imported, and the preview says what was left out.

For Notion, use Settings > General > Export all workspace content, choose Markdown & CSV, and include databases, files and subfolders. Pages keep their nesting as folders, and links between pages, pictures and files keep working. A database becomes a folder with one note per row: its Tags become tags, and other properties go at the top of the note. A link to the database itself opens its table as a CSV file. A page with pages inside it goes in the folder with them. Notion comments, page history, icons and database views are not in the import; files over 20 MB are skipped and listed.
