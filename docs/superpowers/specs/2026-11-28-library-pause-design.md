# Action library and playback controls

Approved through the grouped design questions on November 28, 2026.

## Intent and approach

Make existing saved recordings easy to browse and manage, and allow an Action run to pause between repetitions or stop immediately. Keep the native SwiftUI/AppKit interface, offline storage, existing recordings, macOS 15+ and Apple Silicon support.

Reuse the existing recording store and selection instead of introducing another library or file format. The user approved a bounded list instead of an expanding list, and boundary-based pause instead of interrupting a recorded sequence halfway through. A new pause controller should extend the existing run engine without changing Click mode.

## Library

Show approximately five rows in a bordered scrollable rectangle. Each row has its name on the left, duration toward the right, and pencil/trash buttons at the far right. Retain alphabetical sorting, selection highlighting, delete confirmation and naming dialogs. Clicking the row selects the sequence for the existing Play control; rename/delete target that row by its ID, independently of the selected row. Existing recordings survive unchanged. Keep draft save/discard and replacement safeguards. Disable library mutation and selection throughout an active or paused run.

Use the existing system typography, semantic colors, spacing and native light/dark appearances. Icons have accessible names and help text. Long names truncate without pushing action icons outside the list. Provide an empty state and keyboard-accessible controls.

## Action replay

- Physical Command-P toggles pause/resume. During a repetition it requests pause after that complete repetition, including trailing recorded time. Another press before the boundary cancels the request. At the boundary release synthetic held input and pause before waiting the repeat interval.
- During initial countdown or an interval, pause immediately freezes the wait. Resume continues the remaining wait. Resume from a completed repetition waits the full configured interval. Initial delay is not repeated.
- Paused time does not count toward the run duration. Time while a pause is pending still counts. Retain completed repetition counts. Finishing the last repetition or reaching the duration limit completes the run even if a pause was pending; never invent an additional repetition.
- Physical Command-S immediately cancels the run, including countdown, intervals, pending pause and paused state. Release synthetic held keys/buttons and reset progress so a later Start begins a new run.
- Command-P and Command-S are reserved globally only throughout an Action run, including countdowns, intervals and pause. Recorded versions of those chords must replay to their target app and must not control RepeatDesk. Retain the existing Control-Option-Period emergency stop. Click and recording shortcuts stay unchanged.
- Show Pause, Cancel pause or Resume as appropriate in both main window and menu bar; show pending/paused status and expose Stop throughout. Keep controls usable with the main window closed. A window Resume should return focus to the last external app, as Play does; menu/hotkey Resume keeps focus. Do not start replay if restoring focus fails.
- Sleep, screen lock, secure input and permission-loss interruption behavior remains. Display layout/brightness changes do not stop playback.

## Delivery and verification

User requested cheaper implementation subagents and verification only at the end. Write regression tests during implementation, but defer build, tests, reviews and runtime checks until all implementation is assembled. No baseline test run or per-task reviews. These explicit instructions override skill defaults.

Update the private repository and produce an updated local DMG. Leave `/Applications/RepeatDesk.app` unchanged: installation was not affirmatively requested in the answers. Preserve permission-checking behavior and signing configuration. The new ad-hoc-signed app may need macOS permission approval when installed.

Verify counts, duration, pause-request cancellation, countdown/interval pause, Stop in every state, synthetic shortcut passthrough, real shortcut consumption, held-input cleanup and independent library row operations. Distinguish automated results from end-to-end checks requiring user-granted macOS permissions. Test and build the exact release commit before publishing.
