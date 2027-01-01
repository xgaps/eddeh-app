import SwiftUI

/// Which Eddeh this is, from its Info.plist.
enum AppVersion {
    static var version: String { value("CFBundleShortVersionString") }
    static var build: String { value("CFBundleVersion") }
    /// "Version 0.2.4 (6)", as macOS's own About windows write it.
    static var text: String { "Version \(version) (\(build))" }

    private static func value(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
    }
}

/// Route `.about`, from the "i" beside the hand (Ahmed, 2026-12-22: "add
/// about page with version"): the app, its version and where it comes from.
struct AboutPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("About")
            AboutContent(version: AppVersion.text) { address in
                model.closePopover()
                if let url = URL(string: address) { NSWorkspace.shared.open(url) }
            }
        }
    }
}

struct AboutContent: View {
    let version: String
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Eddeh")
                        .font(.system(size: 20, weight: .semibold))
                    Text(version)
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                    Text("Every small tool, one icon. By gaps labs.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .padding(.top, 4)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)

            PanelSeparator()

            VStack(spacing: 0) {
                PanelActionRow("Website…") { open("https://eddeh.app") }
                PanelActionRow("What's New…") { open("https://github.com/xgaps/eddeh-app/releases") }
                PanelActionRow("Source Code…") { open("https://github.com/xgaps/eddeh-app") }
                PanelActionRow("Gaps Labs…") { open("https://gapslabs.co") }
            }
        }
    }
}
