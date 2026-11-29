import AppKit
import Carbon
import Combine

enum AppMode: String, Codable { case click, action }
enum AppPhase { case idle, armed, recording, positioning, preparing, running, paused }
enum PermissionKind { case accessibility, monitoring }

enum PlaybackStart {
    case keepFocus, focusLastApp, positionPointer

    init(mode: AppMode, delay: Double, fromMenu: Bool, externalIsActive: Bool, pointerReady: Bool) {
        if mode == .click && delay == 0 && !pointerReady {
            self = .positionPointer
        } else if mode == .action && !fromMenu && !externalIsActive {
            self = .focusLastApp
        } else {
            self = .keepFocus
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var mode: AppMode { didSet { storePreference(mode, "mode") } }
    @Published var clickOptions: ClickOptions { didSet { storePreference(clickOptions, "clickOptions") } }
    @Published var clickRun: RunOptions { didSet { storePreference(clickRun, "clickRun") } }
    @Published var actionRun: RunOptions { didSet { storePreference(actionRun, "actionRun") } }
    @Published private(set) var phase = AppPhase.idle
    @Published private(set) var status = "Choose a mode and set up your run."
    @Published var notice: String?
    @Published var permission: PermissionKind?
    @Published var draft: Recording?
    @Published private(set) var recordings: [Recording] = []
    @Published private var librarySelection: UUID?
    @Published private(set) var targetName: String?
    @Published private(set) var pauseRequested = false

    var selectedID: UUID? {
        get { librarySelection }
        set { if phase == .idle { librarySelection = newValue } }
    }

    var activeRecording: Recording? {
        selectedID.map { id in recordings.first { $0.id == id } } ?? draft
    }
    var canPause: Bool { actionPause != nil && phase != .idle }

    private let store: RecordingStore
    private let defaults: UserDefaults
    private let input = MacInput()
    private let keys = HotKeys()
    private var lastApp: NSRunningApplication?
    private var runTask: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    private var runID: UUID?
    private var actionPause: RunPauseController?
    private var timer: Timer?
    private var countdownEnd: ContinuousClock.Instant?
    private var durationEnd: ContinuousClock.Instant?
    private var waitPrefix = ""
    private var playbackPhase = AppPhase.preparing
    private var playbackStatus = "Preparing playback…"
    private var startKeyPressed = false

    init(store: RecordingStore, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.store = store
        func read<T: Decodable>(_ key: String, fallback: T) -> T {
            guard let data = defaults.data(forKey: key) else { return fallback }
            return (try? JSONDecoder().decode(T.self, from: data)) ?? fallback
        }
        mode = read("mode", fallback: AppMode.click)
        clickOptions = read("clickOptions", fallback: ClickOptions())
        clickRun = read("clickRun", fallback: RunOptions())
        actionRun = read("actionRun", fallback: RunOptions())
        keys.onKey = { [weak self] chord, down, time in self?.shortcut(chord, down: down, at: time) }
        input.onInterruption = { [weak self] reason in self?.interrupt(reason) }
        input.onActionControl = { [weak self] control in
            switch control {
            case .pause: self?.togglePause(fromMenu: true)
            case .stop: self?.stop()
            }
        }
        reloadLibrary()
        selectedID = recordings.first?.id
        track(NSWorkspace.shared.frontmostApplication)
    }

    private func storePreference<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    func track(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular, !app.isTerminated else { return }
        lastApp = app
        targetName = app.localizedName
    }

    func arm() {
        guard phase == .idle, mode == .action else { return }
        notice = nil
        guard permitted(.monitoring), usableInput() else { return }
        do {
            try keys.register(.record)
            startKeyPressed = false
            phase = .armed
            status = "Switch to the app you want to record and press ⌘R."
            startMonitoring()
        } catch { notice = error.localizedDescription }
    }

    private func shortcut(_ chord: HotKeys.Chord, down: Bool, at time: TimeInterval) {
        if chord == .startClick {
            guard phase == .positioning else { return }
            if down { startKeyPressed = true; return }
            guard startKeyPressed else { return }
            finishOperation()
            play(fromMenu: true, pointerReady: true)
            return
        }
        if chord == .stop {
            if down && (phase == .preparing || phase == .running || phase == .paused) { stop() }
            return
        }
        if phase == .armed {
            if down { startKeyPressed = true; return }
            guard startKeyPressed else { return }
            do {
                try input.startRecording()
                draft = nil
                librarySelection = nil
                phase = .recording
                status = "Recording your actions. Press ⌘R to finish."
            } catch { interrupt(error.localizedDescription) }
        } else if phase == .recording && down {
            input.stopShortcutBegan(at: time)
            stop(cutoff: time)
        }
    }

    func stop() { stop(cutoff: nil) }

    func stop(cutoff: TimeInterval?) {
        guard phase != .idle else { return }
        let previous = phase
        if previous == .recording {
            draft = input.finishRecording(cutoff: cutoff)
            librarySelection = nil
        }
        runID = nil
        runTask?.cancel()
        runTask = nil
        finishOperation()
        switch previous {
        case .armed: status = "Recording disarmed."
        case .recording: status = draft == nil ? "No actions were recorded." : "Draft ready to play or save."
        default: status = "Playback stopped."
        }
    }

    func interrupt(_ reason: String) {
        guard phase != .idle else { return }
        stop()
        notice = reason
    }

    func play() {
        NSApp.keyWindow?.makeFirstResponder(nil)
        play(fromMenu: false)
    }

    func play(fromMenu: Bool, pointerReady: Bool = false) {
        guard phase == .idle else { return }
        notice = nil
        let options = mode == .click ? clickRun : actionRun
        let clicks = clickOptions
        let sequence = mode == .action ? activeRecording : nil
        do {
            try options.validate()
            if mode == .action {
                guard let sequence else { notice = "Select or record a sequence to play."; return }
                try input.validate(sequence)
            } else { try clicks.validate() }
            guard permitted(.accessibility), usableInput() else { return }
            let front = NSWorkspace.shared.frontmostApplication
            track(front)
            let externalIsActive = front.map { $0.processIdentifier != NSRunningApplication.current.processIdentifier } ?? false
            let start = PlaybackStart(mode: mode, delay: options.startDelay, fromMenu: fromMenu,
                                      externalIsActive: externalIsActive, pointerReady: pointerReady)
            if start == .positionPointer {
                try keys.register(.startClick)
                phase = .positioning
                startKeyPressed = false
                status = "Move the pointer to your target, then press ⌘Return to start."
                startMonitoring()
                return
            }
            let target = start == .focusLastApp ? lastApp : nil
            if start == .focusLastApp && target?.isTerminated != false {
                notice = "Bring the app you want to use to the front, then choose Start from the RepeatDesk menu bar."
                return
            }
            try keys.register(.stop)
            let pause: RunPauseController?
            if sequence != nil {
                try input.startActionControls()
                pause = RunPauseController()
            } else {
                pause = nil
            }
            let id = UUID()
            runID = id
            actionPause = pause
            pause?.onChange = { [weak self] state in
                guard let self, self.runID == id else { return }
                self.pauseRequested = state == .pending
                self.phase = state == .paused ? .paused : self.playbackPhase
                self.refreshPlaybackStatus()
            }
            playbackPhase = .preparing
            playbackStatus = "Preparing playback…"
            phase = .preparing
            status = playbackStatus
            startMonitoring()
            runTask = Task { [weak self] in
                guard let self else { return }
                do {
                    if let target { try await focus(target) }
                    try Task.checkCancellation()
                    try await RunEngine.run(options: options, pause: pause, progress: { [self] progress in
                        self.updateProgress(progress, options: options)
                    }, repetition: { [self] in
                        defer { if self.runID == id { self.input.releaseHeld() } }
                        if let sequence {
                            try await RunEngine.sequence(sequence, event: self.input.post)
                        } else {
                            try await RunEngine.clicks(clicks, click: { try self.input.click(clicks.button) })
                        }
                    })
                    guard runID == id else { return }
                    finishOperation()
                    status = "Run complete."
                } catch {
                    guard runID == id else { return }
                    interrupt(error.localizedDescription)
                }
            }
        } catch {
            keys.clear()
            notice = error.localizedDescription
        }
    }

    func togglePause(fromMenu: Bool = false) {
        guard canPause, let pause = actionPause else { return }
        notice = nil
        if fromMenu || pause.state != .paused {
            resumeTask?.cancel()
            resumeTask = nil
            pause.toggle()
            return
        }
        guard resumeTask == nil else { return }
        let front = NSWorkspace.shared.frontmostApplication
        track(front)
        if front.map({ $0.processIdentifier != NSRunningApplication.current.processIdentifier }) == true {
            pause.toggle()
            return
        }
        let failure = "Couldn’t switch to the target app. Bring it to the front and choose Resume from the RepeatDesk menu bar."
        guard let target = lastApp, !target.isTerminated else {
            notice = failure
            return
        }
        resumeTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await focus(target)
                try Task.checkCancellation()
                guard actionPause === pause else { return }
                resumeTask = nil
                pause.toggle()
            } catch {
                guard !Task.isCancelled, actionPause === pause else { return }
                resumeTask = nil
                notice = failure
            }
        }
    }

