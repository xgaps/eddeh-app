import AppKit
import SwiftUI

// MARK: Activity panel rows

/// Two quiet rows in the Activity panel, Storage and Battery, each opening
/// its own panel. Each shows the one number worth a glance; the detail
/// waits behind the chevron.
struct HealthLinks: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var disk = DiskHealth.shared
    @ObservedObject private var battery = BatteryHealth.shared

    var body: some View {
        VStack(spacing: 1) {
            HealthLinkRow(symbol: "internaldrive", title: "Storage", detail: storageDetail,
                          value: disk.space.map { "\(Storage.bytes($0.available)) free" } ?? "",
                          action: { model.go(.storage) })
            if let reading = battery.reading {
                HealthLinkRow(symbol: BatteryText.symbol(for: reading), title: "Battery",
                              detail: BatteryText.summary(reading),
                              value: "\(Health.percent(reading.health)) capacity",
                              alert: reading.needsService,
                              action: { model.go(.battery) })
            }
        }
        .onAppear {
            disk.refresh()
            battery.refresh()
        }
    }

    private var storageDetail: String {
        guard let ssd = disk.ssd else { return disk.space?.name ?? "Macintosh HD" }
        if ssd.condition != .good { return "SSD: \(ssd.conditionTitle)" }
        return "SSD life used \(ssd.percentUsed)%"
    }
}

/// A panel row that leads somewhere: round icon, title over a gray
/// detail, a value on the right and a chevron.
private struct HealthLinkRow: View {
    let symbol: String
    let title: String
    let detail: String
    let value: String
    var alert = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                RoundIcon(symbol: symbol, hovering: hovering)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundColor(.primary)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundColor(alert ? .orange : .secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 6)
                Text(value)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Storage panel

// The Storage panel itself is Tools/Storage/StorageViews.swift. What is
// here is the list it shows after Look Inside: a folder's own contents.

/// A folder's largest items after Look Inside: the folder's name (a click
/// goes up) with a refresh button, then up to 15 rows, 6 at a time.
struct LargeFilesSection: View {
    @ObservedObject private var disk = DiskHealth.shared
    static let rowHeight: CGFloat = 32
    static let visibleRows = 6

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let folder = disk.folderStack.last {
                    Button { disk.goUp() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 10, weight: .semibold))
                            Text((folder as NSString).lastPathComponent)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundColor(.secondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                    .tip((folder as NSString).abbreviatingWithTildeInPath)
                }
                Spacer(minLength: 4)
                if disk.scanning {
                    Text(disk.itemCount == 0 ? "Looking…" : "Measuring \(disk.scannedCount) of \(disk.itemCount)…")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                } else if disk.lastScan != nil {
                    if disk.scanStoppedEarly {
                        Text("Stopped after 5 minutes")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    IconButton(symbol: "arrow.clockwise", label: "Look again") { disk.scanLargeFiles() }
                }
            }
            .padding(.horizontal, 4)

            if disk.largeFiles.isEmpty {
                HealthDetail(disk.scanning ? "Measuring…" : "Nothing over 1 MB.")
                    .frame(height: Self.rowHeight)
            } else {
                let shown = CGFloat(min(disk.largeFiles.count, Self.visibleRows))
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(disk.largeFiles) { file in
                            LargeFileRow(file: file,
                                         show: { disk.showInFinder(file) },
                                         lookInside: { disk.lookInside(file.path) })
                        }
                    }
                }
                .frame(height: shown * Self.rowHeight + max(shown - 1, 0))
            }
        }
    }
}

