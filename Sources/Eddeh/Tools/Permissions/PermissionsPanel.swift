import SwiftUI

/// Route `.permissions`. On the first launch it is the setup, one page at
/// a time (`PermissionsSetup`); after that a detail panel like the others:
/// each thing macOS has to allow, what it's for, and its live status.
struct PermissionsPanel: View {
    @ObservedObject private var perms = Permissions.shared

    var body: some View {
        Group {
            if perms.setupMode {
                PermissionsSetup()
            } else {
                PermissionsList()
            }
        }
        .onAppear { perms.startLiveChecks() }
        .onDisappear {
            perms.stopLiveChecks()
            perms.clearFlags()
        }
    }
}

private struct PermissionsList: View {
    @ObservedObject private var perms = Permissions.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Permissions")

            Text(perms.reason ?? "Each one needs your OK in macOS. Change them any time.")
                .font(.system(size: 12))
                .foregroundColor(perms.reason == nil ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)

            PanelSeparator()

            VStack(spacing: 2) {
                ForEach(Permission.allCases) { permission in
                    PermissionRow(permission: permission)
                }
            }

            PanelSeparator()

            HStack(spacing: 6) {
                Text("What Eddeh sees and hears stays on this Mac.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                PlainPill(title: "Privacy & Security…") { Permissions.shared.openSettings(nil) }
            }
            .padding(.horizontal, 4)
        }
    }
}

