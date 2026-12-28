# Web app

Today, tasks, notes, memory and a calendar, on the same data your AI clients use. It runs on the Mac that holds the database.

    pnpm navi:install            # build it and keep it running on http://127.0.0.1:3120
    pnpm navi:share              # your tailnet: https://<this-mac>.<tailnet>.ts.net:8447
    pnpm navi:token web laptop   # one link that signs one browser in
    pnpm navi:token revoke laptop

Run `pnpm navi:setup` and then `pnpm navi:install` again after pulling changes. Make one token per browser so you can cancel them one at a time.

## Adding tasks

The add box reads dates, times, repeats, priority and project from what you type, and shows what it understood before you save:

    Pay rent friday 9am every month #Home !high

`#Project` must start with a letter. Priority is `!1` to `!3`, or `!urgent`, `!high`, `!medium`. A bare time such as 15:30 needs "at" or a date next to it. Everything else stays in the title.

## Notes

- **Folders** nest with a slash, such as `Home/Garden`. Pick one in the list to rename or move it with everything inside. The line under a note changes its folder and tags.
- **Links:** type `[[` while editing to link another note. A note lists what links to it.
- **Pictures and files:** paste, drop or use the paperclip, up to 20 MB each. Pictures show in the note and other files download. HEIC pictures only show in Safari. Removing one from a note does not delete it from the database.
- **Diary** opens today's page in the `Diary` folder, and makes it the first time.
- **Trash** keeps deleted notes until you restore them.

## Memory

What every AI connected to Navi knows about you. [More about how it works](mcp.md#memory).

- **Waiting for you:** facts an AI suggested, with your words and where they came from. Keep, edit or discard each one. Nothing here is used yet. The number beside Memory counts them.
- **Kept:** every AI reads these. Add your own, edit or forget them. A fact that can change asks "Still true?" after six months.
- **Forgotten:** no longer used. Restore one, or delete it for good.

## Apple Calendar

Settings, or Apple Calendar on the calendar page, makes a private link.

- **Mac:** in Calendar, choose File > New Calendar Subscription and paste the link. For Location pick **On My Mac**.
- **iPhone:** open Navi on the phone with Tailscale on and use the link there. Or Settings > Apps > Calendar > Calendar Accounts > Add Account > Other > Add Subscribed Calendar.

Do not store the subscription in iCloud: Apple's servers would fetch it, and they are not on your tailnet. Add it on each device instead.

The feed is read-only. Apple Calendar decides how often to refresh, so a change can take a while to show up. One-off events older than a year or more than 18 months away are left out. The link is the only key to the feed: anyone who has it and can reach your tailnet can read it. Only its hash is stored, so it is shown once; delete it in Settings to cut off access.

## How it signs in

On a hosted Navi you can also [sign in with an account](authentication-setup.md), which gives the browser its own token. **Settings → Access tokens** then makes and revokes tokens for other apps, and signs out other browsers.

The browser keeps the device token in a cookie that page scripts cannot read. The Next.js server passes it to the backend's `/app` endpoint, which checks it, allows a fixed list of functions, and signs the owner identity that Convex verifies on each call. Requests from other websites are refused. The page checks for changes every three seconds; there is no offline mode. Note text that could not be saved stays in that browser's local storage and is sent again until it gets through, even after signing in again.

The cookie holds the token itself, and cookies are shared between ports on one host name. So another web app you run on the same Mac, or serve on another port of the same Tailscale name, receives it too. Only run apps there that you trust with your Navi data.

Without `NAVI_SITE_URL` every page says setup is unavailable and holds no data.
