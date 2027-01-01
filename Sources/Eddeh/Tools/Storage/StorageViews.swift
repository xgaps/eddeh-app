import AppKit
import SwiftUI

// MARK: Storage panel

/// What takes the space on this Mac, as one list, biggest first (Ahmed's
/// pick, 2026-12-13): the disk's bar by group, how much is safe to clear,
/// then every app, tool and folder with all of its scattered places added
/// up. A row opens in place to its parts (cache, models, website data),
/// each saying what it is and whether it is safe to clear. Nothing here
/// deletes anything; Uninstall (2026-12-28) moves an app and what it left
/// to the Trash, after showing it all and a click.
struct StoragePanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var disk = DiskHealth.shared
    @ObservedObject private var scan = StorageScan.shared
    @ObservedObject private var uninstall = AppUninstall.shared
    @State private var showsDrive = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Storage")
            summary

            PanelSeparator()
            if uninstall.isShowing {
                // Uninstall: what an app would take with it, asked first.
                UninstallSection()
            } else if disk.folderStack.isEmpty {
                StorageList()
            } else {
                // Look Inside: a folder's own contents, with the way back up.
                LargeFilesSection()
            }

            if !uninstall.isShowing, disk.folderStack.isEmpty, let result = scan.result, !scan.scanning,
               !result.fullAccess, !result.leftOut.isEmpty {
                PanelSeparator()
                StorageLeftOut(result: result,
                               bytes: scan.shares(space: scan.space(real: disk.space)).totals.notCounted)
            }

            PanelSeparator()
            drive

            if !uninstall.isShowing {
                PanelSeparator()
                PanelActionRow("Uninstall an App…") { uninstall.choose(model: model) }
                    .tip("Removes an app with what it left on this Mac. Eddeh shows what goes first, and it all goes to the Trash.")
            }

            PanelSeparator()
            PanelActionRow("Storage Settings…") {
                model.closePopover()
                SystemSettings.open("x-apple.systempreferences:com.apple.settings.Storage")
            }
        }
        .onAppear {
            disk.panelOpened()
            scan.panelOpened()
        }
        .onDisappear {
            disk.panelClosed()
            uninstall.close()
        }
    }

    // MARK: The disk

    /// The disk's name and free space, the bar, and the safe-to-clear line.
    @ViewBuilder
    private var summary: some View {
        let space = scan.space(real: disk.space)
        let split = scan.shares(space: space)
        if let space {
            let purgeable: String = split.totals.purgeable > 0
                ? "Free as Finder counts it. \(Storage.bytes(split.totals.purgeable)) of it is space macOS frees by itself when it is needed."
                : ""
            let clones = scan.shown?.clones ?? 0
            let shared: String = clones > 0
                ? "Copies that share their space on the disk (a duplicate made in Finder) are counted once: \(Storage.bytes(clones)) would have been counted twice."
                : ""
            HealthTitle(space.name, "\(Storage.bytes(space.available)) free of \(Storage.bytes(space.total))")
                .tip([purgeable, shared].filter { !$0.isEmpty }.joined(separator: "\n"))
            if split.shares.isEmpty {
                UsageBar(fraction: Double(space.used) / Double(max(space.total, 1)))
                    .padding(.horizontal, 4)
                HealthDetail("\(Storage.bytes(space.used)) used")
            } else {
                StorageBar(shares: split.shares, total: max(split.totals.total, 1))
                    .padding(.horizontal, 4)
                StorageLegend(shares: split.shares)
            }
        } else {
            HealthDetail(disk.loaded ? "Couldn't read the disk." : "Reading…")
        }
        if let shown = scan.shown, shown.safe > 0 {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(Brand.green)
                Text("\(Storage.bytes(shown.safe)) is safe to clear: caches and packages that come back.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .padding(.top, 1)
            .accessibilityElement(children: .combine)
        }
        if let shown = scan.shown, let snapshots = shown.snapshots, !snapshots.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Text(StorageText.snapshots(snapshots))
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            .tip("macOS doesn't say how much a snapshot holds. Time Machine's go by themselves after a day, or sooner when space runs low.")
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: The drive

    /// The SSD's own health log: one line, which opens to the numbers.
    @ViewBuilder
    private var drive: some View {
        if let ssd = disk.ssd {
            Button { showsDrive.toggle() } label: {
                HStack(spacing: 6) {
                    Text("SSD Health")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    Text(ssd.condition == .good ? "Good, \(ssd.percentUsed)% of its life used" : ssd.conditionTitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(ssd.condition == .good ? Color.primary
                                         : (ssd.condition == .worn ? Color.orange : Color.red))
                        .monospacedDigit()
                    Image(systemName: showsDrive ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 10)
                }
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .accessibilityLabel("SSD Health: \(ssd.conditionTitle)")
            if showsDrive {
                driveNumbers(ssd)
            }
        } else if disk.loaded {
            HealthTitle("SSD Health", "")
            HealthDetail("This drive doesn't share its health log.")
        }
    }

    private func driveNumbers(_ ssd: SSDHealth) -> some View {
        VStack(spacing: 3) {
            LabeledValue("Life used", "\(ssd.percentUsed)%",
                         help: "The drive's own estimate of its rated endurance used so far. 100% is the rated life, not the end of the drive.")
            LabeledValue("Data written", Storage.bytes(ssd.bytesWritten),
                         help: "Everything written to the drive since it was made. Writing is what wears an SSD.")
            LabeledValue("Powered on", Health.hours(ssd.powerOnHours),
                         help: "Hours the drive has been on, over \(Health.count(ssd.powerCycles)) starts.")
            if let temperature = ssd.temperature {
                LabeledValue("Temperature", "\(temperature) °C")
            }
            if ssd.availableSpare < 100 || ssd.mediaErrors > 0 {
                LabeledValue("Spare blocks", "\(ssd.availableSpare)%",
                             help: "Reserve blocks left to replace worn ones. The drive warns below \(ssd.spareThreshold)%.")
            }
            if ssd.mediaErrors > 0 {
                LabeledValue("Media errors", Health.count(ssd.mediaErrors), color: .red)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: The bar

enum StorageLook {
    /// A group's color in the bar and its legend. Color here says which
    /// share is which, nothing else.
    static func color(_ share: String) -> Color {
        switch share {
        case "apps": return Color(red: 0x4A / 255, green: 0x9E / 255, blue: 1)
        case "developer": return Brand.green
        case "files": return Brand.yellow
        case "system": return Color(white: 0.56)
        case "other": return Color(red: 0.69, green: 0.56, blue: 0.94)
        default: return Color.primary.opacity(0.28)
        }
    }

    static let rowHeight: CGFloat = 34
    static let visibleRows = 8
    /// Items under this size are summed in one last line.
    static let least: Int64 = 50_000_000
    /// Parts shown per item; the rest are summed in one line.
    static let mostParts = 8
    /// Where an item's parts begin: under its name, past its icon.
    static let indent: CGFloat = 36
}

/// The disk as one bar: a segment per group, then what wasn't looked at.
/// What is left of the track is free space.
private struct StorageBar: View {
    let shares: [StorageShare]
    let total: Int64
    @Environment(\.inNotch) private var inNotch

    var body: some View {
        GeometryReader { proxy in
            let gap: CGFloat = 1.5
            let usable = max(proxy.size.width - gap * CGFloat(shares.count), 0)
            HStack(spacing: gap) {
                ForEach(shares) { share in
                    Rectangle()
                        .fill(StorageLook.color(share.id))
                        .frame(width: max(2, usable * CGFloat(Double(share.bytes) / Double(total))))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 10)
        .background(inNotch ? Brand.notchSliderTrack : Brand.sliderTrack)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The bar's shares by name, with their sizes.
private struct StorageLegend: View {
    let shares: [StorageShare]

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 10, alignment: .leading)],
                  alignment: .leading, spacing: 3) {
            ForEach(shares) { share in
                HStack(spacing: 5) {
                    Circle()
                        .fill(StorageLook.color(share.id))
                        .frame(width: 7, height: 7)
                    Text(share.name)
                        .foregroundColor(.secondary)
                    Text(Storage.bytes(share.bytes))
                        .foregroundColor(.primary)
                        .monospacedDigit()
                }
                .font(.system(size: 11))
                .lineLimit(1)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 4)
    }
}

// MARK: The list

/// "What Takes the Space": every item of 50 MB and up, biggest first,
/// eight rows at a time. The first scan waits for a click and later ones
/// for the refresh button: a scan reads the whole disk for a few minutes.
private struct StorageList: View {
    @ObservedObject private var scan = StorageScan.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            if let shown = scan.shown {
                list(shown)
            } else if scan.scanning {
                HealthDetail("Looking through this Mac…")
                    .frame(height: StorageLook.rowHeight)
            } else {
                PanelActionRow("Find What Takes the Space") { scan.scan() }
                HealthDetail("Adds up every app with its cache and data, developer tools and your folders. It only reads, and takes a few minutes.")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("What Takes the Space")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            Spacer(minLength: 4)
            if scan.scanning {
                Text(scan.total == 0 ? "Looking…" : "Measuring \(Health.count(scan.done)) of \(Health.count(scan.total))…")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                SmallButton("Stop", height: 20) { scan.stop() }
            } else if let result = scan.result {
                if let date = result.date {
                    Text(scan.isSample ? "Sample" : "Measured \(StorageText.ago(date))")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                IconButton(symbol: "arrow.clockwise", label: "Measure again") { scan.scan() }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 4)
        .frame(minHeight: 24)
    }

    @ViewBuilder
    private func list(_ shown: StorageResult) -> some View {
        let listed = shown.items.filter { $0.bytes >= StorageLook.least }
        let rest = shown.items.count - listed.count
        if listed.isEmpty {
            HealthDetail(scan.scanning ? "Measuring…" : "Nothing over 50 MB.")
                .frame(height: StorageLook.rowHeight)
        } else {
            // An open item needs room for its parts, so the list is then
            // as tall as it gets.
            let rows = CGFloat(scan.openItem == nil ? min(listed.count + (rest > 0 ? 1 : 0), StorageLook.visibleRows)
                               : StorageLook.visibleRows)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(listed) { item in
                            StorageItemRow(item: item, isOpen: scan.openItem == item.id) {
                                scan.openItem = scan.openItem == item.id ? nil : item.id
                            }
                            .id(item.id)
                            if scan.openItem == item.id {
                                StorageParts(item: item)
                            }
                        }
                        if rest > 0 {
                            let small = shown.items.filter { $0.bytes < StorageLook.least }.reduce(Int64(0)) { $0 + $1.bytes }
                            Text("and \(Health.count(rest)) smaller \(rest == 1 ? "one" : "ones"), \(Storage.bytes(small)) together")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 6)
                                .frame(height: StorageLook.rowHeight)
                        }
                    }
                }
                .frame(height: rows * StorageLook.rowHeight + max(rows - 1, 0))
                .onChange(of: scan.openItem) { open in
                    guard let open else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(open, anchor: .top) }
                }
            }
        }
    }
}

/// An app, a tool or a folder: its icon, its name over what of it is safe
/// to clear, its size, and a chevron. A click opens its parts.
private struct StorageItemRow: View {
    let item: StorageEntry
    let isOpen: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                StorageIcon(item: item)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.name)
                        .font(.system(size: 12.5))
                        .foregroundColor(.primary)
                        .truncationMode(.middle)
                    if item.safe >= 1_000_000 {
                        Text("\(Storage.bytes(item.safe)) safe to clear")
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Text(Storage.bytes(item.bytes))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 10)
            }
            .padding(.horizontal, 6)
            .frame(height: StorageLook.rowHeight)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hovering || isOpen ? Brand.round : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(item.about)
        .accessibilityElement(children: .combine)
        .accessibilityHint(isOpen ? "Closes its parts" : "Shows what it is made of")
        .contextMenu {
            if let path = item.app ?? item.path {
                Button("Show in Finder") { StorageText.showInFinder(path) }
                if item.folder {
                    Button("Look Inside") { DiskHealth.shared.lookInside(path) }
                }
                Button("Copy Path") { StorageText.copy(path) }
            }
            if let app = item.app, AppUninstall.canOffer(app) {
                Divider()
                Button("Uninstall \(item.name)…") { AppUninstall.shared.begin(app: app) }
            }
        }
    }
}

/// The app's own icon or the folder's, else the catalog's symbol.
private struct StorageIcon: View {
    let item: StorageEntry

    var body: some View {
        if let path = item.app ?? (item.folder ? item.path : nil), FileManager.default.fileExists(atPath: path) {
            Image(nsImage: FileIcons.icon(for: path))
                .resizable()
                .interpolation(.high)
                .frame(width: 22, height: 22)
        } else {
            Image(systemName: item.symbol ?? "shippingbox")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Brand.round))
        }
    }
}

