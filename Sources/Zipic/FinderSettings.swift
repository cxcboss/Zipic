import AppKit
import CoreServices
import SwiftUI
import TuyaCore

enum FinderRegistration {
    /// Register just this signed helper; no files in ~/Library/Services, no
    /// login item and no directory-wide Finder Sync monitoring.
    @MainActor @discardableResult
    static func refresh(force: Bool = false) -> Bool {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ZipicQuick.app")
        guard let info = Bundle(url: helper),
              info.bundleIdentifier == QuickPreferences.appDomain + ".quick" else { return false }
        let key = "Zipic.FinderRegistration"
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let marker = version + ":" + helper.path
        if !force, UserDefaults.standard.string(forKey: key) == marker { return true }
        guard LSRegisterURL(helper as CFURL, true) == noErr else { return false }
        NSUpdateDynamicServices()
        UserDefaults.standard.set(marker, forKey: key)
        return true
    }
}

struct FinderSettings: View {
    @AppStorage(FinderCompression.settingKey) private var ratio = FinderCompression.defaultRatio
    @State private var registration: Bool?

    var body: some View {
        Form {
            Section {
                Picker(ZipicL10n.string("finder.ratio"), selection: $ratio) {
                    ForEach(FinderCompression.ratios, id: \.self) { option in
                        Text("\(option)×").tag(option)
                    }
                }
                .fixedSize()
                Text(ZipicL10n.format("finder.goal", String(FinderCompression.normalizedRatio(ratio))))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text(ZipicL10n.string("finder.title"))
            }
            Section {
                HStack {
                    Button(ZipicL10n.string("finder.refresh")) {
                        registration = FinderRegistration.refresh(force: true)
                    }
                    if let registration {
                        Text(ZipicL10n.string(registration ? "finder.registered" : "finder.unavailable"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(ZipicL10n.string("finder.route")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 410, height: 242)
    }
}
