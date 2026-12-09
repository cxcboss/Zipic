import AppKit
import SwiftUI
import TuyaCore

private typealias S = ZipicTheme.Space
private typealias T = ZipicTheme.TypeScale

struct MainWindowView: View {
    @ObservedObject var state: AppState
    @State private var dropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            actions
            Divider()
            ZStack {
                if state.jobs.isEmpty {
                    VStack(spacing: S.lg) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: ZipicTheme.thumb, weight: .light))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(AppStrings.dropToCompress).font(T.title)
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: S.sm) {
                            ForEach(state.jobs) { item in
                                JobRow(item: item, canRestore: !state.isBusy, restore: { state.requestRestore(item) })
                            }
                        }
                        .padding(S.lg)
                    }
                }
                if dropTarget {
                    RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg)
                        .fill(ZipicTheme.accent.opacity(0.08))
                        .strokeBorder(ZipicTheme.accent, style: .init(lineWidth: 2, dash: [8, 8]))
                        .padding(S.sm)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            settings
        }
        .background(ZipicTheme.surface)
        .tint(ZipicTheme.accent)
        .dropDestination(for: URL.self) { urls, _ in
            let images = urls.filter { $0.isFileURL && AppState.isSupportedFile($0) }
            state.importFiles(with: images)
            return !images.isEmpty
        } isTargeted: { dropTarget = $0 }
        .alert(item: $state.prompt) { action in
            let cancel = Alert.Button.cancel(Text(AppStrings.cancel)) { state.prompt = nil }
            @MainActor func confirm(_ label: String) -> Alert.Button {
                .destructive(Text(label)) { state.confirm(action) }
            }
            switch action {
            case .overwrite:
                return Alert(title: Text(AppStrings.overwriteTitle), message: Text(AppStrings.overwriteDetail),
                             primaryButton: confirm(AppStrings.overwrite), secondaryButton: cancel)
            case .clearBackups:
                return Alert(title: Text(AppStrings.clearTitle), message: Text(AppStrings.clearDetail),
                             primaryButton: confirm(AppStrings.clearList), secondaryButton: cancel)
            case .restore:
                return Alert(title: Text(AppStrings.restoreTitle), primaryButton: confirm(AppStrings.restore), secondaryButton: cancel)
            case let .notice(message):
                return Alert(title: Text(AppStrings.alertTitle), message: Text(message), dismissButton: .default(Text(AppStrings.ok)))
            }
        }
    }

    private var actions: some View {
        HStack(spacing: S.sm) {
            Button(action: state.openImporter) { Label(AppStrings.addImages, systemImage: "plus") }
                .keyboardShortcut("o")
                .frame(minHeight: ZipicTheme.control)
            Spacer(minLength: S.sm)
            if !state.jobs.isEmpty {
                Text(state.summaryText)
                    .font(T.caption).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(state.isCompressing ? "\(AppStrings.processing) \(state.summaryText)" : state.summaryText)
                if state.isCompressing {
                    Button(state.isStopping ? AppStrings.stopping : AppStrings.stop, action: state.stop)
                        .disabled(state.isStopping)
                } else {
                    Button(AppStrings.recompress, action: state.recompressAll)
                        .disabled(state.isBusy)
                }
                Button(AppStrings.clearList, action: state.clearJobs).disabled(state.isBusy)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, S.lg).padding(.vertical, S.sm)
    }

    private var settings: some View {
        DisclosureGroup(isExpanded: $state.showExtendedSettings) {
            VStack(alignment: .leading, spacing: S.sm) {
                HStack(spacing: S.sm) {
                    NativeChoice(title: AppStrings.compressionMethod, options: CompressionMode.allCases,
                                 selection: state.setting(\.compressionMode), name: { $0.displayName })
                    if state.settings.compressionMode == .quality {
                        Slider(value: state.setting(\.qualityLevel), in: 1...10, step: 1)
                            .accessibilityLabel(AppStrings.compressionMethod)
                        Text("\(Int(state.settings.qualityLevel)) / 10").font(T.caption).monospacedDigit()
                    } else {
                        NumberField(title: AppStrings.targetSize, value: state.intBinding(\.targetSizeKB), unit: "KB")
                    }
                }
                HStack(spacing: S.md) {
                    NumberField(title: AppStrings.width, value: state.optionalIntBinding(\.maxWidth))
                    NumberField(title: AppStrings.height, value: state.optionalIntBinding(\.maxHeight))
                    Toggle(AppStrings.keepAspectRatio, isOn: state.setting(\.keepAspectRatio))
                        .toggleStyle(.checkbox).fixedSize()
                    Spacer(minLength: 0)
                }
                HStack(spacing: S.lg) {
                    NativeChoice(title: AppStrings.outputFormat, options: OutputFormat.allCases,
                                 selection: state.setting(\.outputFormat), name: { $0.displayName })
                    NativeChoice(title: AppStrings.savePath, options: SaveMode.allCases,
                                 selection: state.saveMode, name: { $0.displayName })
                    Spacer(minLength: 0)
                }
                if state.settings.saveMode == .customFolder {
                    HStack(spacing: S.sm) {
                        Button(AppStrings.chooseFolder, action: state.chooseCustomFolder)
                        if let directory = state.settings.customDirectory {
                            Text(directory.path).font(T.caption).lineLimit(1)
                                .truncationMode(.middle).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
            .font(T.body).padding(.top, S.sm)
        } label: {
            Label(AppStrings.settings, systemImage: "slider.horizontal.3").font(T.body)
                .frame(minHeight: ZipicTheme.control)
        }
        .padding(.horizontal, S.lg).padding(.vertical, S.sm)
    }
}

private struct JobRow: View {
    @ObservedObject var item: CompressionItem
    let canRestore: Bool
    let restore: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: S.md) {
            ZStack {
                RoundedRectangle(cornerRadius: ZipicTheme.Radius.md).fill(ZipicTheme.surface)
                if let preview = item.preview {
                    Image(nsImage: preview).resizable().scaledToFit()
                } else {
                    Image(systemName: "photo").font(T.heading).foregroundStyle(.secondary)
                }
            }
            .frame(width: ZipicTheme.thumb, height: ZipicTheme.thumb)
            .clipShape(RoundedRectangle(cornerRadius: ZipicTheme.Radius.md))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: S.sm) {
                HStack(spacing: S.sm) {
                    Text(item.sourceURL.lastPathComponent).font(T.heading)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer(minLength: S.sm)
                    Text(item.state.text).font(T.caption).foregroundStyle(item.state.tint).fixedSize()
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: S.sm, alignment: .leading)],
                          alignment: .leading, spacing: S.xs) {
                    metric(AppStrings.metricDimensions, item.dimensionsText)
                    metric(AppStrings.metricOriginal, item.originalSizeText)
                    metric(AppStrings.metricOutput, item.outputSizeText)
                    metric(AppStrings.metricResult, item.savedText)
                }
                if let url = item.outputURL {
                    HStack(spacing: S.sm) {
                        Text(url.path).font(T.caption).foregroundStyle(.secondary).lineLimit(1)
                            .truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                            Image(systemName: "folder").frame(minWidth: ZipicTheme.control, minHeight: ZipicTheme.control)
                        }.buttonStyle(.borderless).accessibilityLabel(AppStrings.revealInFinder)
                    }
                }
                if let note = item.noteText, !note.isEmpty {
                    Text(note).font(T.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if case let .failed(reason) = item.state {
                    Text(reason).font(T.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                if let point = item.restorePoint {
                    Menu(AppStrings.originalFile) {
                        Button(AppStrings.restore, action: restore).disabled(!canRestore || point.outputDigest == nil)
                        Button(AppStrings.showBackup) { NSWorkspace.shared.activateFileViewerSelecting([point.backupURL]) }
                    }.fixedSize().frame(minHeight: ZipicTheme.control)
                }
            }
        }
        .padding(S.md)
        .background(ZipicTheme.card, in: RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg))
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: S.xs) {
            Text(title).font(T.caption).foregroundStyle(.secondary)
            Text(value).font(T.caption).monospacedDigit().textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct NativeChoice<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let name: (Option) -> String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(options, id: \.self) { option in Text(name(option)).tag(option) }
        }.pickerStyle(.menu).fixedSize().frame(minHeight: ZipicTheme.control)
    }
}

private struct NumberField: View {
    let title: String
    @Binding var value: String
    var unit: String?

    var body: some View {
        HStack(spacing: S.sm) {
            Text(title)
            TextField(AppStrings.automatic, text: $value)
                .accessibilityLabel(title).textFieldStyle(.roundedBorder).monospacedDigit()
                .frame(minWidth: 48, idealWidth: 64, maxWidth: 88)
            if let unit { Text(unit).font(T.caption).foregroundStyle(.secondary) }
        }
        .frame(minHeight: ZipicTheme.control)
    }
}
