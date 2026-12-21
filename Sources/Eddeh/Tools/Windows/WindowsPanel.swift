import AppKit
import Combine
import SwiftUI

/// The Windows panel: buttons that put the front window on a half, a
/// third or a quarter of its screen, the two switches for the keys and
/// for dragging, the saved layouts, and the switch for putting windows
/// back when the screens change.
struct WindowsPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var snapper = WindowSnapper.shared
    @ObservedObject private var layouts = WindowLayouts.shared
    @State private var allowed = AXIsProcessTrusted()
    @State private var renaming: UUID?
    @State private var screens = NSScreen.screens.count
    @State private var stackHover = false
    @State private var stackable = 0

    private let everySecond = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Windows")
            PanelSeparator()

            if !allowed {
                Text("Eddeh needs your OK to move windows for you.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                PanelActionRow("Allow…") { ClickThrough.requestAccess() }
                PanelSeparator()
            }

            HStack(spacing: 6) {
                SectionLabel(snapper.picked == nil ? "Move the Front Window" : "Move a Window")
                appMenu
            }
            places
                .disabled(!allowed)
                .opacity(allowed ? 1 : 0.45)
            stackRow
                .disabled(!allowed)
                .opacity(allowed ? 1 : 0.45)

            PanelSeparator()
            switchRow(symbol: "keyboard", title: "Move with the keyboard",
                      detail: "⌃⌥ with the arrow keys · ⌃⌥↩ fills the screen", isOn: $snapper.keysOn)
            switchRow(symbol: "hand.draw", title: "Snap when dragged to a screen edge",
                      detail: "Sides make halves, the top fills the screen, the bottom makes thirds",
                      isOn: $snapper.dragOn)

            PanelSeparator()
            SectionLabel("Layouts")
            ForEach(Array(layouts.layouts.enumerated()), id: \.element.id) { index, layout in
                LayoutRow(layout: layout, index: index, renaming: $renaming)
            }
            PanelActionRow(layouts.layouts.isEmpty ? "Save the Windows as They Are Now" : "Save Another Layout") {
                withAnimation(AppModel.panelSpring) {
                    _ = layouts.saveCurrent(announce: false)
                }
            }

            PanelSeparator()
            switchRow(symbol: "display.2", title: "Put windows back when screens change",
                      detail: "Each set of screens keeps its own arrangement", isOn: $layouts.autoOn)
        }
        .onAppear {
            snapper.noteFront()
            snapper.resetPick()
            allowed = AXIsProcessTrusted()
            screens = NSScreen.screens.count
            stackable = snapper.stackableCount()
        }
        .onReceive(everySecond) { _ in
            let windows = snapper.stackableCount()
            if windows != stackable { stackable = windows }
            let now = AXIsProcessTrusted()
            if now != allowed { allowed = now }
            let count = NSScreen.screens.count
            if count != screens { screens = count }
            snapper.resetPick(onlyIfGone: true)
        }
        .onDisappear { snapper.resetPick() }
    }

    // MARK: The app

    /// Which app's window the buttons move: the front one unless another
    /// is picked here. A click opens a native menu of the apps with a
    /// window that shows, by name, the one in use checked and under the
    /// pointer, as a pop-up button does.
    private var appMenu: some View {
        let current = snapper.panelApp
        return Button {
            AppMenu.show(apps: snapper.windowApps(), current: current?.pid) { snapper.pick($0) }
        } label: {
            HStack(spacing: 5) {
                if let current {
                    Image(nsImage: current.icon)
                        .resizable()
                        .frame(width: 14, height: 14)
                    Text(current.name)
                        .lineLimit(1)
                } else {
                    Text("Choose an App")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .padding(.trailing, 4)
        .tip("The app whose window these buttons move")
    }

    // MARK: The places

    /// Two lines of eight: halves and quarters, then thirds and the rest.
    private var places: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                place(.leftHalf, keys: "⌃⌥←")
                place(.rightHalf, keys: "⌃⌥→")
                place(.topHalf, keys: "⌃⌥↑ twice")
                place(.bottomHalf, keys: "⌃⌥↓")
                place(.topLeft, keys: "⌃⌥← then ⌃⌥↑")
                place(.topRight, keys: "⌃⌥→ then ⌃⌥↑")
                place(.bottomLeft, keys: "⌃⌥← then ⌃⌥↓")
                place(.bottomRight, keys: "⌃⌥→ then ⌃⌥↓")
            }
            HStack(spacing: 6) {
                place(.leftThird, keys: "⌃⌥← three times")
                place(.centerThird)
                place(.rightThird, keys: "⌃⌥→ three times")
                place(.leftTwoThirds, keys: "⌃⌥← twice")
                place(.rightTwoThirds, keys: "⌃⌥→ twice")
                place(.maximize, keys: "⌃⌥↩")
                PlaceButton(unit: CGRect(x: 0.15, y: 0.15, width: 0.7, height: 0.7), symbol: nil,
                            help: "Center, 70% of the screen") { snapper.fromPanel { snapper.center() } }
                if screens > 1 {
                    PlaceButton(unit: nil, symbol: "rectangle.2.swap", help: "Move to the other screen · ⌃⌥⌘→") {
                        snapper.fromPanel { snapper.moveToOtherScreen(forward: true) }
                    }
                } else {
                    Color.clear.frame(maxWidth: .infinity).frame(height: PlaceButton.height)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    /// Every window of the app one over the other, each title showing.
    private var stackRow: some View {
        let name = snapper.panelApp?.name ?? "the App"
        return Button {
            snapper.fromPanel { snapper.stack() }
            stackable = snapper.stackableCount()
        } label: {
            HStack(spacing: 9) {
                RoundIcon(symbol: "square.stack.3d.down.right", hovering: stackHover)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Stack \(name)’s Windows")
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Text(stackable > 1 ? "\(stackable) windows, one over the other · ⌃⌥⌘↓"
                                       : "One window, nothing to stack · ⌃⌥⌘↓")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 4)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(stackHover ? Brand.fill : Color.clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { stackHover = $0 }
        .tip("Every window of \(name) at one size, a title bar apart · again puts them back")
    }

    private func place(_ place: SnapPlace, keys: String? = nil) -> some View {
        PlaceButton(unit: place.unit, symbol: nil, help: keys.map { "\(place.name) · \($0)" } ?? place.name) {
            snapper.fromPanel { snapper.snap(place) }
        }
    }

    private func switchRow(symbol: String, title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: symbol, isOn: isOn.wrappedValue)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.horizontal, 4)
    }
}

/// A screen in small with the place filled in, as macOS draws its own
/// window tiles.
private struct PlaceGlyph: View {
    let unit: CGRect

    private static let size = CGSize(width: 22, height: 16)
    private static let inset: CGFloat = 2.5

    var body: some View {
        let room = CGSize(width: Self.size.width - 2 * Self.inset, height: Self.size.height - 2 * Self.inset)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.5), lineWidth: 1)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color.primary.opacity(0.9))
                .frame(width: max(room.width * unit.width, 2), height: max(room.height * unit.height, 2))
                .offset(x: Self.inset + room.width * unit.minX, y: Self.inset + room.height * unit.minY)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }
}

