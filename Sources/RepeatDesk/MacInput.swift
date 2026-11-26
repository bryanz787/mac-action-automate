import Carbon
import CoreGraphics
import Foundation

private let generatedTag: Int64 = 0x5250_5444_4553_4B

private let pointerTypes: [CGEventType] = [.mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                                          .rightMouseDown, .rightMouseUp, .rightMouseDragged, .scrollWheel]
private let supportedTypes = pointerTypes + [.keyDown, .keyUp, .flagsChanged]

private struct InputFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private extension CGEvent {
    var keyCode: Int64 { getIntegerValueField(.keyboardEventKeycode) }
    var isCommandChange: Bool { type == .flagsChanged && (keyCode == 54 || keyCode == 55) }
    var isRecordChord: Bool {
        let shortcutModifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate, .maskSecondaryFn]
        return type == .keyDown && keyCode == 15 && flags.intersection(shortcutModifiers) == .maskCommand
    }
}

// Quartz reports both an aggregate flag and device-specific left/right bits.
private struct Modifier {
    let aggregate: CGEventFlags
    let side: CGEventFlags
    let sides: CGEventFlags

    init?(_ key: Int64) {
        let bits: (CGEventFlags, UInt64, UInt64)
        switch key {
        case 54: bits = (.maskCommand, 0x10, 0x18)
        case 55: bits = (.maskCommand, 0x08, 0x18)
        case 56: bits = (.maskShift, 0x02, 0x06)
        case 60: bits = (.maskShift, 0x04, 0x06)
        case 58: bits = (.maskAlternate, 0x20, 0x60)
        case 61: bits = (.maskAlternate, 0x40, 0x60)
        case 59: bits = (.maskControl, 0x01, 0x2001)
        case 62: bits = (.maskControl, 0x2000, 0x2001)
        case 57: bits = (.maskAlphaShift, 0, 0)
        case 63: bits = (.maskSecondaryFn, 0, 0)
        default: return nil
        }
        (aggregate, side, sides) = (bits.0, CGEventFlags(rawValue: bits.1), CGEventFlags(rawValue: bits.2))
    }

    func isDown(_ flags: CGEventFlags, alreadyHeld: Bool = false) -> Bool {
        guard flags.contains(aggregate) else { return false }
        if !flags.intersection(sides).isEmpty { return flags.contains(side) }
        return !alreadyHeld
    }

    func release(from flags: CGEventFlags, otherSideHeld: Bool) -> CGEventFlags {
        var flags = flags.subtracting(side)
        if !otherSideHeld { flags.subtract(aggregate.union(sides)) }
        return flags
    }
}

// Owns events only between the explicit start and finish boundaries.
final class EventCapture {
    private let start: TimeInterval
    private var captured = [CGEvent]()
    private var awaitingStartKeyRelease = true

    init(start: TimeInterval) { self.start = start }

    func append(_ event: CGEvent) {
        guard supportedTypes.contains(event.type), event.getIntegerValueField(.eventSourceUserData) != generatedTag,
              Double(event.timestamp) / 1e9 >= start else { return }
        if awaitingStartKeyRelease, (event.type == .keyUp || event.type == .keyDown), event.keyCode == 15 {
            awaitingStartKeyRelease = false
            if event.type == .keyUp { return }
        }
        if let copy = event.copy() { captured.append(copy) }
    }

