import AppKit
import SwiftUI

/// The live picture of one hidden icon, or the app's icon without Screen
/// Recording. A coral ring marks a change nobody has seen yet.
struct MenuBarAppPicture: View {
    @EnvironmentObject private var apps: MenuBarApps
    let item: MenuBarApp
    /// Draw at this height instead of the icon's own (scaled to fit).
    var height: CGFloat?

    var body: some View {
        Group {
            if let image = apps.images[item.id] {
                if let height, item.frame.height > height {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: item.frame.width * height / item.frame.height, height: height)
                } else {
                    Image(nsImage: image)
                        .interpolation(.high)
                        .frame(width: item.frame.width, height: item.frame.height)
                }
            } else if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .frame(width: 28, height: height ?? item.frame.height)
            } else {
                Image(systemName: "app.dashed")
                    .frame(width: 28, height: height ?? item.frame.height)
            }
        }
        .frame(maxWidth: 120)
        .clipped()
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Brand.coral, lineWidth: 1.5)
                .opacity(apps.changed.contains(item.id) ? 1 : 0))
    }
}

/// Right-click on a copy: turn change alerts on or off for that icon.
struct AlertsMenu: View {
    @EnvironmentObject private var apps: MenuBarApps
    let item: MenuBarApp

    var body: some View {
        let on = apps.alertsOn(item)
        Button(on ? "Turn off change alerts" : "Turn on change alerts") {
            apps.setAlerts(!on, for: item)
        }
        if apps.isBusy(item) && apps.alertChoice[item.id] == nil {
            Text("Changes all the time, so alerts are off")
        }
    }
}

/// The strip of copies under the menu bar, opened by ⌥-click on the Eddeh
/// icon or ⌃⌥D.
struct EddehBarView: View {
    @EnvironmentObject private var apps: MenuBarApps
    @EnvironmentObject private var tidy: MenuBarTidy
    let open: (MenuBarApp) -> Void
    let showAll: () -> Void
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            if !tidy.isOn {
                note("No icons in Eddeh yet")
            } else if apps.items.isEmpty {
                note("No hidden icons")
            } else {
                ForEach(apps.items) { item in
                    Button { open(item) } label: {
                        MenuBarAppPicture(item: item)
                            .padding(.horizontal, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(BarButtonStyle())
                    .tip(item.name)
                    .contextMenu { AlertsMenu(item: item) }
                    .accessibilityLabel(item.name)
                }
            }
            Divider().frame(height: 14).padding(.horizontal, 3)
            if tidy.isOn && !apps.items.isEmpty {
                Button(action: showAll) {
                    Image(systemName: "eye").frame(width: 24, height: 24)
                }
                .buttonStyle(BarButtonStyle())
                .tip("Show all in the menu bar")
            }
            Button(action: edit) {
                Image(systemName: "gearshape").frame(width: 24, height: 24)
            }
            .buttonStyle(BarButtonStyle())
            .tip("Choose icons")
        }
        .padding(4)
        .fixedSize()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .padding(.horizontal, 8)
    }
}

private struct BarButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(.primary)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(configuration.isPressed ? Color.primary.opacity(0.14) : (hovering ? Brand.fillHover : .clear)))
            .onHover { hovering = $0 }
    }
}

/// "Hidden icons" on the popover home: one row of live copies of the
/// hidden icons. Click a copy to show its icon in the menu bar for a
/// minute, right-click for alerts.
/// Edit opens the Menu bar panel. Permission prompts show only when needed.
struct HiddenIconsModule: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var apps: MenuBarApps
    @EnvironmentObject private var tidy: MenuBarTidy

    var body: some View {
        ModuleCard(padding: 8) {
            if !tidy.isOn || apps.items.isEmpty {
                HStack(spacing: 8) {
                    ModuleTitle(title: "Hidden icons", detail: "Move icons here to clear the menu bar")
                    Spacer(minLength: 4)
                    SmallButton("Set up") { model.go(.menuBar) }
                }
                .padding(.horizontal, 2)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 4) {
                        ModuleTitle(title: "Hidden icons")
                            .padding(.leading, 2)
                            .layoutPriority(1)
                        Spacer(minLength: 6)
                        // Full size if they fit, then smaller, then scrolling.
                        ViewThatFits(in: .horizontal) {
                            copies(height: 22)
                            copies(height: 17)
                            ScrollView(.horizontal, showsIndicators: false) { copies(height: 17) }
                        }
                        .padding(.horizontal, 4)
                        .background(Capsule().fill(Brand.sliderTrack))
                        Button("Edit") { model.go(.menuBar) }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                            .padding(.leading, 4)
                            .tip("Choose which icons hide")
                    }
                    HiddenIconsPermissionPrompt()
                }
            }
        }
    }

    private func copies(height: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(apps.items) { item in
                CopyButton(item: item, height: height) { model.openMenuBarApp(item) }
            }
        }
    }
}

/// The line under the hidden icons when a permission is missing: Screen
/// Recording for live copies, Accessibility for clicking them.
struct HiddenIconsPermissionPrompt: View {
    @EnvironmentObject private var apps: MenuBarApps

    var body: some View {
        if !apps.canCapture {
            if apps.askedForScreenRecording {
                prompt("Allowed? Reopen Eddeh to see live icons.", action: "Reopen") { MenuBarApps.relaunch() }
            } else {
                prompt("Live icons need Screen Recording.", action: "Allow") { apps.requestScreenRecording() }
            }
        } else if !ClickThrough.isAllowed {
            prompt("Eddeh needs your OK to show hidden icons.", action: "Allow") { ClickThrough.requestAccess() }
        }
    }

