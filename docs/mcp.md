# Navi MCP server (local)

One store of tasks, notes, events and handoffs that every AI client on this machine shares. It replaces the parts of Todoist and Notion listed under Scope.

## Set up

    pnpm install
    pnpm navi:setup   # creates the local database and signing key; rerun after changing convex/

Then connect clients, replacing `/path/to/navi`:

    claude mcp add --scope user navi -- node --import /path/to/navi/node_modules/tsx/dist/loader.mjs /path/to/navi/mcp/stdio.ts
    codex mcp add navi -- node --import /path/to/navi/node_modules/tsx/dist/loader.mjs /path/to/navi/mcp/stdio.ts

Any client that runs stdio MCP servers can use the same command. The first tool call starts the backend if it is not running.

## Moving between clients

Say "hand this off" in one client, then "continue where I left off" in another. The first calls `save_handoff`; the second calls `get_handoff`, which also returns the current state of linked tasks.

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

The Claude and ChatGPT phone apps cannot connect: their connectors run on servers outside your tailnet. A [hosted version](hosting.md) is being built, where they [sign in with an account](authentication-setup.md).

To stop sharing: `tailscale serve --https=8447 off`.

## Importing

    pnpm navi:import todoist --token-file FILE --skip-project "Getting Started 👋"
    pnpm navi:import notion EXPORT.zip

Both preview first; add `--apply` to write. Running one again adds only new items and never overwrites edits made in Navi. Todoist sections become labels. Completed tasks, comments and Todoist attachments are not imported, and the preview says what was left out.

For Notion, use Settings > General > Export all workspace content, choose Markdown & CSV, and include databases, files and subfolders. Pages keep their nesting as folders, and links between pages, pictures and files keep working. A database becomes a folder with one note per row: its Tags become tags, and other properties go at the top of the note. A link to the database itself opens its table as a CSV file. A page with pages inside it goes in the folder with them. Notion comments, page history, icons and database views are not in the import; files over 20 MB are skipped and listed.
