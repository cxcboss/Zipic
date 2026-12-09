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
        .frame(maxHeight: 310)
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
        EmptyDropZone(isTargeted: isDropTarget, subtitle: ZipicL10n.dropFormats)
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
              .fill(Color.accentColor.opacity(0.1))
              .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [10, 10]))
              .padding(ZipicTheme.Space.xxl)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var actionBar: some View {
    HStack(spacing: ZipicTheme.Space.lg) {
      Button {
        state.openImporter()
      } label: {
        Label(AppStrings.addImages, systemImage: "plus.square")
          .font(ZipicTheme.TypeScale.body)
      }
      .buttonStyle(.link)
      .keyboardShortcut("o")

      Text(state.summaryText)
        .lineLimit(1).monospacedDigit()
        .font(ZipicTheme.TypeScale.caption)
        .foregroundStyle(.secondary)

      Spacer()

      Button(AppStrings.clearList) {
        state.clearJobs()
      }
      .disabled(state.jobs.isEmpty || state.isBusy)

      if state.isCompressing {
        Button(state.isStopping ? AppStrings.stopping : AppStrings.stop, action: state.stop)
          .disabled(state.isStopping)
      } else {
        Button(AppStrings.recompress, action: state.recompressAll)
          .disabled(state.jobs.isEmpty || state.isBusy)
      }
    }
    .padding(.horizontal, ZipicTheme.Space.page)
    .padding(.vertical, ZipicTheme.Space.md)
  }

  private var settingsArea: some View {
    VStack(spacing: ZipicTheme.Space.md) {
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
        withAnimation(.easeInOut(duration: 0.18)) {
          state.showExtendedSettings.toggle()
        }
      } label: {
        Label(
          state.showExtendedSettings ? AppStrings.collapseMore : AppStrings.expandMore,
          systemImage: state.showExtendedSettings ? "chevron.up" : "chevron.down"
        )
        .font(ZipicTheme.TypeScale.caption)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.secondary)

      if state.showExtendedSettings {
        VStack(spacing: ZipicTheme.Space.lg) {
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
                  Spacer(minLength: 0)
                  Button(AppStrings.chooseFolder) {
                    state.chooseCustomFolder()
                  }
                }
              }
            }
          } label: {
            Label(AppStrings.saveSection, systemImage: "folder")
          }
        }
        .padding(.horizontal, ZipicTheme.Space.page)
        .padding(.bottom, ZipicTheme.Space.lg)
        .transition(.move(edge: .bottom).combined(with: .opacity))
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
      }
      .frame(minWidth: 206, maxWidth: .infinity, alignment: .leading)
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
          VStack(alignment: .leading, spacing: ZipicTheme.Space.sm) {
            Slider(value: state.setting(\.qualityLevel), in: 1...10, step: 1)
              .accessibilityLabel(AppStrings.compressionSection)
            HStack {
              Text("1")
              Spacer()
              Text("\(Int(state.settings.qualityLevel))")
                .font(ZipicTheme.TypeScale.caption.weight(.medium))
              Spacer()
              Text("10")
            }
            .font(ZipicTheme.TypeScale.caption)
            .foregroundStyle(.secondary)
          }
        } else {
          LabeledInput(
            title: AppStrings.targetSize, text: state.intBinding(\.targetSizeKB), placeholder: "KB",
            suffix: "KB")
        }
      }
      .frame(minWidth: 238, maxWidth: .infinity, alignment: .leading)
    } label: {
      Label(AppStrings.compressionSection, systemImage: "dial.medium")
    }
  }

}

private struct EmptyDropZone: View {
  let isTargeted: Bool
  let subtitle: String

  var body: some View {
    VStack(spacing: ZipicTheme.Space.md) {
      ZStack {
        RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
          .strokeBorder(
            isTargeted ? Color.accentColor : Color.secondary.opacity(0.45),
            style: StrokeStyle(lineWidth: 2, dash: [10, 10])
          )
          .frame(width: 152, height: 120)
        Image(systemName: "photo.badge.plus")
          .font(.system(size: 60, weight: .light))
          .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary)
      }
      Text(AppStrings.dropToCompress)
        .font(ZipicTheme.TypeScale.title)
      Text(subtitle)
        .font(ZipicTheme.TypeScale.body)
        .foregroundStyle(.secondary)
    }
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
          Spacer(minLength: 12)
          Text(item.state.text)
            .font(ZipicTheme.TypeScale.caption.weight(.medium))
            .foregroundStyle(item.state.tint)
        }

        HStack(spacing: ZipicTheme.Space.lg) {
          MetricLabel(title: AppStrings.metricDimensions, value: item.dimensionsText)
          MetricLabel(title: AppStrings.metricOriginal, value: item.originalSizeText)
          MetricLabel(title: AppStrings.metricOutput, value: item.outputSizeText)
          MetricLabel(title: AppStrings.metricResult, value: item.savedText)
        }

        if let url = item.outputURL {
          Text(url.path)
            .font(ZipicTheme.TypeScale.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle).textSelection(.enabled)
        }

        if let note = item.noteText, !note.isEmpty {
          Text(note)
            .font(ZipicTheme.TypeScale.caption)
            .foregroundStyle(.secondary)
        }

        if item.outputURL != nil {
          Button(AppStrings.revealInFinder, action: onReveal)
            .font(ZipicTheme.TypeScale.caption)
            .buttonStyle(.link)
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
      .regularMaterial, in: RoundedRectangle(cornerRadius: ZipicTheme.Radius.lg, style: .continuous)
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
            .font(.system(size: 22))
            .foregroundStyle(.secondary)
        }
      }
    }
    .frame(width: 88, height: 88)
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
        .frame(minWidth: 48, idealWidth: 92, maxWidth: 120)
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
    HStack(alignment: .center, spacing: ZipicTheme.Space.md) {
      Text(title)
        .font(ZipicTheme.TypeScale.body)
        .fixedSize()

      ForEach(options, id: \.self) { option in
        Button {
          selection = option
        } label: {
          HStack(spacing: ZipicTheme.Space.sm) {
            Image(systemName: selection == option ? "largecircle.fill.circle" : "circle")
              .foregroundStyle(selection == option ? Color.accentColor : Color.secondary)
            Text(label(option))
              .foregroundStyle(.primary)
          }
          .font(ZipicTheme.TypeScale.body)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == option ? [.isSelected] : [])
      }

      Spacer(minLength: 0)
    }
  }
}
