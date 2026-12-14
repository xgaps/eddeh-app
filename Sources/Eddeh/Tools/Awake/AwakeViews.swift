import AppKit
import SwiftUI

/// The "Keep awake" switch card: the round button turns it on
/// indefinitely or off; the title opens the panel. The second line counts
/// down quietly, once a minute.
struct AwakeModule: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 20)) { context in
            SwitchCard(tool: ToolCatalog.awake, isOn: awake.isOn, detail: awake.detail(now: context.date),
                       open: { model.go(.awake) }) { awake.toggle() }
        }
        .contextMenu {
            Button("Indefinitely") { awake.start(.indefinitely) }
            ForEach(AwakePanel.presets, id: \.self) { minutes in
                Button("For \(KeepAwake.length(minutes))") { awake.start(minutes: minutes) }
            }
            if awake.isOn {
                Divider()
                Button("Turn Off") { awake.stop() }
            }
            Divider()
            Button("Options…") { model.go(.awake) }
        }
    }
}

/// The Keep Awake panel: how long, while an app runs, the display, and
/// schedules.
struct AwakePanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var awake = KeepAwake.shared
    @State private var showsCustom = false
    @State private var addingSchedule = false

    static let presets = [15, 60, 120]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Keep Awake") {
                Toggle("Keep awake", isOn: Binding(get: { awake.isOn }, set: { _ in awake.toggle() }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .tip(ToolCatalog.awake.helpText)
            }
            PanelSeparator()

            SectionLabel("Keep Awake For")
            durationRow
            if showsCustom { customRow }
            appRow
            statusLine

            PanelSeparator()
            displayRow

            PanelSeparator()
            SectionLabel("Schedules")
            ForEach(awake.schedules) { ScheduleRow(schedule: $0) }
            if addingSchedule {
                ScheduleEditor { schedule in
                    if let schedule { awake.addSchedule(schedule) }
                    withAnimation(AppModel.panelSpring) { addingSchedule = false }
                }
            } else {
                PanelActionRow("Add Schedule…") {
                    withAnimation(AppModel.panelSpring) { addingSchedule = true }
                }
            }
        }
    }

    // MARK: Durations

    private var durationRow: some View {
        HStack(spacing: 6) {
            DurationPill(title: "∞", help: "Indefinitely", isOn: awake.session == .indefinitely) {
                awake.start(.indefinitely)
            }
            ForEach(Self.presets, id: \.self) { minutes in
                DurationPill(title: minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h",
                             help: "For \(KeepAwake.length(minutes))", isOn: false) {
                    awake.start(minutes: minutes)
                }
            }
            DurationPill(title: "Custom", help: "Choose how long", isOn: showsCustom) {
                withAnimation(AppModel.panelSpring) { showsCustom.toggle() }
            }
        }
        .padding(.horizontal, 4)
    }

    /// − 1 h 30 min + and Start. Steps of 5 min up to an hour, then 15.
    private var customRow: some View {
        HStack(spacing: 8) {
            StepButton(symbol: "minus") { awake.customMinutes = Self.step(awake.customMinutes, by: -1) }
                .disabled(awake.customMinutes <= 5)
            Text(KeepAwake.length(awake.customMinutes))
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 84)
            StepButton(symbol: "plus") { awake.customMinutes = Self.step(awake.customMinutes, by: 1) }
                .disabled(awake.customMinutes >= 24 * 60)
            Spacer(minLength: 4)
            Button("Start") {
                awake.start(minutes: awake.customMinutes)
                withAnimation(AppModel.panelSpring) { showsCustom = false }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 4)
        .transition(.opacity)
    }

    static func step(_ minutes: Int, by direction: Int) -> Int {
        let size = (direction > 0 ? minutes >= 60 : minutes > 60) ? 15 : 5
        let next = direction > 0 ? (minutes / size + 1) * size : ((minutes - 1) / size) * size
        return min(24 * 60, max(5, next))
    }

    // MARK: While an app runs

    private var runningApp: (id: String, name: String)? {
        if case .whileRunning(let id, let name) = awake.session { return (id, name) }
        return nil
    }

    private var appRow: some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: "app.badge.checkmark", isOn: runningApp != nil)
            Menu {
                ForEach(KeepAwake.runningApps(), id: \.processIdentifier) { app in
                    Button {
                        if let id = app.bundleIdentifier {
                            awake.start(.whileRunning(bundleID: id, name: app.localizedName ?? id))
                        }
                    } label: {
                        if let icon = app.icon {
                            Image(nsImage: Self.small(icon))
                        }
                        Text(app.localizedName ?? app.bundleIdentifier ?? "App")
                    }
                }
            } label: {
                Text(runningApp.map { "While \($0.name) is open" } ?? "While an app is open…")
                    .font(.system(size: 13))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.leading, -3.5) // the borderless menu insets its label; line it up with the other rows
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private static func small(_ icon: NSImage) -> NSImage {
        let copy = icon.copy() as? NSImage ?? icon
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    /// "Until 4:12 PM", in gray, when a session has an end.
    @ViewBuilder
    private var statusLine: some View {
        if let end = awake.endDate {
            TimelineView(.periodic(from: Date(), by: 20)) { context in
                Text("Until \(KeepAwake.time(end)) · \(KeepAwake.left(until: end, now: context.date))")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    // MARK: Display

    private var displayRow: some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: "display", isOn: awake.keepsDisplayOn)
            VStack(alignment: .leading, spacing: 1) {
                Text("Keep the display on")
                    .font(.system(size: 13))
                Text(awake.keepsDisplayOn ? "The screen won't dim, sleep or lock" : "Only the Mac stays awake, the screen may sleep")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Spacer(minLength: 4)
            Toggle("Keep the display on", isOn: $awake.keepsDisplayOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.horizontal, 4)
    }
}

/// A small rounded choice, like a segment, accent-filled when chosen.
private struct DurationPill: View {
    let title: String
    let help: String
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(isOn ? .white : .primary)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(Capsule().fill(isOn ? Color.accentColor : (hovering ? Brand.roundHover : Brand.round)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
    }
}

private struct StepButton: View {
    let symbol: String
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            RoundIcon(symbol: symbol, hovering: hovering && isEnabled, size: 22)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

// MARK: Schedules

/// "Weekdays · 9:00 AM – 5:00 PM" with a switch to pause it; hover for
/// delete, right-click for Pause and Delete.
private struct ScheduleRow: View {
    @ObservedObject private var awake = KeepAwake.shared
    let schedule: AwakeSchedule
    @State private var hovering = false

    private var isRunning: Bool {
        if case .schedule(let id, _) = awake.session { return id == schedule.id }
        return false
    }

    var body: some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: "calendar", isOn: isRunning)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(AwakeSchedule.clock(schedule.start)) – \(AwakeSchedule.clock(schedule.end))")
                    .font(.system(size: 13))
                    .foregroundColor(schedule.isPaused ? .secondary : .primary)
                Text(schedule.isPaused ? "\(schedule.daysText) · Paused" : schedule.daysText)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                Button { awake.deleteSchedule(schedule.id) } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .tip("Delete schedule")
            }
            Toggle("On", isOn: Binding(get: { !schedule.isPaused },
                                       set: { awake.setPaused(!$0, for: schedule.id) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .tip(schedule.isPaused ? "Resume" : "Pause")
        }
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button(schedule.isPaused ? "Resume" : "Pause") { awake.setPaused(!schedule.isPaused, for: schedule.id) }
            Button("Delete") { awake.deleteSchedule(schedule.id) }
        }
    }
}

/// Days as seven round letters in the Mac's week order, then From and To.
private struct ScheduleEditor: View {
    @EnvironmentObject private var model: AppModel
    let done: (AwakeSchedule?) -> Void
    @State private var days: Set<Int> = [2, 3, 4, 5, 6]
    @State private var from = ScheduleEditor.today(9 * 60)
    @State private var to = ScheduleEditor.today(17 * 60)

    static func today(_ minutes: Int) -> Date {
        Calendar.current.startOfDay(for: Date()).addingTimeInterval(TimeInterval(minutes) * 60)
    }

    private static func minutes(_ date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    var body: some View {
        let calendar = Calendar.current
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(order, id: \.self) { day in
                    Button {
                        if days.contains(day) { days.remove(day) } else { days.insert(day) }
                    } label: {
                        Text(calendar.veryShortWeekdaySymbols[day - 1])
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(days.contains(day) ? .white : .primary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(days.contains(day) ? Color.accentColor : Brand.round))
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressDimStyle())
                    .tip(calendar.weekdaySymbols[day - 1])
                }
            }
            HStack(spacing: 6) {
                Text("From").foregroundColor(.secondary)
                DatePicker("From", selection: $from, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
                Text("to").foregroundColor(.secondary)
                DatePicker("To", selection: $to, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .datePickerStyle(.stepperField)
            }
            .font(.system(size: 12))
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .controlSize(.small)
                Button("Add") {
                    done(AwakeSchedule(days: days, start: Self.minutes(from), end: Self.minutes(to)))
                }
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)
                .disabled(days.isEmpty || Self.minutes(from) == Self.minutes(to))
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        // The time fields take typing, which macOS gives only to the active app.
        .onAppear { model.activateForTyping() }
    }
}
