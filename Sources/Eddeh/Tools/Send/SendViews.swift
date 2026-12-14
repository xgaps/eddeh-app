import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The Send panel: the files, then where they can go: a device nearby
/// with the LocalSend app, or a QR code for any phone or computer. Files
/// another device sends arrive here too.
struct SendPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var send: SendController
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Send")

            if let note = send.note {
                NoteCard(note: note, send: send)
            }
            if let incoming = send.incoming {
                IncomingCard(incoming: incoming, send: send)
            }

            if send.files.isEmpty {
                empty
            } else {
                fileList
                PanelSeparator()
                devices
                PanelSeparator()
                LinkSection(send: send)
            }

            if let status = send.status {
                HStack(spacing: 6) {
                    Text(status)
                        .foregroundColor(send.failed ? Color.red.opacity(0.9) : Color.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !send.failed, !send.lastReceived.isEmpty {
                        Button("Show in Finder") {
                            model.closePopover()
                            send.revealReceived()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                    }
                }
                .font(.system(size: 11))
                .padding(.horizontal, 4)
            }

            PanelSeparator()
            receiveRow
            protocolRow
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $dropping) { take($0) }
        .onAppear { send.panelOpened() }
        .onDisappear { send.panelClosed() }
    }

    /// Files dropped anywhere on the panel.
    private func take(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        let controller = send
        for provider in wanted {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in controller.add([url]) }
            }
        }
        return true
    }

    // MARK: No files yet

    private var empty: some View {
        VStack(spacing: 7) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 19))
                .foregroundColor(.secondary)
            Text("Drop files here to send them")
                .font(.system(size: 12.5, weight: .medium))
            Text("To a phone or computer on your network")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            HStack(spacing: 8) {
                SendPill(title: "Choose Files…") { model.chooseFilesToSend() }
                if !send.copiedFiles.isEmpty {
                    SendPill(title: send.copiedFiles.count == 1 ? "Add the Copied File"
                                                                 : "Add \(send.copiedFiles.count) Copied Files") {
                        send.addCopiedFiles()
                    }
                }
            }
            .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .foregroundColor(dropping ? Color.accentColor : Color.primary.opacity(0.2)))
    }

    // MARK: Files

    private static let fileRowHeight: CGFloat = 28

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                SectionLabel(send.files.count == 1 ? "1 File" : "\(send.files.count) Files")
                Text(SendPage.size(send.totalSize))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize()
                Button("Add…") { model.chooseFilesToSend() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
                Button("Clear") { send.clearFiles() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.trailing, 4)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(send.files) { file in
                        FileRow(file: file) { send.remove(file) }
                            .frame(height: Self.fileRowHeight)
                    }
                }
            }
            .frame(height: Self.fileRowHeight * CGFloat(min(send.files.count, 4)))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: dropping ? 1 : 0))
        }
    }

    // MARK: Devices

    private var devices: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                SectionLabel("Nearby Devices")
                if send.searching {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                        .frame(width: 24, height: 24)
                } else {
                    IconButton(symbol: "arrow.clockwise", label: "Look again") { send.refresh() }
                }
            }
            if send.peers.isEmpty {
                Text(send.searching ? "Looking for devices…"
                                    : "None found. Open Send in Eddeh or LocalSend on the other device.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .frame(minHeight: 24, alignment: .leading)
            } else {
                ForEach(send.peers) { peer in
                    PeerRow(peer: peer, send: send)
                }
            }
        }
    }

    // MARK: Receiving

    private var receiveRow: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Always ready to receive")
                    .font(.system(size: 12, weight: .medium))
                Text(send.staysVisible ? "Shows as “\(send.alias)” on other devices all the time."
                                       : "Shows as “\(send.alias)” on other devices while Send is open.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Toggle("Always ready to receive", isOn: $send.staysVisible)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    // MARK: Whose protocol this is

    /// The panel's last line: Send speaks LocalSend's open protocol, which
    /// is why the LocalSend app on another device finds this Mac.
    private var protocolRow: some View {
        HStack(spacing: 6) {
            Text("Uses the open LocalSend protocol")
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("localsend.org") {
                model.closePopover()
                if let url = URL(string: "https://localsend.org") { NSWorkspace.shared.open(url) }
            }
            .buttonStyle(.link)
            .font(.system(size: 11, weight: .medium))
            .tip("Open LocalSend’s website")
        }
        .font(.system(size: 11))
        .padding(.horizontal, 4)
    }
}

/// A capsule button; the prominent one is the system accent.
private struct SendPill: View {
    let title: String
    var prominent = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(prominent ? .white : .primary)
                .lineLimit(1)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(prominent ? Color.accentColor : (hovering ? Brand.roundHover : Brand.round)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

/// One file to send: its icon, name and size; hover for Remove.
private struct FileRow: View {
    let file: SendFile
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                .resizable()
                .frame(width: 18, height: 18)
            Text(file.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(SendPage.size(file.size))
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
            .opacity(hovering ? 1 : 0)
            .tip("Remove")
            .accessibilityLabel("Remove \(file.fileName)")
        }
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.fill : .clear))
        .onHover { hovering = $0 }
    }
}

