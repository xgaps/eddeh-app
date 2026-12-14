import AppKit
import SwiftUI

/// The half-width Activity card on the home: CPU with a small graph of the
/// last two minutes, and memory used, as in the mock. A click opens the
/// Activity panel.
struct ActivityModule: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var activity = SystemActivity.shared
    @State private var hovering = false

    var body: some View {
        Button { model.go(.activity) } label: {
            ModuleCard {
                VStack(alignment: .leading, spacing: 4) {
                    valueRow("CPU", SystemActivity.percent(activity.cpu))
                    Sparkline(values: activity.cpuHistory, capacity: SystemActivity.historyLength)
                        .frame(height: 22)
                    valueRow("Memory", SystemActivity.bytes(activity.memoryUsed))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.03 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(ToolCatalog.activity.helpText)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Activity")
    }

    private func valueRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
        }
        .lineLimit(1)
    }
}

/// A gray line graph, newest value at the right edge. Until `capacity`
/// samples are in, the ones there are spread over the whole width, so the
/// graph is never a short dash in an empty box.
struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    var lineWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let step = size.width / CGFloat(max(min(values.count, capacity) - 1, 1))
            let points = values.enumerated().map { index, value in
                CGPoint(x: size.width - CGFloat(values.count - 1 - index) * step,
                        y: size.height - lineWidth / 2 - CGFloat(min(max(value, 0), 1)) * (size.height - lineWidth))
            }
            ZStack {
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
                        path.closeSubpath()
                    }
                    .fill(Color.secondary.opacity(0.18))
                    Path { path in
                        path.move(to: points[0])
                        points.dropFirst().forEach { path.addLine(to: $0) }
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The Activity panel: CPU with a larger graph, memory with its pressure,
/// and every running app and process, heaviest first, with Quit and
/// Force Quit (asked inline before anything is stopped).
struct ActivityPanel: View {
    @ObservedObject private var activity = SystemActivity.shared
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Activity")

            sectionTitle("CPU", SystemActivity.percent(activity.cpu))
            Sparkline(values: activity.cpuHistory, capacity: SystemActivity.historyLength)
                .frame(height: 44)
                .padding(.horizontal, 4)
            detail("User \(SystemActivity.percent(activity.cpuUser))  ·  System \(SystemActivity.percent(activity.cpuSystem))")

            PanelSeparator()

            sectionTitle("Memory",
                         "\(SystemActivity.bytes(activity.memoryUsed)) of \(SystemActivity.bytes(activity.memoryTotal))")
            MemoryBar(used: Double(activity.memoryUsed) / Double(max(activity.memoryTotal, 1)),
                      pressure: activity.pressure)
                .padding(.horizontal, 4)
            detail("Pressure \(activity.pressure.title)  ·  Cached \(SystemActivity.bytes(activity.memoryCached))  ·  Swap \(SystemActivity.bytes(activity.swapUsed))")

            PanelSeparator()

            HealthLinks()

            PanelSeparator()

            ProcessList()

            PanelSeparator()
            PanelActionRow("Open Activity Monitor…") {
                model.closePopover()
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
        }
        .onAppear { activity.setPanelOpen(true) }
        .onDisappear { activity.setPanelOpen(false) }
    }

    private func sectionTitle(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
        }
        .lineLimit(1)
        .padding(.horizontal, 4)
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .monospacedDigit()
            .lineLimit(1)
            .padding(.horizontal, 4)
    }
}

