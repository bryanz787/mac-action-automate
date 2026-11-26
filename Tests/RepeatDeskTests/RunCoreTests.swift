import Foundation
import XCTest
@testable import RepeatDesk

final class RunCoreTests: XCTestCase {
    func testOptionsValidateOnlySelectedLimitAndRejectNonFiniteTimes() throws {
        var options = RunOptions()
        options.startDelay = 0
        options.interval = 0
        options.duration = 0
        XCTAssertNoThrow(try options.validate())

        options.limit = .duration
        XCTAssertThrowsError(try options.validate())
        options.duration = 1
        options.repetitions = 0
        XCTAssertNoThrow(try options.validate())

        options.startDelay = .infinity
        XCTAssertThrowsError(try options.validate())
        options.startDelay = 0
        options.interval = -.ulpOfOne
        XCTAssertThrowsError(try options.validate())
    }

    func testClickOptionsRequirePositiveCountAndFiniteNonnegativeSpacing() throws {
        var options = ClickOptions()
        options.spacing = 0
        XCTAssertNoThrow(try options.validate())
        options.clicks = 0
        XCTAssertThrowsError(try options.validate())
        options.clicks = 1
        options.spacing = .nan
        XCTAssertThrowsError(try options.validate())
    }

    func testLibraryRoundTripsReplacesAndDeletesOneRecording() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingStore(directory: directory)
        let id = UUID()
        let payload = Data([0, 1, 255])
        var recording = Recording(id: id, name: "First name", duration: 1.25, events: [RecordedStep(offset: 0.5, data: payload)])
        XCTAssertTrue(try store.load().recordings.isEmpty)
        try store.save(recording)
        recording.name = "Renamed"
        try store.save(recording)

        let reopened = RecordingStore(directory: directory)
        let contents = try reopened.load()
        XCTAssertEqual(contents.unreadable, 0)
        XCTAssertEqual(contents.recordings.count, 1)
        let entry = try XCTUnwrap(contents.recordings.first)
        XCTAssertEqual(entry.id, id)
        XCTAssertEqual(entry.name, "Renamed")
        XCTAssertEqual(entry.duration, 1.25)
        XCTAssertEqual(entry.events.first?.offset, 0.5)
        XCTAssertEqual(entry.events.first?.data, payload)

