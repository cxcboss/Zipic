import Foundation
import TuyaCore

enum AppStrings {
    static var appName: String { ZipicL10n.appName }
    static var alertTitle: String { ZipicL10n.text("未能完成", "Couldn’t Complete") }
    static var ok: String { ZipicL10n.text("好", "OK") }
    static var cancel: String { ZipicL10n.text("取消", "Cancel") }
    static var addImages: String { ZipicL10n.text("添加图片", "Add Images") }
    static var clearList: String { ZipicL10n.text("清空", "Clear") }
    static var recompress: String { ZipicL10n.text("再次压缩", "Compress Again") }
    static var stop: String { ZipicL10n.text("停止", "Stop") }
    static var stopping: String { ZipicL10n.text("正在停止", "Stopping") }
    static var width: String { ZipicL10n.text("宽", "Width") }
    static var height: String { ZipicL10n.text("高", "Height") }
    static var automatic: String { ZipicL10n.text("自动", "Auto") }
    static var keepAspectRatio: String { ZipicL10n.text("锁定比例", "Keep Aspect Ratio") }
    static var settings: String { ZipicL10n.text("压缩设置", "Compression Settings") }
    static var compressionMethod: String { ZipicL10n.text("压缩方式", "Compression") }
    static var targetSize: String { ZipicL10n.text("目标大小", "Target Size") }
    static var outputFormat: String { ZipicL10n.text("格式", "Format") }
    static var savePath: String { ZipicL10n.text("保存到", "Save To") }
    static var chooseFolder: String { ZipicL10n.text("选择文件夹", "Choose Folder") }
    static var dropToCompress: String { ZipicL10n.text("拖入图片开始压缩", "Drop Images to Compress") }
    static var metricDimensions: String { ZipicL10n.text("尺寸", "Dimensions") }
    static var metricOriginal: String { ZipicL10n.text("原始", "Original") }
    static var metricOutput: String { ZipicL10n.text("输出", "Output") }
    static var metricResult: String { ZipicL10n.text("变化", "Change") }
    static var revealInFinder: String { ZipicL10n.text("在访达中显示", "Show in Finder") }
    static var pending: String { ZipicL10n.text("等待", "Queued") }
    static var processing: String { ZipicL10n.text("压缩中", "Compressing") }
    static var completed: String { ZipicL10n.text("已完成", "Done") }
    static var failed: String { ZipicL10n.text("失败", "Failed") }
    static var cancelled: String { ZipicL10n.text("已停止", "Stopped") }
    static var kept: String { ZipicL10n.text("保留原图", "Original Kept") }
    static var restored: String { ZipicL10n.text("已还原", "Restored") }
    static var restoring: String { ZipicL10n.text("还原中", "Restoring") }
    static var originalFile: String { ZipicL10n.text("原图", "Original File") }
    static var restore: String { ZipicL10n.text("还原原图", "Restore Original") }
    static var showBackup: String { ZipicL10n.text("显示备份", "Show Backup") }
    static var restoreTitle: String { ZipicL10n.text("还原这张原图？", "Restore This Original?") }
    static var overwriteTitle: String { ZipicL10n.text("允许覆盖原图？", "Allow Replacing Originals?") }
    static var overwriteDetail: String { ZipicL10n.text("退出后将不能还原。", "Recovery is only available in this session.") }
    static var overwrite: String { ZipicL10n.text("允许覆盖", "Allow Replacement") }
    static var clearTitle: String { ZipicL10n.text("清空列表和备份？", "Clear List and Backups?") }
    static var clearDetail: String { ZipicL10n.text("清空后将不能还原。", "Clearing the list removes its recovery copies.") }
    static var addImagesPanelTitle: String { addImages }
    static var chooseOutputFolderTitle: String { chooseFolder }
    static func progress(_ finished: Int, _ total: Int) -> String { "\(finished) / \(total)" }

    static func sizeChange(original: Int64, output: Int64) -> String {
        guard original > 0, output != original else { return "—" }
        let delta = abs(Double(output - original) / Double(original) * 100)
        let amount = delta < 1 ? "<1%" : delta.formatted(.number.precision(.fractionLength(0))) + "%"
        return output < original
            ? ZipicL10n.text("减少 \(amount)", "\(amount) smaller")
            : ZipicL10n.text("增加 \(amount)", "\(amount) larger")
    }
}
