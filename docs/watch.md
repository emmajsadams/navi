# Apple Watch app

A SwiftUI app in `watch/`, watchOS 10 or later, with no third-party code. It shows today's and overdue tasks, marks them done with undo, adds a task for today by dictation or typing, reminds you, and has a watch face complication that shows what is due.

## How it gets your tasks

Through the iPhone app. The watch doesn't reach Navi by itself. It asks the iPhone app over WatchConnectivity, and the iPhone app calls Navi. The access token stays on the phone, and the phone accepts only six requests: refresh, mark done, undo, add a task, and keep or discard a suggested memory. The reasons are in [#37](https://github.com/emmajsadams/navi/issues/37).

- **Changes need the iPhone** nearby, with an internet connection. A change that fails says so. A new task that didn't get through stays at the top of the list, so you can try again without making a duplicate. It is lost if the watch app closes first.
- **Away from the iPhone** the last list stays readable and says how old it is.
- **Signing out of the iPhone app** also clears the watch, as soon as the two can talk.

The iPhone sends its tasks after each sync. watchOS decides when to deliver them to a closed app, so the complication can lag. It moves on at midnight by itself.

## Memory

When an AI has suggested a fact about you, Today ends with "2 memories to check". Open it to keep or discard each one. Editing them, and everything you've already kept, are on the iPhone. The watch is sent only what is waiting, plus the fact a suggestion would replace, and only when it asks. What the iPhone sends by itself, which the system stores on both devices, has just the number waiting.

## Reminders

The watch schedules its own, so they go off without the iPhone. A reminder made on another device first has to reach the phone, then the watch. The iPhone schedules the same reminder with the same identifier. **You may still get it twice**: developers report mixed results, and it hasn't been tried on a real watch. "Mark done" on a reminder opens the app, because the watch can only reach the iPhone from an open app. That is also untried on a real watch.

## Put it on your watch

It is part of the iPhone app. Follow [ios.md](ios.md), then run the `NaviWatch` scheme with your watch picked at the top of the Xcode window. Your Apple team also needs to allow the app group `group.com.emmajsadams.navi`, which Xcode sets up with automatic signing.

## Code

- The targets are in `ios/Navi.xcodeproj`, because a watch app that talks to an iPhone app has to ship inside it.
- `watch/NaviWatch` is the app, `watch/NaviWatchWidget` the complication, and `watch/Shared` what both use.
- Models, dates and reminder planning are compiled from `ios/Navi/Core`, not copied. A new file there reaches the watch only if you tick its target in Xcode.
- `ios/Navi/Core/WatchMessages.swift` is everything the two apps say to each other. `ios/Navi/App/WatchLink.swift` is the phone's side.

## Tests

`scripts/apple-tests.sh watch` runs the unit and UI tests in a watch simulator on a Mac. GitHub's job for them is off for now ([docs/ios.md](ios.md#tests)). They launch with `-demo`, which uses made-up data in memory. Without the script:

    xcodebuild test -project ios/Navi.xcodeproj -scheme NaviWatch -destination 'platform=watchOS Simulator,name=Apple Watch Series 12 (46mm)'

Don't turn code signing off: the app and its complication share data through an app group, which needs it.

**The link between the two apps has not been seen working end to end.** Each side is tested, but the iOS 27.3 simulator doesn't start the service (`appconduitd`) that WatchConnectivity needs, so messages never reach the iPhone app there. It needs an iPhone and a watch. To try it with made-up data, launch the iPhone app with `-demo` and the watch app without it.