/// An item: its Finder icon, name over its folder, size on the right.
/// On hover, Show in Finder and (folders) Look Inside buttons appear
/// before the size. A click looks inside a folder, else shows the item in
/// Finder.
private struct LargeFileRow: View {
    let file: LargeFile
    let show: () -> Void
    let lookInside: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: file.canLookInside ? lookInside : show) {
                HStack(spacing: 8) {
                    Image(nsImage: FileIcons.icon(for: file.path))
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 22, height: 22)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(file.name)
                            .font(.system(size: 12.5))
                            .foregroundColor(.primary)
                            .truncationMode(.middle)
                        Text(file.folder)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                            .truncationMode(.head)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .tip(file.canLookInside ? "Look inside" : "Show in Finder")
            if hovering {
                IconButton(symbol: "magnifyingglass", label: "Show in Finder", action: show)
                if file.canLookInside {
                    IconButton(symbol: "chevron.right", label: "Look inside", action: lookInside)
                }
            }
            Text(file.isPartial ? "over \(Storage.bytes(file.size))" : Storage.bytes(file.size))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: LargeFilesSection.rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show in Finder", action: show)
            if file.canLookInside { Button("Look Inside", action: lookInside) }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
    }
}

// MARK: Battery panel

/// Maximum capacity against new, cycles, macOS's condition, what's
/// flowing in or out right now, temperature, the charger, and how
/// capacity has moved since Eddeh started keeping a daily sample.
struct BatteryPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var battery = BatteryHealth.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Battery")

            if let reading = battery.reading {
                HealthTitle("Maximum Capacity", Health.percent(reading.health))
                UsageBar(fraction: reading.health, warn: reading.needsService)
                    .padding(.horizontal, 4)
                HealthDetail("\(reading.condition)  ·  \(cyclesText(reading))",
                             color: reading.needsService ? Color.orange : Color.secondary)

                PanelSeparator()
                VStack(spacing: 3) {
                    LabeledValue("Charge", chargeText(reading))
                    if let power = reading.power, abs(power) >= 0.1 {
                        LabeledValue(power > 0 ? "Charging at" : "Using", String(format: "%.1f W", abs(power)))
                    }
                    LabeledValue("Holds", "\(Health.count(reading.fullCapacity)) of \(Health.count(reading.designCapacity)) mAh",
                                 help: "What a full charge holds now, against what it held new.")
                    if let temperature = reading.temperature {
                        LabeledValue("Temperature", String(format: "%.0f °C", temperature))
                    }
                    LabeledValue("Charger", chargerText(reading))
                }
                .padding(.horizontal, 4)

                PanelSeparator()
                trend(reading)
            } else {
                HealthDetail("This Mac has no battery.")
            }

            PanelSeparator()
            PanelActionRow("Battery Settings…") {
                model.closePopover()
                SystemSettings.open("x-apple.systempreferences:com.apple.Battery-Settings.extension")
            }
        }
        .onAppear { battery.setLive(true) }
        .onDisappear { battery.setLive(false) }
    }

    private func cyclesText(_ reading: BatteryReading) -> String {
        if let rated = reading.designCycles, rated > 0 {
            return "\(Health.count(reading.cycles)) of \(Health.count(rated)) cycles"
        }
        return "\(Health.count(reading.cycles)) cycles"
    }

    private func chargeText(_ reading: BatteryReading) -> String {
        var text = "\(reading.percent)%"
        if reading.fullyCharged || (reading.pluggedIn && !reading.charging && reading.percent >= 99) {
            text += ", charged"
        } else if reading.pluggedIn && !reading.charging {
            text += ", on hold"
        } else if let minutes = reading.minutesRemaining {
            text += ", \(Health.duration(minutes)) to \(reading.charging ? "full" : "empty")"
        }
        return text
    }

    private func chargerText(_ reading: BatteryReading) -> String {
        guard reading.pluggedIn else { return "Not connected" }
        if let name = reading.adapterName { return name }
        if let watts = reading.adapterWatts { return "\(watts) W" }
        return "Connected"
    }

    /// Maximum capacity over time, one sample a day, from the first day
    /// Eddeh ran.
    @ViewBuilder
    private func trend(_ reading: BatteryReading) -> some View {
        let samples = battery.history
        HealthTitle("Since \(samples.first.map { Health.date($0.date) } ?? "today")", trendChange(samples))
        if samples.count >= 2 {
            // 70% to 100% fills the height; Apple's service line is 80%.
            Sparkline(values: samples.map { min(max(($0.health - 0.7) / 0.3, 0), 1) },
                      capacity: samples.count)
                .frame(height: 36)
                .padding(.horizontal, 4)
        } else {
            HealthDetail("Eddeh notes the capacity once a day.\nA trend shows after a few days.")
        }
    }

    private func trendChange(_ samples: [BatterySample]) -> String {
        guard let first = samples.first, let last = samples.last, samples.count >= 2 else { return "" }
        let points = Int(((last.health - first.health) * 100).rounded())
        let cycles = last.cycles - first.cycles
        let change = points == 0 ? "No change" : "\(points > 0 ? "+" : "")\(points) points"
        return cycles > 0 ? "\(change), \(cycles) cycles" : change
    }
}

