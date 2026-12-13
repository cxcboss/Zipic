import Foundation
import TuyaCore

enum AppStrings {
    static var resizeSection: String { ZipicL10n.string("resize") }
    static var compressionSection: String { ZipicL10n.string("compression.panel") }
    static var collapseMore: String { ZipicL10n.string("hide.more.settings") }
    static var expandMore: String { ZipicL10n.string("show.more.settings") }
    static var outputSection: String { ZipicL10n.string("output.section") }
    static var outputFolderMissing: String { ZipicL10n.string("no.output.folder.selected") }
    static var saveSection: String { ZipicL10n.string("saving") }
    static var appName: String { ZipicL10n.appName }
    static var checkUpdates: String { ZipicL10n.string("update.check") }
    static var checkingUpdates: String { ZipicL10n.string("update.checking") }
    static var updateNow: String { ZipicL10n.string("update.now") }
    static var updateLater: String { ZipicL10n.string("update.later") }
    static var currentVersion: String { ZipicL10n.string("update.current") }
    static var updateFailed: String { ZipicL10n.string("update.failed") }
    static var openUpdateFailed: String { ZipicL10n.string("update.browser.failed") }
    static func updateAvailable(_ version: String) -> String { ZipicL10n.format("update.available", version) }
    static var alertTitle: String { ZipicL10n.string("couldn.t.complete") }
    static var ok: String { ZipicL10n.string("ok") }
    static var cancel: String { ZipicL10n.string("cancel") }
    static var addImages: String { ZipicL10n.string("add.images") }
    static var clearList: String { ZipicL10n.string("clear.list") }
    static var recompress: String { ZipicL10n.string("compress.again") }
    static var stop: String { ZipicL10n.string("stop") }
    static var stopping: String { ZipicL10n.string("stopping") }
    static var width: String { ZipicL10n.string("width") }
    static var height: String { ZipicL10n.string("height") }
    static var automatic: String { ZipicL10n.string("auto") }
    static var keepAspectRatio: String { ZipicL10n.string("keep.aspect.ratio") }
    static var compressionMethod: String { ZipicL10n.string("compression.mode") }
    static var targetSize: String { ZipicL10n.string("target.size") }
    static var outputFormat: String { ZipicL10n.string("output.format") }
    static var savePath: String { ZipicL10n.string("save.to") }
    static var chooseFolder: String { ZipicL10n.string("choose.folder") }
    static var dropToCompress: String { ZipicL10n.string("drop.images.to.compress") }
    static var metricDimensions: String { ZipicL10n.string("dimensions") }
    static var metricOriginal: String { ZipicL10n.string("original.size") }
    static var metricOutput: String { ZipicL10n.string("output.size") }
    static var metricResult: String { ZipicL10n.string("change") }
    static var revealInFinder: String { ZipicL10n.string("show.in.finder") }
    static var pending: String { ZipicL10n.string("queued") }
    static var processing: String { ZipicL10n.string("compressing") }
    static var completed: String { ZipicL10n.string("done") }
    static var failed: String { ZipicL10n.string("failed") }
    static var cancelled: String { ZipicL10n.string("stopped") }
    static var kept: String { ZipicL10n.string("original.kept") }
    static var restored: String { ZipicL10n.string("restored") }
    static var restoring: String { ZipicL10n.string("restoring") }
    static var originalFile: String { ZipicL10n.string("original.file") }
    static var restore: String { ZipicL10n.string("restore.original") }
    static var showBackup: String { ZipicL10n.string("show.backup") }
    static var restoreTitle: String { ZipicL10n.string("restore.this.original") }
    static var overwriteTitle: String { ZipicL10n.string("allow.replacing.originals") }
    static var overwriteDetail: String { ZipicL10n.string("recovery.is.only.available.in.this.session") }
    static var overwrite: String { ZipicL10n.string("allow.replacement") }
    static var clearTitle: String { ZipicL10n.string("clear.list.and.backups") }
    static var clearDetail: String { ZipicL10n.string("clearing.the.list.removes.its.recovery.copies") }
    static var addImagesPanelTitle: String { addImages }
    static var chooseOutputFolderTitle: String { chooseFolder }
    static func progress(_ finished: Int, _ total: Int) -> String { "\(finished) / \(total)" }

    static func sizeChange(original: Int64, output: Int64) -> String {
        guard original > 0, output != original else { return "—" }
        let delta = abs(Double(output - original) / Double(original) * 100)
        let amount = delta < 1 ? "<1%" : delta.formatted(.number.precision(.fractionLength(0))) + "%"
        return output < original
            ? ZipicL10n.format("smaller", amount)
            : ZipicL10n.format("larger", amount)
    }
}
