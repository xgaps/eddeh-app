import SwiftUI

/// The home as grouped rows: one card per group, its title at the left and
/// round buttons with their names in five columns (Ahmed's shaping of the
/// panel prototype, board D2, 2026-12-12: "build this into the app").
/// Top to bottom, his order: Screenshot, Tools, Hidden icons, Enable,
/// Resources, Brightness, Sound. Under the menu bar icon (not out of the
/// notch) the Recent captures card stays, after Screenshot.
///
/// Since later that day the home is tiles (`HomeTiles`); these rows show
/// with UserDefaults `HomeLayout` = `rows`, and the module cards from before
/// with `cards` (`AppModel.homeLayout`, debug hook `home tiles|rows|cards`).
struct HomeRows: View {
    @EnvironmentObject private var model: AppModel
    static let gap: CGFloat = 10

    var body: some View {
        VStack(spacing: Self.gap) {
            if ToolCatalog.shows(.captureButton) { ScreenshotRow() }
            if !model.inNotch && ToolCatalog.shows(.recentCaptures) { RecentCapturesModule() }
            if ToolCatalog.shows(.toolButton) { ToolsRow() }
            if ToolCatalog.shows(.hiddenIcons) { HiddenIconsRow() }
            if ToolCatalog.shows(.switchCard) { EnableRow() }
            if ToolCatalog.shows(.activity) || ToolCatalog.shows(.speed) { ResourcesRow() }
            if ToolCatalog.shows(.display) { BrightnessHomeRow() }
            SoundRow()
        }
    }
}

/// The rows' shared measures, from the prototype.
enum HomeRowLook {
    /// The title's column at the left of every row.
    static let titleWidth: CGFloat = 84
    static let titleGap: CGFloat = 6
    static let columns = 5
    static let columnGap: CGFloat = 4
    /// Between two lines of buttons in one row (Hidden icons wraps).
    static let lineGap: CGFloat = 10
    /// A row's content is at least this tall, so a row of sliders isn't
    /// much shorter than a row of buttons.
    static let minHeight: CGFloat = 40
    /// A round button in a row.
    static let button: CGFloat = 30
    /// A column's width in the 500 pt panel: the room a button's name has.
    static let nameRoom: CGFloat = 70

    /// Five equal columns.
    static var grid: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: columnGap), count: columns)
    }

    /// Two equal columns, for sliders side by side. Sliders line up at the
    /// bottom when one of them has a second line over it.
    static var halves: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .bottom), count: 2)
    }
}

/// One row of the home: a card with the group's title at the left
/// (something small may sit under it, such as Hidden icons' Edit) and the
/// group's controls filling the rest.
struct HomeRow<Accessory: View, Content: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        ModuleCard(padding: 10, alignment: .leading) {
            HStack(alignment: .center, spacing: HomeRowLook.titleGap) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    accessory
                }
                .frame(width: HomeRowLook.titleWidth, alignment: .leading)
                content
                    .frame(maxWidth: .infinity)
            }
            .frame(minHeight: HomeRowLook.minHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

extension HomeRow where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

/// A round control with its name under it, as wide as its column. The
/// circle is whatever `icon` draws (a symbol, a gauge, a hidden icon's
/// copy); it is told when the pointer is over the button.
struct RowButton<Icon: View>: View {
    let name: String
    let help: String
    let action: () -> Void
    let icon: (Bool) -> Icon
    @State private var hovering = false

    static var nameSize: CGFloat { 11 }
    /// A name a little wider than its column is set tighter, then smaller,
    /// down to this share of its size, before it is cut with "…".
    static var nameShrink: CGFloat { 0.85 }

    init(name: String, help: String, action: @escaping () -> Void, @ViewBuilder icon: @escaping (Bool) -> Icon) {
        self.name = name
        self.help = help
        self.action = action
        self.icon = icon
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                icon(hovering)
                Text(name)
                    .font(.system(size: Self.nameSize, weight: .medium))
                    .foregroundColor(.primary.opacity(0.85))
                    .lineLimit(1)
                    .allowsTightening(true)
                    .minimumScaleFactor(Self.nameShrink)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(name)
    }
}

/// Buttons as wide as a column of the five-column rows, the first and the
/// last in line with those rows' outer columns and the others spread
/// evenly between (Ahmed, 2026-12-12: "make enable items [spread] to fill
/// the width"). With five buttons it is the five-column grid.
struct SpreadColumns: Layout {
    var columns = HomeRowLook.columns
    var gap = HomeRowLook.columnGap

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        max((width - gap * CGFloat(columns - 1)) / CGFloat(columns), 0)
    }

    private func fullWidth(_ proposal: ProposedViewSize) -> CGFloat {
        guard let proposed = proposal.width, proposed.isFinite else { return 360 }
        return proposed
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = fullWidth(proposal)
        let column = ProposedViewSize(width: columnWidth(width), height: nil)
        let height = subviews.map { $0.sizeThatFits(column).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = columnWidth(bounds.width)
        let step = subviews.count > 1 ? (bounds.width - column) / CGFloat(subviews.count - 1) : 0
        for (index, subview) in subviews.enumerated() {
            let x = subviews.count > 1 ? bounds.minX + step * CGFloat(index) : bounds.midX - column / 2
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: column, height: nil))
        }
    }
}

