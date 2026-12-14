import AppKit
import CoreServices
import FinderSync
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
        VStack(alignment: .leading, spacing: 14) {
            Label(ZipicL10n.string("finder.title"), systemImage: "cursorarrow.click.2").font(.headline)
            VStack(alignment: .leading, spacing: 7) {
                Text(ZipicL10n.string("finder.native.scope"))
                    .fixedSize(horizontal: false, vertical: true)
                Button(ZipicL10n.string("finder.native.enable")) {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
            }
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(ZipicL10n.string("finder.ratio"))
                    Text(ZipicL10n.format("finder.goal", String(FinderCompression.normalizedRatio(ratio))))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Picker(ZipicL10n.string("finder.ratio"), selection: $ratio) {
                    ForEach(FinderCompression.ratios, id: \.self) { option in
                        Text("\(option)×").tag(option)
                    }
                }
                .labelsHidden()
                .frame(width: 78)
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Text(ZipicL10n.string("finder.route"))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Button(ZipicL10n.string("finder.refresh")) {
                        registration = FinderRegistration.refresh(force: true)
                    }
                    if let registration {
                        Text(ZipicL10n.string(registration ? "finder.registered" : "finder.unavailable"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 438, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: ratio, initial: true) { _, newValue in
            FinderSharedRatio.publish(newValue)
        }
    }
}
