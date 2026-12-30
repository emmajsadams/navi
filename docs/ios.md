# iPhone app

A SwiftUI app in `ios/`, iOS 17 or later, with no third-party code. It calls the same MCP endpoint as every other client (`find_tasks`, `update_tasks` and so on). Only the Memory screen uses another address, explained below.

## Put it on your phone

1. Install Xcode on a Mac and open `ios/Navi.xcodeproj`.
2. In Xcode > Settings > Accounts, add your Apple ID. Put your team in `ios/Config/Local.xcconfig` (git ignores it): `DEVELOPMENT_TEAM = ABCDE12345`.
3. Connect the phone, pick it at the top of the window, and press Run. The phone asks you to turn on Developer Mode the first time.

With a free Apple ID the app stops opening after 7 days and has to be run from Xcode again. A paid developer account extends that to a year.

## Sign in

Press **Sign in** and use the same account as on [the website](https://navi.emmajsadams.com). The phone needs only an internet connection. It gets its own session, named `iphone` in the change history. The session is kept in the phone's Keychain, is not included in backups, and lasts as long as the app is used at least once every 90 days. [How it works](authentication-setup.md#the-iphone-and-mac-apps).

**Sign out**, in Settings, ends the session and removes the saved tasks and reminders from the phone. If the session ends some other way, the saved tasks stay readable and the app offers **Sign in**. To shut out a lost phone, run `pnpm navi:hosted token prod revoke iphone`, which ends every session and token with that name.

A phone paired with a QR code by an older version keeps working until you sign out. Pairing itself is gone, so the app can no longer be connected to a Navi running on a Mac.

## Reminders

Any client can set `remindAt` on a task. The app turns those into local notifications, which go off with no connection. **A new or changed reminder reaches the phone only when the app syncs**: when you open it, or when iOS allows a background refresh, which is not guaranteed. A reminder that came due before the phone heard about it, within the last day, is shown as soon as it syncs. Until remote push exists, don't rely on this alone for anything critical, such as medication.

A repeating task moves on when you mark it done. If you skip one, the phone still reminds you at the next 7 occurrences, each with the same task to complete.

Times are wall-clock times: 9:00 means 9:00 wherever the phone is. iOS allows 64 pending notifications per app; Navi schedules the soonest 56 and adds the rest at later syncs.

## Memory

What every AI connected to Navi knows about you ([how it works](mcp.md#memory)). Suggestions wait at the top, with your own words and where they came from: keep, edit or discard them. Tap a kept fact to edit or forget it. Forgotten ones can be restored or deleted for good.

Keeping a memory is not an MCP tool, so an AI can't approve its own suggestion. For this one screen the app calls `/api/app`, on the same server and with the same token. It needs a connection, and the app doesn't save memories on the phone.

## iPhone Duo

Open, Notes shows the list beside the note, and Tasks shows projects beside their tasks. A button hides the list, at the top left of the note or tasks, or in the strip on the right when the phone is sideways. It brings the list back with the same search and place. Closed, it works like any other iPhone. Folding keeps what is open and anything you are typing. The largest iPhones get the same two columns when turned sideways. Build with Xcode 27.1 or later to fill the inner screen.

## Offline

Tasks from the last sync stay readable. Notes and all changes need a connection, and a change that fails says so.

## TestFlight

The app is called Navi Wired in App Store Connect and Navi on the phone. The watch app and its complication are inside it. To upload what is on `main`:

```sh
ASC_KEY_ID=… ASC_ISSUER_ID=… ios/testflight.sh
```

It builds from a fresh copy of the commit, signs it, checks the signatures, and only then uploads. Add `--check` to stop before the upload; that works from any branch, but Apple may still create a certificate or profile. The build number is the number of commits, so every merge gets a higher one. The Mac app has [its own script](mac.md#testflight). These builds are for internal testing only and can't be sent to the App Store.

It needs, once per Mac and never in the repository:

- An App Store Connect API key with the Admin role, saved as `~/.appstoreconnect/private_keys/AuthKey_<key ID>.p8`.
- `DEVELOPMENT_TEAM = <team ID>` in `ios/Config/Local.xcconfig`.

Apple keeps the distribution certificate, so there is none to install. The key can't create App Groups. The watch app's group exists already; a new one needs a single export from Xcode signed in to the developer account.

## Tests

GitHub's jobs for the three apps are off for now, because it has too few Mac machines ([#84](https://github.com/emmajsadams/navi/issues/84)). Run them on a Mac instead, from a clean checkout of the commit to test:

    scripts/apple-tests.sh --post

It runs what the changes since `origin/main` need, as [apple-checks.sh](../scripts/apple-checks.sh) decides, in new simulators that it deletes afterwards. `--post` puts each result on the commit in GitHub. An ignored `Config/Local.xcconfig` is used if there is one, so keep only signing settings in it. Name jobs to choose them: `ios`, `duo`, `watch`, `mac`, `mac-ui`. The last one takes over the mouse and keyboard for about six minutes, so it runs only by name. Screenshots and recordings are in `build/apple-tests/<job>.xcresult`; Mac recordings show the whole screen, so check and crop them before sharing. To use GitHub's Macs again, set the repository variable `GITHUB_MAC_TESTS` to `on`.

UI tests launch with `-demo`, which uses made-up data in memory; they do not prove the backend works. Locally: `xcodebuild test -project ios/Navi.xcodeproj -scheme Navi -destination 'platform=iOS Simulator,name=iPhone 17'`. Three UI tests need a phone that folds; they run only when the simulator is an iPhone Duo. One needs two columns sideways, so run it on an iPhone Pro Max when you change them: `-only-testing:NaviUITests/NaviUITests/testHidingTheListOnALargePhoneSideways`.
