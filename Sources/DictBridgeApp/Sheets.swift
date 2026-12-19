import AppKit
import DictBridgeCore
import SwiftUI

struct ImportSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var request: PendingImport
    @State private var showAdvanced = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.importTitle).font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 6) {
                Text(L.nameLabel).font(.headline)
                TextField("", text: $request.displayName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(L.filesLabel).font(.headline)
                VStack(alignment: .leading, spacing: 3) {
                    fileLine(request.source.mdx, symbol: "doc.text")
                    ForEach(request.source.mdds, id: \.self) { fileLine($0, symbol: "shippingbox") }
                    ForEach(request.source.stylesheets, id: \.self) { fileLine($0, symbol: "paintbrush") }
                    ForEach(request.source.scripts, id: \.self) { fileLine($0, symbol: "curlybraces") }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }

            // Audio comes from the .mdd files; without them there is nothing to choose.
            if !request.source.mdds.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L.includeAudio, isOn: $request.includeAudio)
                    Text(L.includeAudioHint).font(.caption).foregroundStyle(.secondary)
                }
            }

            DisclosureGroup(L.advanced, isExpanded: $showAdvanced) {
                Toggle(L.chineseVariants, isOn: $request.chineseVariants)
                    .padding(.top, 6)
                Picker(L.headwordLabel, selection: $request.headwordMode) {
                    Text(L.headwordAuto).tag(HeadwordMode.auto)
                    Text(L.headwordAlways).tag(HeadwordMode.always)
                    Text(L.headwordNever).tag(HeadwordMode.never)
                }
                .pickerStyle(.menu)
                .padding(.top, 6)
                VStack(alignment: .leading, spacing: 4) {
                    Picker(L.darkModeLabel, selection: $request.darkMode) {
                        Text(L.darkModeAuto).tag(DarkMode.auto)
                        Text(L.darkModeLight).tag(DarkMode.light)
                    }
                    .pickerStyle(.menu)
                    Text(L.darkModeHint).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 6)
            }
            .disclosureGroupStyle(AdvancedOptionsStyle())

            if let old = request.replaces {
                Label(L.replaces(old.name), systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }

            HStack {
                Spacer()
                Button(L.cancel, role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L.convert) {
                    let r = request
                    dismiss()
                    model.startConversion(r)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showAdvanced)
    }

    private struct AdvancedOptionsStyle: DisclosureGroupStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                            .accessibilityHidden(true)
                        configuration.label
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                RevealOptions(progress: configuration.isExpanded ? 1 : 0) {
                    VStack(spacing: 6) { configuration.content }
                        .padding(.top, 4)
                        .accessibilityElement(children: .contain)
                        .accessibilityHidden(!configuration.isExpanded)
                }
                .clipped()
                .allowsHitTesting(configuration.isExpanded)
                .disabled(!configuration.isExpanded)
            }
        }
    }

    // Report the intermediate height to the sheet while keeping the controls at their natural size.
    private struct RevealOptions: Layout {
        var progress: CGFloat

        var animatableData: CGFloat {
            get { progress }
            set { progress = newValue }
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let content = subviews.first else { return .zero }
            let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: size.width, height: size.height * progress)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func fileLine(_ url: URL, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 16)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(fileSize(url)).foregroundStyle(.secondary).monospacedDigit()
        }
        .font(.callout)
    }

    private func fileSize(_ url: URL) -> String {
        let n = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

struct JobView: View {
    @EnvironmentObject var model: AppModel
    let job: ConversionJob
    @State private var showLog = false

    private let stages: [ConversionStage] = [.indexing, .resources, .converting, .compiling, .installing]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                statusIcon
                Text(title).font(.headline)
                Spacer()
                actions
            }

            switch job.status {
            case .running:
                ProgressView(value: job.fraction)
                HStack(spacing: 14) {
                    ForEach(stages, id: \.self) { stage in
                        stageLabel(stage)
                    }
                    Spacer()
                }
                // Apple's build tool reports nothing within a step, and one step can take many
                // minutes on a large dictionary: the running clock shows it has not stalled.
                TimelineView(.periodic(from: job.started, by: 1)) { context in
                    HStack(spacing: 8) {
                        if job.stage == .compiling {
                            Text(L.compileStatus(step: L.buildStep(job.detail),
                                                 time: Self.clock(context.date.timeIntervalSince(job.stageStarted))))
                        } else if !job.detail.isEmpty {
                            Text(job.detail)
                        }
                        Spacer()
                        Text(L.elapsed(Self.clock(context.date.timeIntervalSince(job.started))))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                if job.stage == .compiling {
                    Text(L.compileHint).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .succeeded(let report):
                Text(L.summary(entries: report.entries, keys: report.searchKeys, seconds: report.seconds))
                    .font(.callout)
                Text(L.enableHint).font(.caption).foregroundStyle(.secondary)
                ForEach(report.warnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            case .failed(let message):
                Text(message).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            case .cancelled:
                EmptyView()
            }

            DisclosureGroup(L.log, isExpanded: $showLog) {
                ScrollView {
                    Text(job.log.suffix(400).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 140)
            }
            .font(.callout)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.07)))
    }

    /// `3:07`, or `1:02:45` from an hour on.
    static func clock(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private var title: String {
        switch job.status {
        case .running: return L.converting(job.name)
        case .succeeded: return L.finished(job.name)
        case .failed: return L.failed(job.name)
        case .cancelled: return L.cancel + " — " + job.name
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.status {
        case .running: ProgressView().controlSize(.small)
        case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "stop.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        switch job.status {
        case .running:
            Button(L.cancel) { model.cancelConversion() }
        case .succeeded:
            Button(L.openDictionaryApp) { model.openDictionaryApp() }
            Button(L.done) { model.dismissJob() }.buttonStyle(.borderedProminent)
        case .failed, .cancelled:
            Button(L.copyLog) { model.copyLog() }
            Button(L.close) { model.dismissJob() }
        }
    }

    private func stageLabel(_ stage: ConversionStage) -> some View {
        let current = stages.firstIndex(of: job.stage) ?? 0
        let index = stages.firstIndex(of: stage) ?? 0
        let symbol = index < current ? "checkmark.circle.fill" : (index == current ? "circle.dotted" : "circle")
        return Label(L.stage(stage.rawValue), systemImage: symbol)
            .font(.caption)
            .foregroundStyle(index <= current ? Color.primary : Color.secondary)
    }
}

struct DDKSetupView: View {
    @EnvironmentObject var model: AppModel
    @State private var choosingFolder = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(L.ddkTitle, systemImage: "hammer").font(.title2.weight(.semibold))
            Text(L.ddkBody).fixedSize(horizontal: false, vertical: true)

            if model.ddkDownloading {
                ProgressView(value: model.ddkProgress)
            }

            HStack {
                Button(L.ddkDownload) { model.downloadDDK() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.ddkDownloading)
                Button(L.ddkChoose) { choosingFolder = true }
                    .disabled(model.ddkDownloading)
            }
            Text(L.ddkChooseHint).font(.caption).foregroundStyle(.secondary)
            HStack {
                Link(L.applePage, destination: DDKToolkit.applePage).font(.caption)
                Text("·").foregroundStyle(.secondary)
                Link("nanoskript/dictionary-development-kit", destination: DDKToolkit.mirrorPage).font(.caption)
                Spacer()
                Button(L.cancel) { model.cancelDDKSetup() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.useDDKFolder(url) }
        }
    }
}
