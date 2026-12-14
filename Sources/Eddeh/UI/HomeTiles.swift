import AppKit
import SwiftUI

/// The home as tiles (Ahmed's pick of the panel prototype's board F,
/// 2026-12-12: "Let's try two boxes columns, each with title and some of
/// the icons inside so it's like tiles", then "Build F"). Two columns of
/// tiles, each a group with its title and all of its controls. Left:
/// Tools, Hidden icons, Brightness and sound. Right: Enable, Screenshot,
/// Resources (Ahmed's order, 2026-12-13: "[tools][enable] [hidden icons]
/// [screeenshot] [brigtness and sound][resources]"; until then Screenshot,
/// Hidden icons, Resources | Tools, Enable, Brightness and sound).
///
/// Until 2026-12-13 a tile showed its first three controls and opened on
/// hover to show the rest; Ahmed: "remove the combaced boxes view, it
/// should show all items by default, no hover see all". So every tile is
/// whole all the time and the pointer opens nothing. Under the menu bar
/// icon (not out of the notch) the Recent captures card follows the tiles.
///
/// UserDefaults `HomeLayout` = `rows` or `cards` brings an earlier home
/// back (`AppModel.homeLayout`, debug hook `home tiles|rows|cards`).
struct HomeTiles: View {
    @EnvironmentObject private var model: AppModel
    static let gap: CGFloat = 10

    var body: some View {
        VStack(spacing: Self.gap) {
            HStack(alignment: .top, spacing: Self.gap) {
                VStack(spacing: Self.gap) {
                    if ToolCatalog.shows(.toolButton) {
                        ToolTile(title: "Tools", tools: ToolCatalog.tools(for: .toolButton)) {
                            model.openTool($0.id)
                        }
                    }
                    if ToolCatalog.shows(.hiddenIcons) { HiddenIconsTile() }
                    LevelsTile()
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
                VStack(spacing: Self.gap) {
                    if ToolCatalog.shows(.switchCard) { EnableTile() }
                    if ToolCatalog.shows(.captureButton) {
                        ToolTile(title: "Screenshot", tools: ToolCatalog.tools(for: .captureButton)) {
                            model.perform($0.id)
                        }
                    }
                    if ToolCatalog.shows(.activity) || ToolCatalog.shows(.speed) { ResourcesTile() }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .top)
            }
            if !model.inNotch && ToolCatalog.shows(.recentCaptures) { RecentCapturesModule() }
        }
    }
}

/// The tiles' shared measures, from the prototype.
enum HomeTileLook {
    /// Controls in one line of a tile.
    static let columns = 3
    /// Between two controls, and between two lines of them.
    static let cellGap: CGFloat = 2
    /// One control: 6 pt, its icon, 4 pt, its name, 4 pt.
    static let cellHeight: CGFloat = 52
    /// The room an icon has over its name. Glyphs are drawn bare in it;
    /// the Enable switches are circles this big.
    static let icon: CGFloat = 24
    static let nameHeight: CGFloat = 14
    /// The title's line.
    static let header: CGFloat = 16
    /// The Resources tile's gauges: a ring around each number (Ahmed,
    /// 2026-12-13: "put chart around the numbers in resources"). Its
    /// cells are taller by what the gauge has over an icon.
    static let gauge: CGFloat = 38
    static let gaugeCellHeight: CGFloat = cellHeight + gauge - icon
}

private struct InTileKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside a tile of the home: a control draws itself as a tile's
    /// cell (the Enable switches, which the rows share).
    var inTile: Bool {
        get { self[InTileKey.self] }
        set { self[InTileKey.self] = newValue }
    }
}

/// One tile: a card with its title and all of its controls. `action`
/// sits at the right of the title (Hidden icons' Edit).
struct HomeTile<Action: View, Content: View>: View {
    let title: String
    let action: Action
    let content: Content

    init(_ title: String, @ViewBuilder action: () -> Action, @ViewBuilder content: () -> Content) {
        self.title = title
        self.action = action()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                action
            }
            .padding(.horizontal, 4)
            .frame(height: HomeTileLook.header)
            .padding(.bottom, 3)

            content
        }
        .padding(EdgeInsets(top: 10, leading: 8, bottom: 6, trailing: 8))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(CardBackground())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension HomeTile where Action == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, action: { EmptyView() }, content: content)
    }
}

/// Controls laid out three to a line, each a third of the tile wide. A
/// line that isn't full keeps its places empty, so a lone fourth control
/// sits under the first.
struct TileRows<Cell: View>: View {
    let items: Range<Int>
    var height = HomeTileLook.cellHeight
    let cell: (Int) -> Cell

    init(_ items: Range<Int>, height: CGFloat = HomeTileLook.cellHeight, @ViewBuilder cell: @escaping (Int) -> Cell) {
        self.items = items
        self.height = height
        self.cell = cell
    }

