import AppKit
import SwiftUI

/// The half-width Clock card on the home: the first two cities, a gray
/// name over the time, as in the mock. A click opens the Clock panel.
struct ClockModule: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var clock = WorldClock.shared
    @State private var hovering = false

    var body: some View {
        Button { model.go(.clock) } label: {
            ModuleCard {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        if clock.cities.isEmpty {
                            ModuleTitle(title: "World Clock", detail: "Add a city")
                        }
                        ForEach(clock.cities.prefix(2)) { city in
                            VStack(alignment: .leading, spacing: 0) {
                                Text(city.name)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Text(WorldClock.time(context.date, in: city.timeZone))
                                    .font(.system(size: 15, weight: .medium))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.03 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(ToolCatalog.worldClock.helpText)
        .accessibilityLabel("World Clock")
    }
}

/// The Clock panel: every city with its time and offset, then a search
/// field that adds cities from macOS's time zone list.
struct ClockPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var clock = WorldClock.shared
    @FocusState private var searchFocused: Bool
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("World Clock")

            if clock.cities.isEmpty {
                Text("Add a city to see its time here.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
            } else {
                TimelineView(.everyMinute) { context in
                    VStack(spacing: 1) {
                        ForEach(clock.cities) { CityRow(city: $0, now: context.date) }
                    }
                }
            }

            PanelSeparator()

            HStack(spacing: 6) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                TextField(clock.isFull ? "Remove a city to add another" : "Add a city", text: $clock.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($searchFocused)
                    .disabled(clock.isFull)
                    .onChange(of: clock.query) { _ in clock.selectedIndex = 0 }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(Brand.round))

            let matches = clock.matches
            if !matches.isEmpty {
                VStack(spacing: 1) {
                    ForEach(Array(matches.enumerated()), id: \.element.id) { index, city in
                        MatchRow(city: city, selected: index == clock.selectedIndex) { clock.add(city) }
                    }
                }
            } else if !clock.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("No city found")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 6)
                    .frame(height: 26)
            }
        }
        .onAppear {
            // Typed text only reaches the active app.
            model.activateForTyping()
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { handle(event) } ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            clock.query = ""
        }
    }

    /// Arrows move through the search results, Return adds, Esc clears
    /// the search or goes home.
    private func handle(_ event: NSEvent) -> Bool {
        let matches = clock.matches
        switch Int(event.keyCode) {
        case 125 where !matches.isEmpty: clock.moveSelection(1); return true
        case 126 where !matches.isEmpty: clock.moveSelection(-1); return true
        case 36, 76:
            if matches.indices.contains(clock.selectedIndex) { clock.add(matches[clock.selectedIndex]) }
            return true
        case 53:
            if clock.query.isEmpty { model.goHome() } else { clock.query = "" }
            return true
        default:
            return false
        }
    }
}

/// A city on the clock: name and offset on the left, the time on the right.
/// Hover shows a remove button; right-click to reorder or remove.
private struct CityRow: View {
    @ObservedObject private var clock = WorldClock.shared
    let city: ClockCity
    let now: Date
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(city.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Text(WorldClock.offset(now, in: city.timeZone))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if hovering {
                Button { clock.remove(city) } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .contentShape(Circle())
                }
                .buttonStyle(PressDimStyle())
                .tip("Remove \(city.name)")
                .accessibilityLabel("Remove \(city.name)")
            }
            Text(WorldClock.time(now, in: city.timeZone))
                .font(.system(size: 20, weight: .regular))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Move to Top") { clock.moveToTop(city) }
                .disabled(clock.cities.first == city)
            Button("Move Up") { clock.move(city, by: -1) }
                .disabled(clock.cities.first == city)
            Button("Move Down") { clock.move(city, by: 1) }
                .disabled(clock.cities.last == city)
            Divider()
            Button("Remove") { clock.remove(city) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A search result: the city, its region and its time now.
private struct MatchRow: View {
    let city: ClockCity
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(city.name)
                    .font(.system(size: 13))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(city.region)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(WorldClock.time(Date(), in: city.timeZone))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected || hovering ? Brand.round : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}
