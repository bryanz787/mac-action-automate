import XCTest
@testable import RepeatDesk

final class AppModelTests: XCTestCase {
    func testStartLocationPreservesMenuFocusAndAllowsPositioningAnInstantClick() {
        XCTAssertEqual(PlaybackStart(mode: .action, delay: 0, fromMenu: true, externalIsActive: false, pointerReady: false), .keepFocus)
        XCTAssertEqual(PlaybackStart(mode: .action, delay: 0, fromMenu: false, externalIsActive: false, pointerReady: false), .focusLastApp)
        XCTAssertEqual(PlaybackStart(mode: .click, delay: 0, fromMenu: true, externalIsActive: true, pointerReady: false), .positionPointer)
        XCTAssertEqual(PlaybackStart(mode: .click, delay: 0, fromMenu: true, externalIsActive: true, pointerReady: true), .keepFocus)
        XCTAssertEqual(PlaybackStart(mode: .click, delay: 3, fromMenu: false, externalIsActive: false, pointerReady: false), .keepFocus)
    }

    @MainActor
    func testDraftAndSavedSelectionsSurviveLibraryChanges() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let store = RecordingStore(directory: directory)
        let model = AppModel(store: store, defaults: defaults)
        let event = RecordedStep(offset: 0.25, data: Data([1]))
        let first = Recording(id: UUID(), name: "First", duration: 0.5, events: [event])
        let second = Recording(id: UUID(), name: "Second", duration: 1, events: [event])
        model.draft = first
        model.saveDraft(name: "  Saved  ")
        XCTAssertEqual(model.activeRecording?.name, "Saved")
        XCTAssertNil(model.draft)
        model.draft = second
        model.selectedID = nil
        XCTAssertEqual(model.activeRecording?.id, second.id)
        model.selectedID = first.id
        model.renameSelected(name: "Renamed")
        XCTAssertEqual(model.activeRecording?.name, "Renamed")
        model.deleteSelected()
        XCTAssertEqual(model.activeRecording?.id, second.id)
        XCTAssertTrue(try store.load().recordings.isEmpty)
    }

    @MainActor
    func testRenameAndDeleteAnUnselectedRecordingPreserveSelectionAndDraft() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite)
        }
        let store = RecordingStore(directory: directory)
        let selected = Recording(id: UUID(), name: "First", duration: 0, events: [])
        let step = RecordedStep(offset: 0.5, data: Data([0, 1, 255]))
        let other = Recording(id: UUID(), name: "Second", duration: 1, events: [step])
        let draft = Recording(id: UUID(), name: "Draft", duration: 0, events: [])
        try store.save(selected)
        try store.save(other)
        let model = AppModel(store: store, defaults: defaults)
        model.draft = draft

        model.renameRecording(id: other.id, name: "  Alpha  ")

        XCTAssertEqual(model.selectedID, selected.id)
        XCTAssertEqual(model.activeRecording?.id, selected.id)
        XCTAssertEqual(model.draft?.id, draft.id)
        let reopened = AppModel(store: store, defaults: defaults)
        XCTAssertEqual(reopened.recordings.map(\.id), [other.id, selected.id])
        XCTAssertEqual(reopened.recordings.map(\.name), ["Alpha", "First"])
        let renamed = try XCTUnwrap(reopened.recordings.first)
        XCTAssertEqual(renamed.duration, 1)
        XCTAssertEqual(renamed.events.first?.offset, step.offset)
        XCTAssertEqual(renamed.events.first?.data, step.data)

        model.deleteRecording(id: other.id)

        XCTAssertEqual(model.selectedID, selected.id)
        XCTAssertEqual(model.draft?.id, draft.id)
        XCTAssertEqual(try store.load().recordings.map(\.id), [selected.id])
    }

    @MainActor
    func testModeAndTimingAreRememberedIndependently() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecordingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let first = AppModel(store: store, defaults: defaults)
        first.mode = .action
        first.clickRun.interval = 0.25
        first.actionRun.interval = 3.5
        let restored = AppModel(store: store, defaults: defaults)
        XCTAssertEqual(restored.mode, .action)
        XCTAssertEqual(restored.clickRun.interval, 0.25)
        XCTAssertEqual(restored.actionRun.interval, 3.5)
    }
}