    var body: some View {
        let starts = Array(stride(from: items.lowerBound, to: items.upperBound, by: HomeTileLook.columns))
        VStack(spacing: HomeTileLook.cellGap) {
            ForEach(starts, id: \.self) { start in
                HStack(spacing: HomeTileLook.cellGap) {
                    ForEach(0..<HomeTileLook.columns, id: \.self) { offset in
                        Group {
                            if start + offset < items.upperBound {
                                cell(start + offset)
                            } else {
                                Color.clear
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity)
                    }
                }
                .frame(height: height)
            }
        }
    }
}

/// One control of a tile: whatever `icon` draws in the icon's room, and
/// its name under it. The whole cell is the button and lights up under
/// the pointer.
struct TileCell<Icon: View>: View {
    let name: String
    var nameColor = Color.primary.opacity(0.86)
    /// The room over the name: an icon's, or a gauge's.
    var iconHeight = HomeTileLook.icon
    let help: String
    let action: () -> Void
    let icon: (Bool) -> Icon
    @State private var hovering = false

    init(name: String, nameColor: Color = Color.primary.opacity(0.86), iconHeight: CGFloat = HomeTileLook.icon,
         help: String, action: @escaping () -> Void, @ViewBuilder icon: @escaping (Bool) -> Icon) {
        self.name = name
        self.nameColor = nameColor
        self.iconHeight = iconHeight
        self.help = help
        self.action = action
        self.icon = icon
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                icon(hovering)
                    .frame(height: iconHeight)
                Text(name)
                    .font(.system(size: 11))
                    .foregroundColor(nameColor)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(RowButton<EmptyView>.nameShrink)
                    .frame(height: HomeTileLook.nameHeight)
            }
            .padding(.top, 6)
            .padding(.bottom, 4)
            .padding(.horizontal, 1)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(name)
    }
}

/// A tool's symbol drawn bare, with no circle behind it.
struct TileGlyph: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundColor(.primary)
            .frame(width: HomeTileLook.icon + 4, height: HomeTileLook.icon)
    }
}

/// A small word beside a tile's title that acts: Hidden icons' Edit.
struct TileTextButton: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(hovering ? Color.primary : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

// MARK: Screenshot and Tools

/// A tile of tools, one bare glyph with its name each: Screenshot, Tools.
struct ToolTile: View {
    let title: String
    let tools: [ToolDescriptor]
    let action: (ToolDescriptor) -> Void

    var body: some View {
        HomeTile(title) {
            TileRows(0..<tools.count) { cell(tools[$0]) }
        }
    }

    private func cell(_ tool: ToolDescriptor) -> some View {
        TileCell(name: tool.short, help: tool.helpText) {
            action(tool)
        } icon: { _ in
            TileGlyph(symbol: tool.symbol)
        }
        .accessibilityLabel(tool.name)
    }
}

// MARK: Enable

/// Enable: the switches as small round buttons with their names, blue
/// when on. They are the Enable row's (`EnableSwitch`): a click turns one
/// on or off, the state is in the tooltip and a right-click has the rest.
struct EnableTile: View {
    var body: some View {
        let tools = ToolCatalog.tools(for: .switchCard)
        HomeTile("Enable") {
            TileRows(0..<tools.count) { EnableSwitch(tool: tools[$0]) }
        }
        .environment(\.inTile, true)
    }
}

// MARK: Hidden icons

/// Hidden icons: each hidden menu bar icon's live copy, drawn bare, with
/// its app's name. A click shows the icon in the menu bar for a minute
/// and a right-click has the change alerts, as in the row. Edit sits beside the title. With
/// nothing hidden the tile offers Set up.
struct HiddenIconsTile: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var apps: MenuBarApps
    @EnvironmentObject private var tidy: MenuBarTidy

    private var hasIcons: Bool { tidy.isOn && !apps.items.isEmpty }
    /// The line that asks for Screen Recording or Accessibility shows.
    private var asks: Bool { !apps.canCapture || !ClickThrough.isAllowed }

    var body: some View {
        let items = hasIcons ? apps.items : []
        HomeTile("Hidden icons") {
            if hasIcons {
                TileTextButton("Edit") { model.go(.menuBar) }
                    .tip("Choose which icons hide")
            }
        } content: {
            if hasIcons {
                VStack(spacing: HomeTileLook.cellGap + 2) {
                    TileRows(0..<items.count) { cell(items[$0]) }
                    if asks { HiddenIconsPermissionPrompt() }
                }
            } else {
                HStack(spacing: 8) {
                    Text("Move icons here to clear the menu bar")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    SmallButton("Set up") { model.go(.menuBar) }
                }
                .padding(.horizontal, 4)
                .frame(height: HomeTileLook.cellHeight)
            }
        }
    }

    private func cell(_ item: MenuBarApp) -> some View {
        TileCell(name: HiddenIconsRow.shortName(item.name), help: "\(item.name): click to show it in the menu bar for a minute") {
            model.openMenuBarApp(item)
        } icon: { _ in
            HiddenIconGlyph(item: item)
        }
        .contextMenu { AlertsMenu(item: item) }
    }
}