/// One of the panel's place buttons: the glyph on a soft rounded key.
private struct PlaceButton: View {
    let unit: CGRect?
    let symbol: String?
    let help: String
    let action: () -> Void
    @State private var hovering = false

    static let height: CGFloat = 30

    var body: some View {
        Button(action: action) {
            Group {
                if let unit {
                    PlaceGlyph(unit: unit)
                } else {
                    Image(systemName: symbol ?? "macwindow")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.primary.opacity(0.9))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Brand.roundHover : Brand.round))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(help)
    }
}

/// A saved layout: a click puts the windows back; hover for saving the
/// windows as they are now into it, and for deleting it; right-click for
/// those and Rename.
private struct LayoutRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var layouts = WindowLayouts.shared
    let layout: WindowLayout
    let index: Int
    @Binding var renaming: UUID?
    @State private var hovering = false
    @State private var name = ""
    @FocusState private var focused: Bool

    private var isRenaming: Bool { renaming == layout.id }
    private var key: String? { WindowLayouts.keyName(at: index) }

    var body: some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: "rectangle.3.group", hovering: hovering)
            if isRenaming {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($focused)
                    .onSubmit(commit)
                Button("Done", action: commit)
                    .controlSize(.small)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(layout.name)
                        .font(.system(size: 13))
                        .lineLimit(1)
                    Text(layout.detail)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if hovering {
                    IconButton(symbol: "arrow.triangle.2.circlepath",
                               label: "Save the windows as they are now to \(layout.name)") {
                        layouts.update(layout, announce: false)
                    }
                    IconButton(symbol: "trash", label: "Delete \(layout.name)", action: delete)
                } else if let key {
                    Text(key)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(.trailing, 4)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(hovering && !isRenaming ? Brand.fill : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {
            if !isRenaming { restore() }
        }
        .onHover { hovering = $0 }
        .tip(key.map { "Put the windows back as in \(layout.name) · \($0)" } ?? "Put the windows back as in \(layout.name)")
        .contextMenu {
            Button("Put Windows Back", action: restore)
            Button("Save the Windows as They Are Now") { layouts.update(layout, announce: false) }
            Button("Rename…", action: startRenaming)
            Divider()
            Button("Delete", action: delete)
        }
    }

    /// The panel closes first: it would cover the windows it moves, and
    /// the confirmation shows where the panel was.
    private func restore() {
        model.closePopover()
        layouts.restore(layout)
    }

    private func delete() {
        withAnimation(AppModel.panelSpring) { layouts.delete(layout) }
    }

    /// Typing needs Eddeh active (macOS gives keys only to the active app).
    private func startRenaming() {
        name = layout.name
        model.activateForTyping()
        renaming = layout.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            focused = true
            NSTextInputContext.current?.activate()
        }
    }

    private func commit() {
        layouts.rename(layout, to: name)
        renaming = nil
    }
}

/// The app menu of the Windows panel, an NSMenu so it has the system's
/// own look: each app's icon and name, a check by the one in use.
@MainActor
private final class AppMenu: NSObject {
    private var choose: ((WindowSnapper.WindowApp?) -> Void)?
    private var apps: [WindowSnapper.WindowApp] = []

    static func show(apps: [WindowSnapper.WindowApp], current: pid_t?,
                     choose: @escaping (WindowSnapper.WindowApp?) -> Void) {
        let handler = AppMenu()
        handler.apps = apps
        handler.choose = choose
        let menu = NSMenu()
        menu.autoenablesItems = false
        var checked: NSMenuItem?
        if apps.isEmpty {
            let item = NSMenuItem(title: "No windows to move", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        for app in apps {
            let item = NSMenuItem(title: app.name, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = handler
            item.image = app.icon
            item.tag = Int(app.pid)
            if app.pid == current {
                item.state = .on
                checked = item
            }
            menu.addItem(item)
        }
        // Synchronous: the handler lives until the menu closes.
        menu.popUp(positioning: checked, at: NSEvent.mouseLocation, in: nil)
        withExtendedLifetime(handler) {}
    }

    @objc private func picked(_ item: NSMenuItem) {
        choose?(apps.first { Int($0.pid) == item.tag })
    }
}
