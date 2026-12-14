import AppKit
import Foundation
import Testing
@testable import TuyaCore

struct FinderNativeScopeTests {
    private let fm = FileManager.default

    @Test func supportsOnlyTwoFolderTreesAndFileSelections() throws {
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("zipic-finder-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let a = home.appendingPathComponent("Downloads/work/a.JPG", isDirectory: false)
        let b = home.appendingPathComponent("Pictures/photo.png", isDirectory: false)
        let pdf = home.appendingPathComponent("Downloads/test.pdf", isDirectory: false)
        let scope = FinderMenuScope(home: home)
        #expect(scope.directories.count == 2)
        #expect(scope.allowsMenu(for: [a, b]))
        #expect(scope.allowsMenu(for: [a, pdf]))
        #expect(!scope.allowsMenu(for: [pdf]))
        #expect(!scope.allowsMenu(for: []))
        for invalid in ["Desktop/a.jpg", "Downloads-other/a.jpg", "PicturesBackup/a.jpg", "Documents/a.jpg"] {
            let url = home.appendingPathComponent(invalid, isDirectory: false)
            #expect(!scope.allowsMenu(for: [a, url]))
        }
        #expect(!scope.allowsMenu(for: [home.appendingPathComponent("Downloads/folder.jpg", isDirectory: true)]))
        #expect(!scope.allowsMenu(for: [URL(string: "https://example.invalid/1.jpg")!]))
    }

    @Test func blocksSymlinksBeforeAnyImageRequest() async throws {
        // macOS /var and /tmp are aliases to /private. Use the canonical
        // synthetic test home, as the extension uses the account home.
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("zipic-native-" + UUID().uuidString, isDirectory: true)
        let chosen = home.appendingPathComponent("Downloads/samples", isDirectory: true)
        let outside = home.appendingPathComponent("Elsewhere", isDirectory: true)
        try fm.createDirectory(at: chosen, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        let image = outside.appendingPathComponent("not-mine.jpg")
        let sentinel = Data("unchanged".utf8)
        try sentinel.write(to: image)
        let linkedDir = chosen.appendingPathComponent("escape", isDirectory: true)
        try fm.createSymbolicLink(at: linkedDir, withDestinationURL: outside)
        let linkedFile = linkedDir.appendingPathComponent("not-mine.jpg", isDirectory: false)
        let scope = FinderMenuScope(home: home)
        #expect(scope.allowsMenu(for: [linkedFile]))
        #expect(!scope.safeInput(linkedFile))
        let job = FinderCompression.Batch(files: [linkedFile], action: .replace, ratio: 3,
                                          validateInput: { scope.safeInput($0) })
        let count = await job.run { _, _ in }
        #expect(count == 1)
        #expect(try Data(contentsOf: image) == sentinel)
        #expect(try fm.contentsOfDirectory(atPath: outside.path) == ["not-mine.jpg"])
    }

    @MainActor @Test func actionOrderAndAvailabilityMatchLegacyService() {
        let jpg = URL(fileURLWithPath: "/Users/placeholder/Pictures/甲.jpg")
        let jpeg = URL(fileURLWithPath: "/Users/placeholder/Pictures/b.JPEG")
        let png = URL(fileURLWithPath: "/Users/placeholder/Pictures/c.PNG")
        #expect(FinderActionMenu.commands(for: [jpg, jpeg]) == [.copy, .webP, .convert, .replace])
        #expect(FinderActionMenu.commands(for: [jpg, png]) == [.copy, .webP, .replace])
        #expect(FinderActionMenu.title(.convert, urls: [jpg, jpeg]).hasSuffix("JPG → PNG"))
        #expect(FinderActionMenu.title(.convert, urls: [png]).hasSuffix("PNG → JPG"))
    }
}
