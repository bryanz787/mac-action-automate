# Action Library and Pause Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development. User requested cheaper implementers and verification only at the end; defer all test runs and reviews to Task 3.

**Goal:** Add a bounded recording library with row actions and global boundary pause/immediate stop for Action playback.

**Architecture:** Reuse RecordingStore and RunEngine, adding a pause controller to freeze waits and exclude paused time from duration. Keep Carbon shortcuts for existing behavior; use a tagged-event-aware interception path for Action Command-P/Command-S so recorded chords still reach their target. Present the same state in the window and menu bar.

**Tech Stack:** Swift, SwiftUI, AppKit, CoreGraphics, Carbon; no dependencies.

**Spec:** `docs/superpowers/specs/2026-11-28-library-pause-design.md`

## Global Constraints

- macOS 15+, Apple Silicon, fully offline, existing recording format and data preserved.
- Do not modify macOS permission checks or the installed app.
- Click mode is unchanged; recorded Command-P/Command-S must replay normally.
- User requested all verification at the end; implementers write tests but do not run tests/builds/reviews.
- Use an isolated worktree. Do not spawn additional subagents or commit from implementation agents.

## Review Focus

- Pausing during an interval/countdown preserves remaining wait; duration excludes only actual paused time.
- A pending pause on the last repetition completes normally; zero interval still permits user input.
- Stop while paused cannot leak a continuation/task or leave held input down.
- Synthetic Command-P/Command-S bypass replay controls while manual chords are consumed globally.
- Rename/delete on an unselected row operates on its stable ID and preserves playback selection and drafts.

### Task 1: Replay state, shortcuts and row APIs

**Files:** `Sources/RepeatDesk/RunCore.swift`, `AppModel.swift`, `HotKeys.swift`, `MacInput.swift`; matching tests under `Tests/RepeatDeskTests/` (new focused files allowed).

**Interfaces:** Expose `AppPhase.paused`, `AppModel.pauseRequested: Bool`, `AppModel.canPause: Bool`, `AppModel.togglePause(fromMenu: Bool = false)`, `renameRecording(id: UUID, name: String)`, `deleteRecording(id: UUID)`. Keep existing model functions for compatibility if used by old UI/tests. `.running` remains phase during a pending pause; publish pauseRequested separately. Provide an optional pause controller to RunEngine.run so existing callers are unchanged.

- [ ] Add regression cases for boundary pause and request cancellation, duration freeze, remaining waits, final repetition, immediate cancellation during a pause, and zero intervals. Add pure event-filter tests for generated/manual chords and key repeat. Add multiple-recording persistence and unselected-row rename/delete tests.
- [ ] Implement a small monotonic-clock pause controller used only for Action runs; surface state/progress without reconstructing a cancelled run. All cancellation paths release input and clear controller/shortcut state.
- [ ] Add global Action pause/stop interception that passes generatedTag events and suppresses physical control chords; retain the Carbon emergency stop and report registration failures. Keep permission checks unchanged.
- [ ] Add model commands and ID-specific row actions, refusing mutation while busy and preserving unrelated selection/drafts.
- [ ] Write a short implementation report; no test runs, build or review at this stage.

### Task 2: Library and playback UI

**Files:** `Sources/RepeatDesk/MainView.swift`, `RepeatDeskApp.swift`.

**Interfaces:** Consume Task 1 model functions above. Pause label is Resume when `.paused`, Cancel pause when `pauseRequested`, otherwise Pause. Window calls togglePause(); menu calls togglePause(fromMenu: true).

- [ ] Replace the expanding library with a roughly five-row scrolling rectangle, preserving empty/draft states and existing visual tokens. Pencil/trash buttons align at the far right, outside the row-selection button.
- [ ] Store rename/delete target IDs in view state so confirmation applies to the intended row. Keep delete confirmation and draft protection; disable interaction during active/paused operation.
- [ ] Add Pause/Cancel pause/Resume and Stop to main window/menu bar; update exhaustive phase switches, indicator text, shortcut help and progress presentation.
- [ ] Write a short implementation report; no test runs, build or review at this stage.

### Task 3: Final verification and release

**Files:** `Packaging/Info.plist`, docs as needed; implementer-owned fixes through follow-up if required.

- [ ] Set version 1.1.0 build 4. Update app docs with the new library and shortcut/timing behavior.
- [ ] Review integrated changes against the approved spec and run `swift test --disable-sandbox`; fix regressions and rerun affected checks.
- [ ] Build/verify with `Packaging/build-dmg.sh`. Inspect layout at runtime if possible without changing the installed app or granting permissions silently. Report any manual macOS checks still needed.
- [ ] Commit, fast-forward the clean main checkout, push to the existing private repo and create a v1.1.0 release with the DMG and checksums. Copy artifacts to the original repo's `dist/` for easy access. Do not replace installed app.