/// A device with the LocalSend app: a click offers it the files. What
/// happens next shows on the right.
private struct PeerRow: View {
    let peer: PeerDevice
    @ObservedObject var send: SendController
    @State private var hovering = false

    /// This device's transfer, running or just ended.
    private var transfer: SendController.Outgoing? {
        send.outgoing?.peer.fingerprint == peer.fingerprint ? send.outgoing : nil
    }

    private var busyElsewhere: Bool {
        send.outgoing?.isActive == true && transfer == nil
    }

    var body: some View {
        HStack(spacing: 9) {
            Button {
                send.send(to: peer)
            } label: {
                HStack(spacing: 9) {
                    RoundIcon(symbol: peer.symbol, isOn: transfer?.isActive == true, hovering: hovering)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(peer.alias)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundColor(failed ? Color.red.opacity(0.9) : Color.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .disabled(transfer?.isActive == true || busyElsewhere)
            .tip("Send to \(peer.alias)")

            trailing
        }
        .padding(.horizontal, 4)
        .frame(height: 36)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Brand.fill : .clear))
        .onHover { hovering = $0 }
        .opacity(busyElsewhere ? 0.5 : 1)
    }

    private var failed: Bool {
        if let transfer, case .failed = transfer.state { return true }
        return false
    }

    private var detail: String {
        guard let transfer else { return peer.model ?? "LocalSend" }
        switch transfer.state {
        case .asking: return "Waiting for them to accept…"
        case .sending: return "Sending…"
        case .done: return transfer.count == 1 ? "1 file sent" : "\(transfer.count) files sent"
        case .failed(let text): return text
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if let transfer, transfer.isActive {
            if transfer.state == .sending {
                ProgressView(value: transfer.fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 80)
                Text("\(Int(transfer.fraction * 100))%")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .frame(width: 32, alignment: .trailing)
            }
            Button("Cancel") { send.cancelSending() }
                .buttonStyle(.link)
                .font(.system(size: 11, weight: .medium))
        } else if transfer?.state == .done {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundColor(.green)
        } else if hovering, !busyElsewhere {
            Text(failed ? "Try Again" : "Send")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.accentColor)
                .padding(.trailing, 4)
                .allowsHitTesting(false)
        }
    }
}

/// The link for devices without the app: off, a row that starts it; on,
/// the QR code with the address beside it.
private struct LinkSection: View {
    @ObservedObject var send: SendController
    @State private var copied = false

    var body: some View {
        if let link = send.link {
            HStack(alignment: .top, spacing: 12) {
                Group {
                    if let qr = link.qr {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 112, height: 112)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
                .accessibilityLabel("QR code for the link")

                VStack(alignment: .leading, spacing: 5) {
                    Text("Scan with a phone’s camera. No app needed.")
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text("Or open this address on the same network:")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(link.url)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(downloads(link.downloads))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    HStack(spacing: 8) {
                        SendPill(title: copied ? "Copied" : "Copy Link") {
                            send.copyLink()
                            copied = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copied = false
                            }
                        }
                        SendPill(title: "Stop Sharing") { send.stopLink() }
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 4)
        } else {
            HStack(spacing: 9) {
                RoundIcon(symbol: "qrcode")
                VStack(alignment: .leading, spacing: 1) {
                    Text("Any phone or computer")
                        .font(.system(size: 12, weight: .medium))
                    Text("A code to scan, then a download. No app needed.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                SendPill(title: "Show QR Code", prominent: true) { send.startLink() }
            }
            .padding(.horizontal, 4)
            .frame(height: 36)
        }
    }

    private func downloads(_ count: Int) -> String {
        switch count {
        case 0: return "Nothing downloaded yet"
        case 1: return "1 file downloaded"
        default: return "\(count) files downloaded"
        }
    }
}

/// Another device asks to send files (Accept, Decline), then their
/// progress.
private struct IncomingCard: View {
    let incoming: SendController.Incoming
    @ObservedObject var send: SendController

    private var asking: Bool { incoming.state == .asking }

    var body: some View {
        HStack(spacing: 9) {
            RoundIcon(symbol: "arrow.down", isOn: true)
            VStack(alignment: .leading, spacing: 3) {
                Text(asking ? "\(incoming.from) wants to send \(incoming.count)"
                            : "Receiving \(incoming.count) from \(incoming.from)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if asking {
                    Text(incoming.summary)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    ProgressView(value: incoming.fraction)
                        .progressViewStyle(.linear)
                }
            }
            Spacer(minLength: 4)
            if asking {
                SendPill(title: "Decline") { send.decline() }
                SendPill(title: "Accept", prominent: true) { send.accept() }
                    .keyboardShortcut(.defaultAction)
            } else {
                Text("\(Int(incoming.fraction * 100))%")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                Button("Stop") { send.decline() }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .padding(9)
        .background(CardBackground(cornerRadius: 10))
    }
}

/// A text message from another device.
private struct NoteCard: View {
    let note: SendController.Note
    @ObservedObject var send: SendController

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
                Text("Message from \(note.from)")
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            Text(note.text)
                .font(.system(size: 12))
                .textSelection(.enabled)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SendPill(title: "Copy", prominent: true) {
                    send.copyNote()
                    send.dismissNote()
                }
                SendPill(title: "Dismiss") { send.dismissNote() }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground(cornerRadius: 10))
    }
}
