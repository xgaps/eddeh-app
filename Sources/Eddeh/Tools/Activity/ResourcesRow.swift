import SwiftUI

/// The home's Resources row: a quick look at CPU, memory, disk, battery
/// and internet (Ahmed, 2026-12-12), each a round gauge with its number,
/// the unit small under it and a ring for the share. CPU and Memory open
/// Activity, Disk opens Storage, Battery opens Battery; Internet shows the
/// last download speed, and a click runs the test (again to stop it).
/// The rest of each reading is in the tooltip.
struct ResourcesRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var activity = SystemActivity.shared
    @ObservedObject private var disk = DiskHealth.shared
    @ObservedObject private var battery = BatteryHealth.shared
    @ObservedObject private var speed = SpeedTest.shared

    var body: some View {
        HomeRow("Resources") {
            LazyVGrid(columns: HomeRowLook.grid, spacing: HomeRowLook.lineGap) {
                ForEach(Resource.all(model: model, activity: activity, disk: disk, battery: battery, speed: speed)) { resource in
                    GaugeButton(name: resource.name, number: resource.number, unit: resource.unit,
                                fraction: resource.fraction, dimmed: resource.dimmed,
                                numberSize: resource.numberSize, help: resource.help,
                                action: resource.action)
                }
            }
        }
        // CPU and memory are sampled all the time. Disk space and the
        // battery's charge are read when the panel opens
        // (AppModel.panelOpened) and when the home comes back.
        .onAppear {
            disk.refresh()
            battery.refresh()
        }
    }

    /// "81" for 0.81.
    static func whole(_ share: Double) -> String {
        "\(Int((share * 100).rounded()))"
    }

    /// The download speed as it fits a gauge: "668" Mbps, "8.4" Mbps,
    /// "1.2" Gbps.
    /// Download and upload as one reading: "693/52" Mbps, "8.4/1.2"
    /// Mbps, "1.2/0.9" Gbps. The unit goes by the download, and both
    /// numbers are in it.
    static func pair(down: Double, up: Double) -> (value: String, unit: String) {
        var scale = 1_000_000.0
        var unit = "Mbps"
        if down / scale >= 999.5 { scale = 1_000_000_000; unit = "Gbps" }
        func short(_ bits: Double) -> String {
            let value = bits / scale
            return String(format: value >= 9.95 ? "%.0f" : value >= 0.095 ? "%.1f" : "%.2f", value)
        }
        return ("\(short(down))/\(short(up))", unit)
    }

    static func rate(_ bitsPerSecond: Double) -> (value: String, unit: String) {
        var value = bitsPerSecond / 1_000_000
        var unit = "Mbps"
        if value >= 999.5 { value /= 1000; unit = "Gbps" }
        return (String(format: value >= 9.95 ? "%.0f" : "%.1f", value), unit)
    }
}

/// One reading of the home's quick look at the Mac: its name, the number
/// and its unit, how full it is, and what a click does. The Resources row
/// draws each as a round gauge, the Resources tile as a plain number.
struct Resource: Identifiable {
    let name: String
    let number: String
    let unit: String
    /// The share for a gauge's ring, 0...1. nil for a reading without one.
    var fraction: Double?
    /// Drawn faint.
    var dimmed = false
    /// A low share is the bad end (the battery); for CPU, memory and
    /// disk a high one is.
    var lowIsBad = false
    /// The ring's color when it isn't color coded (the speed test's
    /// progress).
    var tint: Color? = nil
    /// The number's size at a 30 pt circle: smaller for a pair such as
    /// "693/52" (the speed test's download and upload).
    var numberSize: CGFloat = RingGauge.numberSize
    let help: String
    /// Who it is when the name changes (Internet while it tests).
    var key: String? = nil
    let action: () -> Void

    var id: String { key ?? name }

    /// The ring's color in the tiles (Ahmed, 2026-12-13: "also color
    /// coded gauge"): green while fine, yellow from 60% (from 40% down
    /// for the battery), red from 85% (from 20% down). Softer shades
    /// than the system's, which read too bright on the gray card
    /// (Ahmed: "little off colors, like the shade i mean"). The limits
    /// and the shades are Claude's. nil without a ring.
    var level: Color? {
        guard let share = fraction else { return nil }
        if let tint { return tint }
        let used = lowIsBad ? 1 - share : share
        if used >= 0.85 { return Self.softRed }
        if used >= 0.6 { return Self.softAmber }
        return Self.softGreen
    }

