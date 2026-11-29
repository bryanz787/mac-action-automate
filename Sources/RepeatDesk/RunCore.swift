import Foundation

enum MouseChoice: String, Codable, CaseIterable {
    case left, right
}

enum LimitChoice: String, Codable, CaseIterable {
    case count, duration
}

struct RunOptions: Codable, Equatable {
    var limit: LimitChoice = .count
    var repetitions = 1
    var duration = 10.0
    var startDelay = 3.0
    var interval = 1.0

    func validate() throws {
        try validateTime(startDelay, label: "Start delay")
        try validateTime(interval, label: "Repeat interval")
        switch limit {
        case .count:
            guard repetitions > 0 else {
                throw RunInputError.message("Enter at least one repetition.")
            }
        case .duration:
            try validateTime(duration, label: "Run duration", allowZero: false)
        }
    }
}

struct ClickOptions: Codable, Equatable {
    var button: MouseChoice = .left
    var clicks = 1
    var spacing = 0.2

    func validate() throws {
        guard clicks > 0 else {
            throw RunInputError.message("Enter at least one click per repetition.")
        }
        try validateTime(spacing, label: "Click spacing")
    }
}

struct RecordedStep: Codable {
    var offset: Double
    var data: Data
}

struct Recording: Codable, Identifiable {
    var id: UUID
    var name: String
    var duration: Double
    var events: [RecordedStep]

    fileprivate func validateTiming() throws {
        try validateTime(duration, label: "Recording duration")
        var previousOffset = 0.0
        for event in events {
            guard (previousOffset...duration).contains(event.offset) else {
                throw RunInputError.message("The recording contains an invalid event time.")
            }
            previousOffset = event.offset
        }
    }
}

struct RecordingStore {
    let directory: URL

    func load() throws -> (recordings: [Recording], unreadable: Int) {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            )
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ([], 0)
        }

        let decoder = JSONDecoder()
        var recordings: [Recording] = []
        var unreadable = 0
        for file in files where file.pathExtension == "json" {
            do {
                let recording = try decoder.decode(Recording.self, from: Data(contentsOf: file))
                guard file.lastPathComponent == url(for: recording.id).lastPathComponent else {
                    unreadable += 1
                    continue
                }
                try recording.validateTiming()
                recordings.append(recording)
            } catch {
                unreadable += 1
            }
        }

        recordings.sort { left, right in
            let order = left.name.localizedStandardCompare(right.name)
            if order == .orderedSame { return left.id.uuidString < right.id.uuidString }
            return order == .orderedAscending
        }
        return (recordings, unreadable)
    }

    func save(_ recording: Recording) throws {
        try recording.validateTiming()
        let data = try JSONEncoder().encode(recording)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: recording.id), options: .atomic)
    }

    func delete(_ id: UUID) throws {
        do {
            try FileManager.default.removeItem(at: url(for: id))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
    }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: false).appendingPathExtension("json")
    }
}

enum RunProgress {
    case countdown
    case repetition(Int)
    case interval(Int)
}

@MainActor
final class RunPauseController {
    enum State: Equatable { case active, paused }

    private let clock = ContinuousClock()
    private let releaseHeldInput: () -> Void
    private var pausedAt: ContinuousClock.Instant?
    private var pausedDuration: Duration = .zero
    private var activeAttempt: Task<Void, Error>?
    private var sleeper: Task<Void, Error>?
    private var resumption: CheckedContinuation<Void, Never>?
    fileprivate(set) var durationDeadline: ContinuousClock.Instant?

    var onChange: ((State) -> Void)?
    private(set) var state = State.active {
        didSet { if oldValue != state { onChange?(state) } }
    }

    init(releaseHeldInput: @escaping () -> Void = {}) {
        self.releaseHeldInput = releaseHeldInput
    }

    var now: ContinuousClock.Instant {
        (pausedAt ?? clock.now).advanced(by: .zero - pausedDuration)
    }

    func toggle() {
        switch state {
        case .active:
            let instant = now
            guard activeAttempt != nil || durationDeadline.map({ instant < $0 }) != false else { return }
            pausedAt = instant.advanced(by: pausedDuration)
            activeAttempt?.cancel()
            sleeper?.cancel()
            releaseHeldInput()
            state = .paused
        case .paused:
            if let pausedAt {
                pausedDuration += pausedAt.duration(to: clock.now)
            }
            pausedAt = nil
            state = .active
            wakeWaiter()
        }
    }

    fileprivate func replayAttempt(
        _ repetition: @escaping @MainActor () async throws -> Void,
        starting: () -> Void
    ) async throws -> Bool {
        guard state == .active else { return false }
        let attempt = Task { [self] in
            defer { activeAttempt = nil }
            try Task.checkCancellation()
            try await repetition()
        }
        activeAttempt = attempt
        starting()
        let result = await withTaskCancellationHandler {
            await attempt.result
        } onCancel: {
            attempt.cancel()
        }

        try Task.checkCancellation()
        // The attempt stays cancelled even if playback already resumed.
        if attempt.isCancelled {
            if case .failure(let error) = result, !(error is CancellationError) { throw error }
            return false
        }
        try result.get()
        return true
    }