/// An open item's parts, biggest first, under one line on what the item
/// keeps.
private struct StorageParts: View {
    let item: StorageEntry

    var body: some View {
        let parts = Array(item.parts.prefix(StorageLook.mostParts))
        let rest = item.parts.count - parts.count
        VStack(alignment: .leading, spacing: 1) {
            if !item.about.isEmpty {
                Text(item.about)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, StorageLook.indent)
                    .padding(.trailing, 6)
                    .padding(.vertical, 3)
            }
            ForEach(parts) { part in
                StoragePartRow(part: part)
            }
            if rest > 0 {
                let small = item.parts.dropFirst(parts.count).reduce(Int64(0)) { $0 + $1.bytes }
                Text("and \(rest) smaller \(rest == 1 ? "one" : "ones"), \(Storage.bytes(small)) together")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.leading, StorageLook.indent)
                    .padding(.vertical, 3)
            }
            if let app = item.app, AppUninstall.canOffer(app) {
                HStack {
                    SmallButton("Uninstall \(item.name)…", height: 20) { AppUninstall.shared.begin(app: app) }
                        .tip("Shows what removing it takes, with what it left on this Mac. Nothing moves until you say so, and it all goes to the Trash.")
                    Spacer(minLength: 0)
                }
                .padding(.leading, StorageLook.indent)
                .padding(.top, 3)
            }
        }
        .padding(.bottom, 5)
    }
}

