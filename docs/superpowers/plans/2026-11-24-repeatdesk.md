# RepeatDesk implementation plan

Use subagent-driven development for the independent modules. The orchestrator owns integration and delivery.

Build the approved [offline personal Mac utility](../specs/2026-11-24-repeatdesk-design.md) in a native Swift package with an application bundle. Target Apple Silicon and macOS 15. Use SwiftUI, AppKit, Carbon hotkeys and Quartz, with no downloaded dependencies.

## Review focus

- Run deadlines inside a repetition or between repetitions
- Unbalanced input and shortcut leakage when stopping
- Playback starting in the wrong app or on a disconnected screen
- Interrupted writes, unreadable recordings and draft replacement
- Losing the stop control when the main window is closed

## 1. Shared types, local library and playback scheduling

- [x] Define RunOptions, ClickOptions, RecordedStep and Recording under Sources/RepeatDesk. Store each named recording in Application Support with an opaque identifier and atomic writes. Preserve valid files if a different one is corrupt.
- [x] Test repetition boundaries, countdown exclusion, zero intervals, cancellation and persisted data round trips. Implement the scheduler using a monotonic clock and cancellable waits. Emit progress on the main thread. Complete an active repetition when only the duration expires.

## 2. macOS input

- [x] Implement capture and replay in Sources/RepeatDesk/MacInput.swift. Scope recording to the explicitly started session, capture supported input and store relative timestamps. Register only active shortcuts, remove boundary chords, and shut down on permission loss or secure input. Start and Stop shortcuts belong to application control.
- [x] Validate all target coordinates, follow the pointer for each generated click, and post recorded events with their global locations and held states. Release synthetic buttons or keys during cleanup. Test shortcut filtering or event serialization synthetically without injecting live input into another application.

## 3. Main window, menu and state

- [x] Implement the native two-mode view in Sources/RepeatDesk/MainView.swift. Bind numeric inputs with units, list locally saved sequences, expose draft actions and stop/progress states. Use the system appearance and focus behavior.
- [x] Connect the two engines in Sources/RepeatDesk/AppModel.swift. Track the last external application, validate inputs, display permission recovery, and confirm before losing drafts. Wire the Dock window, global controls and always-available status item in Sources/RepeatDesk/RepeatDeskApp.swift. Check cancellation, focus handoff, menu stop trimming and wake/display interruptions.

## 4. Delivery

- [x] Run the package tests and release build. Assemble and locally sign RepeatDesk.app in the user's Applications folder with a stable bundle identifier. Check metadata, arm64 architecture, signature and linkage. Smoke-test launching in the GUI session if available. Report separately any checks requiring live user input or privacy grants.

## Release verification

The installed bundle is `~/Applications/RepeatDesk.app`. Launch Services confirmed it was running from that path. It has a valid local code signature, an arm64 executable and only system library dependencies. The package suite passed all 27 tests, and both main-window views were rendered for inspection.

For a zero-delay click run, Start temporarily reserves Command–Return so the pointer can be positioned before the first click. After the run starts, Control–Option–Period stops it. Live input delivery across applications, system permission dialogs, sleep/lock interruption and global hotkey delivery still require a user-granted macOS session. Automated event tests use a local synthetic event destination.