    private func prompt(_ text: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "lock")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.secondary)
            Text(text)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            SmallButton(action, action: perform)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.fill))
    }
}

/// One live copy in the Hidden icons row.
private struct CopyButton: View {
    let item: MenuBarApp
    var height: CGFloat = 22
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            MenuBarAppPicture(item: item, height: height)
                .padding(.horizontal, 1)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hovering ? Brand.round : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(item.name)
        .contextMenu { AlertsMenu(item: item) }
        .accessibilityLabel(item.name)
    }
}

/// A small gray capsule button for "Set up", "Allow" and "Reopen".
struct SmallButton: View {
    let title: String
    var height: CGFloat = 22
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, height: CGFloat = 22, action: @escaping () -> Void) {
        self.title = title
        self.height = height
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.primary)
                .padding(.horizontal, 9)
                .frame(height: height)
                .background(Capsule().fill(hovering ? Brand.roundHover : Brand.round))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .fixedSize()
    }
}

/// The placement panel: every menu bar icon with Bar / Eddeh / Hide, its
/// change alert bell, and the permissions it needs. Slides in from the
/// popover home, like Capture history.
struct MenuBarPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var apps: MenuBarApps
    @EnvironmentObject private var tidy: MenuBarTidy

    var body: some View {
        let canMove = ClickThrough.isAllowed
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Menu Bar") {
                Toggle("Tidy menu bar", isOn: Binding(get: { tidy.isOn }, set: { _ in tidy.toggle() }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .tip(ToolCatalog.tidy.helpText)
            }
            PanelSeparator()

            if !apps.canCapture || !canMove {
                PermissionsCard(canSee: apps.canCapture, canMove: canMove)
                PanelSeparator()
            }

            SectionLabel("Icons")
                .tip(canMove
                      ? "Pick where each icon lives. The bell means Eddeh tells you when it changes."
                      : "Without Accessibility, use Arrange and ⌘-drag icons yourself.")
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(apps.allItems) { item in
                        PlacementRow(item: item, canMove: canMove)
                    }
                }
            }
            .frame(maxHeight: 330)
            .fixedSize(horizontal: false, vertical: true)

            PanelSeparator()
            PanelActionRow(tidy.isArranging ? "Done Arranging" : "Arrange Menu Bar…") { tidy.toggleArrange() }
                .tip(MenuBarTidy.arrangeHint)
        }
        .onAppear { apps.setPanelOpen(true) }
        .onDisappear { apps.setPanelOpen(false) }
    }
}

private struct PlacementRow: View {
    @EnvironmentObject private var apps: MenuBarApps
    let item: MenuBarApp
    let canMove: Bool

    var body: some View {
        HStack(spacing: 8) {
            // The live copy in a 26 pt circle, like the icons in Apple's
            // detail views.
            MenuBarAppPicture(item: item, height: 24)
                .frame(width: 26, height: 26)
                .clipShape(Circle())
                .background(Circle().fill(Brand.round))
            VStack(alignment: .leading, spacing: 0) {
                Text(item.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                if item.isSystem {
                    Text("macOS").font(.system(size: 10.5)).foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 4)
            if item.isLocked {
                Label("Stays in place", systemImage: "lock")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .padding(.trailing, 4)
            } else if apps.movingID == item.id {
                ProgressView().controlSize(.small).padding(.trailing, 30)
            } else {
                Picker("", selection: Binding(
                    get: { apps.placement(of: item) },
                    set: { place in Task { await apps.setPlacement(place, for: item) } }
                )) {
                    ForEach(MenuBarPlacement.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .fixedSize()
                .disabled(!canMove || apps.movingID != nil)
                bell
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 36)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(item.name)
    }

    private var bell: some View {
        let on = apps.alertsOn(item)
        return Button { apps.setAlerts(!on, for: item) } label: {
            Image(systemName: on ? "bell" : "bell.slash")
                .font(.system(size: 11))
                .foregroundColor(on ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(apps.placement(of: item) == .eddeh ? 1 : 0.35)
        .tip(on ? "Alerts on" : (apps.isBusy(item) ? "Changes all the time, so alerts are off" : "Alerts off"))
    }
}

private struct PermissionsCard: View {
    @EnvironmentObject private var apps: MenuBarApps
    let canSee: Bool
    let canMove: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Permissions")
            row(symbol: "rectangle.dashed.badge.record", title: "Screen Recording",
                detail: "To see each icon", allowed: canSee,
                reopen: apps.askedForScreenRecording) { apps.requestScreenRecording() }
            row(symbol: "accessibility", title: "Accessibility",
                detail: "To click and move icons", allowed: canMove) { ClickThrough.requestAccess() }
            Text("Both stay on this Mac. Reopen Eddeh after allowing.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private func row(symbol: String, title: String, detail: String, allowed: Bool, reopen: Bool = false, allow: @escaping () -> Void) -> some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: symbol, isOn: allowed)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 13))
                Text(detail).font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            if allowed {
                Label("Allowed", systemImage: "checkmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
            } else if reopen {
                Chip("Reopen", symbol: "arrow.clockwise") { MenuBarApps.relaunch() }
            } else {
                Chip("Allow", symbol: "lock.open", action: allow)
            }
        }
    }
}
