import Carbon
import Foundation

/// Only the currently relevant chord is registered with the window server.
final class HotKeys {
    enum Chord: UInt32 { case record = 1, stop, startClick }

    enum ActionControl: Equatable {
        case pause, stop

        init?(keyCode: Int64) {
            switch Int(keyCode) {
            case kVK_ANSI_P: self = .pause
            case kVK_ANSI_S: self = .stop
            default: return nil
            }
        }
    }

    var onKey: ((Chord, Bool, TimeInterval) -> Void)?
    private var handler: EventHandlerRef?
    private var registration: EventHotKeyRef?
    private static let signature: OSType = 0x5250444B

    func register(_ chord: Chord) throws {
        clear()
        if handler == nil {
            var kinds = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
                EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
            }
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                        EventParamType(typeEventHotKeyID), nil,
                                        MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                      id.signature == HotKeys.signature, let key = Chord(rawValue: id.id)
                else { return OSStatus(eventNotHandledErr) }
                let owner = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
                owner.onKey?(key, GetEventKind(event) == kEventHotKeyPressed, GetEventTime(event))
                return noErr
            }, kinds.count, &kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else { throw HotKeyError(chord: chord) }
        }
        let key: Int
        let modifiers: Int
        switch chord {
        case .record: (key, modifiers) = (kVK_ANSI_R, cmdKey)
        case .stop: (key, modifiers) = (kVK_ANSI_Period, controlKey | optionKey)
        case .startClick: (key, modifiers) = (kVK_Return, cmdKey)
        }
        let identifier = EventHotKeyID(signature: Self.signature, id: chord.rawValue)
        let result = RegisterEventHotKey(UInt32(key), UInt32(modifiers), identifier,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &registration)
        guard result == noErr else { throw HotKeyError(chord: chord) }
    }

    func clear() {
        if let registration { UnregisterEventHotKey(registration) }
        registration = nil
    }

    deinit {
        clear()
        if let handler { RemoveEventHandler(handler) }
    }
}

private struct HotKeyError: LocalizedError {
    let chord: HotKeys.Chord
    var errorDescription: String? {
        let name: String
        switch chord {
        case .record: name = "Command–R"
        case .stop: name = "Control–Option–Period"
        case .startClick: name = "Command–Return"
        }
        return "Couldn’t register \(name). Check whether another app is using this shortcut and try again."
    }
}
