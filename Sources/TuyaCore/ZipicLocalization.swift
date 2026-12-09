import Foundation

public enum ZipicL10n {
    public enum Language: String, Sendable {
        case simplified = "zh-Hans", traditional = "zh-Hant", english = "en"
    }

    /// Honor the OS and per-app language order. A region is not a language.
    public static func match(_ preferences: [String]) -> Language {
        for value in preferences {
            let parts = value.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
            switch parts.first {
            case "en": return .english
            case "zh":
                if parts.contains("hans") { return .simplified }
                if parts.contains("hant") { return .traditional }
                return parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) ? .traditional : .simplified
            default: continue
            }
        }
        return .simplified
    }

    public static let language = match(UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
    private static let table: Bundle = {
        // Use the native language directory in the shipped app, or SwiftPM's
        // resource bundle in development. No absolute build path in the app.
        if let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
           FileManager.default.fileExists(atPath: url.appendingPathComponent("Localizable.strings").path),
           let bundle = Bundle(url: url) { return bundle }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: language.rawValue, withExtension: "lproj"),
           let bundle = Bundle(url: url) { return bundle }
        #endif
        return Bundle.main
    }()

    public static func string(_ key: String) -> String {
        table.localizedString(forKey: key, value: nil, table: "Localizable")
    }

    public static func format(_ key: String, _ value: String) -> String {
        String(format: string(key), locale: Locale(identifier: language.rawValue), value)
    }

    public static var appName: String { string("app.name") }
    public static var dropFormats: String { string("formats") }
    public static func imageCount(_ count: Int) -> String {
        format(count == 1 ? "image.one" : "image.many", String(count))
    }
}
