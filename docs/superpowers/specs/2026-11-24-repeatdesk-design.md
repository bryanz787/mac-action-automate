# RepeatDesk for Mac

Design for review, November 24, 2026

## Purpose and delivery

RepeatDesk is the proposed name for a personal, offline Apple Silicon Mac app. Deliver a self-contained app bundle that launches from Finder or the Dock on the user's Mac running macOS 15.7.7. Use native SwiftUI and AppKit controls and macOS input services. Store settings and saved recordings in the current user's local app data. The app must launch, record, save, quit, reopen and replay with Wi-Fi turned off.

## Approaches considered

The user chose a main window with a menu bar indicator. It gives timing controls and the recording library room while keeping status and Stop accessible from another app. A menu bar panel alone would save Dock space, but its compact layout would make browsing recordings harder.

The main window has a Click / Action switch, mode-specific controls and a common set of repeat controls. Use system text sizes, native light and dark appearances, aligned labels and explicit time units. Show the active state in words in the menu. Use a distinct recording indicator that stays visible when the window closes. Closing the window leaves the app available from the menu bar. Quitting ends the current operation.

## Click mode

Choose Left or Right, the number of clicks per repetition and the time between clicks. Each click lands at the current pointer position, including when the user moves it mid-set. One repetition is one complete set. Measure click spacing from the start of one click to the start of the next. The repeat interval starts when the final click in a set is released. A one-click set uses only the repeat interval.

For example, with a three-second start delay, five clicks per set, 200 ms between clicks and a two-second repeat interval, wait three seconds, deliver five clicks spaced 200 ms apart, then wait two seconds before the next set.

## Action mode

1. Click **Arm recording**, switch to the target app and press **⌘R** to start. Arming reserves the shortcut. Capture begins only on start. Show the recording state in the menu bar without moving focus from the target app.
2. Capture pointer movement, left and right button presses and releases, drags, scrolling, key presses and releases, key repeats and modifier changes as delivered by macOS. Record monotonic time offsets and a position in global screen coordinates for pointer events. Replay the recorded positions even if windows have moved. Keyboard input goes to whichever app has focus at that point in the sequence. Pinch, rotation and desktop-switch gestures are outside the requested input set.
3. Press **⌘R** again to stop and disarm. Consume the start and stop shortcuts and exclude their keystrokes and modifier transitions from the sequence. Preserve ordinary shortcuts within the recording. A menu bar Stop control must also end capture if the recording shortcut becomes unavailable. When used, end the sequence at the click that opened RepeatDesk's menu. Exclude that click and all menu interaction that follows it. Earlier pointer movement stays in the recording.
4. Keep the result as an unsaved draft. Give the user a choice to play it, name and save it, or discard it. Protect an unsaved draft when replacing it or quitting. The library lists each saved sequence by name and duration in a bounded, scrollable rectangle showing approximately five rows. Select a row to play it; pencil and trash icons at the far right rename or delete that specific recording. Confirm deletion. Save a complete sequence atomically under the user's Application Support directory and remember controls locally.
5. Play events in order at their original time offsets. The proposed timing includes the pauses from starting capture to the first action and from the last action to stopping capture. Preserve how long keys and mouse buttons are held. macOS scheduling and the receiving app determine actual delivery precision.

When Play is pressed in RepeatDesk's window, the proposed behavior is to return focus to the last app the user was working in before starting the countdown. Show that app's name beside Play. If that app is unavailable, ask the user to focus a target app and start from the menu bar. Starting playback from the menu bar keeps the current app in focus. The user can switch apps during the countdown.

## Timing and stopping

Both modes have **Start delay**, **Repeat interval** and **Run for** controls. Run for selects exactly one limit, a whole number of repetitions or a duration. Start delay runs once before the first repetition and is excluded from the duration limit. In Action mode it applies to playback. The repeat interval is the pause between completed repetitions and counts toward the duration limit.

Begin another repetition only while time remains. Finish any repetition already in progress when the duration expires. Never wait a final repeat interval after the last repetition. Display progress during the countdown, active repetition and pause.

The global emergency stop shortcut is **Control–Option–Period** in both modes. Action playback also reserves **Command–P** for pause/resume and **Command–S** for immediate Stop, including when another app has focus. These shortcuts apply during countdowns, intervals and pauses, and are released when the run ends. Recorded Command–P/Command–S keystrokes still replay to the target app.

During a repetition, Pause finishes that repetition before waiting. Pressing Pause again before the boundary cancels the request. When paused, Resume continues the same run and repetition count. Pausing a countdown or repeat interval freezes the remaining wait. A pause at the end of a repetition leaves the full interval to wait on resume. Paused time is excluded from the duration limit; a pending pause does not extend it. The final repetition completes the run normally rather than leaving it paused.

Stop cancels further events immediately and releases any keys and mouse buttons held by playback. Pause/Cancel pause/Resume and Stop are also available in the window and menu bar. Recording and playback are mutually exclusive. UI changes cannot start a second operation over the first, and library controls remain disabled while a run is active or paused.

## Mac integration and recovery

Request macOS input permissions when the user first tries a feature that needs them. Explain how to enable the relevant permission in System Settings, and check again when the user returns. Honor macOS secure input. End capture or playback if secure input prevents normal operation, explain the interruption and allow the user to keep the part captured before it. Write recordings to local disk only when the user chooses Save, and keep recorded input out of logs. [Apple's macOS input permission overview](https://developer.apple.com/videos/play/wwdc2019/701/?time=1995)

Replay posts recorded pointer coordinates and continues through display layout changes, including coordinates outside the current display bounds. Stop an active operation on sleep or screen lock. During cancellation or interruption, release any synthetic input still held down. A fresh start is required after waking.

## Builder decisions and verification

RepeatDesk as the working name, the Swift implementation, the stop shortcut, draft and library controls, return of focus on Play, treatment of leading and trailing pauses and the recovery behavior above are proposals. The builder can choose the on-disk format, build tooling, control defaults and appropriate native time-entry widgets. Defaults must support a quick one-repetition test, allow a zero start delay or repeat interval, and distinguish milliseconds from seconds.

Verify pointer-following clicks, original-coordinate drags, shortcut exclusion, key hold and release, recorded timing, both repeat limits, cancellation in every playback phase, and reopening a saved sequence offline. Check Dock and menu bar interaction with the main window closed. Distinguish automated checks from end-to-end checks requiring a logged-in Mac session and user-granted permissions.
