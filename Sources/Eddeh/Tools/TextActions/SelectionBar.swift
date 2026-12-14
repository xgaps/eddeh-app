import AppKit
import Combine
import SwiftUI

/// The small bar above a selection (Copy, Translate) and the translation
/// panel that takes its place. Both are borderless non-activating panels,
/// so the app with the selection stays in front.
///
/// The bar is easy to dismiss: any click elsewhere, a key, a scroll, an app
/// switch, or the pointer moving away. An open translation is not: only a
/// click outside Eddeh's windows, Esc, or a new selection closes it
/// (Ahmed, 2026-12-05: it vanished when he clicked its options or pressed
/// ⌘C). Keys and scrolling are ignored then, and so is Eddeh itself
/// becoming the active app, which a click inside Apple's popover causes.
@MainActor
final class SelectionBarController {
    weak var actions: TextActions?

    private enum Mode { case bar, systemTranslation, translation }

    private var panel: PopoverPanel?
    private var mode: Mode = .bar
    private var selection: TextSelection?
    private let state = SelectionBarState()
    private var monitors: [Any] = []
    private var activationObserver: NSObjectProtocol?
    private var popoverObserver: AnyCancellable?
    /// The app that was in front when Apple's Translate popover opened
    /// (macOS 14); it comes back when the popover closes.
    private var previousApp: NSRunningApplication?

    /// Where the selection is, in Cocoa coordinates: the bar centers on x
    /// and sits above `top`, or below `bottom` when there's no room.
    private struct Anchor { var x: CGFloat; var top: CGFloat; var bottom: CGFloat; var visible: NSRect }
    private var anchor: Anchor?

    var visibleFrame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }

    func show(_ selection: TextSelection, near point: NSPoint) {
        hide()
        self.selection = selection
        anchor = Self.anchor(for: selection.rect, mouse: point)
        state.copied = false
        state.showSystemTranslation = false
        mode = .bar

        let view = SelectionBarView(
            state: state, text: selection.text, appName: selection.app.localizedName ?? "This App",
            canTranslate: Translator.support != .unavailable,
            copy: { [weak self] in self?.copy() },
            translate: { [weak self] in self?.translate() },
            exclude: { [weak self] in
                guard let id = selection.app.bundleIdentifier else { return }
                self?.actions?.exclude(id)
            })
        let panel = makePanel(NSHostingView(rootView: view), cornerRadius: 8, key: false)
        place(panel)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        watch()
    }

    /// `returnFocus`: for Esc and the popover closing itself, when Eddeh
    /// may be left in front with nothing to show.
    func hide(returnFocus: Bool = false) {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        activationObserver = nil
        popoverObserver = nil
        // Before the state changes, so the popover closing isn't taken
        // for the person dismissing it.
        mode = .bar
        state.showSystemTranslation = false
        panel?.orderOut(nil)
        panel = nil
        selection = nil
        // Eddeh was made active for Apple's popover. If it still is a
        // moment later (Esc, the popover's own Done), hand the front back.
        // After a click into another app, that app is in front by then.
        let app = previousApp
        previousApp = nil
        guard returnFocus, let app else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard NSApp.isActive, self?.panel == nil, !app.isTerminated else { return }
            app.activate(options: [])
        }
    }

    // MARK: Actions

    private func copy() {
        guard let selection else { return }
        actions?.copy(selection)
        state.copied = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            if self?.state.copied == true, self?.mode == .bar { self?.hide() }
        }
    }

    func translate() {
        guard let selection, let actions else { return }
        switch Translator.support {
        case .unavailable:
            return
        case .systemPopover:
            // Apple's Translate popover, anchored on the bar (macOS 14).
            // A popover needs a key window in the active app: without
            // them a click on its options made Eddeh active mid-click and
            // ⌘C went to the other app, and either one closed it.
            mode = .systemTranslation
            previousApp = selection.app
            panel?.allowsKey = true
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKey()
            state.showSystemTranslation = true
            // When the popover closes itself (Esc, a click outside it),
            // the bar goes with it.
            popoverObserver = state.$showSystemTranslation
                .dropFirst()
                .filter { !$0 }
                .sink { [weak self] _ in
                    Task { @MainActor in
                        if self?.mode == .systemTranslation { self?.hide(returnFocus: true) }
                    }
                }
        case .inline:
            mode = .translation
            let job = TranslationJob(text: selection.text, target: actions.target)
            let view = TranslationView(
                job: job,
                copy: { [weak self] text in self?.actions?.copyTranslation(text) },
                close: { [weak self] in self?.hide() },
                heightChanged: { [weak self] height in self?.resize(height: height) })
            panel?.orderOut(nil)
            let panel = makePanel(NSHostingView(rootView: view), cornerRadius: 12, key: true)
            place(panel)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Panels

    private func makePanel(_ hosting: NSView, cornerRadius: CGFloat, key: Bool) -> PopoverPanel {
        let panel = PopoverPanel(content: hosting, cornerRadius: cornerRadius)
        panel.allowsKey = key
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.onEscape = { [weak self] in self?.hide(returnFocus: true) }
        let size = hosting.fittingSize
        panel.setContentSize(NSSize(width: ceil(size.width), height: ceil(size.height)))
        self.panel = panel
        return panel
    }

    private func resize(height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        panel.setContentSize(NSSize(width: panel.frame.width, height: ceil(height)))
        place(panel)
    }

    private func place(_ panel: NSPanel) {
        guard let anchor else { return }
        let size = panel.frame.size
        let visible = anchor.visible
        var y = anchor.top + 6
        if y + size.height > visible.maxY - 4 { y = anchor.bottom - 6 - size.height }
        y = max(visible.minY + 4, y)
        let x = min(max(anchor.x - size.width / 2, visible.minX + 4), visible.maxX - size.width - 4)
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    /// The selection's bounds when the app gave believable ones (near the
    /// pointer), else a line's height around the pointer.
    private static func anchor(for rect: CGRect?, mouse: NSPoint) -> Anchor {
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        if let rect {
            let cocoa = TextActions.cocoa(rect)
            if cocoa.insetBy(dx: -200, dy: -200).contains(mouse), visible.intersects(cocoa) {
                let x = min(max(mouse.x, cocoa.minX), cocoa.maxX)
                return Anchor(x: x, top: cocoa.maxY, bottom: cocoa.minY, visible: visible)
            }
        }
        return Anchor(x: mouse.x, top: mouse.y + 12, bottom: mouse.y - 14, visible: visible)
    }

    // MARK: Closing

    /// A click anywhere else, typing, scrolling, switching apps, or moving
    /// the pointer well away from the bar closes it. An open translation
    /// only closes on a click outside Eddeh's windows or a switch to
    /// another app.
    private func watch() {
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel, .mouseMoved]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let point = NSEvent.mouseLocation
            MainActor.assumeIsolated { self?.event(type, at: point) }
        }) {
            monitors.append(monitor)
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                // Eddeh itself coming to the front is a click inside the
                // translation, not a switch away.
                guard pid != getpid() else { return }
                self?.hide()
            }
        }
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint) {
        guard let panel else { return }
        if type == .mouseMoved {
            guard mode == .bar else { return }
            let frame = panel.frame
            let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
            let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
            if hypot(dx, dy) > 150 { hide() }
            return
        }
        if mode != .bar {
            // Typing and scrolling leave a translation alone.
            guard type != .keyDown, type != .scrollWheel else { return }
            // So does a click on any of Eddeh's windows (the popover is one).
            let inside = NSApp.windows.contains { $0.isVisible && $0.frame.insetBy(dx: -4, dy: -4).contains(point) }
            if inside { return }
        }
        hide()
    }
}

