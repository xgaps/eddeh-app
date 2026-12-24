import SwiftUI

/// The small icon at a text box's edge: the Eddeh mark, or a microphone
/// while Eddeh listens. A click opens the list (or stops listening); a
/// right-click can turn it off for the app.
struct TextBoxIcon: View {
    @ObservedObject var helper: TextBoxHelper
    @ObservedObject private var dictation = Dictation.shared
    @State private var hovering = false

    var body: some View {
        Button { helper.iconClicked() } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(helper.listOpen ? Color.accentColor.opacity(0.28) : (hovering ? Brand.round : Color.clear))
                if dictation.phase != .idle {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.accentColor)
                } else {
                    EddehMarkSmall(square: 5)
                }
            }
            .frame(width: TextBoxHelper.iconSize, height: TextBoxHelper.iconSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .tip(dictation.phase != .idle ? "Stop listening" : "Eddeh: clipboard, voice and passwords")
        .contextMenu {
            if let pid = helper.box?.pid, let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier {
                Button("Don't Show in \(app.localizedName ?? "This App")") { helper.exclude(id) }
            }
            Button("Turn Off Eddeh at Text Boxes") { helper.isOn = false }
        }
        .accessibilityLabel("Eddeh")
    }
}

/// The 2 × 2 keys of the Eddeh mark, the top-right one sky blue.
struct EddehMarkSmall: View {
    let square: CGFloat

    var body: some View {
        let gap = square * 0.3
        VStack(spacing: gap) {
            HStack(spacing: gap) { key(.primary.opacity(0.75)); key(Color(red: 0.2, green: 0.65, blue: 1)) }
            HStack(spacing: gap) { key(.primary.opacity(0.75)); key(.primary.opacity(0.75)) }
        }
    }

    private func key(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: square * 0.28).fill(color).frame(width: square, height: square)
    }
}