/// One part: its name, whether it is safe to clear, what it is, its size.
/// The tooltip adds how to clear it and where it is.
private struct StoragePartRow: View {
    let part: StoragePart
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(part.count > 1 ? "\(part.name) (\(Health.count(part.count)))" : part.name)
                        .font(.system(size: 12))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    StorageTag(clear: part.clear)
                }
                if !part.what.isEmpty {
                    Text(part.what)
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if part.clear == "safe", let recent = part.recent, recent > 0 {
                    Text(recent >= part.bytes
                         ? "Changed this week, so not counted as safe yet."
                         : "\(Storage.bytes(recent)) of it changed this week, so it isn't counted as safe.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if hovering, let place = part.places.first {
                IconButton(symbol: "magnifyingglass", label: "Show in Finder") { StorageText.showInFinder(place.path) }
            }
            Text(Storage.bytes(part.bytes))
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.trailing, 16)
        }
        .padding(.leading, StorageLook.indent)
        .padding(.trailing, 6)
        .padding(.vertical, 3)
        .frame(minHeight: 30)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .tip(StorageText.detail(part))
        .accessibilityElement(children: .combine)
        .contextMenu {
            if let place = part.places.first {
                Button("Show in Finder") { StorageText.showInFinder(place.path) }
                if StorageText.isFolder(place.path) {
                    Button("Look Inside") { DiskHealth.shared.lookInside(place.path) }
                }
                Button("Copy Path") { StorageText.copy(place.path) }
            }
        }
    }
}