    fileprivate func wait(until end: ContinuousClock.Instant) async throws {
        try await withTaskCancellationHandler {
            while true {
                try Task.checkCancellation()
                if state == .paused {
                    await withCheckedContinuation { resumption = $0 }
                } else if end > now {
                    let wallDeadline = end.advanced(by: pausedDuration)
                    let sleep = Task { [clock] in
                        try await clock.sleep(until: wallDeadline, tolerance: .zero)
                    }
                    sleeper = sleep
                    _ = await sleep.result
                    sleeper = nil
                } else {
                    // Zero intervals still give a queued pause or stop a chance to run.
                    await Task.yield()
                    try Task.checkCancellation()
                    if state != .paused { return }
                }
            }
        } onCancel: {
            Task { @MainActor in self.wakeWaiter() }
        }
    }

    fileprivate func finish() {
        pausedAt = nil
        pausedDuration = .zero
        durationDeadline = nil
        state = .active
    }

    private func wakeWaiter() {
        sleeper?.cancel()
        let continuation = resumption
        resumption = nil
        continuation?.resume()
    }
}

@MainActor
enum RunEngine {
    static func run(
        options: RunOptions,
        pause: RunPauseController? = nil,
        progress: (RunProgress) -> Void,
        repetition: @escaping @MainActor () async throws -> Void
    ) async throws {
        defer { pause?.finish() }
        try options.validate()
        try Task.checkCancellation()

        let clock = ContinuousClock()
        @MainActor
        func now() -> ContinuousClock.Instant { pause?.now ?? clock.now }
        @MainActor
        func waitForPlayback(until end: ContinuousClock.Instant) async throws {
            if let pause {
                try await pause.wait(until: end)
            } else {
                try await wait(until: end, clock: clock)
            }
        }
        if options.startDelay > 0 {
            let start = now().advanced(by: .seconds(options.startDelay))
            progress(.countdown)
            try await waitForPlayback(until: start)
        }

        let deadline = options.limit == .duration
            ? now().advanced(by: .seconds(options.duration))
            : nil
        pause?.durationDeadline = deadline
        var completed = 0
        while true {
            try Task.checkCancellation()
            if let pause, pause.state == .paused {
                try await pause.wait(until: pause.now)
            }
            if let deadline, now() >= deadline { return }

            let repetitionProgress = RunProgress.repetition(completed + 1)
            if let pause {
                guard try await pause.replayAttempt(repetition, starting: { progress(repetitionProgress) }) else {
                    continue
                }
            } else {
                progress(repetitionProgress)
                try Task.checkCancellation()
                try await repetition()
            }
            completed += 1

            try Task.checkCancellation()
            let finishedAt = now()
            if let deadline {
                if finishedAt >= deadline { return }
            } else if completed == options.repetitions {
                return
            }

            if options.interval > 0 || pause != nil {
                progress(.interval(completed))
            }
            let intervalEnd = finishedAt.advanced(by: .seconds(options.interval))
            let waitEnd = deadline.map { min($0, intervalEnd) } ?? intervalEnd
            try await waitForPlayback(until: waitEnd)
        }
    }

    static func clicks(_ options: ClickOptions, click: () throws -> Void) async throws {
        try options.validate()
        let clock = ContinuousClock()
        let spacing = Duration.seconds(options.spacing)

        for index in 0..<options.clicks {
            try Task.checkCancellation()
            let startedAt = clock.now
            try click()
            if index < options.clicks - 1 {
                try await wait(until: startedAt.advanced(by: spacing), clock: clock)
            }
        }
    }

    static func sequence(_ recording: Recording, event: (RecordedStep) throws -> Void) async throws {
        try Task.checkCancellation()
        try recording.validateTiming()
        let clock = ContinuousClock()
        let start = clock.now

        for step in recording.events {
            try await wait(until: start.advanced(by: .seconds(step.offset)), clock: clock)
            try event(step)
        }
        try await wait(until: start.advanced(by: .seconds(recording.duration)), clock: clock)
    }

    private static func wait(until instant: ContinuousClock.Instant, clock: ContinuousClock) async throws {
        try Task.checkCancellation()
        if instant > clock.now {
            try await clock.sleep(until: instant, tolerance: .zero)
        } else {
            // A burst of events or zero-length intervals must still let Stop run.
            await Task.yield()
        }
        try Task.checkCancellation()
    }
}

private enum RunInputError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

private func validateTime(_ seconds: Double, label: String, allowZero: Bool = true) throws {
    // Keep waits well within the monotonic clock's nanosecond range.
    let maximumDuration = Double(Int32.max)
    guard (0...maximumDuration).contains(seconds), allowZero || seconds > 0 else {
        let minimum = allowZero ? "zero or more" : "more than zero"
        throw RunInputError.message("\(label) must be \(minimum) and within the supported time range.")
    }
}
