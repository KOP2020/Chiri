import AppKit
import SFSafeSymbols
import SwiftUI
import UniformTypeIdentifiers

struct PaperWindowView: View {
    // MARK: Internal

    @ObservedObject var job: PaperJob

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    dropArea
                    if job.source != nil { outputPath }
                    if let error = job.error {
                        Label {
                            Text(verbatim: error).textSelection(.enabled)
                        } icon: {
                            Image(systemSymbol: .exclamationmarkTriangleFill)
                        }
                        .foregroundStyle(.orange).font(.callout)
                    }
                    if !models.ready {
                        HStack {
                            Text("paper.needs_models")
                            Spacer()
                            Button("local_models.title") { LocalWindows.shared.showModels() }
                        }
                    }
                    options
                    if job.phase != .ready { progress }
                }
                .padding(24)
            }
            Divider()
            actions
        }
        .onChange(of: fast) { _ in job.clearProgress() }
        .onChange(of: quote) { _ in job.clearProgress() }
        .onAppear { models.refresh() }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !job.busy else { return false }
            job.select(url)
            return url.isFileURL && url.pathExtension.lowercased() == "pdf"
        } isTargeted: { value in
            targeted = value && !job.busy
        }
    }

    // MARK: Private

    @ObservedObject private var models = LocalModelManager.shared
    @AppStorage("localAI.paper.fast") private var fast = false
    @AppStorage("localAI.paper.quote") private var quote = true
    @State private var targeted = false

    private var dropArea: some View {
        Button {
            job.choosePDF()
        } label: {
            Group {
                if let source = job.source {
                    HStack(spacing: 13) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: source.path))
                            .resizable().frame(width: 48, height: 48)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: source.lastPathComponent)
                                .font(.headline).lineLimit(2).truncationMode(.middle)
                            Text("paper.output_format").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !job.busy { Text("paper.change").foregroundStyle(Color.accentColor) }
                    }
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 10) {
                        Image(systemSymbol: .docText)
                            .font(.system(size: 36, weight: .light)).foregroundStyle(Color.accentColor)
                        Text("paper.drop").font(.title3.bold())
                        Text("paper.output_format").font(.callout).foregroundStyle(.secondary)
                    }
                    .padding()
                }
            }
            .frame(maxWidth: .infinity, minHeight: job.source == nil ? 182 : 84)
            .background(
                RoundedRectangle(cornerRadius: 13)
                    .fill(targeted ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 13)
                    .strokeBorder(
                        targeted ? Color.accentColor : Color.secondary.opacity(0.38),
                        style: StrokeStyle(lineWidth: targeted ? 2 : 1, dash: job.source == nil ? [6, 5] : [])
                    )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(job.busy)
    }

    private var outputPath: some View {
        HStack(spacing: 10) {
            Label("paper.output", systemSymbol: .folder)
            if let output = job.output {
                let path = (output.path as NSString).abbreviatingWithTildeInPath
                Text(verbatim: path).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
            Spacer(minLength: 0)
            Button("paper.change") { job.chooseFolder() }.disabled(job.busy)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("paper.mode", selection: $fast) {
                Text("paper.standard").tag(false)
                Text("paper.fast").tag(true)
            }
            .pickerStyle(.segmented)
            Text(fast ? "paper.fast_hint" : "paper.standard_hint")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("paper.quote", isOn: $quote)
                .toggleStyle(.checkbox)
        }
        .disabled(job.busy)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                switch job.phase {
                case .finished:
                    Label("paper.finished", systemSymbol: .checkmarkCircleFill).foregroundStyle(.green)
                case .failed:
                    Text("paper.failed")
                case .paused:
                    Text("paper.paused")
                case .cancelling:
                    Text("paper.stopping")
                default:
                    if job.step.isEmpty { Text("paper.preparing") } else { Text(verbatim: job.step) }
                }
                Spacer()
                if job.total > 0 {
                    let current = min(job.completed + 1, job.total)
                    Text(verbatim: "\(current) / \(job.total)").monospacedDigit()
                }
                if let start = job.started {
                    Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    Text(Duration.seconds(job.duration).formatted(.time(pattern: .minuteSecond)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if job.busy || job.phase == .paused {
                ProgressView(value: job.fraction)
                    .progressViewStyle(.linear)
                Text("paper.resume_hint").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var actions: some View {
        HStack {
            if let result = job.result {
                Button("paper.reveal") { NSWorkspace.shared.activateFileViewerSelecting([result]) }
                Button("paper.open") { NSWorkspace.shared.open(result) }
                Button("paper.preview") { LocalWindows.shared.showPreview(result) }
                    .buttonStyle(.borderedProminent)
            } else {
                Label("paper.local", systemSymbol: .lock).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            if job.busy {
                Button("paper.pause") { job.pause() }.disabled(job.phase == .cancelling)
            } else if job.phase == .finished {
                Button("paper.next") { job.choosePDF() }.keyboardShortcut(.defaultAction)
            } else if job.source == nil {
                Button("paper.choose") { job.choosePDF() }.keyboardShortcut(.defaultAction)
            } else {
                Button(job.phase == .paused ? "paper.resume" : "paper.start") {
                    job.start(fast: fast, quote: quote)
                }
                .disabled(!models.ready || models.operation != nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }
}
