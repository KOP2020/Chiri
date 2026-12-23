import AppKit
import Defaults
import Magnet
import SFSafeSymbols
import SwiftUI

// MARK: - LocalModelsView

struct LocalModelsView: View {
    // MARK: Internal

    typealias Model = LocalModelFiles.File

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 13) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable().frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: Bundle.main.applicationName).font(.title2.bold())
                            Text("local_models.description")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 3)
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            if shortcut == ShortcutManager.defaultSelectionShortcut {
                                Text("local_models.shortcut")
                            } else {
                                HStack {
                                    Text("menu_selectWord_Translate")
                                    Text(verbatim: ShortcutWrapper(.selectionShortcut).wrappedValue)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if !trusted {
                                Text("local_models.permission_hint")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        if trusted {
                            Image(systemSymbol: .checkmarkCircleFill).foregroundStyle(.green)
                        } else {
                            Button("local_models.grant") {
                                _ = EventMonitor.shared.isAccessibilityEnabled()
                                EventMonitor.shared.authorize()
                            }
                        }
                    }
                }
                Section {
                    row(
                        manager.translation.name,
                        key: "local_models.translation",
                        symbol: .characterBookClosed,
                        files: [manager.translation.file],
                        state: translationStatus
                    )
                    row(
                        "PaddleOCR-VL · 1.8",
                        key: "local_models.ocr",
                        symbol: .textViewfinder,
                        files: [.ocr, .projector],
                        state: status.ocr
                    )
                    row(
                        "PP-DocLayoutV4",
                        key: "local_models.layout",
                        symbol: .docViewfinder,
                        files: [.layout],
                        state: layoutLoaded ? .ready : nil
                    )
                    if let operation = manager.operation {
                        progress(operation)
                    }
                    if let error = manager.failure {
                        Text(verbatim: error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
                    } else if manager.verified {
                        Label("local_models.verified", systemSymbol: .checkmarkSealFill).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("local_models.models")
                } footer: {
                    Text("local_models.idle_hint")
                }
                Section {
                    DisclosureGroup("local_models.advanced", isExpanded: $advanced) {
                        IdlePicker(title: "local_models.translation_idle", seconds: $textIdle)
                        IdlePicker(title: "local_models.ocr_idle", seconds: $ocrIdle)
                        HStack {
                            Button("local_models.import") { manager.chooseFiles() }.disabled(paper.busy)
                            Button("local_models.verify") { manager.verify() }.disabled(!manager.ready)
                            Button("local_models.folder") { manager.showFolder() }
                            Spacer()
                            if manager.failure != nil, manager.ready {
                                Button("local_models.repair") { manager.download(replace: true) }.disabled(paper.busy)
                            }
                        }
                        .disabled(manager.operation != nil)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button("local_models.release") {
                    Task {
                        await LocalInference.releaseIdleModels()
                        status = await LocalInference.shared.status()
                        layoutLoaded = await PaperLayout.shared.isLoaded
                    }
                }
                .disabled(status.ocr == .unloaded && status.translation == .unloaded && !layoutLoaded)
                Spacer()
                if manager.translationReady {
                    Button("menu_input_translate") { QueryWindowManager.shared.inputTranslate() }
                }
                if !manager.ready {
                    Button("local_models.download_all") { manager.download() }
                        .disabled(manager.operation != nil)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("paper.title") { LocalWindows.shared.showPaper() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
        }
        .onChange(of: textIdle) { _ in Task { await LocalInference.shared.reschedule() } }
        .onChange(of: ocrIdle) { _ in Task { await LocalInference.shared.reschedule() } }
        .task {
            while !Task.isCancelled {
                manager.refresh()
                let newStatus = await LocalInference.shared.status()
                if newStatus != status { status = newStatus }
                let layout = await PaperLayout.shared.isLoaded
                if layoutLoaded != layout { layoutLoaded = layout }
                let granted = AXIsProcessTrusted()
                if trusted != granted {
                    trusted = granted
                    if granted { ShortcutManager.shared.setupGlobalShortcutActions() }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    // MARK: Private

    @ObservedObject private var paper = LocalWindows.shared.paper
    @ObservedObject private var manager = LocalModelManager.shared
    @State private var status = LocalInference.Status(translation: .unloaded, ocr: .unloaded)
    @State private var layoutLoaded = false
    @State private var trusted = AXIsProcessTrusted()
    @State private var advanced = false
    @AppStorage(LocalInference.translationIdleKey) private var textIdle = LocalInference.Model.translation
        .defaultIdleSeconds
    @AppStorage(LocalInference.ocrIdleKey) private var ocrIdle = LocalInference.Model.ocr.defaultIdleSeconds

    @Default(.selectionShortcut) private var shortcut

    private var translationStatus: LocalInference.State {
        guard let file = status.translationFile else { return status.translation }
        return file == manager.translation.file ? status.translation : .unloaded
    }

    private var translationMenu: some View {
        Menu {
            ForEach(LocalModelFiles.Translation.allCases, id: \.self) { choice in
                let size = ByteCountFormatter.string(fromByteCount: choice.file.bytes, countStyle: .file)
                let title = Text(verbatim: "\(choice.name) · \(size)")
                Button {
                    manager.selectTranslation(choice)
                } label: {
                    if choice == manager.translation {
                        Label { title } icon: { Image(systemSymbol: .checkmark) }
                    } else if manager.installed.contains(choice.file) {
                        title
                    } else {
                        Text("local_models.download") + Text(verbatim: " ") + title
                    }
                }
            }
        } label: {
            Text(verbatim: manager.translation.name).fontWeight(.medium)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(manager.operation != nil || paper.busy)
    }

    private func progress(_ operation: LocalModelManager.Operation) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(operation.verifying ? "local_models.verifying" : "local_models.downloading")
                Text(verbatim: operation.model.rawValue).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("local_models.cancel") { manager.cancel() }
            }
            .font(.callout)
            ProgressView(value: operation.fraction)
        }
    }

    private func row(
        _ name: String, key: LocalizedStringKey, symbol: SFSymbol, files: [Model], state: LocalInference.State?
    )
        -> some View {
        let size = ByteCountFormatter.string(fromByteCount: files.reduce(0) { $0 + $1.bytes }, countStyle: .file)
        return HStack(spacing: 12) {
            Image(systemSymbol: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                if files.first == manager.translation.file {
                    translationMenu
                } else {
                    Text(verbatim: name).fontWeight(.medium)
                }
                HStack(spacing: 5) {
                    Text(key)
                    Text(verbatim: "· \(size)")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if files.allSatisfy(manager.installed.contains) {
                switch state {
                case .loading: Text("local_models.loading").foregroundStyle(.secondary)
                case .ready: Text("local_models.loaded").foregroundStyle(.green)
                case .busy: Text("local_models.busy").foregroundStyle(.green)
                case .unloaded: Text("local_models.unloaded").foregroundStyle(.secondary)
                case nil: Text("local_models.on_demand").foregroundStyle(.secondary)
                }
            } else {
                Button("local_models.download") { manager.download(files) }.disabled(manager.operation != nil)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - IdlePicker

private struct IdlePicker: View {
    // MARK: Internal

    let title: LocalizedStringKey

    @Binding var seconds: Int

    var body: some View {
        LabeledContent(title) {
            Menu {
                ForEach(Self.presets, id: \.self) { minutes in
                    Button {
                        seconds = minutes * 60
                    } label: {
                        option(Text(verbatim: timeLabel(minutes)), checked: seconds == minutes * 60)
                    }
                }
                Divider()
                Button {
                    draft = String(seconds / 60)
                    editing = true
                } label: {
                    option(Text("local_models.custom_idle"), checked: !Self.presets.contains(seconds / 60))
                }
            } label: {
                Text(verbatim: timeLabel(seconds / 60))
            }
            .fixedSize()
            .popover(isPresented: $editing, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(title).font(.headline)
                    TextField("local_models.minutes_hint", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .focused($focused)
                    Text("local_models.minutes_hint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("cancel", role: .cancel) { editing = false }
                            .keyboardShortcut(.cancelAction)
                        Button("ok") {
                            guard let minutes else { return }
                            seconds = minutes * 60
                            editing = false
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(minutes == nil)
                    }
                }
                .frame(width: 236)
                .padding(16)
                .onAppear { focused = true }
            }
        }
    }

    // MARK: Private

    private static let presets = [5, 10, 15, 20, 30]

    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var minutes: Int? {
        let value = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = UInt32(value), count > 0 else { return nil }
        return Int(count)
    }

    @ViewBuilder
    private func option(_ text: Text, checked: Bool) -> some View {
        if checked {
            Label { text } icon: { Image(systemSymbol: .checkmark) }
        } else {
            text
        }
    }

    private func timeLabel(_ minutes: Int) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = .minute
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = AppLanguage.current.locale
        formatter.calendar = calendar
        return formatter.string(from: TimeInterval(minutes * 60)) ?? "\(minutes) min"
    }
}