    private func focus(_ target: NSRunningApplication) async throws {
        NSApp.yieldActivation(to: target)
        guard target.activate(from: .current, options: []) else { throw FocusError() }
        for _ in 0..<50 {
            try Task.checkCancellation()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        throw FocusError()
    }

    private var playbackNow: ContinuousClock.Instant { actionPause?.now ?? ContinuousClock().now }

    private func updateProgress(_ progress: RunProgress, options: RunOptions) {
        countdownEnd = nil
        switch progress {
        case .countdown:
            playbackPhase = .preparing
            waitPrefix = "Starting in"
            countdownEnd = playbackNow.advanced(by: .seconds(options.startDelay))
        case .interval(let completed):
            playbackPhase = .running
            let next = playbackNow.advanced(by: .seconds(options.interval))
            waitPrefix = "Set \(completed) complete. Next set in"
            countdownEnd = next
            if let durationEnd, durationEnd <= next {
                waitPrefix = "Set \(completed) complete. Run ends in"
                countdownEnd = durationEnd
            }
        case .repetition(let number):
            playbackPhase = .running
            if number == 1 && options.limit == .duration {
                durationEnd = playbackNow.advanced(by: .seconds(options.duration))
            }
            playbackStatus = options.limit == .count ? "Repetition \(number) of \(options.repetitions)" : "Repetition \(number)"
        }
        if phase != .paused { phase = playbackPhase }
        refreshPlaybackStatus()
    }

    private func refreshPlaybackStatus() {
        var label = playbackStatus
        if let countdownEnd {
            let left = max(.zero, playbackNow.duration(to: countdownEnd)).components
            let seconds = Double(left.seconds) + Double(left.attoseconds) / 1e18
            label = "\(waitPrefix) \(seconds.formatted(.number.precision(.fractionLength(1)))) s"
        }
        if phase == .paused {
            label = "Paused · \(label)"
        } else if pauseRequested {
            label = "\(label) · Pausing after this repetition"
        }
        if status != label { status = label }
    }

    private func startMonitoring() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkActiveOperation() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func checkActiveOperation() {
        guard phase != .idle else { return }
        if IsSecureEventInputEnabled() {
            interrupt("Secure input is active. Start again after leaving the protected field.")
            return
        }
        let required: PermissionKind = phase == .armed || phase == .recording ? .monitoring : .accessibility
        if !hasPermission(required) {
            interrupt("macOS input access changed. Restore access in System Settings to continue.")
            permission = required
        } else if actionPause != nil && !input.actionControlsEnabled {
            interrupt("macOS interrupted the playback shortcuts. Start playback again when you’re ready.")
        } else if countdownEnd != nil {
            refreshPlaybackStatus()
        }
    }

    private func finishOperation() {
        keys.clear()
        input.stopActionControls()
        timer?.invalidate()
        timer = nil
        countdownEnd = nil
        durationEnd = nil
        input.releaseHeld()
        runID = nil
        runTask = nil
        resumeTask?.cancel()
        resumeTask = nil
        actionPause = nil
        pauseRequested = false
        phase = .idle
    }

    private func usableInput() -> Bool {
        guard !IsSecureEventInputEnabled() else {
            notice = "Secure input is active. Leave the protected field and try again."
            return false
        }
        return true
    }

    private func hasPermission(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .monitoring: return CGPreflightListenEventAccess()
        case .accessibility: return CGPreflightPostEventAccess()
        }
    }