    static let softGreen = Color(red: 0.42, green: 0.75, blue: 0.52)
    static let softAmber = Color(red: 0.88, green: 0.72, blue: 0.36)
    static let softRed = Color(red: 0.86, green: 0.43, blue: 0.40)
    /// Progress, not a level (the speed test's ring): Claude's pick.
    static let softBlue = Color(red: 0.42, green: 0.62, blue: 0.88)

    /// CPU, Memory, Disk, Battery (on a Mac that has one) and Internet, for
    /// the tools that are on.
    @MainActor
    static func all(model: AppModel, activity: SystemActivity, disk: DiskHealth, battery: BatteryHealth,
                    speed: SpeedTest) -> [Resource] {
        var list: [Resource] = []
        if ToolCatalog.shows(.activity) {
            let cpu = min(max(activity.cpu, 0), 1)
            list.append(Resource(name: "CPU", number: ResourcesRow.whole(cpu), unit: "%", fraction: cpu,
                                 help: "CPU \(SystemActivity.percent(cpu)). Opens Activity · \(ToolCatalog.activity.hotkey?.display ?? "")") {
                model.go(.activity)
            })

            let total = activity.memoryTotal
            let memory = total > 0 ? min(Double(activity.memoryUsed) / Double(total), 1) : 0
            list.append(Resource(name: "Memory", number: ResourcesRow.whole(memory), unit: "%", fraction: memory,
                                 help: "Memory: \(SystemActivity.bytes(activity.memoryUsed)) of \(SystemActivity.bytes(total)) used. Opens Activity") {
                model.go(.activity)
            })

            let space = disk.space
            let used = space.map { $0.total > 0 ? min(Double($0.used) / Double($0.total), 1) : 0 }
            let diskHelp = space.map { "Disk: \(Storage.bytes($0.available)) free of \(Storage.bytes($0.total)). Opens Storage" }
                ?? "Disk. Opens Storage"
            list.append(Resource(name: "Disk", number: used.map(ResourcesRow.whole) ?? "–", unit: "%", fraction: used,
                                 help: diskHelp) {
                model.go(.storage)
            })

            if let reading = battery.reading {
                let charge = min(max(Double(reading.percent) / 100, 0), 1)
                let state = reading.charging ? ", charging" : (reading.pluggedIn ? ", plugged in" : "")
                list.append(Resource(name: "Battery", number: "\(reading.percent)", unit: "%", fraction: charge, lowIsBad: true,
                                     help: "Battery \(reading.percent)%\(state). Opens Battery") {
                    model.go(.battery)
                })
            }
        }
        if ToolCatalog.shows(.speed) {
            // While a test runs (Ahmed, 2026-12-13: "can the internet
            // speed test show some progress when testing ?"): the name
            // says the phase (Testing, Download, Upload), the number is
            // that direction's speed right now, and a soft blue ring
            // fills as the test goes, half for each direction. Then the
            // ring closes and fades, and the result's download shows.
            //
            // At rest the gauge shows download and upload as a pair,
            // "693/52", in a smaller size (Ahmed, 2026-12-13: "the upload
            // speed is not shown, maybe we can change the number to
            // 500/30 ? smaller font?").
            let live = speed.live
            let shown: (value: String, unit: String)?
            var size = RingGauge.numberSize
            if let current = live.flatMap({ $0.phase == .done ? nil : $0.current }) {
                shown = ResourcesRow.rate(current)
            } else if let last = speed.last {
                shown = ResourcesRow.pair(down: last.download, up: last.upload)
                size = RingGauge.pairSize
            } else {
                shown = nil
            }
            list.append(Resource(name: live?.phase.title ?? "Internet", number: shown?.value ?? "–",
                                 unit: shown?.unit ?? "Mbps", fraction: live?.progress, tint: Self.softBlue,
                                 numberSize: size, help: internetHelp(speed), key: "Internet") {
                speed.running ? speed.cancel() : speed.run()
            })
        }
        return list
    }

