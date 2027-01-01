import SwiftUI

/// Each route's own content height, measured while it shows. During a
/// transition both the old and the new view report; only the current
/// route's height sizes the panel, so the window moves once, straight to
/// its new size.
private struct RouteHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { max($0, $1) }
    }
}

/// The whole popover: the current view on top, a footer pinned to the
/// bottom. The panel's height follows the current view (StatusItemController
/// animates it with the top edge fixed); the content area clips to the
/// window, so a view taller than the window as it grows is simply cut off
/// at the bottom until the window catches up.
struct PopoverRootView: View {
    @EnvironmentObject private var model: AppModel
    static let padding: CGFloat = 10
    static let footerGap: CGFloat = 6
    /// Out of the notch: the sides and bottom, and the room over the first
    /// card, under the black strip: the same as at the sides, since the
    /// gray body starts there (it was 6 pt while the whole panel was black).
    static let notchPadding: CGFloat = 12
    static let notchGap: CGFloat = notchPadding

    var body: some View {
        Group {
            if !model.panelLive {
                // Closed: nothing to watch or draw (AppModel.panelLive).
                Color.clear
            } else if model.inNotch { notchBody } else { popoverBody }
        }
        .onPreferenceChange(RouteHeightKey.self) { heights in
            // SwiftUI calls this on the main thread.
            MainActor.assumeIsolated {
                guard let content = heights[model.route.key] else { return }
                let total: CGFloat
                if model.inNotch {
                    total = model.notchSize.height + Self.notchGap + content + Self.notchPadding
                } else {
                    guard let footer = heights["footer"] else { return }
                    total = content + footer + Self.footerGap + Self.padding * 2
                }
                model.onContentHeightChange(total)
            }
        }
    }

    /// The panel out of the notch: a black row beside the camera with the
    /// mark on the left and the footer's buttons on the right, then the
    /// current view on Control Center's gray (Brand.notchPanel). 500 pt
    /// wide. The strip stays black, so it still reads as the notch grown
    /// wider; the gray is part of the content, so it fades in with it
    /// inside the black shape and is cut to that shape's round corners.
    private var notchBody: some View {
        VStack(spacing: 0) {
            // The panel's part of the menu bar, edge to edge: a click on
            // its black closes the panel (Ahmed, 2026-12-11), as a click on
            // the notch does. The row's buttons take their own clicks.
            NotchTopRow(notchWidth: model.notchSize.width)
                .frame(height: model.notchSize.height)
                .padding(.horizontal, Self.notchPadding)
                .contentShape(Rectangle())
                .onTapGesture {
                    DebugHooks.note("notch: click on the panel's top row closes it")
                    model.closePopover()
                }
            routes
                .padding(.horizontal, Self.notchPadding)
                .padding(.top, Self.notchGap)
        }
        .padding(.bottom, Self.notchPadding)
        .frame(width: PopoverPanel.notchWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Brand.notchPanel.padding(.top, model.notchSize.height))
        .environment(\.inNotch, true)
    }

