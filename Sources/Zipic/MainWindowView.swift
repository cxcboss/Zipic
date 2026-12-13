import AppKit
import SwiftUI
import TuyaCore

struct MainWindowView: View {
  @ObservedObject var state: AppState
  @State private var isDropTarget = false

  var body: some View {
    VStack(spacing: 0) {
      contentArea
      Divider()
      actionBar
      Divider()
      if state.showExtendedSettings {
        GeometryReader { geo in
          ScrollView { settingsArea.frame(minHeight: geo.size.height, alignment: .top) }
        }
        .frame(maxHeight: ZipicTheme.Layout.settingsHeight)
      } else {
        settingsArea.padding(.bottom, ZipicTheme.Space.sm)
      }
    }
    .background(Color(nsColor: .windowBackgroundColor))
    .tint(ZipicTheme.accent)
    .dropDestination(for: URL.self) { urls, _ in
      let images = urls.filter { $0.isFileURL && AppState.isSupportedFile($0) }
      state.importFiles(with: images)
      return !images.isEmpty
    } isTargeted: {
      isDropTarget = $0
    }
    .alert(item: $state.prompt) { action in
      let cancel = Alert.Button.cancel(Text(AppStrings.cancel)) { state.prompt = nil }
      @MainActor func confirm(_ label: String) -> Alert.Button {
        .destructive(Text(label)) { state.confirm(action) }
      }
      switch action {
      case .overwrite:
        return Alert(
          title: Text(AppStrings.overwriteTitle), message: Text(AppStrings.overwriteDetail),
          primaryButton: confirm(AppStrings.overwrite), secondaryButton: cancel)
      case .clearBackups:
        return Alert(
          title: Text(AppStrings.clearTitle), message: Text(AppStrings.clearDetail),
          primaryButton: confirm(AppStrings.clearList), secondaryButton: cancel)
      case .restore:
        return Alert(
          title: Text(AppStrings.restoreTitle), primaryButton: confirm(AppStrings.restore),
          secondaryButton: cancel)
      case .notice(let message):
        return Alert(
          title: Text(AppStrings.alertTitle), message: Text(message),
          dismissButton: .default(Text(AppStrings.ok)))
      }
    }
  }