/// Memory used as a share of the Mac's memory. Gray while pressure is
/// normal; orange or red when macOS reports memory pressure.
private struct MemoryBar: View {
    let used: Double
    let pressure: SystemActivity.Pressure

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.sliderTrack)
                Capsule()
                    .fill(color)
                    .frame(width: max(proxy.size.height, proxy.size.width * min(max(used, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var color: Color {
        switch pressure {
        case .normal: return Color.secondary
        case .warning: return .yellow
        case .critical: return .red
        }
    }
}

/// Running apps and processes, heaviest first by CPU or memory (the
/// menu on the right), apps first if chosen. Hover a row for its quit
/// button; ⌥-click it, or right-click, for Force Quit. Nothing is stopped
/// until the row's own Quit is clicked.
private struct ProcessList: View {
    @ObservedObject private var activity = SystemActivity.shared
    static let rowHeight: CGFloat = 26
    static let visibleRows = 8

    var body: some View {
        let all = activity.sortedProcesses
        let unverified = all.filter { activity.issues(of: $0) != nil }
        let list = activity.onlyUnverified ? unverified : all
        let apps = activity.appsFirst ? list.filter(\.isApp) : []
        let others = activity.appsFirst ? list.filter { !$0.isApp } : list
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Processes")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                if !unverified.isEmpty || activity.onlyUnverified {
                    Button { activity.onlyUnverified.toggle() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.shield")
                            Text("\(unverified.count) unverified")
                        }
                        .font(.system(size: 11))
                        .foregroundColor(activity.onlyUnverified ? .accentColor : .secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                    .tip(activity.onlyUnverified ? "Show all processes"
                          : "Show only programs that aren't signed by a known developer and notarized by Apple")
                }
                Spacer(minLength: 4)
                sortMenu
            }
            .padding(.horizontal, 4)

            if list.isEmpty {
                Text(activity.onlyUnverified ? "Nothing unverified is running." : "Measuring…")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: Self.rowHeight)
            } else {
                let headers = activity.appsFirst && !apps.isEmpty
                let count = list.count + (headers ? 2 : 0)
                let shown = CGFloat(min(count, Self.visibleRows))
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            if headers {
                                groupLabel("Apps")
                                rows(apps)
                                groupLabel("Background")
                            }
                            rows(others)
                        }
                    }
                    // Whole rows only, so the last one isn't cut in half.
                    .frame(height: shown * Self.rowHeight + max(shown - 1, 0))
                    // A new sort or filter starts at the top, heaviest first.
                    .onChange(of: "\(activity.sortKey)|\(activity.appsFirst)|\(activity.onlyUnverified)") { _ in
                        if headers {
                            proxy.scrollTo("label-Apps", anchor: .top)
                        } else if let first = others.first?.id {
                            proxy.scrollTo(first, anchor: .top)
                        }
                    }
                    .onChange(of: activity.confirming) { confirming in
                        if let id = confirming?.id {
                            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                        }
                    }
                }
            }
        }
        .onChange(of: list.map(\.id)) { ids in
            if let id = activity.confirming?.id, !ids.contains(id) { activity.confirming = nil }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $activity.sortKey) {
                Text("CPU").tag(SystemActivity.SortKey.cpu)
                Text("Memory").tag(SystemActivity.SortKey.memory)
            }
            .pickerStyle(.inline)
            Divider()
            Toggle("List Apps First", isOn: $activity.appsFirst)
            Toggle("Show Only Unverified", isOn: $activity.onlyUnverified)
        } label: {
            HStack(spacing: 3) {
                Text(activity.sortKey == .cpu ? "CPU" : "Memory")
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tip("Sort and group the list")
    }

    private func groupLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .padding(.horizontal, 6)
            .padding(.bottom, 3)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, maxHeight: Self.rowHeight, alignment: .bottomLeading)
            .id("label-" + title)
    }

    private func rows(_ items: [AppUsage]) -> some View {
        ForEach(items) { item in
            ProcessRow(item: item, sortKey: activity.sortKey, issues: activity.issues(of: item),
                       confirmingForce: activity.confirming?.id == item.id ? activity.confirming?.force : nil,
                       ask: { force in activity.confirming = .init(id: item.id, force: force) },
                       cancel: { activity.confirming = nil },
                       confirm: { force in activity.confirmQuit(item, force: force) })
        }
    }
}

/// One app or process: icon and name, then its numbers (the sort key in
/// bold). Hover shows a quit button; while asking, the row reads
/// "Quit Chrome?" with Cancel and Quit.
private struct ProcessRow: View {
    let item: AppUsage
    let sortKey: SystemActivity.SortKey
    /// Why it's unverified; nil when it's fine.
    let issues: [String]?
    /// nil when not asking; false for Quit, true for Force Quit.
    let confirmingForce: Bool?
    let ask: (Bool) -> Void
    let cancel: () -> Void
    let confirm: (Bool) -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 20, height: 20)
            if let force = confirmingForce {
                // Cancel, Quit and Force Quit side by side; ⌥-click made
                // Force Quit the default (Return).
                Text(item.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                ConfirmButton("Cancel") { cancel() }
                    .keyboardShortcut(.cancelAction)
                if force {
                    ConfirmButton("Quit") { confirm(false) }
                    ConfirmButton("Force Quit", destructive: true) { confirm(true) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    ConfirmButton("Quit") { confirm(false) }
                        .keyboardShortcut(.defaultAction)
                    ConfirmButton("Force Quit", destructive: true) { confirm(true) }
                }
            } else {
                Text(item.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let issues {
                    Image(systemName: "exclamationmark.shield")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .tip("Unverified: " + issues.joined(separator: ". ") + ".")
                        .accessibilityLabel("Unverified")
                }
                Spacer(minLength: 6)
                if hovering && !item.isProtected {
                    Button {
                        ask(NSEvent.modifierFlags.contains(.option))
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressDimStyle())
                    .tip("Quit \(item.name) · ⌥-click to force quit")
                    .accessibilityLabel("Quit \(item.name)")
                }
                Text(sortKey == .cpu ? SystemActivity.bytes(item.memory) : cpuText)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                Text(sortKey == .cpu ? cpuText : SystemActivity.bytes(item.memory))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .frame(minWidth: sortKey == .cpu ? 40 : 58, alignment: .trailing)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: ProcessList.rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(hovering || confirmingForce != nil ? Brand.round : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if let issues {
                Section("Unverified") {
                    ForEach(issues, id: \.self) { Text($0) }
                }
            }
            if !item.isProtected {
                Button("Quit \(item.name)…") { ask(false) }
                Button("Force Quit \(item.name)…") { ask(true) }
            }
            if let path = item.checkPath ?? item.bundlePath {
                Divider()
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Like Activity Monitor: 100% is one full core.
    private var cpuText: String {
        let value = item.cpu * 100
        return value < 10 ? String(format: "%.1f%%", value) : "\(Int(value.rounded()))%"
    }

    @ViewBuilder
    private var icon: some View {
        if let path = item.bundlePath {
            Image(nsImage: AppIcons.icon(for: path))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Brand.round))
        }
    }
}

/// A small capsule button for inline confirmations.
private struct ConfirmButton: View {
    let title: String
    var destructive = false
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, destructive: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.destructive = destructive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(destructive ? .red : .primary)
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Capsule().fill(hovering ? Brand.roundHover : Brand.round))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

/// App icons by bundle path, kept so rows don't reload them every sample.
@MainActor
enum AppIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        if let image = cache[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}