/// The compact list under the icon.
struct TextBoxList: View {
    @ObservedObject var helper: TextBoxHelper
    @ObservedObject private var dictation = Dictation.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if helper.box?.kind == .password {
                passwordPart
            } else {
                textPart
            }
        }
        .padding(4)
        .frame(width: TextBoxHelper.listWidth, alignment: .leading)
        .font(.system(size: 13))
    }

    // MARK: Password

    private var passwordPart: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                ListRow(help: "Paste this password") { helper.usePassword() } content: {
                    Text(helper.password)
                        .font(.system(size: 12.5, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ListRow(help: "Another password", width: 32) { helper.newPassword() } content: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                ListRow(help: helper.passwordCopied ? "Copied · cleared from the clipboard after a minute"
                                                    : "Copy this password · cleared from the clipboard after a minute",
                        width: 32) {
                    helper.copyPassword()
                } content: {
                    Image(systemName: helper.passwordCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(helper.passwordCopied ? .accentColor : .primary)
                        .frame(maxWidth: .infinity)
                }
            }
            Button { helper.passwordSettings() } label: {
                Text("Length and characters are set in Eddeh")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .underline(false)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .tip("Open Eddeh's password settings")
        }
    }

    // MARK: Clipboard and voice

    private var textPart: some View {
        let entries = helper.entries
        return VStack(alignment: .leading, spacing: 0) {
            if helper.offersVoice {
                ListRow(help: "Speak, then click the icon or press ⌃⌥O to stop") { helper.voice() } content: {
                    HStack(spacing: 9) {
                        Image(systemName: "mic")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 22)
                        Text("Type with your voice")
                        Spacer(minLength: 4)
                        Text("hold fn").font(.system(size: 11)).foregroundColor(.secondary)
                    }
                }
                Divider().padding(.horizontal, 8).padding(.vertical, 3)
            }
            if entries.isEmpty {
                Text("Nothing copied yet")
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            }
            ForEach(entries) { entry in
                ListRow(help: entry.formatted ? "Pastes as plain text · ⌥-click keeps its formatting" : nil) {
                    helper.paste(entry)
                } content: {
                    ClipLine(entry: entry, clips: helper.clips)
                }
            }
            if entries.contains(where: \.formatted) {
                Divider().padding(.horizontal, 8).padding(.vertical, 3)
                Toggle(isOn: $helper.keepFormatting) {
                    Text("Keep formatting").font(.system(size: 12)).foregroundColor(.secondary)
                    + Text(" · next paste").font(.system(size: 12)).foregroundColor(Color.secondary.opacity(0.7))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .tip("Or ⌥-click a row")
            }
        }
    }
}

/// One clipboard item: a small glyph or picture, its first line, and
/// where and when it was copied.
@MainActor
private struct ClipLine: View {
    let entry: TextBoxHelper.Entry
    let clips: ClipboardHistory?

    var body: some View {
        HStack(spacing: 9) {
            glyph.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 4) {
                    if let icon = appIcon {
                        Image(nsImage: icon).resizable().frame(width: 12, height: 12)
                            .accessibilityLabel(entry.item.appName ?? "")
                    }
                    Text(detail).font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var title: String {
        let item = entry.item
        if item.kind == .image { return item.title.replacingOccurrences(of: "Image", with: "Picture") }
        return item.title.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? item.title
    }

    /// The age, after the icon of the app it was copied from (Ahmed: "replace
    /// app name with it's icon"); the name only where the app isn't found.
    private var detail: String {
        var parts = [Ago.short(entry.item.copiedAt)]
        if appIcon == nil, let name = entry.item.appName { parts.insert(name, at: 0) }
        if entry.formatted { parts.append("Formatted") }
        return parts.joined(separator: " · ")
    }

    private var appIcon: NSImage? { BundleIcons.icon(for: entry.item.appBundleID) }

    @ViewBuilder private var glyph: some View {
        switch entry.look {
        case .image:
            if let name = entry.item.imageFile, let clips, let image = NSImage(contentsOf: clips.url(name)) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 16).clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                symbol("photo")
            }
        case .files: symbol("doc")
        case .email: symbol("envelope")
        case .link: symbol("link")
        case .text: symbol("text.alignleft")
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 12, weight: .medium)).foregroundColor(.secondary)
    }
}

/// Apps' icons by bundle id, looked up once.
@MainActor
enum BundleIcons {
    private static var cache: [String: NSImage] = [:]
    private static var missing: Set<String> = []

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID, !missing.contains(bundleID) else { return nil }
        if let icon = cache[bundleID] { return icon }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            missing.insert(bundleID)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        cache[bundleID] = icon
        return icon
    }
}

/// A row of the list: the whole row is the button, lighter under the
/// pointer.
private struct ListRow<Content: View>: View {
    var help: String?
    var width: CGFloat?
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        let button = Button(action: action) {
            content()
                .padding(.horizontal, 8)
                .frame(minHeight: 36)
                .frame(width: width)
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Brand.round : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        if let help { button.tip(help) } else { button }
    }
}

/// The switch in Enable: on, the icon shows at text boxes.
struct TextBoxSwitchButton: View {
    @ObservedObject private var helper = TextBoxHelper.shared

    var body: some View {
        SwitchButton(tool: ToolCatalog.textBoxes, isOn: helper.isOn, detail: detail) { helper.isOn.toggle() }
    }

    private var detail: String {
        guard helper.isOn else { return "Off" }
        return AXIsProcessTrusted() ? "On" : "Needs Click and paste for you"
    }
}

/// The switch card, for the home with `HomeLayout` = `cards`.
struct TextBoxModule: View {
    @ObservedObject private var helper = TextBoxHelper.shared

    var body: some View {
        SwitchCard(tool: ToolCatalog.textBoxes, isOn: helper.isOn, detail: helper.isOn ? "On" : "Off") {
            helper.isOn.toggle()
        }
    }
}
