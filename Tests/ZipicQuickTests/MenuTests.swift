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

extension FinderMenuTests {
    /// Opt in on a WindowServer runner only. Separate UI preparation from
    /// Finder cold launch, compositor time and the compression itself.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ZIPIC_PROFILE_FINDER"] == "1"))
    func appKitFeedbackDoesNotTakeFocusOrLeaveAWindow() throws {
        let app = NSApplication.shared
        _ = try #require(NSScreen.main)
        let service = QuickService()
        let focus = app.keyWindow
        let hud = ProgressHUD()
        for iteration in 1...2 {
            let start = ProcessInfo.processInfo.systemUptime
            let menu = service.makeMenu(for: [URL(fileURLWithPath: "/tmp/appkit-sample.png")])
            let shown = ProcessInfo.processInfo.systemUptime
            #expect(menu.items.count == 5)
            hud.show(total: 3)
            let ordered = ProcessInfo.processInfo.systemUptime
            defer { hud.dismiss() }
            let panel = try #require(app.windows.first { $0.isVisible && $0 is NSPanel && $0.ignoresMouseEvents })
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            #expect(app.keyWindow === focus)
            hud.advance(1, total: 3)
            hud.dismiss()
            #expect(!panel.isVisible)
            #expect(app.keyWindow === focus)
            print("Finder probe: \(iteration) menu build \((shown - start) * 1000) ms, feedback order \((ordered - shown) * 1000) ms")
        }
    }
}