/// "Safe to clear" in green, "Clear with care" in gray, nothing for what
/// should stay.
private struct StorageTag: View {
    let clear: String

    var body: some View {
        if clear == "safe" {
            tag("Safe to clear", text: Brand.green, fill: Brand.green.opacity(0.16))
        } else if clear == "care" {
            tag("Clear with care", text: .secondary, fill: Brand.round)
        }
    }

    private func tag(_ title: String, text: Color, fill: Color) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundColor(text)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(Capsule().fill(fill))
    }
}

// MARK: What wasn't looked at

/// What macOS keeps Eddeh out of, and the way to let it in. Eddeh never
/// asks by itself: the button opens System Settings' Full Disk Access
/// list, where the person turns Eddeh on, or doesn't.
private struct StorageLeftOut: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var scan = StorageScan.shared
    let result: StorageResult
    let bytes: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HealthTitle("Not Looked At Yet", bytes > 0 ? Storage.bytes(bytes) : "")
            HStack(alignment: .center, spacing: 8) {
                Text(explanation)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if scan.fullAccess {
                    SmallButton("Measure Again") { scan.scan() }
                } else {
                    SmallButton("Allow…") {
                        model.closePopover()
                        SystemSettings.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
                    }
                    .tip("Opens Full Disk Access in System Settings. Turn Eddeh on there, then measure again. Eddeh still only reads.")
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var explanation: String {
        if scan.fullAccess {
            return "Eddeh has Full Disk Access now. Measure again to count the rest."
        }
        return "macOS keeps apps out of \(StorageText.list(result.leftOut)). With Full Disk Access, Eddeh can count them too."
    }
}

// MARK: Words

enum StorageText {
    /// "just now", "12 min ago", "3 h ago", "yesterday", "on 12 Dec".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 90 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if seconds < 24 * 3600 { return "\(Int(seconds / 3600)) h ago" }
        if Calendar.current.isDateInYesterday(date) { return "yesterday" }
        return "on \(Health.date(date))"
    }

    /// "Photos, Mail and Messages"; past five names, "… and 4 more".
    static func list(_ names: [String]) -> String {
        guard names.count > 6 else { return ListFormatter.localizedString(byJoining: names) }
        return names.prefix(5).joined(separator: ", ") + " and \(names.count - 5) more"
    }

    /// A part's tooltip: what it is, how to clear it, and where it is.
    static func detail(_ part: StoragePart) -> String {
        var lines: [String] = []
        if !part.what.isEmpty { lines.append(part.what) }
        if !part.how.isEmpty { lines.append(part.how) }
        for place in part.places {
            let name = place.label ?? (place.path as NSString).abbreviatingWithTildeInPath
            lines.append("\(name)  \(Storage.bytes(place.bytes))")
        }
        if part.count > part.places.count, !part.places.isEmpty {
            lines.append("and \(Health.count(part.count - part.places.count)) more")
        }
        return lines.joined(separator: "\n")
    }

    /// "Time Machine keeps 3 local snapshots on the disk: files you
    /// delete stay there until macOS removes them."
    static func snapshots(_ snapshots: [StorageSnapshot]) -> String {
        var owners: [String] = []
        for snapshot in snapshots where !owners.contains(snapshot.owner) { owners.append(snapshot.owner) }
        let count = snapshots.count == 1 ? "a local snapshot" : "\(snapshots.count) local snapshots"
        let verb = owners.count == 1 ? "keeps" : "keep"
        return "\(list(owners)) \(verb) \(count) on the disk: files you delete stay there until macOS removes them."
    }

    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    static func showInFinder(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    static func copy(_ path: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(path, forType: .string)
    }
}
