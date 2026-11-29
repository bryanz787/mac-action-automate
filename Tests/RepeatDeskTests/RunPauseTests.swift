import Foundation
import XCTest
@testable import RepeatDesk

final class RunPauseTests: XCTestCase {
    @MainActor
    func testPendingPauseFinishesTheSequenceAndWaitsTheFullIntervalOnResume() async throws {
        let pause = RunPauseController()
        let reachedPause = expectation(description: "Paused at the repetition boundary")
        let clock = ContinuousClock()
        let recording = Recording(id: UUID(), name: "Sequence", duration: 0.06, events: [
            RecordedStep(offset: 0, data: Data([1])),
            RecordedStep(offset: 0.03, data: Data([2])),
        ])
        var delivered: [Data] = []
        var firstFinished = false
        var secondStarted: ContinuousClock.Instant?
        pause.onChange = { state in
            if state == .paused {
                XCTAssertTrue(firstFinished)
                XCTAssertEqual(delivered, [Data([1]), Data([2])])
                reachedPause.fulfill()
            }
        }

        let run = Task {
            try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 0.08),
                                    pause: pause, progress: { _ in }, repetition: {
                if firstFinished {
                    secondStarted = clock.now
                    return
                }
                try await RunEngine.sequence(recording) { step in
                    delivered.append(step.data)
                    if step.data == Data([1]) {
                        pause.toggle()
                        XCTAssertEqual(pause.state, .pending)
                    }
                }
                firstFinished = true
            })
        }
        defer { run.cancel() }
        await fulfillment(of: [reachedPause], timeout: 2)
        let resumedAt = clock.now
        pause.toggle()
        try await run.value

        let start = try XCTUnwrap(secondStarted)
        XCTAssertGreaterThanOrEqual(resumedAt.duration(to: start), .milliseconds(75))
    }

    @MainActor
    func testSecondRequestCancelsAPendingPause() async throws {
        let pause = RunPauseController()
        var states: [RunPauseController.State] = []
        var count = 0
        pause.onChange = { states.append($0) }
        try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 0),
                                pause: pause, progress: { _ in }, repetition: {
            count += 1
            if count == 1 {
                pause.toggle()
                pause.toggle()
            }
        })
        XCTAssertEqual(states, [.pending, .active])
        XCTAssertEqual(count, 2)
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
    func testPendingPauseNeverBlocksCountOrDurationCompletion() async throws {
        let options = [
            RunOptions(startDelay: 0, interval: 0),
            RunOptions(limit: .duration, duration: 0.03, startDelay: 0, interval: 0),
        ]
        for settings in options {
            let pause = RunPauseController()
            var states: [RunPauseController.State] = []
            var completed = 0
            pause.onChange = { state in
                states.append(state)
                if state == .paused { pause.toggle() }
            }
            try await RunEngine.run(options: settings, pause: pause, progress: { _ in }, repetition: {
                completed += 1
                pause.toggle()
                if settings.limit == .duration {
                    try await Task.sleep(for: .milliseconds(50))
                }
            })
            XCTAssertEqual(completed, 1)
            XCTAssertTrue(states.contains(.pending))
            XCTAssertFalse(states.contains(.paused))
            pause.onChange = nil
        }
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
    func testStopCancelsPausedZeroIntervalBeforeAnotherRepetition() async {
        let pause = RunPauseController()
        let reachedPause = expectation(description: "Paused with a zero interval")
        let cancelled = expectation(description: "Stop completed while paused")
        var count = 0
        pause.onChange = { state in
            if state == .paused { reachedPause.fulfill() }
        }
        let run = Task {
            do {
                try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 0),
                                        pause: pause, progress: { _ in }, repetition: {
                    count += 1
                    if count == 1 { pause.toggle() }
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
        await fulfillment(of: [reachedPause], timeout: 2)
        run.cancel()
        await fulfillment(of: [cancelled], timeout: 1)
    }
}
