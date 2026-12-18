import SwiftUI

/// The half-width Speed card beside Activity, in the Speedtest look Ahmed
/// picked (2026-12-04): a circled ↓ (teal) and ↑ (purple) with the unit,
/// two big light condensed numbers, and a Ping line under them with idle
/// latency (yellow ⇆) and latency while downloading and uploading. A click
/// runs a test (another click while it runs stops it). No panel.
struct SpeedModule: View {
    @ObservedObject private var speed = SpeedTest.shared
    @State private var hovering = false

    static let downColor = Color.teal
    static let upColor = Color.purple
    static let idleColor = Color.yellow

    var body: some View {
        Button { speed.running ? speed.cancel() : speed.run() } label: {
            ModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 8) {
                        rate(speed.last?.download, live: liveRate(.download), symbol: "arrow.down", color: Self.downColor)
                        rate(speed.last?.upload, live: liveRate(.upload), symbol: "arrow.up", color: Self.upColor)
                    }
                    Spacer(minLength: 4)
                    pingRow
                }
                .frame(maxHeight: .infinity)
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.03 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// The speed right now in the direction being tested, else nil.
    private func liveRate(_ phase: SpeedTest.Phase) -> Double? {
        guard speed.running, let live = speed.live, live.phase == phase else { return nil }
        return live.current
    }

    /// One column: the circled arrow and unit, then the big number. While
    /// its direction is tested it shows the speed right now at full
    /// strength; the other column shows the last result, faint.
    private func rate(_ bitsPerSecond: Double?, live: Double?, symbol: String, color: Color) -> some View {
        let big = (live ?? bitsPerSecond).map(SpeedTest.bigNumber)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                CircledArrow(symbol: symbol, color: color)
                Text(big?.unit ?? "Mbps")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
            }
            Text(big?.value ?? "–")
                .font(.system(size: 30, weight: .light).width(.condensed))
                .monospacedDigit()
                .foregroundColor(big == nil ? .secondary : .primary)
                .opacity(speed.running && live == nil ? 0.4 : 1)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Ping  ⇆ 13  ↓ 27  ↑ 8" (ms), or a spinner while testing. The numbers
    /// never truncate; with up latency past a second the label gives way first.
    private var pingRow: some View {
        HStack(spacing: 4) {
            if speed.running {
                ProgressView().controlSize(.mini)
                Text(testingText)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            } else {
                Text("Ping")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .layoutPriority(-1)
                Spacer(minLength: 0)
                ping(speed.last?.latency, symbol: "arrow.left.arrow.right", color: Self.idleColor)
                ping(speed.last?.downLatency, symbol: "arrow.down", color: Self.downColor)
                ping(speed.last?.upLatency, symbol: "arrow.up", color: Self.upColor)
            }
        }
        .lineLimit(1)
        .frame(height: 14)
    }

    private func ping(_ ms: Double?, symbol: String, color: Color) -> some View {
        HStack(spacing: 2) {
            CircledArrow(symbol: symbol, color: color, size: 11)
            Text(ms.map { String(format: "%.0f", $0) } ?? "–")
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundColor(ms == nil ? .secondary : .primary)
                .fixedSize()
        }
    }

    private var testingText: String {
        switch speed.live?.phase {
        case .download: return "Testing download…"
        case .upload: return "Testing upload…"
        default: return "Testing…"
        }
    }

    private var helpText: String {
        if speed.running { return "Testing internet speed… Click to stop" }
        let action = ToolCatalog.speed.helpText
        guard let last = speed.last else { return speed.failed ? "Speed test failed. \(action)" : action }
        let age = RelativeDateTimeFormatter().localizedString(for: last.date, relativeTo: Date())
        let via = last.interface.map { " on \($0)" } ?? ""
        let hourly = SpeedSample.shared.helpLine.map { " \($0)" } ?? ""
        return "Tested \(age)\(via). Ping is idle latency, then latency while downloading and uploading.\(hourly) \(action)"
    }

    private var accessibilityText: String {
        guard let last = speed.last else { return "Internet speed, not tested" }
        return "Internet speed: download \(SpeedTest.mbps(last.download)), upload \(SpeedTest.mbps(last.upload))"
            + (last.latency.map { ", ping \(SpeedTest.ms($0))" } ?? "")
    }
}

/// An arrow in a thin colored ring, as on Speedtest.
struct CircledArrow: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 12

    var body: some View {
        ZStack {
            Circle().strokeBorder(color, lineWidth: 1.2)
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundColor(color)
        }
        .frame(width: size, height: size)
    }
}