  private var contentArea: some View {
    ZStack {
      if state.jobs.isEmpty {
        Button(action: state.openImporter) {
          EmptyDropZone(isTargeted: isDropTarget)
        }
        .buttonStyle(WorkbenchButtonStyle())
        .accessibilityLabel(AppStrings.addImages)
      } else {
        ScrollView {
          LazyVStack(spacing: ZipicTheme.Space.md) {
            ForEach(state.jobs) { item in
              JobRowView(
                item: item, canRestore: !state.isBusy, restore: { state.requestRestore(item) },
                onReveal: {
                  if let url = item.outputURL {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                  }
                })
            }
          }
          .padding(ZipicTheme.Space.page)
        }
        .overlay(alignment: .center) {
          if isDropTarget {
            RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
              .fill(ZipicTheme.accent.opacity(0.1))
              .stroke(ZipicTheme.accent, style: ZipicTheme.dropOutline)
              .padding(ZipicTheme.Space.md)
              .allowsHitTesting(false)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ZipicTheme.surface)
  }

  private var actionBar: some View {
    HStack(spacing: ZipicTheme.Space.md) {
      Button(action: state.openImporter) {
        Label(AppStrings.addImages, systemImage: "plus.circle.fill")
          .font(ZipicTheme.TypeScale.body.weight(.medium))
      }
      .buttonStyle(WorkbenchButtonStyle())
      .keyboardShortcut("o")

      if !state.jobs.isEmpty {
        Text(state.summaryText)
          .lineLimit(1).monospacedDigit()
          .font(ZipicTheme.TypeScale.caption)
          .foregroundStyle(.secondary)
        if state.isCompressing && state.batchCount > 0 {
          ProgressView(value: Double(state.finishedCount), total: Double(state.batchCount))
            .progressViewStyle(.linear)
            .frame(maxWidth: ZipicTheme.Layout.progressWidth)
            .accessibilityLabel(AppStrings.processing)
            .layoutPriority(-1)
        }
      }

      Spacer(minLength: 0)
      Button(AppStrings.clearList, action: state.clearJobs)
        .disabled(state.jobs.isEmpty || state.isBusy)

      if state.isCompressing {
        Button(state.isStopping ? AppStrings.stopping : AppStrings.stop, action: state.stop)
          .disabled(state.isStopping)
      } else {
        Button(AppStrings.recompress, action: state.recompressAll)
          .disabled(state.jobs.isEmpty || state.isBusy)
      }
    }
    .controlSize(.large)
    .padding(.horizontal, ZipicTheme.Space.page)
    .padding(.vertical, ZipicTheme.Space.sm)
  }

  private var settingsArea: some View {
    VStack(spacing: ZipicTheme.Space.sm) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .top, spacing: ZipicTheme.Space.lg) {
          resizePanel
          compressionPanel
        }
        VStack(alignment: .leading, spacing: ZipicTheme.Space.md) {
          resizePanel
          compressionPanel
        }
      }
      .padding(.horizontal, ZipicTheme.Space.page)

      Button {
        state.showExtendedSettings.toggle()
      } label: {
        Label(
          state.showExtendedSettings ? AppStrings.collapseMore : AppStrings.expandMore,
          systemImage: state.showExtendedSettings ? "chevron.up" : "chevron.down"
        )
        .font(ZipicTheme.TypeScale.caption)
      }
      .buttonStyle(WorkbenchButtonStyle())
      .foregroundStyle(.secondary)

      if state.showExtendedSettings {
        VStack(spacing: ZipicTheme.Space.md) {
          GroupBox {
            RadioRow(
              title: AppStrings.outputFormat,
              options: OutputFormat.allCases,
              selection: state.setting(\.outputFormat)
            ) { format in
              format.displayName
            }
          } label: {
            Label(AppStrings.outputSection, systemImage: "photo")
          }

          GroupBox {
            VStack(alignment: .leading, spacing: ZipicTheme.Space.md) {
              RadioRow(
                title: AppStrings.savePath,
                options: SaveMode.allCases,
                selection: state.saveMode
              ) { mode in
                mode.displayName
              }

              if state.settings.saveMode == .customFolder {
                HStack(spacing: ZipicTheme.Space.md) {
                  Text(state.settings.customDirectory?.path ?? AppStrings.outputFolderMissing)
                    .font(ZipicTheme.TypeScale.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                  Spacer(minLength: 0)
                  Button(AppStrings.chooseFolder) {
                    state.chooseCustomFolder()
                  }
                  .fixedSize()
                }
              }
            }
          } label: {
            Label(AppStrings.saveSection, systemImage: "folder")
          }
        }
        .padding(.horizontal, ZipicTheme.Space.page)
        .padding(.bottom, ZipicTheme.Space.lg)
      }
    }
    .padding(.top, ZipicTheme.Space.lg)
  }
  private var resizePanel: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: ZipicTheme.Space.md) {
        HStack(spacing: ZipicTheme.Space.md) {
          LabeledInput(
            title: AppStrings.width, text: state.optionalIntBinding(\.maxWidth),
            placeholder: AppStrings.automatic)
          LabeledInput(
            title: AppStrings.height, text: state.optionalIntBinding(\.maxHeight),
            placeholder: AppStrings.automatic)
        }

        Toggle(AppStrings.keepAspectRatio, isOn: state.setting(\.keepAspectRatio))
          .toggleStyle(.checkbox)
          .frame(minHeight: ZipicTheme.control)
      }
      .frame(minWidth: ZipicTheme.Layout.resizeWidth, maxWidth: .infinity, alignment: .leading)
    } label: {
      Label(AppStrings.resizeSection, systemImage: "aspectratio")
    }
  }

  private var compressionPanel: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: ZipicTheme.Space.md) {
        RadioRow(
          title: AppStrings.compressionMethod,
          options: CompressionMode.allCases,
          selection: state.setting(\.compressionMode)
        ) { mode in
          mode.displayName
        }

        if state.settings.compressionMode == .quality {
          let strength = "\(Int(state.settings.qualityLevel)) / 10"
          HStack(spacing: ZipicTheme.Space.md) {
            Slider(value: state.setting(\.qualityLevel), in: 1...10, step: 1)
              .accessibilityLabel(CompressionMode.quality.displayName)
              .accessibilityValue(strength)
            Text(strength)
              .monospacedDigit().fixedSize()
              .font(ZipicTheme.TypeScale.caption.weight(.medium))
              .accessibilityHidden(true)
          }
          .frame(minHeight: ZipicTheme.control)
        } else {
          LabeledInput(
            title: AppStrings.targetSize, text: state.intBinding(\.targetSizeKB), placeholder: "KB",
            suffix: "KB")
        }
      }
      .frame(minWidth: ZipicTheme.Layout.compressionWidth, maxWidth: .infinity, alignment: .leading)
    } label: {
      Label(AppStrings.compressionSection, systemImage: "dial.medium")
    }
  }

}

