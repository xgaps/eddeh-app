import SwiftUI

/// The home. Since 2026-12-12 it is tiles that open under the pointer
/// (`HomeTiles`, Ahmed's pick of the panel prototype's board F); the
/// grouped rows from earlier that day are `HomeRows` (`HomeLayout` =
/// `rows`). The layout from before both stays below for `HomeLayout` =
/// `cards`: design B ("Control Center"), module cards on a 2-column grid. Its top row is the Capture card (left) and the switch
/// cards stacked on the right; full-width modules follow. Only modules of
/// enabled tools show, and the top row closes up when one side is empty.
struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    static let gap: CGFloat = 10

    private var captureTools: [ToolDescriptor] { ToolCatalog.tools(for: .captureButton) }
    private var switchTools: [ToolDescriptor] { ToolCatalog.tools(for: .switchCard) }

    /// Full-width modules, top to bottom.
    private let wideModules: [HomeModule] = [.recentCaptures, .hiddenIcons, .display, .toolButton]
    /// Half-width cards in one row, placed just above Display.
    private let glances: [HomeModule] = [.clock, .activity, .speed]

    /// Out of the notch there's no Recent captures card: a capture shows its
    /// thumbnail in the notch instead (Ahmed, 2026-12-05).
    private var shownWideModules: [HomeModule] {
        wideModules.filter(ToolCatalog.shows).filter { !(model.inNotch && $0 == .recentCaptures) }
    }

    var body: some View {
        switch model.homeLayout {
        case .tiles: HomeTiles()
        case .rows: HomeRows()
        case .cards: cards
        }
    }

    private var cards: some View {
        VStack(spacing: Self.gap) {
            topRow
            ForEach(shownWideModules, id: \.self) { wide in
                if wide == .display { glanceRow }
                module(wide)
            }
            if !ToolCatalog.shows(.display) { glanceRow }
        }
    }

    /// Clock, Activity and Speed side by side, the same height. One alone takes
    /// the full width.
    @ViewBuilder
    private var glanceRow: some View {
        let shown = glances.filter(ToolCatalog.shows)
        if !shown.isEmpty {
            HStack(alignment: .top, spacing: Self.gap) {
                ForEach(shown, id: \.self) { module($0).frame(maxWidth: .infinity) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var topRow: some View {
        let switches = switchTools
        if !captureTools.isEmpty && !switches.isEmpty {
            HStack(alignment: .top, spacing: Self.gap) {
                CaptureModule(tools: captureTools)
                    .frame(maxWidth: .infinity)
                VStack(spacing: Self.gap) {
                    ForEach(switches) { switchCard(for: $0) }
                }
                .frame(maxWidth: .infinity)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if !captureTools.isEmpty {
            CaptureModule(tools: captureTools)
        } else if !switches.isEmpty {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Self.gap), GridItem(.flexible())], spacing: Self.gap) {
                ForEach(switches) { switchCard(for: $0) }
            }
        }
    }

    /// One switch card per switch tool. A new switch adds a case here.
    @ViewBuilder
    private func switchCard(for tool: ToolDescriptor) -> some View {
        switch tool.id {
        case .menuBarTidy: TidyModule()
        case .keepAwake: AwakeModule()
        case .textActions: TextActionsModule()
        case .dictation: VoiceTypingModule()
        case .textBoxes: TextBoxModule()
        default: EmptyView()
        }
    }

    /// One view per full-width module. A new module adds a case here.
    @ViewBuilder
    private func module(_ module: HomeModule) -> some View {
        switch module {
        case .recentCaptures: RecentCapturesModule()
        case .hiddenIcons: HiddenIconsModule()
        case .display: DisplayModule()
        case .toolButton: ToolsModule()
        case .clock: ClockModule()
        case .activity: ActivityModule()
        case .speed: SpeedModule()
        case .captureButton, .switchCard: EmptyView()
        }
    }
}

/// The Capture card: a round button per capture tool. Up to three sit in
/// one row; more go two to a row, as in the mock.
struct CaptureModule: View {
    @EnvironmentObject private var model: AppModel
    let tools: [ToolDescriptor]

    var body: some View {
        let count = tools.count <= 3 ? tools.count : 2
        ModuleCard(alignment: .center) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: max(count, 1)), spacing: 10) {
                ForEach(tools) { tool in
                    RoundToolButton(tool: tool) { model.perform(tool.id) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Capture")
    }
}
