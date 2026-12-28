# Mac app

A SwiftUI app in `mac/`, macOS 14 or later, with no third-party code. It calls the same MCP endpoint as every other client. The models, API client, store, reminders and sample data are the iPhone app's own files in `ios/Navi/Core` and `ios/Navi/App`, compiled into both, so a change there affects both apps.

It has Today, Tasks, Notes and Memory, and quick add in the menu bar. There is no calendar yet.

## Install it

Install **TestFlight** from the Mac App Store, sign in with the Apple Account that was invited, and install Navi Wired there. TestFlight also brings updates. A build stops working after 90 days, so upload a new one before then.

Or build it yourself with Xcode, from the repo root:

    xcodebuild -project mac/Navi.xcodeproj -scheme Navi -configuration Release -derivedDataPath mac/build build
    ditto mac/build/Build/Products/Release/Navi.app /Applications/Navi.app

That copy is signed for this Mac only. To sign with your own team, see `mac/Config/Base.xcconfig`.

## Sign in

Press **Sign In** and use the same account as on [the website](https://navi.emmajsadams.com). The page opens in your browser, in a private window if the browser has them for this. The Mac needs only an internet connection. It gets its own session, named `mac` in the change history. The session is kept in this Mac's Keychain and lasts as long as the app is used at least once every 90 days. [How it works](authentication-setup.md#the-iphone-and-mac-apps).

**Sign Out…**, in Settings, ends the session and removes the saved tasks and reminders from the Mac. If the session ends some other way, the saved tasks and anything you were typing stay, and the app offers **Sign In**. To shut out a lost Mac, run `pnpm navi:hosted token prod revoke mac`, which ends every session and token with that name.

A Mac connected with a token by an older version keeps working until you sign out. The app can no longer be connected with a token, or to a Navi running on a Mac.

**Coming from a copy you built before TestFlight:** quit it and delete it from Applications first, so only one Navi sends reminders. macOS asks again whether Navi may send notifications. Choose **Allow**, or reminders stay silent. Tasks appear after the first sync.

If you change between the TestFlight copy and one you built, macOS may ask whether the new copy can use the saved session. Choose **Always Allow**. If you refused, Navi can't replace or remove the old one: delete the `com.emmajsadams.navi` item in Keychain Access, then sign in again.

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

## TestFlight

The app is called Navi Wired in App Store Connect, beside the iPhone app. To upload what is on `main`:

    ASC_KEY_ID=… ASC_ISSUER_ID=… mac/testflight.sh

It works like [the iPhone's](ios.md#testflight), needs the same key and team file, and takes `--check` to stop before the upload.

## Tests

    xcodebuild test -project mac/Navi.xcodeproj -scheme Navi -destination platform=macOS -derivedDataPath mac/build

Add `-only-testing:NaviTests` to skip the UI tests, which take over the mouse and keyboard while they run. Tests use made-up data in memory (`-demo`); they do not prove the backend works. Test builds have their own bundle ID, so they don't touch an installed Navi. To look at the sample data yourself: `open -n mac/build/Build/Products/Debug/Navi.app --args -demo YES -appearance dark` (or `light`).

The app icon is drawn from `docs/design/icon-light.svg` by `swift mac/make-icon.swift`.