/// A hidden icon's live copy at the icon's own size, with nothing behind
/// it (a little smaller when it is wider than its place). Without Screen
/// Recording it is the app's icon. A coral dot marks a change nobody has
/// seen yet.
struct HiddenIconGlyph: View {
    @EnvironmentObject private var apps: MenuBarApps
    let item: MenuBarApp
    static let width: CGFloat = 32

    var body: some View {
        picture
            .frame(width: Self.width, height: HomeTileLook.icon)
            .clipped()
            .overlay(alignment: .topTrailing) {
                Circle()
                    .fill(Brand.coral)
                    .frame(width: 6, height: 6)
                    .opacity(apps.changed.contains(item.id) ? 1 : 0)
            }
    }

    @ViewBuilder
    private var picture: some View {
        if let image = apps.images[item.id] {
            // A menu bar item is its glyph with room around it, and as
            // tall as the menu bar: the room above and below is cut off.
            let scale = min(1, Self.width / max(item.frame.width, 1))
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: item.frame.width * scale, height: item.frame.height * scale)
        } else if let icon = NSRunningApplication(processIdentifier: item.pid)?.icon {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "app.dashed")
                .font(.system(size: 16, weight: .medium))
        }
    }
}

// MARK: Resources

/// Resources: the Mac at a glance, each reading a round gauge (the rows'
/// `RingGauge`, larger): the number with its unit small under it, a ring
/// for the share (none for Internet), and its name under the gauge. The
/// readings and what a click does are the Resources row's
/// (`Resource.all`).
struct ResourcesTile: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var activity = SystemActivity.shared
    @ObservedObject private var disk = DiskHealth.shared
    @ObservedObject private var battery = BatteryHealth.shared
    @ObservedObject private var speed = SpeedTest.shared

    var body: some View {
        let list = Resource.all(model: model, activity: activity, disk: disk, battery: battery, speed: speed)
        HomeTile("Resources") {
            TileRows(0..<list.count, height: HomeTileLook.gaugeCellHeight) { cell(list[$0]) }
        }
        // Disk space and the battery's charge are read when the panel
        // opens (AppModel.panelOpened) and when the home comes back.
        .onAppear {
            disk.refresh()
            battery.refresh()
        }
    }

    private func cell(_ resource: Resource) -> some View {
        TileCell(name: resource.name, nameColor: .secondary, iconHeight: HomeTileLook.gauge, help: resource.help,
                 action: resource.action) { _ in
            RingGauge(number: resource.number, unit: resource.unit, fraction: resource.fraction,
                      dimmed: resource.dimmed, size: HomeTileLook.gauge,
                      weight: .regular, tint: resource.level, numberSize: resource.numberSize)
        }
        .accessibilityValue("\(resource.number) \(resource.unit == "%" ? "percent" : resource.unit)")
    }
}

// MARK: Brightness and sound

/// Brightness and sound: one thin slider per line with a small glyph
/// before it in place of the device's name (the name is in the tooltip):
/// every screen, then the volume and the microphone. A click on the
/// speaker or the microphone mutes it.
struct LevelsTile: View {
    @EnvironmentObject private var brightness: DisplayBrightness
    @ObservedObject private var sound = SoundLevels.shared

    private enum Level: Identifiable {
        case screen(ScreenBrightness)
        case volume
        case microphone

        var id: String {
            switch self {
            case .screen(let screen): return "screen \(screen.id)"
            case .volume: return "volume"
            case .microphone: return "microphone"
            }
        }
    }

    var body: some View {
        let hasBrightness = ToolCatalog.shows(.display)
        let screens = hasBrightness ? brightness.screens : []
        var levels: [Level] = screens.map { Level.screen($0) }
        if sound.output.exists { levels.append(.volume) }
        if sound.input.exists { levels.append(.microphone) }
        return Group {
            if !levels.isEmpty {
                HomeTile(hasBrightness ? "Brightness and sound" : "Sound") {
                    lines(levels)
                        .padding(.vertical, 2)
                        .frame(minHeight: HomeTileLook.cellHeight, alignment: .top)
                }
                .contextMenu {
                    if hasBrightness {
                        Toggle("Brightness keys control the screen under the pointer", isOn: Binding(
                            get: { brightness.keysOn }, set: { brightness.setKeysOn($0) }))
                    }
                }
            }
        }
        .task { if hasBrightness { await brightness.refresh() } }
    }

