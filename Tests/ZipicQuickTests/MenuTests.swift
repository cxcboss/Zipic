import AppKit
import Testing
import TuyaCore
@testable import ZipicQuick

@MainActor
struct FinderMenuTests {
    @Test func actualMenuUsesOnlyOneConditionalItem() {
        _ = NSApplication.shared
        let service = QuickService()
        let jpg = URL(fileURLWithPath: "/tmp/苹果.JPG"), jpeg = URL(fileURLWithPath: "/tmp/2.jpeg")
        let png = URL(fileURLWithPath: "/tmp/3.PnG"), bmp = URL(fileURLWithPath: "/tmp/4.bmp")
        let text = URL(fileURLWithPath: "/tmp/notes.txt")
        for selection in [[jpg], [jpg, jpeg], [png], [jpg, png], [jpg, text], [bmp]] {
            let menu = service.makeMenu(for: selection)
            let keys = menu.items.compactMap { $0.representedObject as? String }
            let expected = [[jpg], [jpg, jpeg], [png]].contains(selection)
            #expect(keys == (expected ? ["copy", "webP", "convert", "replace"] : ["copy", "webP", "replace"]))
            #expect(menu.items.last?.representedObject as? String == "replace")
            if expected {
                let direction = selection.first == png ? "PNG → JPG" : "JPG → PNG"
                #expect(menu.items[2].title.contains(direction))
            }
        }
        #expect(service.responds(to: NSSelectorFromString("zipicQuick:userData:error:")))
        #expect(!service.applicationShouldOpenUntitledFile(.shared))
    }

    @Test func servicesReadsWholePasteboardAndNeverConvertsRemoteURLs() {
        _ = NSApplication.shared
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let files = ["图 缩.jpg", "A.JPEG", "b#1.png"].map { URL(fileURLWithPath: "/tmp/" + $0) }
        let ok = pb.writeObjects(files.map { $0 as NSURL })
        #expect(ok)
        #expect(QuickService.files(from: pb) == files)
        pb.clearContents()
        pb.writeObjects([NSURL(string: "https://example.invalid/1.jpg")!])
        #expect(QuickService.files(from: pb).isEmpty)
    }

    @Test func failuresCountFailedNotAttempted() {
        #expect(QuickService.failureTitle(count: 1, total: 1) == ZipicL10n.string("finder.failed"))
        let title = QuickService.failureTitle(count: 2, total: 15)
        #expect(title.contains("2"))
        #expect(!title.contains("15"))
    }
}
