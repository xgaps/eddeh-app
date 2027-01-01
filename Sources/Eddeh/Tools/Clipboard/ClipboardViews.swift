import AppKit
import SwiftUI

/// The Clipboard panel: search, then recent items, pinned ones first.
/// Click or Return pastes into the app in front; ⌥ pastes plain text.
struct ClipboardPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var clips: ClipboardHistory
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?

    var body: some View {
        let list = clips.filtered
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Clipboard")

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                TextField("Search", text: $clips.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .onChange(of: clips.query) { _ in clips.selectedID = nil }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(Brand.round))

            PanelSeparator()

            if list.isEmpty {
                Text(clips.items.isEmpty ? "Copied text, images and files show up here." : "Nothing matches.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                let pinned = list.filter(\.pinned)
                let recent = list.filter { !$0.pinned }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if !pinned.isEmpty {
                                SectionLabel("Pinned").padding(.bottom, 3)
                                rows(pinned)
                                if !recent.isEmpty { SectionLabel("Recent").padding(.top, 8).padding(.bottom, 3) }
                            }
                            rows(recent)
                        }
                    }
                    .frame(height: min(CGFloat(list.count) * 40 + (pinned.isEmpty ? 0 : 50), 360))
                    .onChange(of: clips.selectedID) { id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }

            if clips.items.contains(where: { !$0.pinned }) {
                PanelSeparator()
                PanelActionRow("Clear Unpinned Items") { clips.clearUnpinned() }
            }
        }
        .onAppear {
            model.activateForTyping()
            // Focus after Eddeh is active, so text input goes to the field.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                searchFocused = true
                NSTextInputContext.current?.activate()
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { handle(event) } ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            clips.query = ""
            clips.selectedID = nil
        }
    }

    private func rows(_ items: [ClipItem]) -> some View {
        ForEach(items) { item in
            ClipRow(item: item, selected: item.id == clips.selected?.id)
                .id(item.id)
        }
    }

    /// Arrows move, Return pastes (⌥ plain), Esc clears the search or goes home.
    private func handle(_ event: NSEvent) -> Bool {
        switch Int(event.keyCode) {
        case 125: clips.moveSelection(1); return true
        case 126: clips.moveSelection(-1); return true
        case 36, 76:
            if let item = clips.selected { model.pasteClip(item, plain: event.modifierFlags.contains(.option)) }
            return true
        case 53:
            if clips.query.isEmpty { model.goHome() } else { clips.query = "" }
            return true
        default:
            return false
        }
    }
}

private struct ClipRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var clips: ClipboardHistory
    let item: ClipItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 9) {
            leading
            VStack(alignment: .leading, spacing: 1) {
                (Text(preview) + Text(item.secret == nil ? "" : "  ••••••••").foregroundColor(.secondary))
                    .font(.system(size: 13))
                    .lineLimit(item.kind == .text ? 2 : 1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 3) {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(.secondary)
                    }
                    TimelineView(.periodic(from: Date(), by: 30)) { context in
                        Text(Ago.short(item.copiedAt, now: context.date))
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                appIcon
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 38)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Brand.round : Color.clear))
        .contentShape(Rectangle())
        .onHover { if $0 { clips.selectedID = item.id } }
        .onTapGesture {
            model.pasteClip(item, plain: NSEvent.modifierFlags.contains(.option))
        }
        .contextMenu {
            if item.secret != nil {
                // Kept in memory only, so it can't be pinned.
                Button("Paste") { model.pasteClip(item, plain: true) }
                Button("Copy") { model.copyClip(item) }
                Divider()
                Button("Not a Secret") { clips.markNotSecret(item) }
                Button("Delete") { clips.delete(item) }
            } else {
                Button("Paste") { model.pasteClip(item, plain: false) }
                Button("Paste as Plain Text") { model.pasteClip(item, plain: true) }
                Button("Copy") { model.copyClip(item) }
                if item.kind == .text, LinkCleaner.hasTracking(item.text ?? "") {
                    Divider()
                    Button("Paste Clean Link") { model.pasteCleanLink(item) }
                    Button("Copy Clean Link") { model.copyCleanLink(item) }
                }
                Divider()
                Button(item.pinned ? "Unpin" : "Pin") { clips.togglePin(item) }
                Button("Delete") { clips.delete(item) }
            }
        }
        .tip(tip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(item.appName ?? ""), \(Ago.short(item.copiedAt))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.pasteClip(item, plain: false) }
    }

    private var tip: String {
        if item.secret != nil { return "Hidden and never saved · gone 10 minutes after copying · click to paste" }
        return item.kind == .text ? "Click to paste · ⌥-click pastes plain text" : "Click to paste"
    }

    private var isLink: Bool {
        let text = item.title
        return !text.contains(" ") && (text.hasPrefix("http://") || text.hasPrefix("https://"))
    }

    private var preview: String {
        guard item.kind == .text else { return item.title }
        // Collapse runs of whitespace so two lines show real text.
        return item.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    @ViewBuilder
    private var leading: some View {
        switch item.kind {
        case .image:
            if let name = item.imageFile {
                ThumbnailView(url: clips.url(name))
                    .frame(width: 44, height: 30)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
            }
        case .files:
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.fileURLs.first?.path ?? "/"))
                .resizable()
                .frame(width: 26, height: 26)
                .frame(width: 30)
        case .text:
            RoundIcon(symbol: item.secret != nil ? "key.fill" : isLink ? "link" : "text.alignleft", isOn: selected)
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        if let id = item.appBundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 14, height: 14)
                .tip(item.appName ?? "")
        }
    }
}

/// The Tools card: round buttons for panel tools, five to a row.
struct ToolsModule: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ModuleCard {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 10) {
                ForEach(ToolCatalog.tools(for: .toolButton)) { tool in
                    RoundToolButton(tool: tool) { model.openTool(tool.id) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tools")
    }
}
