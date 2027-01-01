import SwiftUI

/// One thumbnail: click selects, double-click opens in Preview, drag drops
/// the PNG into any app. Hover shows Copy, Copy Link, Show and Delete; right-click has
/// the same and Open.
struct ShotThumb: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var history: CaptureHistory
    let shot: Shot
    var showsAge = true
    var aspect: CGFloat = 16 / 10
    @State private var hovering = false

    var body: some View {
        let url = history.url(for: shot)
        let selected = model.selectedShot?.id == shot.id
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay(ThumbnailView(url: url))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                if showsAge && !hovering { AgoBadge(date: shot.createdAt).padding(3) }
            }
            .overlay {
                if shot.isVideo && !hovering { PlayBadge() }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .opacity(selected ? 1 : 0))
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { model.open(shot) }
            .onTapGesture { model.select(shot) }
            .overlay(alignment: .bottom) {
                if hovering {
                    HStack(spacing: 3) {
                        ThumbAction(symbol: "doc.on.doc", label: "Copy") { model.copy(shot) }
                        if ToolCatalog.isEnabled(ToolCatalog.markup) && !shot.isVideo {
                            ThumbAction(symbol: "pencil.tip", label: "Mark Up") { model.markUp(shot) }
                        }
                        if ToolCatalog.isEnabled(ToolCatalog.convert) && shot.isVideo {
                            ThumbAction(symbol: "photo.stack", label: "Make a GIF") { model.convert(shot, gif: true) }
                        }
                        if ToolCatalog.isEnabled(ToolCatalog.share) {
                            ThumbAction(symbol: "link", label: "Copy Link") { model.shareShot(shot) }
                        }
                        ThumbAction(symbol: "folder", label: "Show in Finder") { model.reveal(shot) }
                        ThumbAction(symbol: "trash", label: "Delete") { model.delete(shot) }
                    }
                    .padding(4)
                    .transition(.opacity)
                }
            }
            .onHover { inside in withAnimation(.easeOut(duration: 0.1)) { hovering = inside } }
            .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
            .contextMenu {
                Button("Copy") { model.copy(shot) }
                if ToolCatalog.isEnabled(ToolCatalog.markup) && !shot.isVideo {
                    Button("Mark Up") { model.markUp(shot) }
                }
                if ToolCatalog.isEnabled(ToolCatalog.convert) {
                    if shot.isVideo {
                        Button("Make a GIF") { model.convert(shot, gif: true) }
                    }
                    Button("Compress or Convert…") { model.convert(shot) }
                }
                if ToolCatalog.isEnabled(ToolCatalog.share) {
                    Button("Copy Link") { model.shareShot(shot) }
                }
                Button("Open") { model.open(shot) }
                Button("Show in Finder") { model.reveal(shot) }
                Divider()
                Button("Delete") { model.delete(shot) }
            }
            .tip(shot.summary)
            .accessibilityLabel("\(shot.kind.title) capture, \(Ago.short(shot.createdAt))")
    }
}

/// A recording's thumbnail: a small play mark in its middle.
private struct PlayBadge: View {
    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: 8, weight: .bold))
            .foregroundColor(.white)
            .offset(x: 0.5)
            .frame(width: 18, height: 18)
            .background(Circle().fill(Color.black.opacity(0.55)))
            .allowsHitTesting(false)
    }
}

/// A small dark round button on a hovered thumbnail.
private struct ThumbAction: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.black.opacity(hovering ? 0.75 : 0.55)))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(label)
        .accessibilityLabel(label)
    }
}

/// Recent captures: the last three shots and a link to History.
struct RecentCapturesModule: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var history: CaptureHistory

    var body: some View {
        ModuleCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ModuleTitle(title: "Recent captures")
                    Spacer()
                    if !history.shots.isEmpty && ToolCatalog.isEnabled(ToolCatalog.history) {
                        Button("History") { model.go(.history) }
                            .buttonStyle(.link)
                            .font(.system(size: 11))
                            .tip(ToolCatalog.history.helpText)
                    }
                }
                if history.shots.isEmpty {
                    Text("Your shots show up here. Try ⌃⌥A.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 30)
                } else {
                    HStack(spacing: 6) {
                        let shots = Array(history.shots.prefix(3))
                        ForEach(shots) { ShotThumb(shot: $0, aspect: 1.85) }
                        // Keep three equal slots when there are fewer shots.
                        ForEach(shots.count..<3, id: \.self) { _ in
                            Color.clear.aspectRatio(1.85, contentMode: .fit)
                        }
                    }
                }
            }
        }
    }
}

struct HistoryPanel: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var history: CaptureHistory

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(history.shots) { shot in
                VStack(alignment: .leading, spacing: 3) {
                    ShotThumb(shot: shot, showsAge: false)
                    Text("\(shot.kind.title) · \(Ago.short(shot.createdAt))")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Capture History")
            PanelSeparator()

            if history.shots.isEmpty {
                Text("Nothing captured yet. Shots stay here for \(CaptureHistory.keepDays) days.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else {
                SectionLabel("Last \(CaptureHistory.keepDays) Days")
                // Up to two rows fit as they are; more rows scroll.
                Group {
                    if history.shots.count > 6 {
                        ScrollView { grid }
                            .frame(height: 300)
                    } else {
                        grid
                    }
                }
                .padding(.horizontal, 2)
            }

            PanelSeparator()
            PanelActionRow("Open Captures Folder…") { model.openCapturesFolder() }
        }
    }
}
