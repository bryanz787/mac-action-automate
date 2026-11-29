# Action library and playback controls

Approved through the grouped design questions on November 28, 2026. Updated for immediate Action pause on November 29.

## Intent and approach

Make existing saved recordings easy to browse and manage, and allow an Action run to pause or stop immediately. Keep the native SwiftUI/AppKit interface, offline storage, existing recordings, macOS 15+ and Apple Silicon support.

Reuse the existing recording store and selection in a bounded list. The pause controller extends the existing run engine for Action playback.

## Library

Show approximately five rows in a bordered scrollable rectangle. Each row has its name on the left, duration toward the right, and pencil/trash buttons at the far right. Retain alphabetical sorting, selection highlighting, delete confirmation and naming dialogs. Clicking the row selects the sequence for the existing Play control; rename/delete target that row by its ID, independently of the selected row. Existing recordings survive unchanged. Keep draft save/discard and replacement safeguards. Disable library mutation and selection throughout an active or paused run.

Use the existing system typography, semantic colors, spacing and native light/dark appearances. Icons have accessible names and help text. Long names truncate without pushing action icons outside the list. Provide an empty state and keyboard-accessible controls.

## Action replay

- Physical Command-P toggles pause and resume. Pausing during a repetition immediately releases synthetic held input and discards the remaining recorded events and trailing time. Resume restarts that repetition from its beginning without an additional countdown or repeat interval.
- Pausing an initial countdown or repeat interval freezes the wait. Resume continues the remaining wait.
- Count only fully completed repetitions. Active time spent on an interrupted attempt counts toward the run duration. Paused time is excluded. If no time remains on resume, finish the run.
- Physical Command-S immediately cancels the run during countdowns, repetitions, intervals and pauses. Release synthetic held keys and buttons and reset progress for the next run.
- Command-P and Command-S are reserved globally only throughout an Action run, including countdowns, intervals and pause. Recorded versions of those chords must replay to their target app and must not control RepeatDesk. Retain the existing Control-Option-Period emergency stop. Click and recording shortcuts stay unchanged.
- Show Pause or Resume in both the main window and menu bar, indicate when playback is paused, and expose Stop throughout. Keep controls usable with the main window closed. Window Resume restores focus to the last external app before playback continues. Menu and shortcut Resume keep focus.
- Sleep, screen lock, secure input and permission-loss interruption behavior remains. Display layout/brightness changes do not stop playback.

## Delivery and verification

User requested cheaper implementation subagents and verification only at the end. Write regression tests during implementation, but defer build, tests, reviews and runtime checks until all implementation is assembled. No baseline test run or per-task reviews. These explicit instructions override skill defaults.

Update the private repository and produce an updated local DMG. Leave `/Applications/RepeatDesk.app` unchanged: installation was not affirmatively requested in the answers. Preserve permission-checking behavior and signing configuration. The new ad-hoc-signed app may need macOS permission approval when installed.

Verify counts, duration, restart after an interrupted repetition, countdown and interval pause, Stop in every state, synthetic shortcut passthrough, real shortcut consumption, held-input cleanup and independent library row operations. Distinguish automated results from end-to-end checks requiring user-granted macOS permissions. Test and build the exact release commit before publishing.