/// A slider with a small gray name over it: a screen's brightness, the
/// volume, the microphone.
struct LabeledSlider: View {
    let name: String
    /// A second gray line, when the slider can't be used and why.
    var hint: String?
    let value: Double
    let enabled: Bool
    let symbol: String
    /// What VoiceOver calls the slider.
    let label: String
    let onChange: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .truncationMode(.middle)
                if let hint {
                    Text(hint)
                }
            }
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .lineLimit(1)
            CapsuleSlider(value: value, enabled: enabled, symbol: symbol, onChange: onChange)
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Screenshot and Tools

/// Screenshot: a round button per capture tool.
struct ScreenshotRow: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HomeRow("Screenshot") {
            LazyVGrid(columns: HomeRowLook.grid, spacing: HomeRowLook.lineGap) {
                ForEach(ToolCatalog.tools(for: .captureButton)) { tool in
                    RoundToolButton(tool: tool) { model.perform(tool.id) }
                }
            }
        }
    }
}

/// Tools: a round button per tool that opens a panel or starts at once.
struct ToolsRow: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HomeRow("Tools") {
            LazyVGrid(columns: HomeRowLook.grid, spacing: HomeRowLook.lineGap) {
                ForEach(ToolCatalog.tools(for: .toolButton)) { tool in
                    RoundToolButton(tool: tool) { model.openTool(tool.id) }
                }
            }
        }
    }
}

// MARK: Enable

/// Enable: the switches as round buttons with their names, blue when on. A
/// click turns one on or off. What the switch cards had beside that is
/// under a right-click (Arrange and Edit for the menu bar, Keep awake's
/// durations, each tool's Options…), and the state the cards spelled out
/// ("6 hidden", "45 min left") is in the tooltip.
struct EnableRow: View {
    var body: some View {
        HomeRow("Enable") {
            SpreadColumns {
                ForEach(ToolCatalog.tools(for: .switchCard)) { EnableSwitch(tool: $0) }
            }
        }
    }
}

/// The switch of one tool, for the Enable row and the Enable tile. A new
/// switch adds a case here.
struct EnableSwitch: View {
    let tool: ToolDescriptor

    var body: some View {
        switch tool.id {
        case .menuBarTidy: TidySwitchButton()
        case .keepAwake: AwakeSwitchButton()
        case .textActions: TextActionsSwitchButton()
        case .dictation: VoiceTypingSwitchButton()
        case .textBoxes: TextBoxSwitchButton()
        default: EmptyView()
        }
    }
}

/// One switch of the Enable row, or of the Enable tile (a smaller circle,
/// `\.inTile`).
struct SwitchButton: View {
    let tool: ToolDescriptor
    /// The name under the button, where the tool's short name is too long.
    var name: String?
    let isOn: Bool
    /// "6 hidden", "45 min left": after the tool's name in the tooltip.
    let detail: String
    let toggle: () -> Void
    @Environment(\.inTile) private var inTile

    var body: some View {
        Group {
            if inTile {
                TileCell(name: name ?? tool.short, help: "\(tool.helpText) · \(detail)", action: toggle) { hovering in
                    RoundIcon(symbol: tool.symbol, isOn: isOn, hovering: hovering, size: HomeTileLook.icon)
                }
            } else {
                RowButton(name: name ?? tool.short, help: "\(tool.helpText) · \(detail)", action: toggle) { hovering in
                    RoundIcon(symbol: tool.symbol, isOn: isOn, hovering: hovering, size: HomeRowLook.button)
                }
            }
        }
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct TidySwitchButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var tidy: MenuBarTidy
    @EnvironmentObject private var apps: MenuBarApps

    private var detail: String {
        if tidy.isArranging { return "Arranging" }
        if tidy.isPeeking { return "Showing all" }
        guard tidy.isOn else { return "Off" }
        return apps.items.isEmpty ? "On" : "\(apps.items.count) hidden"
    }

    var body: some View {
        SwitchButton(tool: ToolCatalog.tidy, name: "Tidy icons", isOn: tidy.isOn, detail: detail) { tidy.toggle() }
            .contextMenu {
                Button(tidy.isArranging ? "Done arranging" : "Arrange…") { tidy.toggleArrange() }
                Button("Edit menu bar…") { model.go(.menuBar) }
            }
    }
}

private struct AwakeSwitchButton: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var awake = KeepAwake.shared

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 20)) { context in
            SwitchButton(tool: ToolCatalog.awake, isOn: awake.isOn, detail: awake.detail(now: context.date)) {
                awake.toggle()
            }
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

private struct TextActionsSwitchButton: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var actions: TextActions

    private var detail: String {
        guard actions.isOn else { return "Off" }
        return Translator.support == .inline ? "To \(Translator.name(actions.target))" : "On"
    }

    var body: some View {
        SwitchButton(tool: ToolCatalog.textActions, isOn: actions.isOn, detail: detail) { actions.isOn.toggle() }
            .contextMenu {
                Button("Options…") { model.go(.textActions) }
            }
    }
}

private struct VoiceTypingSwitchButton: View {
    @ObservedObject private var dictation = Dictation.shared

    private var detail: String {
        guard dictation.isOn else { return "Off" }
        return dictation.phase == .idle ? "Hold fn" : "Listening…"
    }

    var body: some View {
        SwitchButton(tool: ToolCatalog.dictation, isOn: dictation.isOn, detail: detail) {
            dictation.isOn.toggle()
        }
    }
}