    private func lines(_ levels: [Level]) -> some View {
        VStack(spacing: 8) {
            ForEach(levels) { level in
                switch level {
                case .screen(let screen):
                    ScreenLine(screen: screen) { brightness.set($0, for: screen.id) }
                case .volume:
                    SoundLine(level: sound.output, fallback: "Speakers", symbol: "speaker.wave.2.fill",
                              mutedSymbol: "speaker.slash.fill", label: "Volume", mute: "Mute", unmute: "Unmute",
                              missing: "This device has no volume of its own",
                              onMute: { sound.toggleMute(input: false) }, onChange: { sound.setVolume($0) })
                case .microphone:
                    SoundLine(level: sound.input, fallback: "Microphone", symbol: "mic.fill",
                              mutedSymbol: "mic.slash.fill", label: "Microphone level",
                              mute: "Mute the microphone", unmute: "Unmute the microphone",
                              missing: "This microphone has no level of its own",
                              onMute: { sound.toggleMute(input: true) }, onChange: { sound.setMicrophone($0) })
                }
            }
        }
        .padding(.horizontal, 6)
    }
}

/// A screen's brightness: a display or a laptop glyph, then the slider.
private struct ScreenLine: View {
    let screen: ScreenBrightness
    let onChange: (Double) -> Void

    private var usable: Bool { screen.canControl && screen.value != nil }
    private var help: String {
        if screen.canControl { return "\(screen.name) brightness" }
        return screen.isBuiltIn ? "\(screen.name): not available" : "\(screen.name): turn on DDC/CI on the display"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: screen.isBuiltIn ? "laptopcomputer" : "display")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color.primary.opacity(0.86))
                .frame(width: ThinSlider.height, height: ThinSlider.height)
            ThinSlider(value: screen.value ?? 0, enabled: usable, onChange: onChange)
                .accessibilityLabel("\(screen.name) brightness")
        }
        .opacity(usable ? 1 : 0.5)
        .tip(help)
    }
}

/// The volume or the microphone's level: its glyph, which is the mute
/// button, then the slider. Muted, the glyph is slashed and the slider's
/// fill is faint, its knob where it was; dragging it up unmutes.
private struct SoundLine: View {
    let level: SoundLevel
    let fallback: String
    let symbol: String
    let mutedSymbol: String
    let label: String
    let mute: String
    let unmute: String
    let missing: String
    let onMute: () -> Void
    let onChange: (Double) -> Void
    @State private var hovering = false

    private var name: String { level.name.isEmpty ? fallback : level.name }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onMute) {
                Image(systemName: level.muteOn ? mutedSymbol : symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(level.muteOn ? Color.secondary : Color.primary.opacity(0.86))
                    .frame(width: ThinSlider.height, height: ThinSlider.height)
                    .background(Circle().fill(hovering ? Brand.round : Color.clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hovering = $0 }
            .disabled(!level.mutable)
            .opacity(level.mutable ? 1 : 0.5)
            .tip("\(name): \(level.muteOn ? unmute : mute)")
            .accessibilityLabel(level.muteOn ? unmute : mute)
            ThinSlider(value: level.value ?? 0, enabled: level.value != nil, dimmed: level.muteOn, onChange: onChange)
                .accessibilityLabel(label)
                .tip(level.value == nil ? missing : "\(name): \(label)")
        }
    }
}

/// A thin slider: a 4 pt track, the level filled from the left, and a
/// round knob. The whole line's height takes the drag.
struct ThinSlider: View {
    let value: Double
    let enabled: Bool
    /// Still usable, its fill drawn faint: the volume while muted.
    var dimmed = false
    let onChange: (Double) -> Void
    static let height: CGFloat = 20
    static let track: CGFloat = 4
    static let knob: CGFloat = 14
    @Environment(\.inNotch) private var inNotch

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let travel = max(width - Self.knob, 0)
            let x = travel * min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(inNotch ? Brand.notchSliderTrack : Brand.sliderTrack)
                    .frame(height: Self.track)
                if enabled {
                    Capsule()
                        .fill(Color.primary.opacity(dimmed ? 0.35 : 0.92))
                        .frame(width: x + Self.knob / 2, height: Self.track)
                    Circle()
                        .fill(Color.white)
                        .frame(width: Self.knob, height: Self.knob)
                        .shadow(color: .black.opacity(0.3), radius: 1.5, x: 0, y: 0.5)
                        .offset(x: x)
                }
            }
            .frame(width: width, height: proxy.size.height, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled, travel > 0 else { return }
                onChange(min(max((drag.location.x - Self.knob / 2) / travel, 0), 1))
            })
        }
        .frame(height: Self.height)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: onChange(min(value + 0.0625, 1))
            case .decrement: onChange(max(value - 0.0625, 0))
            @unknown default: break
            }
        }
    }
}
