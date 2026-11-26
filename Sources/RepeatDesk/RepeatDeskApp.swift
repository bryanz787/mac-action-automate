import AppKit
import Combine
import SwiftUI

@main
@MainActor
enum RepeatDeskApp {
    static func main() {
        let app = NSApplication.shared
        let delegate = DesktopDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class DesktopDelegate: NSObject, NSApplicationDelegate {
    private let model: AppModel
    private var window: NSWindow!
    private var item: NSStatusItem!
    private var stateSubscription: AnyCancellable?
    private var menuCutoff: TimeInterval?

    override init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        model = AppModel(store: RecordingStore(directory: support.appendingPathComponent("RepeatDesk/Recordings", isDirectory: true)))
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read-only diagnostic for checking the installed app's own grant via Launch Services.
        if CommandLine.arguments.contains("--check-click-access") {
            let allowed = PermissionKind.accessibility.isGranted()
            if !allowed { model.permission = .accessibility }
            let state = allowed ? "granted" : "not granted"
            FileHandle.standardOutput.write(Data("RepeatDesk click access: \(state)\n".utf8))
        }
        configureMainMenu()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "RepeatDesk"
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: MainView(model: model))
        window.setContentSize(NSSize(width: 760, height: 660))
        window.contentMinSize = NSSize(width: 600, height: 500)
        window.center()
        window.setFrameAutosaveName("RepeatDeskMain")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(openStatusMenu)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        stateSubscription = model.$phase.combineLatest(model.$status).sink { [weak self] phase, status in
            self?.updateIndicator(phase, status)
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activated(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspace.addObserver(self, selector: #selector(locked), name: NSWorkspace.willSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(locked), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(locked), name: NSNotification.Name("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showWindow()
    }

    private func configureMainMenu() {
        let bar = NSMenu()
        let application = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = application
        bar.addItem(appItem)
        application.addItem(withTitle: "About RepeatDesk", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        application.addItem(.separator())
        application.addItem(withTitle: "Hide RepeatDesk", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        application.addItem(withTitle: "Quit RepeatDesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        bar.addItem(editItem)
        for (name, selector, key) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(selector), keyEquivalent: key)
        }
        let windows = NSMenu(title: "Window")
        let windowItem = NSMenuItem()
        windowItem.submenu = windows
        bar.addItem(windowItem)
        windows.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.mainMenu = bar
        NSApp.windowsMenu = windows
    }

    private func updateIndicator(_ phase: AppPhase, _ status: String) {
        guard let button = item?.button else { return }
        let symbol: String
        let title: String
        switch phase {
        case .idle: symbol = "repeat"; title = ""
        case .armed: symbol = "record.circle"; title = "Armed"
        case .recording: symbol = "record.circle.fill"; title = "Recording"
        case .positioning: symbol = "cursorarrow"; title = "⌘↩ to start"
        case .preparing: symbol = "timer"; title = "Starting"
        case .running: symbol = "repeat"; title = "Running"
        }
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        button.contentTintColor = phase == .recording ? .systemRed : nil
        button.title = title.isEmpty ? "" : " " + title
        button.toolTip = "RepeatDesk — " + status
        button.setAccessibilityLabel("RepeatDesk " + (title.isEmpty ? "menu" : title))
    }

    @objc private func openStatusMenu() {
        guard let button = item.button else { return }
        menuCutoff = NSApp.currentEvent?.timestamp ?? ProcessInfo.processInfo.systemUptime
        defer { menuCutoff = nil }
        let menu = NSMenu()
        menu.addItem(withTitle: model.notice ?? model.status, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if model.phase == .idle {
            let start = menu.addItem(withTitle: model.mode == .click ? "Start clicking" : "Start selected recording",
                                     action: #selector(startFromMenu), keyEquivalent: "")
            start.target = self
            if model.mode == .action && model.activeRecording == nil { start.action = nil }
        } else {
            let stop = menu.addItem(withTitle: model.phase == .armed ? "Disarm recording" : "Stop",
                                    action: #selector(stopFromMenu), keyEquivalent: "")
            stop.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open RepeatDesk", action: #selector(showWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit RepeatDesk", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "").target = NSApp
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 2), in: button)
    }

    @objc private func startFromMenu() {
        model.play(fromMenu: true)
        if model.permission != nil || model.notice != nil { showWindow() }
    }
    @objc private func stopFromMenu() { model.stop(cutoff: menuCutoff) }
    @objc private func locked() { model.interrupt("The Mac locked or went to sleep. Start again when you’re ready.") }
    @objc private func displaysChanged() {
        if model.phase == .running || model.phase == .preparing {
            model.interrupt("The display layout changed. Check the screen positions and start again.")
        }
    }
    @objc private func activated(_ note: Notification) {
        model.track(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
    }
    @objc private func showWindow() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    func applicationDidBecomeActive(_ notification: Notification) { model.refreshPermissions() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        model.stop(cutoff: menuCutoff)
        guard model.draft != nil else { return .terminateNow }
        showWindow()
        let alert = NSAlert()
        alert.messageText = "Quit with an unsaved recording?"
        alert.informativeText = "Keep RepeatDesk open to save your draft, or discard it and quit."
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Discard and Quit")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