    @MainActor
    private static func internetHelp(_ speed: SpeedTest) -> String {
        if speed.running {
            switch speed.live?.phase {
            case .download: return "Testing download speed… Click to stop"
            case .upload: return "Testing upload speed… Click to stop"
            default: return "Testing internet speed… Click to stop"
            }
        }
        let action = "Click to test · \(ToolCatalog.speed.hotkey?.display ?? "")"
        guard let last = speed.last else { return speed.failed ? "Speed test failed. \(action)" : "Internet speed. \(action)" }
        let ping = last.latency.map { ", ping \(SpeedTest.ms($0))" } ?? ""
        let age = RelativeDateTimeFormatter().localizedString(for: last.date, relativeTo: Date())
        let via = last.interface.map { " on \($0)" } ?? ""
        let hourly = SpeedSample.shared.helpLine.map { " \($0)" } ?? ""
        return "↓ \(SpeedTest.mbps(last.download))  ↑ \(SpeedTest.mbps(last.upload))\(ping). Tested \(age)\(via).\(hourly) \(action)"
    }
}

/// One gauge of the Resources row with its name under it.
struct GaugeButton: View {
    let name: String
    let number: String
    let unit: String
    /// How far the ring goes around, 0...1. nil draws no ring.
    let fraction: Double?
    var dimmed = false
    var numberSize: CGFloat = RingGauge.numberSize
    let help: String
    let action: () -> Void

    var body: some View {
        RowButton(name: name, help: help, action: action) { hovering in
            RingGauge(number: number, unit: unit, fraction: fraction, dimmed: dimmed, hovering: hovering,
                      numberSize: numberSize)
        }
        .accessibilityValue("\(number) \(unit == "%" ? "percent" : unit)")
    }
}

/// A round button's circle as a gauge: the number, its unit small under
/// it, and a ring along the circle's edge that starts at the top.
///
/// The number and the unit are placed by their baselines (15.55 and
/// 22.15 of a 30 pt circle), not stacked as lines: stacked, the number's
/// line box put its digits 6 pt above the circle's middle (Ahmed on the
/// prototype: "numbers are far to top"). Placed this way the two together
/// sit in the middle to a quarter of a point. The prototype's baselines
/// (16.3 and 22.9) put the ink 0.75 pt low in the app: measured on the
/// Mac, the digits ran 8.5 to 16.5 pt and the "%" 18 to 23 pt.
struct RingGauge: View {
    let number: String
    let unit: String
    let fraction: Double?
    var dimmed = false
    var hovering = false
    var size: CGFloat = HomeRowLook.button
    /// The number's and the unit's weight: semibold in the rows, regular
    /// in the tiles (Ahmed, 2026-12-13: "lighter font for the numbers").
    var weight: Font.Weight = .semibold
    /// The ring's color; the text's color (white in dark) when nil.
    var tint: Color? = nil
    /// The number's size at a 30 pt circle (scaled with the circle).
    var numberSize: CGFloat = RingGauge.numberSize

    static let numberSize: CGFloat = 10.5
    /// A pair such as "693/52" fits the circle at this size: about 30 pt
    /// of a 38 pt tile gauge for six characters.
    static let pairSize: CGFloat = 7

    @State private var lastFraction: Double = 0

    private static let ringWidth: CGFloat = 2.2
    private var scale: CGFloat { size / 30 }

    var body: some View {
        Circle()
            .fill(hovering ? Brand.roundHover : Brand.round)
            .frame(width: size, height: size)
            .overlay(
                Circle()
                    .inset(by: Self.ringWidth * scale / 2)
                    .trim(from: 0, to: min(max(fraction ?? lastFraction, 0), 1))
                    .stroke(tint ?? Color.primary, style: StrokeStyle(lineWidth: Self.ringWidth * scale, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .opacity(fraction == nil ? 0 : 1)
                    .animation(.easeOut(duration: 0.4), value: fraction))
            // A ring that goes away (the speed test's, at its end) fades
            // at the length it had instead of winding back to the top.
            .onChange(of: fraction) { value in
                if let value { lastFraction = value }
            }
            .overlay(alignment: .top) {
                Text(number)
                    .font(.system(size: numberSize * scale, weight: weight))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    // A smaller number sits a little higher, so the
                    // number and the unit stay centered together.
                    .alignmentGuide(.top) { $0[.firstTextBaseline] - (15.55 - (Self.numberSize - numberSize) * 0.25) * scale }
                    .opacity(dimmed ? 0.4 : 1)
            }
            .overlay(alignment: .top) {
                Text(unit)
                    .font(.system(size: (unit == "%" ? 7 : 6.5) * scale, weight: weight))
                    .lineLimit(1)
                    .fixedSize()
                    .alignmentGuide(.top) { $0[.firstTextBaseline] - 22.15 * scale }
                    .opacity(dimmed ? 0.3 : 0.72)
            }
            .foregroundColor(.primary)
            .animation(.easeOut(duration: 0.2), value: dimmed)
    }
}
