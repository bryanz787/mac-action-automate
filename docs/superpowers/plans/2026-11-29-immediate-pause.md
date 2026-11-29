# Immediate Action Pause

User-requested change to the approved Action controls, November 29, 2026.

## Behavior

Command-P pauses an active Action repetition immediately, discards its remaining events and trailing time, and releases synthetic held keys/buttons. Resume starts the sequence from its beginning, without an extra start delay or repeat interval for the discarded attempt. An interrupted attempt does not count as a completed repetition; completed repetitions are retained. Elapsed active time still counts toward a duration limit, paused time does not. If no duration remains on resume, the run finishes without starting another repetition.

Pausing during countdown/interval keeps the existing remaining-wait behavior. Command-S and emergency stop cancel immediately, including while paused. Recorded Command-P/Command-S still pass to the target app. Click mode, storage, permissions, signing and library layout are unchanged. Remove the obsolete pending-pause state and Cancel pause labels. Existing approved global shortcut scope and focus restoration remain.

## Implementation

1. Update RunPauseController/RunEngine so pausing cancels the active repetition without cancelling the whole run. Preserve a discarded-attempt indication even if the user immediately resumes before cancellation unwinds. Await the old attempt's cleanup before starting another; propagate real Stop cancellation and unrelated errors. Keep Click mode on its existing path.
2. In AppModel release held input on pause immediately, preserve duration state across restarted first attempts, and remove pending-pause state/copy in model and window/menu. Update existing design docs to describe the new behavior.
3. Replace obsolete boundary-pause tests and cover immediate interruption, restart from the first event, preserved counts/duration, fast pause/resume, held-input cleanup and Stop while paused or running. Keep countdown/interval and synthetic-shortcut coverage.
4. Root reviews and runs tests only after implementation, per user's workflow preference. Package 1.1.1 build 5, verify DMG, push source and private release, and copy installer to the main checkout's dist directory. Leave the installed app unchanged.

Delegate implementation to the existing Sol agent; root performs final verification. No new approvals or design questions needed for this bounded behavior change. No test runs, builds or intermediate reviews from implementer before handoff.
