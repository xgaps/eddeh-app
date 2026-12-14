import AppKit
import SwiftUI

/// The switch card in the right column: the round button turns the bar on
/// and off; the title opens the Text Actions panel.
struct TextActionsModule: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var actions: TextActions

    private var detail: String {
        guard actions.isOn else { return "Off" }
        return Translator.support == .inline ? "To \(Translator.name(actions.target))" : "On"
    }

    var body: some View {
        SwitchCard(tool: ToolCatalog.textActions, isOn: actions.isOn, detail: detail,
                   open: { model.go(.textActions) }) { actions.isOn.toggle() }
    }
}

/// Settings: on or off, the language to translate to, and apps where the
/// bar never shows.
struct TextActionsPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var actions: TextActions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Text Actions") {
                Toggle("Text actions", isOn: $actions.isOn)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Text("Select text in any app to copy or translate it.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            if !ClickThrough.isAllowed {
                PanelActionRow("Allow Accessibility…") { ClickThrough.requestAccess() }
            }

            if Translator.support != .unavailable {
                PanelSeparator()
                SectionLabel("Translate To")
                languageMenu
                if Translator.support == .systemPopover {
                    Text("On macOS 14, Apple's Translate popover picks the language.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                }
            }

            PanelSeparator()
            SectionLabel("Don't Show In")
            if actions.excluded.isEmpty {
                Text("No apps")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 26)
            } else {
                ForEach(actions.excluded, id: \.self) { id in
                    ExcludedAppRow(bundleID: id) { actions.include(id) }
                }
            }
            addAppMenu
        }
    }

    private var languageMenu: some View {
        Menu {
            Picker("Translate To", selection: $actions.targetID) {
                Text("Same as the Mac (\(Translator.name(Translator.systemLanguage)))").tag("")
                Divider()
                ForEach(Translator.languages.sorted { Translator.name($0) < Translator.name($1) }, id: \.self) { id in
                    Text(Translator.name(id)).tag(id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            menuLabel(Translator.name(actions.target))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    private var addAppMenu: some View {
        let apps = NSWorkspace.shared.runningApplications
            .filter { app in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return false }
                return id != Bundle.main.bundleIdentifier && !actions.excluded.contains(id)
            }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        return Menu {
            ForEach(apps, id: \.processIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "App") {
                    if let id = app.bundleIdentifier { actions.exclude(id) }
                }
            }
        } label: {
            menuLabel("Add App…", chevron: false)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    private func menuLabel(_ title: String, chevron: Bool = true) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.primary)
            Spacer(minLength: 4)
            if chevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 26)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// An excluded app: icon, name, and a remove button on hover.
private struct ExcludedAppRow: View {
    let bundleID: String
    let remove: () -> Void
    @State private var hovering = false

    private var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    private var name: String {
        guard let url else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                } else {
                    Image(systemName: "app.dashed")
                        .resizable()
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 20, height: 20)
            Text(name)
                .font(.system(size: 13))
                .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                IconButton(symbol: "xmark", label: "Show text actions in \(name)", action: remove)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { Button("Remove", action: remove) }
    }
}
