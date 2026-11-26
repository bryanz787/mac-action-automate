import XCTest
@testable import RepeatDesk

final class AppModelTests: XCTestCase {
    @MainActor
    func testAcceptedPermissionRequestWaitsForUsableAccessBeforeStarting() {
        var preflightAllowed = false
        var requestAllowed = false
        var requests = [PermissionKind]()
        let model = AppModel(store: RecordingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)),
                             checkAccess: { _ in preflightAllowed }, requestAccess: { kind in
                                 requests.append(kind)
                                 return requestAllowed
                             })
        XCTAssertFalse(model.permitted(.accessibility))
        XCTAssertEqual(model.permission, .accessibility)
        model.refreshPermissions()
        XCTAssertEqual(requests, [.accessibility])
        model.retryPermission()
        XCTAssertEqual(model.permission, .accessibility)
        XCTAssertTrue(model.needsPermissionRecovery)

        requestAllowed = true
        model.retryPermission()
        XCTAssertEqual(requests, [.accessibility, .accessibility, .accessibility])
        XCTAssertEqual(model.permission, .accessibility)
        XCTAssertTrue(model.needsPermissionRecovery)
        XCTAssertFalse(model.permitted(.accessibility))
        XCTAssertEqual(model.permission, .accessibility)
        preflightAllowed = true
        model.retryPermission()
        XCTAssertNil(model.permission)
        XCTAssertFalse(model.needsPermissionRecovery)

        preflightAllowed = false
        requestAllowed = false
        XCTAssertFalse(model.permitted(.accessibility))
        preflightAllowed = true
        model.refreshPermissions()
        XCTAssertNil(model.permission)
        XCTAssertEqual(requests.count, 5)
    }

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
