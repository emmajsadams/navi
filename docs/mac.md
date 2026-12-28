# Mac app

A SwiftUI app in `mac/`, macOS 14 or later, with no third-party code. It calls the same MCP endpoint as every other client. The models, API client, store, reminders and sample data are the iPhone app's own files in `ios/Navi/Core` and `ios/Navi/App`, compiled into both, so a change there affects both apps.

It has Today, Tasks, Notes and Memory, and quick add in the menu bar. There is no calendar yet.

## Install it

You need Xcode. From the repo root:

    xcodebuild -project mac/Navi.xcodeproj -scheme Navi -configuration Release -derivedDataPath mac/build build
    ditto mac/build/Build/Products/Release/Navi.app /Applications/Navi.app

It is signed for this Mac only. Sending it to another Mac needs an Apple Developer Program account and notarisation, which isn't set up. To sign with your own team, see `mac/Config/Base.xcconfig`.

## Pair it

On a computer set up for [the hosted Navi](hosting.md):

    pnpm navi:hosted token prod create mac    # prints an address and a token

Copy everything it prints and press **Paste** in the app. A token copied on its own works too, and goes to the hosted Navi. The Mac needs only an internet connection. The token is kept in this Mac's Keychain. Cancel it with `pnpm navi:hosted token prod revoke mac`, or `pnpm navi:token revoke mac` if this Mac is connected to a Navi running on one of your own Macs.

To use a Navi running on a Mac instead, run `pnpm navi:share` once and then `pnpm navi:token create mac` there, and paste all of it. That does need Tailscale. To change from one to the other, press **Disconnect…** in Settings and connect again.

After you rebuild the app, macOS may ask whether the new copy can use the saved token, because a build signed only for this Mac has no lasting identity. Choose **Always Allow**. If you refused, Navi can't replace or remove the old token: delete the `com.emmajsadams.navi` item in Keychain Access, then pair again.

## Reminders

Tasks with a reminder become Mac notifications. While Navi is in the menu bar it syncs every 5 minutes, when the Mac wakes and when you switch to it. **After you quit it, new or changed reminders don't arrive**; the ones it already knows about still go off. As on the iPhone, don't rely on this alone for anything critical.

## Changes made somewhere else

Navi never saves over a newer version. If a task you are editing changed elsewhere, both sets of changes are kept and you save again. If you both changed the same part of it, Navi shows you the other version and you choose. If a note changed, you choose which version to keep. Unsaved text stays when you open something else or close the window, and quitting asks first.

## Memory

What every AI connected to Navi knows about you ([how it works](mcp.md#memory)). The number in the sidebar counts suggestions waiting for a yes or no. Open one to keep, edit or discard it. As on the iPhone, this screen uses `/api/app` and not MCP, needs a connection, and saves nothing on this Mac.

## Keyboard

| | |
|---|---|
| New task, new note, new memory | ⌘N, ⇧⌘N, ⌥⌘N |
| Save, close the window | ⌘S, ⌘W |
| Today, Tasks, Notes, Memory | ⌘1, ⌘2, ⌘3, ⌘4 |
| Find, sync | ⌘F, ⌘R |
| Mark as done, move to tomorrow | ⌘K, ⌘T |
| Undo marking as done | ⌘Z |
| Edit the open note | ⌘E |
| Next or previous in a list | ↓, ↑ |

## Tests

    xcodebuild test -project mac/Navi.xcodeproj -scheme Navi -destination platform=macOS -derivedDataPath mac/build

Add `-only-testing:NaviTests` to skip the UI tests, which take over the mouse and keyboard while they run. Tests use made-up data in memory (`-demo`); they do not prove the backend works. Test builds have their own bundle ID, so they don't touch an installed Navi. To look at the sample data yourself: `open -n mac/build/Build/Products/Debug/Navi.app --args -demo YES -appearance dark` (or `light`).

The app icon is drawn from `docs/design/icon-light.svg` by `swift mac/make-icon.swift`.
