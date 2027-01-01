import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Convert panel: the pictures and videos dropped in, a row of
/// buttons for each thing it can do with them, and what came out. Every
/// button works on all the files it fits, at once.
struct ConvertPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var convert: FileConvert
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Convert")

            if let note = convert.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if convert.files.isEmpty {
                empty
            } else {
                fileList
                PanelSeparator()
                actions
                if let running = convert.running {
                    RunningRow(running: running) { convert.cancel() }
                }
                if !convert.results.isEmpty {
                    PanelSeparator()
                    resultList
                }
            }

            Text("New files go next to the originals, which are kept as they are.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
                .padding(.top, 2)
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { providers in ConvertDrop.take(providers) { urls in convert.add(urls) } }
        .onAppear { convert.panelOpened() }
    }

    // MARK: No files yet

    private var empty: some View {
        VStack(spacing: 7) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 19))
                .foregroundColor(.secondary)
            Text("Drop pictures or videos here")
                .font(.system(size: 12.5, weight: .medium))
            Text("Make them smaller, change their format, or turn a video into a GIF")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ConvertPill(title: "Choose Files…") { model.chooseFilesToConvert() }
                if !convert.copiedFiles.isEmpty {
                    ConvertPill(title: convert.copiedFiles.count == 1 ? "Add the Copied File"
                                                                       : "Add \(convert.copiedFiles.count) Copied Files") {
                        convert.addCopiedFiles()
                    }
                }
            }
            .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundColor(dropping ? Color.accentColor : Color.primary.opacity(0.2)))
    }

    // MARK: Files

    private static let rowHeight: CGFloat = 30

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                SectionLabel(convert.files.count == 1 ? "1 File" : "\(convert.files.count) Files")
                Text(ConvertResult.size(convert.totalSize))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize()
                Button("Add…") { model.chooseFilesToConvert() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
                Button("Clear") { convert.clear() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
                    .disabled(convert.running != nil)
                    .padding(.trailing, 4)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(convert.files) { file in
                        ConvertFileRow(file: file, busy: convert.running?.name == file.name) { convert.remove(file) }
                            .frame(height: Self.rowHeight)
                    }
                }
            }
            .frame(height: Self.rowHeight * CGFloat(min(convert.files.count, 4)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: dropping ? 1 : 0))
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(alignment: .leading, spacing: 7) {
            ActionRow(title: "Make smaller") {
                ForEach(CompressLevel.allCases, id: \.self) { level in
                    pill(level.title, tip: level.tip, action: .compress(level))
                }
            }
            if convert.hasPictures {
                ActionRow(title: "Pictures as") {
                    ForEach(PictureFormat.writable, id: \.self) { format in
                        pill(format.title, tip: format.tip, action: .picture(format))
                    }
                }
            }
            if convert.hasVideos {
                ActionRow(title: "Videos as") {
                    ForEach(VideoFormat.allCases, id: \.self) { format in
                        pill(format.title, tip: format.tip, action: .video(format))
                    }
                }
                ActionRow(title: "Make a GIF") {
                    ForEach(GIFSize.allCases, id: \.self) { size in
                        pill(size.title, tip: size.tip, action: .gif(size))
                    }
                }
            }
        }
    }

    private func pill(_ title: String, tip: String, action: ConvertAction) -> some View {
        let count = convert.targets(for: action).count
        let extra = convert.files.count > 1 && count < convert.files.count
            ? (count == 1 ? " (1 file)" : " (\(count) files)") : ""
        return ConvertPill(title: title) { convert.run(action) }
            .disabled(convert.running != nil)
            .tip(tip + extra)
    }

    // MARK: Results

    private var resultList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                SectionLabel("Done")
                let saved = convert.savedOutputs
                if saved.count > 1 {
                    Button("Copy All") { convert.copy(saved) }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                    Button("Show All") {
                        model.closePopover()
                        convert.reveal(saved)
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
                    if ToolCatalog.isEnabled(ToolCatalog.sendFiles) {
                        Button("Send All") { model.sendConverted(saved) }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.trailing, 4)
                    }
                }
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(convert.results) { result in
                        ResultRow(result: result, convert: convert)
                            .frame(height: Self.rowHeight + 4)
                    }
                }
            }
            .frame(height: (Self.rowHeight + 4) * CGFloat(min(convert.results.count, 4)))
        }
    }
}

/// Dropped file URLs, read from their providers.
enum ConvertDrop {
    static func take(_ providers: [NSItemProvider], add: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        for provider in wanted {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in add([url]) }
            }
        }
        return true
    }
}