@MainActor
final class SelectionBarState: ObservableObject {
    @Published var copied = false
    @Published var showSystemTranslation = false
}

/// Two plain text buttons on a small menu-like capsule.
struct SelectionBarView: View {
    @ObservedObject var state: SelectionBarState
    let text: String
    let appName: String
    let canTranslate: Bool
    let copy: () -> Void
    let translate: () -> Void
    let exclude: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            BarButton(title: state.copied ? "Copied" : "Copy", symbol: state.copied ? "checkmark" : nil, action: copy)
            if canTranslate {
                Rectangle()
                    .fill(Color.primary.opacity(0.15))
                    .frame(width: 0.5, height: 14)
                BarButton(title: "Translate", symbol: nil, action: translate)
            }
        }
        .padding(2)
        .fixedSize()
        .systemTranslation(isPresented: $state.showSystemTranslation, text: text)
        .contextMenu {
            Button("Don't Show in \(appName)", action: exclude)
        }
    }
}

private struct BarButton: View {
    let title: String
    let symbol: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold))
                }
                Text(title)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundColor(.primary)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

private struct TranslationHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// The translation: "Spanish → English", the text, and Copy.
struct TranslationView: View {
    @ObservedObject var job: TranslationJob
    let copy: (String) -> Void
    let close: () -> Void
    let heightChanged: (CGFloat) -> Void

    static let width: CGFloat = 300

    private var languages: String {
        if let source = job.sourceName { return "\(source) → \(job.targetName)" }
        return "To \(job.targetName)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(languages)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if case .done(let text) = job.phase {
                    IconButton(symbol: "doc.on.doc", label: "Copy Translation") { copy(text) }
                        .keyboardShortcut("c", modifiers: .command)
                }
            }
            .frame(minHeight: 24)
            content
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(width: Self.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { proxy in
            Color.clear.preference(key: TranslationHeightKey.self, value: proxy.size.height)
        })
        .onPreferenceChange(TranslationHeightKey.self) { height in
            MainActor.assumeIsolated { heightChanged(height) }
        }
        .runsTranslation(job)
    }

    @ViewBuilder
    private var content: some View {
        switch job.phase {
        case .working:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Translating…").foregroundColor(.secondary)
            }
            .font(.system(size: 13))
        case .done(let text):
            if text.count > 500 {
                ScrollView {
                    translated(text)
                }
                .frame(height: 220)
            } else {
                translated(text)
            }
        case .same:
            note("Already in \(job.targetName).")
        case .failed(let message):
            note(message)
        case .needsLanguages:
            VStack(alignment: .leading, spacing: 6) {
                note("Download \(job.sourceName ?? "the language") and \(job.targetName) for Translate.")
                Button("Open Translation Languages…") {
                    close()
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func translated(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
