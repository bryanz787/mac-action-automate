import SwiftUI

struct MainView: View {
    @ObservedObject var model: AppModel

    @State private var confirmReplace = false
    @State private var confirmDelete = false
    @State private var confirmDiscard = false
    @State private var showSave = false
    @State private var showRename = false
    @State private var renameTargetID: UUID?
    @State private var deleteTargetID: UUID?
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
            Button("Delete", role: .destructive) {
                if let deleteTargetID { model.deleteRecording(id: deleteTargetID) }
                deleteTargetID = nil
            }
        } message: {
            Text("This permanently deletes \(deleteTargetName).")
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
            Button("Rename") {
                if let renameTargetID { model.renameRecording(id: renameTargetID, name: recordingName) }
                renameTargetID = nil
            }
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
                if model.canPause {
                    Button(pauseLabel) { model.togglePause() }
                        .accessibilityIdentifier("pauseButton")
                }
                if busy {
                    Button("Stop", action: model.stop)
                        .keyboardShortcut(".", modifiers: [.control, .option])
                        .accessibilityIdentifier("stopButton")
                }
            }
            if model.phase == .preparing || model.phase == .running {
                ProgressView().controlSize(.small)
            } else if model.phase == .paused {
                Label("Paused", systemImage: "pause.fill")
                    .font(.callout).foregroundStyle(.secondary)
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
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "lock.shield")
                    Text(permission == .accessibility ? "Allow Accessibility access in System Settings to continue." : "Allow Input Monitoring in System Settings to continue.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Open Settings", action: model.openPermissionSettings)
                    Button("Check Again", action: model.refreshPermissions)
                }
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
        case .running: return model.pauseRequested ? "Pausing" : "Running"
        case .paused: return "Paused"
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
        case .paused: return "pause.circle.fill"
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
            ScrollView {
                VStack(spacing: 0) {
                if let draft = model.draft {
                    draftRow(duration: draft.duration)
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
                        recordingRow(recording)
                        if recording.id != model.recordings.last?.id { Divider() }
                    }
                }
                }
            }
            .frame(height: libraryHeight)
            .scrollIndicators(.automatic)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.1)))
            .disabled(busy)
            HStack {
                if isDraftSelected {
                    Button("Save Draft…") { recordingName = ""; showSave = true }
                        .accessibilityIdentifier("saveDraftButton")
                    Button("Discard…") { confirmDiscard = true }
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

    private var deleteTargetName: String {
        guard let deleteTargetID,
              let recording = model.recordings.first(where: { $0.id == deleteTargetID }) else { return "this recording" }
        return "\u{201c}\(recording.name)\u{201d}"
    }

    private var libraryHeight: CGFloat {
        if model.recordings.isEmpty && model.draft == nil { return 76 }
        return CGFloat(min(model.recordings.count + (model.draft == nil ? 0 : 1), 5)) * 48
    }

    private func draftRow(duration: Double) -> some View {
        Button { model.selectedID = nil } label: {
            rowContents(name: "Unsaved draft", duration: duration, selected: isDraftSelected)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(isDraftSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .accessibilityLabel("Unsaved draft, \(duration.formatted(.number.precision(.fractionLength(1...2)))) seconds\(isDraftSelected ? ", selected" : "")")
    }

    private func recordingRow(_ recording: Recording) -> some View {
        let selected = model.selectedID == recording.id
        return HStack(spacing: 4) {
            Button { model.selectedID = recording.id } label: {
                rowContents(name: recording.name, duration: recording.duration, selected: selected)
                    .padding(.leading, 12).padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(recording.name), \(recording.duration.formatted(.number.precision(.fractionLength(1...2)))) seconds\(selected ? ", selected" : "")")
            .accessibilityHint("Select this recording for playback")

            Button {
                renameTargetID = recording.id
                recordingName = recording.name
                showRename = true
            } label: {
                Image(systemName: "pencil")
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Rename \(recording.name)")
            .help("Rename recording")

            Button {
                deleteTargetID = recording.id
                confirmDelete = true
            } label: {
                Image(systemName: "trash")
                    .frame(width: 30, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Delete \(recording.name)")
            .help("Delete recording")
            .padding(.trailing, 8)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
    }

    private func rowContents(name: String, duration: Double, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            Text(name)
                .fontWeight(selected ? .semibold : .regular)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(duration, format: .number.precision(.fractionLength(1...2)))
                .monospacedDigit().foregroundStyle(.secondary)
                .fixedSize()
            Text("sec").foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    private var pauseLabel: String {
        if model.phase == .paused { return "Resume" }
        if model.pauseRequested { return "Cancel pause" }
        return "Pause"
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
            if model.canPause {
                Text("⌘P pause · ⌘S stop · ⌃⌥. emergency stop")
                    .font(.callout).foregroundStyle(.secondary)
            } else if model.phase == .preparing || model.phase == .running || model.phase == .paused {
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