/// A title on the left, then the buttons.
private struct ActionRow<Buttons: View>: View {
    let title: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 92, alignment: .leading)
            buttons
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }
}

/// A capsule button, like Send's.
struct ConvertPill: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.primary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(hovering && isEnabled ? Brand.roundHover : Brand.round))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
    }
}

/// One file in the list: its icon, name, what it is and its size; hover
/// for Remove.
private struct ConvertFileRow: View {
    let file: ConvertFile
    let busy: Bool
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable()
                .frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(file.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !file.detail.isEmpty {
                    Text(file.detail)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(ConvertResult.size(file.size))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .monospacedDigit()
                .fixedSize()
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Brand.round))
                    .contentShape(Circle())
            }
            .buttonStyle(PressDimStyle())
            .opacity(hovering && !busy ? 1 : 0)
            .disabled(busy)
            .tip("Remove")
            .accessibilityLabel("Remove \(file.name)")
        }
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.fill : .clear))
        .onHover { hovering = $0 }
    }
}

/// The file being worked on, a bar, and Stop.
private struct RunningRow: View {
    let running: FileConvert.Running
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(running.total > 1
                     ? "\(running.action.doing): \(running.index) of \(running.total), \(running.name)"
                     : "\(running.action.doing): \(running.name)")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button("Stop", action: cancel)
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
            }
            ProgressView(value: running.progress)
                .progressViewStyle(.linear)
                .controlSize(.small)
        }
        .padding(.horizontal, 4)
    }
}

/// One result: the new file (drag it anywhere), its sizes, and Copy,
/// Show and Send on hover. Or why nothing was saved.
private struct ResultRow: View {
    @EnvironmentObject private var model: AppModel
    let result: ConvertResult
    @ObservedObject var convert: FileConvert
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            if let output = result.output, result.isSaved {
                Image(nsImage: NSWorkspace.shared.icon(forFile: output.path))
                    .resizable()
                    .frame(width: 18, height: 18)
            } else {
                Image(systemName: failed ? "exclamationmark.circle" : "minus.circle")
                    .font(.system(size: 13))
                    .foregroundColor(failed ? Color.red.opacity(0.85) : .secondary)
                    .frame(width: 18, height: 18)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(result.output?.lastPathComponent ?? result.sourceName)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(result.summary)
                    .font(.system(size: 10))
                    .foregroundColor(failed ? Color.red.opacity(0.85) : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 6)
            if let output = result.output, result.isSaved {
                HStack(spacing: 4) {
                    small("doc.on.doc", "Copy") { convert.copy([output]) }
                    small("folder", "Show in Finder") {
                        model.closePopover()
                        convert.reveal([output])
                    }
                    if ToolCatalog.isEnabled(ToolCatalog.sendFiles) {
                        small("paperplane", "Send") { model.sendConverted([output]) }
                    }
                }
                .opacity(hovering ? 1 : 0)
            }
        }
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.fill : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDrag {
            guard let output = result.output, result.isSaved else { return NSItemProvider() }
            return NSItemProvider(contentsOf: output) ?? NSItemProvider()
        }
        .tip(result.isSaved ? "Drag it into any app" : result.summary)
    }

    private var failed: Bool {
        if case .failed = result.outcome { return true }
        return false
    }

    private func small(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Brand.round))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
        .tip(label)
        .accessibilityLabel(label)
    }
}

// MARK: Dropping on the notch

/// Files dragged onto the notch open the panel on this: two places to
/// drop them, Send and Convert. A drop on the notch itself still goes to
/// Send, as before Convert.
struct DropChooserPanel: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Drop Files")
            HStack(spacing: 8) {
                DropZone(symbol: "paperplane", title: "Send",
                         detail: "To a phone or computer on your network") { urls in
                    model.send.add(urls)
                    model.go(.send)
                }
                DropZone(symbol: ToolCatalog.convert.symbol, title: "Convert",
                         detail: "Make smaller, change the format, or make a GIF") { urls in
                    FileConvert.shared.add(urls)
                    model.go(.convert)
                }
            }
        }
    }
}

private struct DropZone: View {
    let symbol: String
    let title: String
    let detail: String
    let take: @MainActor ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .regular))
                .foregroundColor(targeted ? .accentColor : .secondary)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(detail)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 128)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(targeted ? Color.accentColor.opacity(0.14) : Brand.fill))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundColor(targeted ? Color.accentColor : Color.primary.opacity(0.2)))
        .onDrop(of: [UTType.fileURL], isTargeted: $targeted) { ConvertDrop.take($0, add: take) }
        .accessibilityLabel("Drop to \(title.lowercased())")
    }
}