/// The first launch: a welcome, one page per permission with a longer
/// reason and its own Allow, then a summary.
private struct PermissionsSetup: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var perms = Permissions.shared

    private var pages: [Permission] { perms.setupList }
    private var step: Int { min(max(perms.setupStep, 0), perms.setupSteps - 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if step == 0 {
                    welcome
                } else if step <= pages.count {
                    page(pages[step - 1])
                } else {
                    summary
                }
            }
            .id(step)
            .transition(.opacity)
            Spacer(minLength: 16)
            bottom
        }
        .padding(.horizontal, 10)
        .padding(.top, 12)
        .padding(.bottom, 4)
        // The same height on every page, so the panel doesn't jump.
        .frame(minHeight: 258, alignment: .top)
        .animation(.easeOut(duration: 0.2), value: step)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 52, height: 52)
                .padding(.leading, -4)
                .padding(.bottom, 10)
            Text(perms.setupAgain ? "Eddeh needs your OK again" : "Welcome to Eddeh")
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 6)
            Text(perms.setupAgain
                 ? "macOS turned off what you allowed before, as it does for a copy of Eddeh signed another way. Here's what each one is for, one at a time."
                 : "Many small tools behind one icon. A few need your OK in macOS first. Here's what each one is for, one at a time.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func page(_ permission: Permission) -> some View {
        let state = perms.state(permission)
        return VStack(alignment: .leading, spacing: 0) {
            RoundIcon(symbol: permission.symbol, isOn: state == .allowed || state == .needsRelaunch, size: 44)
                .padding(.bottom, 12)
            Text(permission.title)
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 6)
            Text(permission.explanation)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("macOS calls this \(permission.macName).")
                .font(.system(size: 11.5))
                .foregroundColor(.secondary.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
            if let status = status(state) {
                HStack(spacing: 5) {
                    if state != .denied, state != .stillOff {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.accentColor)
                    }
                    Text(status)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
                .padding(.top, 12)
            }
        }
    }

    private func status(_ state: PermissionState) -> String? {
        switch state {
        case .allowed: return "Allowed"
        case .needsRelaunch: return perms.relaunchText
        case .stillOff: return perms.stillOffText
        case .denied: return "Turned off. You can allow it in System Settings."
        case .notAsked: return nil
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("You're set")
                .font(.system(size: 17, weight: .semibold))
                .padding(.bottom, 6)
            Text("Change any of these later with the hand button.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 12)
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Permission.allCases) { permission in
                    let state = perms.state(permission)
                    HStack(spacing: 8) {
                        RoundIcon(symbol: permission.symbol, isOn: state == .allowed || state == .needsRelaunch, size: 20)
                        Text(permission.title)
                            .font(.system(size: 12.5))
                        Spacer(minLength: 8)
                        Text(summaryWord(state))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    private func summaryWord(_ state: PermissionState) -> String {
        switch state {
        case .allowed: return "Allowed"
        case .needsRelaunch: return "After reopening"
        case .denied, .stillOff: return "Off"
        case .notAsked: return "Not yet"
        }
    }

    @ViewBuilder private var bottom: some View {
        HStack(spacing: 6) {
            if step == 0 {
                Text(perms.setupAgain ? (pages.count == 1 ? "One to allow." : "\(pages.count) to allow.") : "Takes about a minute.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            } else if step <= pages.count {
                HStack(spacing: 6) {
                    ForEach(1...pages.count, id: \.self) { index in
                        Circle()
                            .fill(index == step ? Color.primary : Color.primary.opacity(0.22))
                            .frame(width: 6, height: 6)
                    }
                }
            }
            Spacer(minLength: 6)
            buttons
        }
    }

    @ViewBuilder private var buttons: some View {
        if step == 0 {
            PlainPill(title: "Later", large: true) { finish() }
            PermissionPill(title: "Get Started", prominent: true, large: true) { next() }
        } else if step <= pages.count {
            let permission = pages[step - 1]
            switch perms.state(permission) {
            case .allowed:
                PermissionPill(title: "Continue", prominent: true, large: true) { next() }
            case .needsRelaunch:
                PlainPill(title: "Later", large: true) { next() }
                PlainPill(title: "Settings…", large: true) { perms.openSettings(permission) }
                PermissionPill(title: "Reopen Eddeh", prominent: true, large: true) {
                    perms.setupStep = step + 1
                    perms.relaunch()
                }
            case .denied:
                PlainPill(title: "Not now", large: true) { next() }
                PermissionPill(title: "Open Settings…", large: true) { perms.openSettings(permission) }
            case .stillOff where perms.needsRemovingByHand:
                PlainPill(title: "Not now", large: true) { next() }
                PermissionPill(title: "Open Settings…", prominent: true, large: true) { perms.openByHand() }
            case .notAsked, .stillOff:
                PlainPill(title: "Not now", large: true) { next() }
                PermissionPill(title: "Allow…", prominent: true, large: true) { perms.request(permission) }
                    .disabled(perms.isAsking)
            }
        } else {
            PermissionPill(title: "Done", prominent: true, large: true) { finish() }
        }
    }

    private func next() { perms.setupStep = step + 1 }

    private func finish() {
        perms.finishSetup()
        model.goHome()
    }
}

private struct PermissionRow: View {
    let permission: Permission
    @ObservedObject private var perms = Permissions.shared

    private var state: PermissionState { perms.state(permission) }

    private var detail: String {
        switch state {
        case .needsRelaunch: return perms.relaunchText
        case .stillOff: return perms.stillOffText
        case .denied: return "Turned off. You can allow it in System Settings."
        default: return permission.macName
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            RoundIcon(symbol: permission.symbol, isOn: state == .allowed || state == .needsRelaunch)
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.title)
                    .font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.accentColor.opacity(perms.flagged.contains(permission) ? 0.14 : 0))
                .padding(.horizontal, -4))
        .animation(.easeOut(duration: 0.2), value: state)
    }

    @ViewBuilder private var action: some View {
        switch state {
        case .allowed:
            HStack(spacing: 4) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.accentColor)
                Text("Allowed")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .padding(.trailing, 4)
        case .needsRelaunch:
            HStack(spacing: 2) {
                PlainPill(title: "Settings…") { perms.openSettings(permission) }
                PermissionPill(title: "Reopen Eddeh", prominent: true) { perms.relaunch() }
            }
        case .stillOff where perms.needsRemovingByHand:
            PermissionPill(title: "Open Settings…", prominent: true) { perms.openByHand() }
        case .denied:
            PermissionPill(title: "Open Settings…") { perms.openSettings(permission) }
        case .notAsked, .stillOff:
            PermissionPill(title: "Allow", prominent: perms.flagged.contains(permission)) {
                perms.request(permission)
            }
            .disabled(perms.isAsking)
        }
    }
}

/// A small capsule button: gray, or the accent color for the next step.
struct PermissionPill: View {
    let title: String
    var prominent = false
    /// The setup's buttons: 28 pt, like the web capture's.
    var large = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: large ? 13 : 12, weight: .medium))
                .foregroundColor(prominent ? .white : .primary)
                .lineLimit(1)
                .padding(.horizontal, large ? 16 : 11)
                .frame(height: large ? 28 : 22)
                .background(Capsule().fill(prominent ? Color.accentColor
                                           : (hovering ? Brand.roundHover : Brand.round)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

/// A text button with no fill until hovered, like Later.
private struct PlainPill: View {
    let title: String
    var large = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: large ? 13 : 12))
                .foregroundColor(hovering ? .primary : .secondary)
                .lineLimit(1)
                .padding(.horizontal, large ? 12 : 8)
                .frame(height: large ? 28 : 22)
                .background(Capsule().fill(hovering ? Brand.round : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}
