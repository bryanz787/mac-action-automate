import Foundation
import XCTest
@testable import RepeatDesk

final class RunPauseTests: XCTestCase {
    @MainActor
    func testResumeRetriesTheInterruptedRepetitionWithoutAnotherInterval() async throws {
        let pause = RunPauseController()
        let interrupted = expectation(description: "Second repetition was interrupted")
        var repetitions: [Int] = []
        var intervals: [Int] = []
        var attempts = 0
        let run = Task {
            try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 0.05),
                                    pause: pause, progress: { progress in
                switch progress {
                case .repetition(let number): repetitions.append(number)
                case .interval(let completed): intervals.append(completed)
                case .countdown: XCTFail("A zero start delay should not count down")
                }
            }, repetition: {
                attempts += 1
                if attempts == 2 {
                    defer { interrupted.fulfill() }
                    pause.toggle()
                    try Task.checkCancellation()
                    XCTFail("Pause must cancel the active repetition")
                }
            })
        }
        defer { run.cancel() }
        await fulfillment(of: [interrupted], timeout: 2)
        XCTAssertEqual(pause.state, .paused)
        XCTAssertEqual(attempts, 2)
        pause.toggle()
        try await run.value

        XCTAssertEqual(repetitions, [1, 2, 2])
        XCTAssertEqual(intervals, [1])
    }

    @MainActor
    func testRapidPauseAndResumeDiscardsAnAttemptThatReturnsAfterCleanup() async throws {
        let pause = RunPauseController()
        var attempts = 0
        var firstCleanedUp = false
        try await RunEngine.run(options: RunOptions(startDelay: 0, interval: 0),
                                pause: pause, progress: { _ in }, repetition: {
            attempts += 1
            if attempts == 1 {
                pause.toggle()
                pause.toggle()
                await Task.yield()
                firstCleanedUp = true
            } else {
                XCTAssertTrue(firstCleanedUp)
            }
        })
        XCTAssertEqual(attempts, 2)
    }

    @MainActor
    func testRapidPauseFromProgressDiscardsTheAttemptBeforeItStarts() async throws {
        let pause = RunPauseController()
        var announced: [Int] = []
        var posted = 0
        try await RunEngine.run(options: RunOptions(startDelay: 0, interval: 0),
                                pause: pause, progress: { progress in
            guard case .repetition(let number) = progress else { return }
            announced.append(number)
            if announced.count == 1 {
                pause.toggle()
                pause.toggle()
            }
        }, repetition: {
            posted += 1
        })
        XCTAssertEqual(announced, [1, 1])
        XCTAssertEqual(posted, 1)
    }

    @MainActor
    func testCountdownResumesWithOnlyItsRemainingWait() async throws {
        let pause = RunPauseController()
        let countdown = expectation(description: "Countdown began")
        let clock = ContinuousClock()
        var beganAt: ContinuousClock.Instant?
        var replayedAt: ContinuousClock.Instant?
        let run = Task {
            try await RunEngine.run(options: RunOptions(startDelay: 0.25, interval: 0),
                                    pause: pause, progress: { progress in
                if case .countdown = progress {
                    beganAt = pause.now
                    countdown.fulfill()
                }
            }, repetition: { replayedAt = clock.now })
        }
        defer { run.cancel() }
        await fulfillment(of: [countdown], timeout: 2)
        try await Task.sleep(for: .milliseconds(80))
        pause.toggle()
        XCTAssertEqual(pause.state, .paused)
        let frozen = pause.now
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(pause.now, frozen)
        XCTAssertNil(replayedAt)
        let resumed = clock.now
        pause.toggle()
        try await run.value
        let elapsedBeforePause = try XCTUnwrap(beganAt).duration(to: frozen)
        let elapsedAfterResume = try resumed.duration(to: XCTUnwrap(replayedAt))
        XCTAssertGreaterThanOrEqual(elapsedBeforePause + elapsedAfterResume, .milliseconds(245))
        XCTAssertLessThan(elapsedAfterResume, .milliseconds(230))
    }

    @MainActor
    func testIntervalPausePreservesItsRemainingWaitAndDurationBudget() async throws {
        let pause = RunPauseController()
        let interval = expectation(description: "First interval began")
        let clock = ContinuousClock()
        var completed = 0
        var beganAt: ContinuousClock.Instant?
        var secondStarted: ContinuousClock.Instant?
        let run = Task {
            let options = RunOptions(limit: .duration, duration: 0.40, startDelay: 0, interval: 0.25)
            try await RunEngine.run(options: options, pause: pause, progress: { progress in
                if case .interval(1) = progress {
                    beganAt = pause.now
                    interval.fulfill()
                }
            }, repetition: {
                completed += 1
                if completed == 2 { secondStarted = clock.now }
            })
        }
        defer { run.cancel() }
        await fulfillment(of: [interval], timeout: 2)
        try await Task.sleep(for: .milliseconds(80))
        pause.toggle()
        XCTAssertEqual(pause.state, .paused)
        let frozen = pause.now
        try await Task.sleep(for: .milliseconds(450))
        XCTAssertEqual(completed, 1)
        let resumed = clock.now
        pause.toggle()
        try await run.value
        XCTAssertEqual(completed, 2)
        let elapsedBeforePause = try XCTUnwrap(beganAt).duration(to: frozen)
        let elapsedAfterResume = try resumed.duration(to: XCTUnwrap(secondStarted))
        XCTAssertGreaterThanOrEqual(elapsedBeforePause + elapsedAfterResume, .milliseconds(245))
        XCTAssertLessThan(elapsedAfterResume, .milliseconds(230))
    }

    @MainActor
    func testResumeWithNoDurationLeftFinishesWithoutRestarting() async throws {
        let pause = RunPauseController()
        let paused = expectation(description: "Paused an active repetition after the deadline")
        var attempts = 0
        pause.onChange = { state in
            if state == .paused { paused.fulfill() }
        }
        let run = Task {
            try await RunEngine.run(options: RunOptions(limit: .duration, duration: 0.08, startDelay: 0, interval: 0),
                                    pause: pause, progress: { _ in }, repetition: {
                attempts += 1
                try await Task.sleep(for: .milliseconds(120))
                if attempts == 1 {
                    pause.toggle()
                    try Task.checkCancellation()
                }
            })
        }
        defer { run.cancel() }
        await fulfillment(of: [paused], timeout: 2)
        XCTAssertEqual(pause.state, .paused)
        pause.toggle()
        try await run.value
        XCTAssertEqual(attempts, 1)
    }

    @MainActor
    func testPauseDoesNotSwallowAnUnrelatedRepetitionError() async {
        enum PlaybackError: Error { case failed }
        let pause = RunPauseController()
        let finished = expectation(description: "Repetition error ended the run")
        let run = Task {
            defer { finished.fulfill() }
            do {
                try await RunEngine.run(options: RunOptions(startDelay: 0, interval: 0),
                                        pause: pause, progress: { _ in }, repetition: {
                    pause.toggle()
                    throw PlaybackError.failed
                })
                XCTFail("Expected the repetition error")
            } catch PlaybackError.failed {
                XCTAssertEqual(pause.state, .active)
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
        defer { run.cancel() }
        await fulfillment(of: [finished], timeout: 1)
    }

    @MainActor
    func testStopCancelsActionCountdownBeforeReplaying() async throws {
        try await assertStopCancelsWait(
            options: RunOptions(startDelay: 5, interval: 0),
            expectedRepetitions: 0
        ) { progress in
            if case .countdown = progress { return true }
            return false
        }
    }

    @MainActor
    func testStopCancelsActionIntervalBeforeTheNextRepetition() async throws {
        try await assertStopCancelsWait(
            options: RunOptions(repetitions: 2, startDelay: 0, interval: 5),
            expectedRepetitions: 1
        ) { progress in
            if case .interval(1) = progress { return true }
            return false
        }
    }

    @MainActor
    private func assertStopCancelsWait(
        options: RunOptions,
        expectedRepetitions: Int,
        isWaiting: @escaping (RunProgress) -> Bool
    ) async throws {
        let pause = RunPauseController()
        let waiting = expectation(description: "Action playback reached the wait")
        let cancelled = expectation(description: "Stop cancelled the wait promptly")
        var count = 0
        let run = Task {
            defer { cancelled.fulfill() }
            do {
                try await RunEngine.run(options: options, pause: pause, progress: { progress in
                    if isWaiting(progress) { waiting.fulfill() }
                }, repetition: {
                    count += 1
                })
                XCTFail("Expected Stop to cancel the run")
            } catch is CancellationError {
                XCTAssertEqual(count, expectedRepetitions)
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
        defer { run.cancel() }
        await fulfillment(of: [waiting], timeout: 2)
        try await Task.sleep(for: .milliseconds(20))
        run.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
    }

    @MainActor
    func testStopCancelsAnActiveRepetition() async {
        let started = expectation(description: "Repetition started")
        let cancelled = expectation(description: "Stop completed during repetition")
        let run = Task {
            defer { cancelled.fulfill() }
            do {
                try await RunEngine.run(options: RunOptions(startDelay: 0, interval: 0),
                                        pause: RunPauseController(), progress: { _ in }, repetition: {
                    started.fulfill()
                    try await Task.sleep(for: .seconds(5))
                    XCTFail("Stop must cancel the repetition task")
                })
                XCTFail("Expected Stop to cancel the run")
            } catch is CancellationError {
                XCTAssertTrue(Task.isCancelled)
            } catch {
                XCTFail("Unexpected error \(error)")
            }
        }
        defer { run.cancel() }
        await fulfillment(of: [started], timeout: 2)
        run.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
    }

    @MainActor
    func testPauseInterruptsTrailingTimeAndStopCancelsThePausedRun() async throws {
        let pause = RunPauseController()
        let interrupted = expectation(description: "Paused without waiting for trailing time")
        let cancelled = expectation(description: "Stop completed while paused")
        let recording = Recording(id: UUID(), name: "Trailing time", duration: 5,
                                  events: [RecordedStep(offset: 0, data: Data([1]))])
        var count = 0
        let run = Task {
            do {
                try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 0),
                                        pause: pause, progress: { _ in }, repetition: {
                    count += 1
                    defer { interrupted.fulfill() }
                    try await RunEngine.sequence(recording) { _ in pause.toggle() }
                    XCTFail("Pause must discard trailing time")
                })
                XCTFail("Expected Stop to cancel the run")
            } catch is CancellationError {
                XCTAssertEqual(count, 1)
            } catch {
                XCTFail("Unexpected error \(error)")
            }
            cancelled.fulfill()
        }
        defer { run.cancel() }
        await fulfillment(of: [interrupted], timeout: 1)
        XCTAssertEqual(pause.state, .paused)
        try await Task.sleep(for: .milliseconds(20))
        run.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
    }
}