// MARK: Pieces

/// A section's gray title and its value on the right.
struct HealthTitle: View {
    let title: String
    let value: String
    var valueColor: Color = .primary

    init(_ title: String, _ value: String, valueColor: Color = .primary) {
        self.title = title
        self.value = value
        self.valueColor = valueColor
    }

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(valueColor)
                .monospacedDigit()
        }
        .lineLimit(1)
        .padding(.horizontal, 4)
    }
}

/// A gray line under a bar.
struct HealthDetail: View {
    let text: String
    var color: Color = .secondary

    init(_ text: String, color: Color = .secondary) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundColor(color)
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }
}

/// "Data written ....... 41.2 TB": a gray label, the value on the right.
struct LabeledValue: View {
    let label: String
    let value: String
    var help: String?
    var color: Color = .primary

    init(_ label: String, _ value: String, help: String? = nil, color: Color = .primary) {
        self.label = label
        self.value = value
        self.help = help
        self.color = color
    }

    var body: some View {
        HStack {
            Text(label)
                .foregroundColor(.secondary)
            Spacer(minLength: 6)
            Text(value)
                .foregroundColor(color)
                .monospacedDigit()
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .frame(height: 17)
        .tip(help ?? "")
        .accessibilityElement(children: .combine)
    }
}

/// A thin bar like the Memory bar: gray, orange when there's a concern.
struct UsageBar: View {
    let fraction: Double
    var warn = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Brand.sliderTrack)
                Capsule()
                    .fill(warn ? Color.orange : Color.secondary)
                    .frame(width: max(proxy.size.height, proxy.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Finder icons by path, kept so rows don't reload them.
@MainActor
enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for path: String) -> NSImage {
        if let image = cache[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}

enum SystemSettings {
    static func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
}

enum BatteryText {
    static func symbol(for reading: BatteryReading) -> String {
        if reading.charging { return "battery.100.bolt" }
        switch reading.percent {
        case 88...: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }

    /// "412 cycles · Normal", or the concern when there is one.
    static func summary(_ reading: BatteryReading) -> String {
        "\(Health.count(reading.cycles)) cycles  ·  \(reading.condition)"
    }
}

/// Disk sizes the way Finder counts them (1 GB = 1,000,000,000 bytes).
enum Storage {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func bytes(_ value: UInt64) -> String {
        bytes(Int64(clamping: value))
    }
}

enum Health {
    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    static func count<T: BinaryInteger>(_ value: T) -> String {
        NumberFormatter.localizedString(from: NSNumber(value: Int64(clamping: value)), number: .decimal)
    }

    /// "2,140 hours (89 days)".
    static func hours(_ value: UInt64) -> String {
        let days = value / 24
        return days >= 2 ? "\(count(value)) h, \(count(days)) days" : "\(count(value)) hours"
    }

    /// "2 h 10 min", "45 min".
    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    static func date(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate(
            Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year) ? "d MMM" : "d MMM yyyy")
        return formatter.string(from: date)
    }
}
