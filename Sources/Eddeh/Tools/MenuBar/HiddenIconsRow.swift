import AppKit
import SwiftUI

/// The home's Hidden icons row: each hidden menu bar icon as a round
/// button with its app's name under it, five to a line (Ahmed, 2026-12-12:
/// "we can't tell the apps names in hidden icons ?"), and Edit under the
/// row's title. A click shows the icon in the menu bar for a minute, a
/// right-click has the change alerts, as on the copies before. With
/// nothing hidden the row offers Set up; a missing permission shows its
/// line under the icons.
struct HiddenIconsRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var apps: MenuBarApps
    @EnvironmentObject private var tidy: MenuBarTidy

    private var hasIcons: Bool { tidy.isOn && !apps.items.isEmpty }

    /// An icon's name as it fits under its button: the whole name when a
    /// column holds it (RowButton lets a name shrink a little, which is
    /// what "Input Sources" needs), else its first word, so "Bitdefender
    /// Endpoint Security Tools" reads "Bitdefender" and not "Bitdefende…".
    /// The tooltip has the whole name.
    static func shortName(_ name: String) -> String {
        let font = NSFont.systemFont(ofSize: RowButton<EmptyView>.nameSize, weight: .medium)
        let width = (name as NSString).size(withAttributes: [.font: font]).width
        guard width > HomeRowLook.nameRoom / RowButton<EmptyView>.nameShrink,
              let first = name.split(separator: " ").first, first.count >= 3, first.count < name.count
        else { return name }
        return String(first)
    }

    var body: some View {
        HomeRow("Hidden icons") {
            if hasIcons {
                SmallButton("Edit", height: 20) { model.go(.menuBar) }
                    .tip("Choose which icons hide")
            }
        } content: {
            if hasIcons {
                VStack(alignment: .leading, spacing: 8) {
                    LazyVGrid(columns: HomeRowLook.grid, spacing: HomeRowLook.lineGap) {
                        ForEach(apps.items) { item in
                            RowButton(name: Self.shortName(item.name), help: "\(item.name): click to show it in the menu bar for a minute") {
                                model.openMenuBarApp(item)
                            } icon: { hovering in
                                HiddenIconCircle(item: item, hovering: hovering)
                            }
                            .contextMenu { AlertsMenu(item: item) }
                        }
                    }
                    HiddenIconsPermissionPrompt()
                }
            } else {
                HStack(spacing: 8) {
                    Text("Move icons here to clear the menu bar")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    SmallButton("Set up") { model.go(.menuBar) }
                }
            }
        }
    }
}

/// A hidden icon's live copy in a round button's circle, at the icon's own
/// size (a little smaller when it is wider than the circle). Without
/// Screen Recording it is the app's icon. A coral ring marks a change
/// nobody has seen yet.
struct HiddenIconCircle: View {
    @EnvironmentObject private var apps: MenuBarApps
    let item: MenuBarApp
    var hovering = false
    var size: CGFloat = HomeRowLook.button

    var body: some View {
        ZStack {
            Circle().fill(hovering ? Brand.roundHover : Brand.round)
            picture
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(
            Circle()
                .strokeBorder(Brand.coral, lineWidth: 1.5)
                .opacity(apps.changed.contains(item.id) ? 1 : 0))
    }

    @ViewBuilder
    private var picture: some View {
        if let image = apps.images[item.id] {
            // A menu bar item is its glyph with a few points of room on
            // each side, so one as wide as the circle still has its glyph
            // well inside.
            let scale = min(1, (size - 2) / max(item.frame.width, 1))
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: item.frame.width * scale, height: item.frame.height * scale)
        } else if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 16, height: 16)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 13, weight: .semibold))
        }
    }
}