    func finish(at end: TimeInterval, shortcut: Bool) -> Recording? {
        let duration = max(0, end - start)
        let events = captured.filter { Double($0.timestamp) / 1e9 < end }
            .prefix { !shortcut || !$0.isRecordChord }

        // A Command press that was used for an actual action belongs to that action,
        // even if the same held key later participates in the stop shortcut.
        var unused = [Int64: Int]()
        var heldCommands = Set<Int64>()
        for (index, event) in events.enumerated() {
            if event.isCommandChange, let modifier = Modifier(event.keyCode) {
                if modifier.isDown(event.flags, alreadyHeld: heldCommands.contains(event.keyCode)) {
                    heldCommands.insert(event.keyCode)
                    unused[event.keyCode] = index
                } else {
                    heldCommands.remove(event.keyCode)
                    unused[event.keyCode] = nil
                }
            } else if event.type != .mouseMoved {
                unused.removeAll()
            }
        }
        let omitted = shortcut ? Set(unused.values) : []
        heldCommands.removeAll()
        var steps = [RecordedStep]()
        var lastFlags: CGEventFlags = []
        func add(_ event: CGEvent, at offset: Double) {
            if let data = event.data {
                steps.append(RecordedStep(offset: max(offset, steps.last?.offset ?? 0), data: data as Data))
                lastFlags = event.flags
            }
        }

        for (index, event) in events.enumerated() where !omitted.contains(index) {
            let offset = max(0, Double(event.timestamp) / 1e9 - start)
            if event.isCommandChange, let modifier = Modifier(event.keyCode) {
                if modifier.isDown(event.flags, alreadyHeld: heldCommands.contains(event.keyCode)) {
                    heldCommands.insert(event.keyCode)
                } else if heldCommands.remove(event.keyCode) == nil {
                    continue // Orphaned release from the start shortcut.
                }
            } else if event.flags.contains(.maskCommand), heldCommands.isEmpty {
                if event.type == .mouseMoved {
                    event.flags.subtract(CGEventFlags.maskCommand.union(CGEventFlags(rawValue: 0x18)))
                } else {
                    // The user kept Command held from the start chord for a real shortcut.
                    let code: CGKeyCode = event.flags.rawValue & 0x10 != 0 ? 54 : 55
                    if let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true) {
                        down.type = .flagsChanged
                        down.flags = event.flags
                        heldCommands.insert(Int64(code))
                        add(down, at: offset)
                    }
                }
            }
            add(event, at: offset)
        }
        if shortcut {
            for code in heldCommands.sorted() {
                guard let modifier = Modifier(code),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false) else { continue }
                heldCommands.remove(code)
                up.type = .flagsChanged
                up.flags = modifier.release(from: lastFlags, otherSideHeld: !heldCommands.isEmpty)
                add(up, at: duration)
            }
        }
        guard !steps.isEmpty else { return nil }
        return Recording(id: UUID(), name: "Untitled recording", duration: duration, events: steps)
    }
}

final class MacInput {
    var onInterruption: ((String) -> Void)?
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var capture: EventCapture?
    private var shortcutTime: TimeInterval?
    private let source = CGEventSource(stateID: .privateState)
    private let emit: (CGEvent) -> Void
    private let pointer: () -> CGPoint?
    private let displayBounds: () -> [CGRect]
    private let secureInput: () -> Bool

    private enum Held: Equatable {
        case key(Int64), modifier(Int64), button(CGMouseButton)
    }
    private var held = [Held]()
    private var latestFlags: CGEventFlags = []
    private var latestPointer = CGPoint.zero

