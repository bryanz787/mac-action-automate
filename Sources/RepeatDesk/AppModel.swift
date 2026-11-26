import AppKit
import Carbon
import Combine

enum AppMode: String, Codable { case click, action }
enum AppPhase { case idle, armed, recording, positioning, preparing, running }
enum PermissionKind {
    case accessibility, monitoring

    func isGranted() -> Bool {
        switch self {
        case .accessibility: return CGPreflightPostEventAccess()
        case .monitoring: return CGPreflightListenEventAccess()
        }
    }

    func request() -> Bool {
        switch self {
        case .accessibility: return CGRequestPostEventAccess()
        case .monitoring: return CGRequestListenEventAccess()
        }
    }
}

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
    @Published private(set) var needsPermissionRecovery = false
    @Published var draft: Recording?
    @Published private(set) var recordings: [Recording] = []
    @Published var selectedID: UUID?
    @Published private(set) var targetName: String?
    var activeRecording: Recording? {
        selectedID.map { id in recordings.first { $0.id == id } } ?? draft
    }

    private let store: RecordingStore
    private let defaults: UserDefaults
    private let checkAccess: (PermissionKind) -> Bool
    private let requestAccess: (PermissionKind) -> Bool
    private let input = MacInput()
    private let keys = HotKeys()
    private var lastApp: NSRunningApplication?
    private var runTask: Task<Void, Never>?
    private var runID: UUID?
    private var timer: Timer?
    private var countdownEnd: TimeInterval?
    private var durationEnd: TimeInterval?
    private var waitPrefix = ""
    private var startKeyPressed = false

    init(store: RecordingStore, defaults: UserDefaults = .standard,
         checkAccess: @escaping (PermissionKind) -> Bool = { $0.isGranted() },
         requestAccess: @escaping (PermissionKind) -> Bool = { $0.request() }) {
        self.defaults = defaults
        self.store = store
        self.checkAccess = checkAccess
        self.requestAccess = requestAccess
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
            if down && (phase == .preparing || phase == .running) { stop() }
            return
        }
        if phase == .armed {
            if down { startKeyPressed = true; return }
            guard startKeyPressed else { return }
            do {
                try input.startRecording()
                draft = nil
                selectedID = nil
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
            selectedID = nil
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
            let id = UUID()
            runID = id
            phase = .preparing
            status = "Preparing playback…"
            startMonitoring()
            runTask = Task { [weak self] in
                guard let self else { return }
                do {
                    if let target { try await focus(target) }
                    try Task.checkCancellation()
                    try await RunEngine.run(options: options, progress: { [self] progress in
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
        } catch { notice = error.localizedDescription }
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

    private func updateProgress(_ progress: RunProgress, options: RunOptions) {
        countdownEnd = nil
        switch progress {
        case .countdown:
            phase = .preparing
            waitPrefix = "Starting in"
            countdownEnd = ProcessInfo.processInfo.systemUptime + options.startDelay
        case .interval(let completed):
            phase = .running
            let next = ProcessInfo.processInfo.systemUptime + options.interval
            waitPrefix = "Set \(completed) complete. Next set in"
            countdownEnd = next
            if let durationEnd, durationEnd <= next {
                waitPrefix = "Set \(completed) complete. Run ends in"
                countdownEnd = durationEnd
            }
        case .repetition(let number):
            phase = .running
            if number == 1 && options.limit == .duration {
                durationEnd = ProcessInfo.processInfo.systemUptime + options.duration
            }
            status = options.limit == .count ? "Repetition \(number) of \(options.repetitions)" : "Repetition \(number)"
        }
        refreshCountdown()
    }

    private func refreshCountdown() {
        guard let countdownEnd else { return }
        let left = max(0, countdownEnd - ProcessInfo.processInfo.systemUptime)
        let label = "\(waitPrefix) \(left.formatted(.number.precision(.fractionLength(1)))) s"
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
        if !checkAccess(required) {
            interrupt("macOS input access changed. Restore access in System Settings to continue.")
            permission = required
            needsPermissionRecovery = true
        } else { refreshCountdown() }
    }

    private func finishOperation() {
        keys.clear()
        timer?.invalidate()
        timer = nil
        countdownEnd = nil
        durationEnd = nil
        input.releaseHeld()
        runID = nil
        runTask = nil
        phase = .idle
    }

    private func usableInput() -> Bool {
        guard !IsSecureEventInputEnabled() else {
            notice = "Secure input is active. Leave the protected field and try again."
            return false
        }
        return true
    }

    func permitted(_ kind: PermissionKind) -> Bool {
        let repeated = permission == kind
        var granted = checkAccess(kind)
        var accepted = false
        if !granted {
            accepted = requestAccess(kind)
            // A macOS approval can take effect on the next launch. Start and the
            // active-run monitor must agree that this process can send events.
            granted = checkAccess(kind)
        }
        permission = granted ? nil : kind
        needsPermissionRecovery = !granted && (repeated || accepted)
        return granted
    }

    func retryPermission() {
        guard let permission else { return }
        if permitted(permission) {
            notice = nil
            status = permission == .monitoring ? "Input access confirmed. Arm recording when ready." : "Click access confirmed. You can start playback."
        }
    }

    func refreshPermissions() {
        if let permission, checkAccess(permission) {
            self.permission = nil
            needsPermissionRecovery = false
        }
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
        self.draft = nil
        status = "Recording saved on this Mac."
    }

    func renameSelected(name: String) {
        guard phase == .idle, selectedID != nil, let item = activeRecording else { return }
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
            selectedID = item.id
            return true
        } catch { notice = error.localizedDescription; return false }
    }

    func deleteSelected() {
        guard phase == .idle, let selectedID else { return }
        do {
            try store.delete(selectedID)
            reloadLibrary()
            self.selectedID = draft == nil ? recordings.first?.id : nil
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