/// Only custom, borderless actions need extra pointer feedback. Leave standard
/// command buttons, pickers and text fields native for keyboard and VoiceOver.
private struct WorkbenchButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false

  func makeBody(configuration: Configuration) -> some View {
    let pressed = enabled && configuration.isPressed
    configuration.label
      .padding(.horizontal, ZipicTheme.Space.xs)
      .frame(minWidth: ZipicTheme.control, minHeight: ZipicTheme.control)
      .background(
        Color.primary.opacity(enabled && hovered ? 0.05 : 0),
        in: RoundedRectangle(cornerRadius: ZipicTheme.Radius.sm, style: .continuous)
      )
      .contentShape(Rectangle())
      .opacity(!enabled ? 0.5 : pressed ? 0.85 : 1)
      .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
      .animation(reduceMotion ? nil : ZipicTheme.pressAnimation, value: pressed)
      .onHover { hovered = $0 }
  }
}

private struct EmptyDropZone: View {
  let isTargeted: Bool

  var body: some View {
    ViewThatFits(in: .vertical) {
      VStack(spacing: ZipicTheme.Space.md) {
        ZStack {
          RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
            .strokeBorder(
              isTargeted ? ZipicTheme.accent : Color.secondary.opacity(0.45),
              style: ZipicTheme.dropOutline
            )
            .frame(width: ZipicTheme.Layout.dropWidth, height: ZipicTheme.Layout.dropHeight)
          Image(systemName: "photo.badge.plus")
            .font(ZipicTheme.TypeScale.dropSymbol)
            .foregroundStyle(isTargeted ? ZipicTheme.accent : Color.secondary)
        }
        Text(AppStrings.dropToCompress).font(ZipicTheme.TypeScale.title)
        Text(ZipicL10n.dropFormats)
          .font(ZipicTheme.TypeScale.caption)
          .foregroundStyle(.secondary)
      }
      Label(AppStrings.dropToCompress, systemImage: "photo.badge.plus")
        .font(ZipicTheme.TypeScale.heading)
        .foregroundStyle(isTargeted ? ZipicTheme.accent : Color.primary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct JobRowView: View {
  @ObservedObject var item: CompressionItem
  let canRestore: Bool
  let restore: () -> Void
  let onReveal: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: ZipicTheme.Space.lg) {
      preview
      VStack(alignment: .leading, spacing: ZipicTheme.Space.sm) {
        HStack(alignment: .firstTextBaseline) {
          Text(item.sourceURL.lastPathComponent)
            .font(ZipicTheme.TypeScale.heading)
            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
          Spacer(minLength: ZipicTheme.Space.md)
          HStack(spacing: ZipicTheme.Space.sm) {
            Circle().fill(item.state.tint)
              .frame(width: ZipicTheme.Space.sm, height: ZipicTheme.Space.sm)
              .accessibilityHidden(true)
            Text(item.state.text)
              .font(ZipicTheme.TypeScale.caption.weight(.medium))
          }
          .fixedSize()
        }

        HStack(alignment: .top, spacing: ZipicTheme.Space.md) {
          MetricLabel(title: AppStrings.metricDimensions, value: item.dimensionsText)
          MetricLabel(title: AppStrings.metricOriginal, value: item.originalSizeText)
          MetricLabel(title: AppStrings.metricOutput, value: item.outputSizeText)
          MetricLabel(title: AppStrings.metricResult, value: item.savedText)
        }

        if let url = item.outputURL {
          HStack(spacing: ZipicTheme.Space.sm) {
            Text(url.path)
              .font(ZipicTheme.TypeScale.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle).textSelection(.enabled)
            Button(AppStrings.revealInFinder, action: onReveal)
              .font(ZipicTheme.TypeScale.caption)
              .buttonStyle(WorkbenchButtonStyle())
              .fixedSize()
          }
        }

        if let note = item.noteText, !note.isEmpty {
          Text(note)
            .font(ZipicTheme.TypeScale.caption)
            .foregroundStyle(.secondary).textSelection(.enabled)
        }

        if let point = item.restorePoint {
          Menu(AppStrings.originalFile) {
            Button(AppStrings.restore, action: restore).disabled(
              !canRestore || point.outputDigest == nil)
            Button(AppStrings.showBackup) {
              NSWorkspace.shared.activateFileViewerSelecting([point.backupURL])
            }
          }.fixedSize()
        }

        if case .failed(let message) = item.state {
          Text(message)
            .font(ZipicTheme.TypeScale.caption)
            .foregroundStyle(.red).textSelection(.enabled)
        }
      }
    }
    .padding(ZipicTheme.Space.lg)
    .background(
      ZipicTheme.card, in: RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
        .stroke(Color.primary.opacity(0.06), lineWidth: 1)
    )
  }

  @ViewBuilder
  private var preview: some View {
    Group {
      if let preview = item.preview {
        Image(nsImage: preview)
          .resizable()
          .scaledToFit()
      } else {
        ZStack {
          RoundedRectangle(cornerRadius: ZipicTheme.Radius.md, style: .continuous)
            .fill(Color.secondary.opacity(0.08))
          Image(systemName: "photo")
            .font(ZipicTheme.TypeScale.title)
            .foregroundStyle(.secondary)
        }
      }
    }
    .frame(width: ZipicTheme.thumb, height: ZipicTheme.thumb)
    .accessibilityHidden(true)
    .clipShape(RoundedRectangle(cornerRadius: ZipicTheme.Radius.md, style: .continuous))
  }
}

private struct MetricLabel: View {
  let title: String
  let value: String

  var body: some View {
    VStack(alignment: .leading, spacing: ZipicTheme.Space.xs) {
      Text(title)
        .font(ZipicTheme.TypeScale.caption)
        .foregroundStyle(.secondary)
      Text(value).monospacedDigit().textSelection(.enabled)
        .font(ZipicTheme.TypeScale.caption.weight(.medium))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct LabeledInput: View {
  let title: String
  @Binding var text: String
  let placeholder: String
  var suffix: String?

  var body: some View {
    HStack(spacing: ZipicTheme.Space.sm) {
      Text(title)
        .font(ZipicTheme.TypeScale.body)
      TextField(placeholder, text: $text)
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .frame(minWidth: ZipicTheme.Layout.inputMin, idealWidth: ZipicTheme.Layout.inputIdeal,
               maxWidth: ZipicTheme.Layout.inputMax)
        .accessibilityLabel(title)
      if let suffix {
        Text(suffix)
          .foregroundStyle(.secondary)
      }
    }
  }
}

private struct RadioRow<Option: Hashable>: View {
  let title: String
  let options: [Option]
  @Binding var selection: Option
  let label: (Option) -> String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      picker.pickerStyle(.radioGroup).horizontalRadioGroupLayout().fixedSize()
      picker.pickerStyle(.menu)
    }
    .frame(maxWidth: .infinity, minHeight: ZipicTheme.control, alignment: .leading)
  }

  private var picker: some View {
    Picker(title, selection: $selection) {
      ForEach(options, id: \.self) { option in
        Text(label(option)).tag(option)
      }
    }
    .labelsHidden()
    .accessibilityLabel(title)
    .font(ZipicTheme.TypeScale.body)
  }
}