    init(emit: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
         pointer: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
         displayBounds: @escaping () -> [CGRect] = MacInput.connectedBounds,
         secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() }) {
        self.emit = emit
        self.pointer = pointer
        self.displayBounds = displayBounds
        self.secureInput = secureInput
        source?.localEventsSuppressionInterval = 0
    }

    private static func connectedBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map(CGDisplayBounds)
    }

    private func checkSecureInput() throws {
        if secureInput() { throw InputFailure("Secure Keyboard Entry is active. Resume after leaving the protected field.") }
    }

    func startRecording() throws {
        guard capture == nil else { throw InputFailure("A recording is already active.") }
        try checkSecureInput()
        let mask = supportedTypes.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                Unmanaged<MacInput>.fromOpaque(context).takeUnretainedValue().receive(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            throw InputFailure("macOS could not start recording. Check Input Monitoring in Privacy & Security.")
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            throw InputFailure("macOS could not connect the recording session.")
        }
        self.tap = tap
        runLoopSource = source
        shortcutTime = nil
        capture = EventCapture(start: ProcessInfo.processInfo.systemUptime)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func receive(_ type: CGEventType, _ event: CGEvent) {
        guard capture != nil, tap != nil else { return }
        let reason: String
        if secureInput() {
            reason = "Secure Keyboard Entry interrupted recording. You can keep the part already recorded."
        } else if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reason = "macOS interrupted input capture. You can keep the part already recorded."
        } else {
            capture?.append(event)
            return
        }
        detachTap()
        onInterruption?(reason)
    }

    func stopShortcutBegan(at time: TimeInterval) { shortcutTime = time }

    func finishRecording(cutoff: TimeInterval? = nil) -> Recording? {
        detachTap()
        let result = capture?.finish(at: cutoff ?? shortcutTime ?? ProcessInfo.processInfo.systemUptime, shortcut: shortcutTime != nil)
        capture = nil
        shortcutTime = nil
        return result
    }

    private func detachTap() {
        if let tap { CFMachPortInvalidate(tap) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        runLoopSource = nil
        tap = nil
    }

    deinit { detachTap() }

    private func decoded(_ step: RecordedStep) throws -> CGEvent {
        guard let event = CGEvent(withDataAllocator: nil, data: step.data as CFData), supportedTypes.contains(event.type) else {
            throw InputFailure("The recording contains an unreadable or unsupported input event.")
        }
        if !pointerTypes.contains(event.type), !(0...Int64(UInt16.max)).contains(event.keyCode) {
            throw InputFailure("The recording contains an invalid key code.")
        }
        return event
    }

    func validate(_ recording: Recording) throws {
        let bounds = displayBounds()
        var previous: Double = 0
        guard recording.duration.isFinite, recording.duration >= 0 else { throw InputFailure("The recording duration is invalid.") }
        for step in recording.events {
            guard step.offset.isFinite, step.offset >= previous, step.offset <= recording.duration else {
                throw InputFailure("The recording contains invalid timing.")
            }
            previous = step.offset
            let event = try decoded(step)
            if pointerTypes.contains(event.type) && !bounds.contains(where: { $0.contains(event.location) }) {
                throw InputFailure("“\(recording.name)” includes a position outside the connected displays. Reconnect or rearrange the displays before playing it.")
            }
        }
    }

    func post(_ step: RecordedStep) throws {
        try checkSecureInput()
        let event = try decoded(step)
        if pointerTypes.contains(event.type) {
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 0)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 0)
        }
        track(event)
        send(event)
    }

    private func send(_ event: CGEvent) {
        event.setSource(source)
        event.setIntegerValueField(.eventSourceUserData, value: generatedTag)
        event.timestamp = DispatchTime.now().uptimeNanoseconds
        emit(event)
    }

    private func track(_ event: CGEvent) {
        latestFlags = event.flags
        if pointerTypes.contains(event.type) { latestPointer = event.location }
        let item: Held
        let down: Bool
        switch event.type {
        case .keyDown, .keyUp:
            item = .key(event.keyCode)
            down = event.type == .keyDown
        case .flagsChanged:
            guard let modifier = Modifier(event.keyCode) else { return }
            item = .modifier(event.keyCode)
            down = modifier.isDown(event.flags, alreadyHeld: held.contains(item))
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
            item = .button(event.type == .leftMouseDown || event.type == .leftMouseUp ? .left : .right)
            down = event.type == .leftMouseDown || event.type == .rightMouseDown
        default: return
        }
        if down {
            if !held.contains(item) { held.append(item) }
        } else {
            held.removeAll { $0 == item }
        }
    }

    func click(_ button: MouseChoice) throws {
        try checkSecureInput()
        let left = button == .left
        let target: CGMouseButton = left ? .left : .right
        guard let location = pointer(),
              let down = CGEvent(mouseEventSource: source, mouseType: left ? .leftMouseDown : .rightMouseDown, mouseCursorPosition: location, mouseButton: target),
              let up = CGEvent(mouseEventSource: source, mouseType: left ? .leftMouseUp : .rightMouseUp, mouseCursorPosition: location, mouseButton: target) else {
            throw InputFailure("macOS could not create a click at the pointer.")
        }
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        send(down)
        send(up)
    }

    func releaseHeld() {
        while let item = held.popLast() {
            let event: CGEvent?
            switch item {
            case .button(let button):
                event = CGEvent(mouseEventSource: source, mouseType: button == .left ? .leftMouseUp : .rightMouseUp,
                                mouseCursorPosition: pointer() ?? latestPointer, mouseButton: button)
            case .key(let code):
                event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
            case .modifier(let code):
                guard let modifier = Modifier(code) else { continue }
                let otherSideHeld = held.contains {
                    guard case .modifier(let other) = $0 else { return false }
                    return Modifier(other)?.aggregate == modifier.aggregate
                }
                latestFlags = modifier.release(from: latestFlags, otherSideHeld: otherSideHeld)
                event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: false)
                event?.type = .flagsChanged
            }
            if let event {
                event.flags = latestFlags
                send(event)
            }
        }
        latestFlags = []
    }
}