    private func permitted(_ kind: PermissionKind) -> Bool {
        if hasPermission(kind) { permission = nil; return true }
        permission = kind
        switch kind {
        case .monitoring: _ = CGRequestListenEventAccess()
        case .accessibility: _ = CGRequestPostEventAccess()
        }
        refreshPermissions()
        return permission == nil
    }

    func refreshPermissions() {
        if let permission, hasPermission(permission) { self.permission = nil }
    }

    func openPermissionSettings() {
        guard let permission else { return }
        let pane = permission == .monitoring ? "Privacy_ListenEvent" : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func reloadLibrary() {
        do {
            let result = try store.load()
            recordings = result.recordings
            if result.unreadable > 0 { notice = "Some saved recordings could not be read. Their files are still on disk." }
        } catch { notice = error.localizedDescription }
    }

    func saveDraft(name: String) {
        guard phase == .idle, let draft, save(draft, name: name) else { return }
        selectedID = draft.id
        self.draft = nil
        status = "Recording saved on this Mac."
    }

    func renameSelected(name: String) {
        guard let selectedID else { return }
        renameRecording(id: selectedID, name: name)
    }

    func renameRecording(id: UUID, name: String) {
        guard phase == .idle, let item = recordings.first(where: { $0.id == id }) else { return }
        _ = save(item, name: name)
    }

    private func save(_ item: Recording, name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { notice = "Enter a name for this recording."; return false }
        var item = item
        item.name = name
        do {
            try store.save(item)
            reloadLibrary()
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    func deleteSelected() {
        guard let selectedID else { return }
        deleteRecording(id: selectedID)
    }

    func deleteRecording(id: UUID) {
        guard phase == .idle, recordings.contains(where: { $0.id == id }) else { return }
        do {
            try store.delete(id)
            reloadLibrary()
            if selectedID == id { selectedID = draft == nil ? recordings.first?.id : nil }
        } catch { notice = error.localizedDescription }
    }

    func discardDraft() {
        guard phase == .idle else { return }
        draft = nil
        selectedID = recordings.first?.id
        status = "Draft discarded."
    }
}

private struct FocusError: LocalizedError {
    var errorDescription: String? { "Couldn’t switch to the target app. Bring it to the front and start playback from the RepeatDesk menu bar." }
}