        try reopened.delete(id)
        XCTAssertTrue(try store.load().recordings.isEmpty)
    }

    func testLibraryReportsCorruptFilesAlongsideValidEntries() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RecordingStore(directory: directory)
        let recording = Recording(id: UUID(), name: "Kept", duration: 0, events: [])
        try store.save(recording)
        try Data([1, 2]).write(to: directory.appendingPathComponent("\(UUID().uuidString).json"))

        let contents = try store.load()
        XCTAssertEqual(contents.recordings.map(\.id), [recording.id])
        XCTAssertEqual(contents.unreadable, 1)
    }

    @MainActor
    func testCountPausesOnlyBetweenRepetitions() async throws {
        let options = RunOptions(repetitions: 2, startDelay: 0, interval: 0.06)
        let clock = ContinuousClock()
        var states: [String] = []
        var firstSetCompleted: ContinuousClock.Instant?
        var secondSetStarted: ContinuousClock.Instant?

        try await RunEngine.run(options: options, progress: { progress in
            switch progress {
            case .countdown: states.append("countdown")
            case .repetition(let number): states.append("repetition \(number)")
            case .interval(let number): states.append("interval \(number)")
            }
        }, repetition: {
            if firstSetCompleted == nil {
                try await Task.sleep(for: .milliseconds(30))
                firstSetCompleted = clock.now
            } else {
                secondSetStarted = clock.now
            }
            states.append("performed")
        })

        XCTAssertEqual(states, ["repetition 1", "performed", "interval 1", "repetition 2", "performed"])
        let end = try XCTUnwrap(firstSetCompleted)
        let next = try XCTUnwrap(secondSetStarted)
        XCTAssertGreaterThanOrEqual(end.duration(to: next), .milliseconds(55))
    }

    @MainActor
    func testDurationStartsAfterCountdownAndFinishesAnActiveRepetition() async throws {
        let options = RunOptions(limit: .duration, duration: 0.03, startDelay: 0.1, interval: 0)
        var completed = 0

        try await RunEngine.run(options: options, progress: { _ in }, repetition: {
            try await Task.sleep(for: .milliseconds(50))
            completed += 1
        })

        XCTAssertEqual(completed, 1)
    }

    @MainActor
    func testDurationEndsDuringAnIntervalWithoutStartingAnotherRepetition() async throws {
        let options = RunOptions(limit: .duration, duration: 0.03, startDelay: 0, interval: 1)
        let clock = ContinuousClock()
        let start = clock.now
        var completed = 0

        try await RunEngine.run(options: options, progress: { _ in }, repetition: {
            completed += 1
        })

        XCTAssertEqual(completed, 1)
        XCTAssertLessThan(start.duration(to: clock.now), .milliseconds(700))
    }

    @MainActor
    func testCancellationDuringCountdownPostsNoRepetitions() async {
        var task: Task<Void, Error>?
        var completed = 0
        task = Task {
            try await RunEngine.run(options: RunOptions(startDelay: 5), progress: { progress in
                if case .countdown = progress {
                    Task { task?.cancel() }
                }
            }, repetition: {
                completed += 1
            })
        }

        do {
            try await task?.value
            XCTFail("The countdown finished after cancellation")
        } catch is CancellationError {
            XCTAssertEqual(completed, 0)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    @MainActor
    func testCancellationDuringIntervalPostsNoNextRepetition() async {
        var task: Task<Void, Error>?
        var completed = 0
        task = Task {
            try await RunEngine.run(options: RunOptions(repetitions: 2, startDelay: 0, interval: 1), progress: { progress in
                if case .interval = progress {
                    Task { task?.cancel() }
                }
            }, repetition: {
                completed += 1
            })
        }

        do {
            try await task?.value
            XCTFail("The repeat interval finished after cancellation")
        } catch is CancellationError {
            XCTAssertEqual(completed, 1)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    @MainActor
    func testZeroIntervalGivesManualStopAChanceToCancel() async {
        var task: Task<Void, Error>?
        var completed = 0
        task = Task {
            try await RunEngine.run(options: RunOptions(repetitions: 1_000, startDelay: 0, interval: 0), progress: { _ in }, repetition: {
                completed += 1
                if completed == 1 {
                    Task { task?.cancel() }
                }
            })
        }

        do {
            try await task?.value
            XCTFail("The loop completed without giving Stop time to run")
        } catch is CancellationError {
            XCTAssertGreaterThan(completed, 0)
            XCTAssertLessThan(completed, 1_000)
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    @MainActor
    func testClicksMeasureSpacingFromStartToStart() async throws {
        let clock = ContinuousClock()
        var starts: [ContinuousClock.Instant] = []

        try await RunEngine.clicks(ClickOptions(clicks: 3, spacing: 0.12)) {
            starts.append(clock.now)
            if starts.count == 2 { Thread.sleep(forTimeInterval: 0.26) }
        }

        XCTAssertEqual(starts.count, 3)
        let first = try XCTUnwrap(starts.first)
        let second = try XCTUnwrap(starts.dropFirst().first)
        let third = try XCTUnwrap(starts.dropFirst(2).first)
        XCTAssertGreaterThanOrEqual(first.duration(to: second), .milliseconds(115))
        XCTAssertGreaterThanOrEqual(second.duration(to: third), .milliseconds(260))
        XCTAssertLessThan(second.duration(to: third), .milliseconds(360))
    }

    @MainActor
    func testSequenceKeepsLeadingAndTrailingTimeAndDoesNotAccumulateEventDelay() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let events = [RecordedStep(offset: 0.05, data: Data([1])), RecordedStep(offset: 0.22, data: Data([2]))]
        let recording = Recording(id: UUID(), name: "Timed", duration: 0.28, events: events)
        var delivered: [Data] = []
        var starts: [ContinuousClock.Instant] = []

        try await RunEngine.sequence(recording) { step in
            delivered.append(step.data)
            starts.append(clock.now)
            if step.data == Data([1]) { Thread.sleep(forTimeInterval: 0.12) }
        }

        XCTAssertEqual(delivered, [Data([1]), Data([2])])
        let first = try XCTUnwrap(starts.first)
        let second = try XCTUnwrap(starts.dropFirst().first)
        XCTAssertGreaterThanOrEqual(start.duration(to: first), .milliseconds(45))
        XCTAssertGreaterThanOrEqual(start.duration(to: second), .milliseconds(215))
        XCTAssertLessThan(start.duration(to: second), .milliseconds(310))
        XCTAssertGreaterThanOrEqual(second.duration(to: clock.now), .milliseconds(35))
    }

    @MainActor
    func testSequenceCancellationDuringARecordedPausePostsNoNextEvent() async {
        let recording = Recording(id: UUID(), name: "Pauses", duration: 1, events: [
            RecordedStep(offset: 0, data: Data([1])), RecordedStep(offset: 1, data: Data([2])),
        ])
        var task: Task<Void, Error>?
        var delivered: [Data] = []
        task = Task {
            try await RunEngine.sequence(recording) { event in
                delivered.append(event.data)
                if event.data == Data([1]) { Task { task?.cancel() } }
            }
        }

        do {
            try await task?.value
            XCTFail("The recording finished after cancellation")
        } catch is CancellationError {
            XCTAssertEqual(delivered, [Data([1])])
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }

    @MainActor
    func testMalformedSequenceFailsBeforeDeliveringItsFirstEvent() async {
        let recording = Recording(id: UUID(), name: "Malformed", duration: 0, events: [
            RecordedStep(offset: 0, data: Data([1])), RecordedStep(offset: 1, data: Data([2])),
        ])

        do {
            try await RunEngine.sequence(recording) { _ in XCTFail("A malformed sequence delivered events") }
            XCTFail("A malformed sequence was accepted")
        } catch {
            XCTAssertFalse(error is CancellationError)
        }
    }
}
