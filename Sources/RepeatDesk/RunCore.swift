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
enum RunEngine {
    static func run(
        options: RunOptions,
        progress: (RunProgress) -> Void,
        repetition: () async throws -> Void
    ) async throws {
        try options.validate()
        try Task.checkCancellation()

        let clock = ContinuousClock()
        if options.startDelay > 0 {
            let start = clock.now.advanced(by: .seconds(options.startDelay))
            progress(.countdown)
            try await wait(until: start, clock: clock)
        }

        let deadline = options.limit == .duration
            ? clock.now.advanced(by: .seconds(options.duration))
            : nil
        var completed = 0
        while true {
            try Task.checkCancellation()
            if let deadline, clock.now >= deadline { return }

            progress(.repetition(completed + 1))
            try Task.checkCancellation()
            try await repetition()
            completed += 1

            try Task.checkCancellation()
            let finishedAt = clock.now
            if let deadline {
                if finishedAt >= deadline { return }
            } else if completed == options.repetitions {
                return
            }

            if options.interval > 0 {
                progress(.interval(completed))
            }
            let intervalEnd = finishedAt.advanced(by: .seconds(options.interval))
            let waitEnd = deadline.map { min($0, intervalEnd) } ?? intervalEnd
            try await wait(until: waitEnd, clock: clock)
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
