import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    @State private var confirmReplace = false
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    @State private var showSave = false
    @State private var showRename = false
    @State private var recordingName = ""

    private var busy: Bool { model.phase != .idle }
    private var isDraftSelected: Bool { model.selectedID == nil && model.draft != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            statusArea
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if model.mode == .click {
                        clickControls
                    } else {
                        actionControls
                    }
                    repeatControls
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            Divider()
            actionBar
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(minWidth: 600, minHeight: 500)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Replace unsaved recording?", isPresented: $confirmReplace) {
            Button("Cancel", role: .cancel) { }
            Button("Replace", role: .destructive) { model.arm() }
        } message: {
            Text("The draft will be replaced when the new recording starts. Save it first to keep it.")
        }
        .alert("Delete recording?", isPresented: $confirmDelete) {
            Button("Cancel", role: .cancel) { }
            Button("Delete", role: .destructive) { model.deleteSelected() }
        } message: {
            Text("This permanently deletes the selected recording.")
        }
        .alert("Discard draft?", isPresented: $confirmDiscard) {
            Button("Cancel", role: .cancel) { }
            Button("Discard", role: .destructive) { model.discardDraft() }
        } message: {
            Text("The unsaved recording will be lost.")
        }
        .alert("Save recording", isPresented: $showSave) {
            TextField("Name", text: $recordingName)
            Button("Cancel", role: .cancel) { }
            Button("Save") { model.saveDraft(name: recordingName) }
                .disabled(recordingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Give this recording a name for your library.")
        }
        .alert("Rename recording", isPresented: $showRename) {
            TextField("Name", text: $recordingName)
            Button("Cancel", role: .cancel) { }
            Button("Rename") { model.renameSelected(name: recordingName) }
                .disabled(recordingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text("RepeatDesk")
                    .font(.title2.weight(.semibold))
                if model.mode == .click {
                    Text("Clicks follow your pointer.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 20)
            Picker("Mode", selection: $model.mode) {
                Text("Click").tag(AppMode.click)
                Text("Action").tag(AppMode.action)
            }
            .pickerStyle(.segmented)
            .frame(width: 200)
            .disabled(busy)
            .accessibilityIdentifier("modePicker")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
    }

    private var statusArea: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: statusSymbol)
                    .foregroundStyle(model.phase == .recording ? Color.red : Color.accentColor)
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle).font(.headline)
                    Text(model.status).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {
                    Button("Stop", action: model.stop)
                        .keyboardShortcut(".", modifiers: [.control, .option])
                        .accessibilityIdentifier("stopButton")
                }
            }
            if model.phase == .preparing || model.phase == .running {
                ProgressView().controlSize(.small)
            }
            if let notice = model.notice {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle")
                    Text(notice).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.notice = nil } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss notice")
                }
                .font(.callout)
                .padding(10)
                .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            if let permission = model.permission {
                VStack(alignment: .leading, spacing: 8) {
                    Label(permission == .accessibility ? "Allow RepeatDesk to send clicks and keystrokes in Privacy & Security → Accessibility." : "Allow RepeatDesk to record input in Privacy & Security → Input Monitoring.", systemImage: "lock.shield")
                    if model.needsPermissionRecovery {
                        Text("Already enabled? Quit RepeatDesk with ⌘Q and reopen the copy below. If macOS still denies access, remove the old RepeatDesk entry in Settings and add this app.")
                            .fixedSize(horizontal: false, vertical: true)
                        Text(Bundle.main.bundleURL.path)
                            .foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    HStack {
                        Button("Open Settings", action: model.openPermissionSettings)
                        Button("Check Again", action: model.retryPermission)
                        if model.needsPermissionRecovery {
                            Button("Show App in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.callout)
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var statusTitle: String {
        switch model.phase {
        case .idle: return "Ready"
        case .armed: return "Recording armed"
        case .recording: return "Recording"
        case .positioning: return "Position your pointer"
        case .preparing: return "Starting"
        case .running: return "Running"
        }
    }

    private var statusSymbol: String {
        switch model.phase {
        case .idle: return "checkmark.circle"
        case .armed: return "record.circle"
        case .recording: return "record.circle.fill"
        case .positioning: return "cursorarrow"
        case .preparing: return "timer"
        case .running: return "repeat.circle.fill"
        }
    }

    private var clickControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Click settings", "A repetition is one complete set of clicks.")
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                GridRow {
                    Text("Mouse button")
                    Picker("Mouse button", selection: $model.clickOptions.button) {
                        Text("Left").tag(MouseChoice.left)
                        Text("Right").tag(MouseChoice.right)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 160)
                    .accessibilityIdentifier("mouseButtonPicker")
                }
                GridRow {
                    Text("Clicks per repetition")
                    integerField("Clicks per repetition", value: $model.clickOptions.clicks)
                        .accessibilityIdentifier("clickCountField")
                }
                GridRow {
                    Text("Time between clicks")
                    HStack(spacing: 6) {
                        TextField("Time between clicks in milliseconds", value: Binding(
                            get: { model.clickOptions.spacing * 1_000 },
                            set: { model.clickOptions.spacing = $0 / 1_000 }
                        ), format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 76)
                        .accessibilityIdentifier("clickSpacingField")
                        Text("milliseconds").foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(busy)
        }
    }

    private var actionControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                sectionHeading("Recordings", "Arm, switch apps, then press ⌘R to start and stop.")
                Spacer()
                Button("Arm recording") {
                    if model.draft != nil { confirmReplace = true } else { model.arm() }
                }
                .disabled(busy)
                .accessibilityIdentifier("armRecordingButton")
            }
            VStack(spacing: 0) {
                if let draft = model.draft {
                    recordingRow(name: "Unsaved draft", duration: draft.duration, selected: isDraftSelected) {
                        model.selectedID = nil
                    }
                    if !model.recordings.isEmpty { Divider() }
                }
                if model.recordings.isEmpty && model.draft == nil {
                    HStack {
                        Image(systemName: "waveform.path")
                            .font(.title2).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("No recordings yet").fontWeight(.medium)
                            Text("Arm a recording to capture your first action.").foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(16)
                } else {
                    ForEach(model.recordings, id: \.id) { recording in
                        recordingRow(name: recording.name, duration: recording.duration, selected: model.selectedID == recording.id) {
                            model.selectedID = recording.id
                        }
                        if recording.id != model.recordings.last?.id { Divider() }
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
            .disabled(busy)
            HStack {
                if isDraftSelected {
                    Button("Save Draft…") { recordingName = ""; showSave = true }
                        .accessibilityIdentifier("saveDraftButton")
                    Button("Discard…") { confirmDiscard = true }
                } else if let selected = model.activeRecording {
                    Button("Rename…") { recordingName = selected.name; showRename = true }
                    Button("Delete…") { confirmDelete = true }
                }
                Spacer()
            }
            .disabled(busy)
            if model.targetName == nil {
                Text("No recent target app. Focus an app and start playback from the menu bar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func recordingRow(name: String, duration: Double, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(name).fontWeight(selected ? .semibold : .regular)
                Spacer()
                Text(duration, format: .number.precision(.fractionLength(1...2)))
                    .monospacedDigit().foregroundStyle(.secondary)
                Text("sec").foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name), \(duration.formatted(.number.precision(.fractionLength(1...2)))) seconds\(selected ? ", selected" : "")")
    }

    private var repeatControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading("Repeat settings", "The start delay runs once; the interval is the pause between repetitions.")
            if model.mode == .click {
                runFields($model.clickRun)
            } else {
                runFields($model.actionRun)
            }
        }
        .disabled(busy)
    }

    private func runFields(_ options: Binding<RunOptions>) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
            GridRow {
                Text("Start delay")
                secondsField("Start delay", value: options.startDelay)
                    .accessibilityIdentifier("startDelayField")
            }
            GridRow {
                Text("Repeat interval")
                secondsField("Repeat interval", value: options.interval)
                    .accessibilityIdentifier("repeatIntervalField")
            }
            GridRow(alignment: .center) {
                Text("Run for")
                HStack(spacing: 10) {
                    Picker("Run for", selection: options.limit) {
                        Text("Repetitions").tag(LimitChoice.count)
                        Text("Duration").tag(LimitChoice.duration)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 200)
                    .accessibilityIdentifier("runLimitPicker")
                    if options.wrappedValue.limit == .count {
                        integerField("Repetitions", value: options.repetitions)
                            .accessibilityIdentifier("repetitionsField")
                    } else {
                        secondsField("Duration", value: options.duration)
                            .accessibilityIdentifier("durationField")
                    }
                }
            }
        }
    }

    private var actionBar: some View {
        HStack {
            if model.phase == .preparing || model.phase == .running {
                Text("Stop with ⌃⌥.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !busy && model.mode == .click && model.clickRun.startDelay == 0 {
                Text("With zero delay, position the pointer and press ⌘Return after Start.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if !busy {
                Button(model.mode == .click ? "Start clicking" : playLabel, action: model.play)
                    .buttonStyle(.borderedProminent)
                    .disabled(model.mode == .action && model.activeRecording == nil)
                    .accessibilityIdentifier("playButton")
            }
        }
        .frame(minHeight: 28)
    }

    private var playLabel: String {
        if let target = model.targetName { return "Play in \(target)" }
        return "Play recording"
    }

    private func sectionHeading(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func integerField(_ label: String, value: Binding<Int>) -> some View {
        TextField(label, value: value, format: .number.grouping(.never))
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 76)
    }

    private func secondsField(_ label: String, value: Binding<Double>) -> some View {
        HStack(spacing: 6) {
            TextField(label, value: value, format: .number.precision(.fractionLength(0...3)))
                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 76)
            Text("seconds").foregroundStyle(.secondary)
        }
    }
}
