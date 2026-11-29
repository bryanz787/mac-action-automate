import CoreGraphics
import XCTest
@testable import RepeatDesk

final class MacInputTests: XCTestCase {
    private func key(_ type: CGEventType, _ code: CGKeyCode, _ time: Double, _ flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        event.type = type
        event.flags = flags
        event.timestamp = UInt64(time * 1_000_000_000)
        return event
    }

    private func mouse(_ type: CGEventType, _ time: Double, _ flags: CGEventFlags = []) -> CGEvent {
        let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: 21, y: 35), mouseButton: .left)!
        event.flags = flags
        event.timestamp = UInt64(time * 1_000_000_000)
        return event
    }

    private func decode(_ step: RecordedStep) throws -> CGEvent {
        try XCTUnwrap(CGEvent(withDataAllocator: nil, data: step.data as CFData))
    }

    private func step(_ event: CGEvent) -> RecordedStep {
        RecordedStep(offset: 0, data: event.data! as Data)
    }

    func testReplayControlsConsumePhysicalChordsButPassGeneratedVersions() throws {
        var filter = ActionShortcutFilter()
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) }, secureInput: { false })
        for (code, control) in [(CGKeyCode(35), HotKeys.ActionControl.pause), (CGKeyCode(1), .stop)] {
            let down = key(.keyDown, code, 10, .maskCommand)
            XCTAssertEqual(filter.handle(down), .perform(control))

            try input.post(step(down))
            try input.post(step(key(.keyUp, code, 11, .maskCommand)))
            XCTAssertEqual(filter.handle(emitted[emitted.count - 2]), .pass)
            XCTAssertEqual(filter.handle(emitted[emitted.count - 1]), .pass)
            XCTAssertEqual(filter.handle(key(.keyUp, code, 12)), .suppress)
            XCTAssertEqual(filter.handle(key(.keyDown, code, 13)), .pass)
            XCTAssertEqual(filter.handle(key(.keyDown, code, 14, [.maskCommand, .maskShift])), .pass)
        }
    }

    func testPhysicalKeyRepeatIsConsumedWithoutRetogglingPause() {
        var filter = ActionShortcutFilter()
        let commandP = key(.keyDown, 35, 10, .maskCommand)
        let repeatP = key(.keyDown, 35, 11, .maskCommand)
        repeatP.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertEqual(filter.handle(commandP), .perform(.pause))
        XCTAssertEqual(filter.handle(repeatP), .suppress)
        XCTAssertEqual(filter.handle(key(.keyUp, 35, 12)), .suppress)
        XCTAssertEqual(filter.handle(repeatP), .suppress)
        XCTAssertEqual(filter.handle(key(.keyUp, 35, 13)), .suppress)
        XCTAssertEqual(filter.handle(commandP), .perform(.pause))
    }

    @MainActor
    func testPauseReleasesHeldInputImmediatelyAndReplaysFromTheBeginning() async throws {
        var emitted = [CGEventType]()
        let input = MacInput(emit: { emitted.append($0.type) }, pointer: { CGPoint(x: 21, y: 35) },
                             secureInput: { false })
        let pause = RunPauseController(releaseHeldInput: input.releaseHeld)
        let unwound = expectation(description: "Interrupted attempt unwound")
        let keyDown = step(key(.keyDown, 0, 10))
        let mouseDown = step(mouse(.leftMouseDown, 10))
        var keyUp = step(key(.keyUp, 0, 11))
        var mouseUp = step(mouse(.leftMouseUp, 11))
        keyUp.offset = 0.04
        mouseUp.offset = 0.05
        let recording = Recording(id: UUID(), name: "Held input", duration: 0.10,
                                  events: [keyDown, mouseDown, keyUp, mouseUp])
        var attempts = 0
        let run = Task {
            try await RunEngine.run(options: RunOptions(startDelay: 0, interval: 0), pause: pause,
                                    progress: { _ in }, repetition: {
                attempts += 1
                defer {
                    input.releaseHeld()
                    if attempts == 1 { unwound.fulfill() }
                }
                try await RunEngine.sequence(recording) { event in
                    try input.post(event)
                    if attempts == 1, event.data == mouseDown.data {
                        pause.toggle()
                        XCTAssertEqual(emitted, [.keyDown, .leftMouseDown, .leftMouseUp, .keyUp])
                    }
                }
            })
        }
        defer { run.cancel() }
        await fulfillment(of: [unwound], timeout: 1)
        XCTAssertEqual(pause.state, .paused)
        XCTAssertEqual(emitted, [.keyDown, .leftMouseDown, .leftMouseUp, .keyUp])
        pause.toggle()
        try await run.value
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(emitted, [.keyDown, .leftMouseDown, .leftMouseUp, .keyUp,
                                 .keyDown, .leftMouseDown, .keyUp, .leftMouseUp])
    }

    func testStopChordRemovesItsCommandAndKeepsEarlierMotionAndOrdinaryR() throws {
        let capture = EventCapture(start: 10)
        capture.append(key(.keyUp, 15, 10.05, .maskCommand)) // late release from the start shortcut
        capture.append(key(.flagsChanged, 55, 10.1))
        capture.append(key(.keyDown, 15, 10.2))
        capture.append(key(.keyUp, 15, 10.3))
        capture.append(key(.flagsChanged, 55, 10.4, .maskCommand))
        capture.append(mouse(.mouseMoved, 10.5, .maskCommand))
        capture.append(key(.keyDown, 15, 10.6, .maskCommand))
        let recording = try XCTUnwrap(capture.finish(at: 10.7, shortcut: true))
        XCTAssertEqual(recording.duration, 0.7, accuracy: 0.0001)
        let events = try recording.events.map(decode)
        XCTAssertEqual(events.map(\.type), [.keyDown, .keyUp, .mouseMoved])
        XCTAssertFalse(try XCTUnwrap(events.last).flags.contains(.maskCommand))
    }

    func testCommandUsedForCopySurvivesReuseForStopShortcut() throws {
        let capture = EventCapture(start: 10)
        capture.append(key(.flagsChanged, 55, 10.2, .maskCommand))
        capture.append(key(.keyDown, 8, 10.3, .maskCommand))
        capture.append(key(.keyUp, 8, 10.4, .maskCommand))
        let recording = try XCTUnwrap(capture.finish(at: 11, shortcut: true))
        let events = try recording.events.map(decode)
        XCTAssertEqual(events.map(\.type), [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        XCTAssertEqual(events.map { $0.flags.contains(.maskCommand) }, [true, true, true, false])
        XCTAssertEqual(recording.events.first!.offset, 0.2, accuracy: 0.0001)
        XCTAssertEqual(recording.events.last!.offset, 1, accuracy: 0.0001)
    }

    func testMenuCutoffKeepsDragAndDoubleClickButExcludesOpeningClick() throws {
        let capture = EventCapture(start: 10)
        let down = mouse(.leftMouseDown, 10.1)
        down.setIntegerValueField(.mouseEventClickState, value: 2)
        capture.append(down)
        capture.append(mouse(.leftMouseDragged, 10.2))
        capture.append(mouse(.leftMouseUp, 10.3))
        capture.append(mouse(.mouseMoved, 10.4))
        capture.append(mouse(.leftMouseDown, 10.5))
        capture.append(mouse(.leftMouseUp, 10.6))
        let recording = try XCTUnwrap(capture.finish(at: 10.5, shortcut: false))
        let events = try recording.events.map(decode)
        XCTAssertEqual(events.map(\.type), [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .mouseMoved])
        XCTAssertEqual(events[0].getIntegerValueField(.mouseEventClickState), 2)
        XCTAssertEqual(events[1].location, CGPoint(x: 21, y: 35))
        XCTAssertEqual(recording.duration, 0.5)
    }

    func testDisplayChangesAllowOffscreenReplayAndStillRejectUnsupportedEvents() throws {
        var displays = [CGRect(x: -100, y: 0, width: 100, height: 100), CGRect(x: 0, y: 50, width: 100, height: 100)]
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) },
                             displayBounds: { displays }, secureInput: { false })
        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -11, wheel2: 0, wheel3: 0)!
        func validate() throws {
            try input.validate(Recording(id: UUID(), name: "Two displays", duration: 1, events: [step(scroll)]))
        }
        scroll.location = CGPoint(x: -50, y: 25)
        XCTAssertNoThrow(try validate())
        scroll.location = CGPoint(x: 50, y: 25)
        XCTAssertNoThrow(try validate())
        try input.post(step(scroll))
        displays = [CGRect(x: 0, y: 0, width: 20, height: 20)]
        XCTAssertNoThrow(try validate())
        try input.post(step(scroll))
        XCTAssertEqual(emitted.map(\.location), [CGPoint(x: 50, y: 25), CGPoint(x: 50, y: 25)])
        scroll.location = CGPoint(x: 50, y: 75)
        scroll.type = .tabletPointer
        XCTAssertThrowsError(try validate())
    }

    func testCleanupReleasesKeysModifiersAndMouseOnlyOnce() throws {
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) }, pointer: { CGPoint(x: 21, y: 35) }, secureInput: { false })
        try input.post(step(key(.flagsChanged, 56, 1, .maskShift)))
        try input.post(step(key(.keyDown, 0, 1, .maskShift)))
        try input.post(step(mouse(.leftMouseDown, 1, .maskShift)))
        input.releaseHeld()
        input.releaseHeld()
        XCTAssertEqual(emitted.map(\.type), [.flagsChanged, .keyDown, .leftMouseDown, .leftMouseUp, .keyUp, .flagsChanged])
        XCTAssertFalse(try XCTUnwrap(emitted.last).flags.contains(.maskShift))
    }

    func testClickPairsTrackCurrentPointerForEachClick() throws {
        var position = CGPoint(x: 35, y: 42)
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) }, pointer: { position }, secureInput: { false })
        try input.click(.left)
        position = CGPoint(x: 79, y: 83)
        try input.click(.right)
        XCTAssertEqual(emitted.map(\.type), [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp])
        XCTAssertEqual(emitted.map(\.location), [CGPoint(x: 35, y: 42), CGPoint(x: 35, y: 42), position, position])
    }

    func testPointerReplayClearsArchivedWindowIDsAndKeepsScreenCoordinates() throws {
        let event = mouse(.leftMouseDown, 10)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: 912)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 937)
        let recorded = step(event)
        let archived = try decode(recorded)
        XCTAssertEqual(archived.getIntegerValueField(.mouseEventWindowUnderMousePointer), 912)
        XCTAssertEqual(archived.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent), 937)

        var posted: CGEvent?
        let input = MacInput(emit: { posted = $0.copy() }, secureInput: { false })
        try input.post(recorded)
        let output = try XCTUnwrap(posted)
        XCTAssertEqual(output.location, CGPoint(x: 21, y: 35))
        XCTAssertEqual(output.getIntegerValueField(.mouseEventWindowUnderMousePointer), 0)
        XCTAssertEqual(output.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent), 0)
    }

    func testReplayPreservesActionPayloadWhileRemovingCapturedRouting() throws {
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) }, secureInput: { false })
        let repeatKey = key(.keyDown, 2, 12, [.maskShift, .maskAlternate])
        repeatKey.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        repeatKey.setIntegerValueField(.eventTargetUnixProcessID, value: 10023)
        XCTAssertEqual(repeatKey.getIntegerValueField(.eventTargetUnixProcessID), 10023)
        try input.post(step(repeatKey))
        let output = try XCTUnwrap(emitted.first)
        XCTAssertEqual(output.getIntegerValueField(.eventTargetUnixProcessID), 0)
        XCTAssertEqual(output.getIntegerValueField(.keyboardEventAutorepeat), 1)
        XCTAssertEqual(output.getIntegerValueField(.keyboardEventKeycode), 2)
        XCTAssertEqual(output.flags, [.maskShift, .maskAlternate])
        XCTAssertNotEqual(output.timestamp, repeatKey.timestamp)

        let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: -17, wheel2: 3, wheel3: 0)!
        scroll.location = CGPoint(x: -100, y: 72)
        scroll.flags = .maskControl
        scroll.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 2)
        try input.post(step(scroll))
        let posted = try XCTUnwrap(emitted.last)
        XCTAssertEqual(posted.location, CGPoint(x: -100, y: 72))
        XCTAssertEqual(posted.flags, .maskControl)
        XCTAssertEqual(posted.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), -17)
        XCTAssertEqual(posted.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 3)
        XCTAssertEqual(posted.getIntegerValueField(.scrollWheelEventMomentumPhase), 2)

        let capture = EventCapture(start: 0)
        capture.append(posted)
        XCTAssertNil(capture.finish(at: 1e12, shortcut: false))
    }

    func testReleasingOneOfTwoShiftKeysKeepsTheOtherHeldUntilCleanup() throws {
        var emitted = [CGEvent]()
        let input = MacInput(emit: { emitted.append($0.copy()!) }, secureInput: { false })
        let leftShift = CGEventFlags.maskShift.union(CGEventFlags(rawValue: 0x02))
        let rightShift = CGEventFlags.maskShift.union(CGEventFlags(rawValue: 0x04))
        try input.post(step(key(.flagsChanged, 56, 1, leftShift)))
        try input.post(step(key(.flagsChanged, 60, 1, leftShift.union(rightShift))))
        try input.post(step(key(.flagsChanged, 56, 1, rightShift)))
        input.releaseHeld()
        XCTAssertEqual(emitted.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [56, 60, 56, 60])
        XCTAssertEqual(emitted.map(\.flags), [leftShift, leftShift.union(rightShift), rightShift, []])
    }

    func testProtectedInputInterruptsPostingAndClickingAndPermitsRelease() throws {
        var emitted = [CGEvent]()
        var protected = false
        let input = MacInput(emit: { emitted.append($0.copy()!) }, secureInput: { protected })
        try input.post(step(key(.keyDown, 8, 10)))
        protected = true
        XCTAssertThrowsError(try input.post(step(key(.keyDown, 9, 10))))
        XCTAssertThrowsError(try input.click(.left))
        input.releaseHeld()
        XCTAssertEqual(emitted.map(\.type), [.keyDown, .keyUp])
        XCTAssertEqual(emitted.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [8, 8])
    }
}