    private var popoverBody: some View {
        VStack(spacing: 0) {
            routes

            FooterView()
                .measured("footer")
                .padding(.top, Self.footerGap)
        }
        .padding(Self.padding)
        .frame(width: model.popoverWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        // Control Center's panel is a little darker at the top.
        .background(
            LinearGradient(colors: [Brand.panelShade, .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.35)))
        .background(Brand.panelTint)
    }

    private var routes: some View {
        ZStack(alignment: .top) {
            switch model.route {
            case .home:
                HomeView().measured("home").transition(.panelSwap)
            case .history:
                HistoryPanel().measured("history").transition(.panelSwap)
            case .menuBar:
                MenuBarPanel().measured("menuBar").transition(.panelSwap)
            case .clipboard:
                ClipboardPanel().measured("clipboard").transition(.panelSwap)
            case .web:
                WebCapturePanel(web: model.web).measured("web").transition(.panelSwap)
            case .clock:
                ClockPanel().measured("clock").transition(.panelSwap)
            case .activity:
                ActivityPanel().measured("activity").transition(.panelSwap)
            case .storage:
                StoragePanel().measured("storage").transition(.panelSwap)
            case .battery:
                BatteryPanel().measured("battery").transition(.panelSwap)
            case .colors:
                ColorsPanel().measured("colors").transition(.panelSwap)
            case .awake:
                AwakePanel().measured("awake").transition(.panelSwap)
            case .download:
                DownloadPanel(download: model.download).measured("download").transition(.panelSwap)
            case .send:
                SendPanel(send: model.send).measured("send").transition(.panelSwap)
            case .convert:
                ConvertPanel(convert: FileConvert.shared).measured("convert").transition(.panelSwap)
            case .drop:
                DropChooserPanel().measured("drop").transition(.panelSwap)
            case .windows:
                WindowsPanel().measured("windows").transition(.panelSwap)
            case .qr:
                QRPanel().measured("qr").transition(.panelSwap)
            case .password:
                PasswordPanel().measured("password").transition(.panelSwap)
            case .textActions:
                TextActionsPanel().measured("textActions").transition(.panelSwap)
            case .permissions:
                PermissionsPanel().measured("permissions").transition(.panelSwap)
            case .about:
                AboutPanel().measured("about").transition(.panelSwap)
            }
        }
        // minHeight 0: take the window's height even when the view is
        // taller (mid-animation), and cut it off at the bottom.
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

/// The notch panel's top row, beside the camera: the Eddeh mark on the
/// left; Captures folder and Quit on the right (the popover's footer).
private struct NotchTopRow: View {
    @EnvironmentObject private var model: AppModel
    let notchWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                EddehMark(size: 13)
                Text("Eddeh")
                    .font(.system(size: 12, weight: .medium))
            }
            .padding(.leading, 8)
            Spacer(minLength: notchWidth)
            HStack(spacing: 2) {
                AboutButton()
                PermissionsButton()
                if ToolCatalog.shows(.recentCaptures) {
                    IconButton(symbol: "folder", label: "Open the Captures folder") { model.openCapturesFolder() }
                }
                IconButton(symbol: "power", label: "Quit Eddeh") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}

private extension View {
    /// Lays the view out at its own height and reports it under `key`.
    func measured(_ key: String) -> some View {
        fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: RouteHeightKey.self, value: [key: proxy.size.height])
            })
    }
}

extension AnyTransition {
    /// Control Center's module-to-detail change: a crossfade with a slight
    /// scale from the top.
    static var panelSwap: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }
}

extension AppModel.Route {
    var key: String {
        switch self {
        case .home: return "home"
        case .history: return "history"
        case .menuBar: return "menuBar"
        case .clipboard: return "clipboard"
        case .web: return "web"
        case .clock: return "clock"
        case .activity: return "activity"
        case .storage: return "storage"
        case .battery: return "battery"
        case .colors: return "colors"
        case .awake: return "awake"
        case .download: return "download"
        case .send: return "send"
        case .convert: return "convert"
        case .drop: return "drop"
        case .windows: return "windows"
        case .qr: return "qr"
        case .password: return "password"
        case .textActions: return "textActions"
        case .permissions: return "permissions"
        case .about: return "about"
        }
    }
}

/// The "i" that opens About, with the version (and goes back home when it
/// shows).
private struct AboutButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        IconButton(symbol: model.route == .about ? "info.circle.fill" : "info.circle",
                   label: "About Eddeh") { model.go(model.route == .about ? .home : .about) }
    }
}

/// The hand that opens Permissions (and goes back home when it shows).
private struct PermissionsButton: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        IconButton(symbol: model.route == .permissions ? "hand.raised.fill" : "hand.raised",
                   label: "Permissions") { model.togglePermissions() }
    }
}

/// Small icon buttons only, right-aligned, like the mock's bottom row.
private struct FooterView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack(spacing: 2) {
            Spacer()
            AboutButton()
            PermissionsButton()
            if ToolCatalog.shows(.recentCaptures) {
                IconButton(symbol: "folder", label: "Open the Captures folder") { model.openCapturesFolder() }
            }
            IconButton(symbol: "power", label: "Quit Eddeh") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.trailing, 2)
    }
}
