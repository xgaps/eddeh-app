import SwiftUI

/// The Download panel: a link, what to get, and one button. A link on the
/// clipboard is filled in; the title and length show once yt-dlp has
/// looked the link up.
struct DownloadPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var download: DownloadController
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Download")

            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                TextField("Link to a video", text: $download.address)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($addressFocused)
                    .disabled(download.isBusy)
                    .onSubmit { download.start() }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Capsule().fill(Brand.round))

            if download.info != nil || download.lookingUp {
                VideoInfoRow(info: download.info)
            }

            if download.tools.canDownload {
                choices
                action
            }
            if !download.tools.isComplete {
                ToolsMissing(download: download)
            }

            if let status = download.status {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundColor(download.failed ? Color.red.opacity(0.9) : Color.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            PanelSeparator()
            PanelActionRow(download.lastFile == nil ? "Open Downloads Folder…" : "Show in Finder…") {
                model.closePopover()
                download.revealLast()
            }
        }
        .onAppear {
            download.panelOpened()
            model.activateForTyping()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if download.address.isEmpty {
                    addressFocused = true
                    NSTextInputContext.current?.activate()
                }
            }
        }
    }

    /// Video, Audio or Transcript, and the quality or format on the right.
    private var choices: some View {
        HStack(spacing: 8) {
            Picker("", selection: $download.kind) {
                ForEach(DownloadKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 4)
            switch download.kind {
            case .video:
                Menu {
                    Picker("", selection: $download.height) {
                        Text("Best").tag(0)
                        ForEach(download.heightChoices, id: \.self) { Text(DownloadController.heightTitle($0)).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(DownloadController.heightTitle(download.height))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .tip("Highest quality to get")
            case .audio:
                Menu {
                    Picker("", selection: $download.audioFormat) {
                        ForEach(AudioFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(download.audioFormat.title)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(!download.tools.canMerge)
            case .transcript:
                Text("Saved as text")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .font(.system(size: 12))
        .disabled(download.isBusy)
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var action: some View {
        if let progress = download.progress {
            VStack(alignment: .leading, spacing: 5) {
                if progress < 0 {
                    ProgressView().progressViewStyle(.linear)
                } else {
                    ProgressView(value: progress).progressViewStyle(.linear)
                }
                HStack(spacing: 6) {
                    Text(download.stage + "…")
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(download.detail)
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                    Button("Cancel") { download.cancel() }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                }
                .font(.system(size: 11))
            }
            .padding(.horizontal, 4)
            .frame(height: 34)
        } else {
            AccentButton(title: download.kind.buttonTitle) { download.start() }
                .tip(ToolCatalog.download.helpText)
                .frame(height: 34)
        }
    }
}

/// The capsule button the Web page panel uses too.
private struct AccentButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Capsule().fill(Color.accentColor))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
    }
}

/// Thumbnail, title, and who posted it with the length.
private struct VideoInfoRow: View {
    let info: VideoInfo?

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Brand.round)
                if let url = info?.thumbnail {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                }
            }
            .frame(width: 64, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                if let info {
                    Text(info.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(2)
                    Text([info.uploader, info.durationText].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else {
                    Text("Looking up the link…")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 40)
    }
}

/// Shown while a tool is missing. Without yt-dlp: what's needed and one
/// button. With yt-dlp from Homebrew but no ffmpeg or Deno: one line.
private struct ToolsMissing: View {
    @ObservedObject var download: DownloadController

    private var missing: String {
        var shown: [String] = []
        for name in DownloadTools.missingNames(download.tools).map({ $0 == "ffprobe" ? "ffmpeg" : $0 })
        where !shown.contains(name) {
            shown.append(name)
        }
        return ListFormatter.localizedString(byJoining: shown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !download.tools.canDownload {
                Text("Downloads use yt-dlp, ffmpeg and Deno, free tools Eddeh keeps in its own folder.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            if let value = download.installProgress {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: value).progressViewStyle(.linear)
                    Text(download.installName.isEmpty ? "Getting the tools…" : "Getting \(download.installName)…")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
            } else if !download.tools.canDownload {
                AccentButton(title: "Get Download Tools") { download.installTools() }
                    .tip("About 140 MB, from GitHub and ffmpeg.martin-riedl.de")
                    .frame(height: 34)
            } else {
                HStack(spacing: 6) {
                    Text("Without \(missing), some videos may not download.")
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Get") { download.installTools() }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                        .tip("Into Eddeh's own folder")
                }
                .font(.system(size: 11))
                .padding(.horizontal, 4)
            }
        }
    }
}
