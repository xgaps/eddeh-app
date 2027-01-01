import SwiftUI

/// The QR panel (Tools › QR): Scan on top, with the codes read lately,
/// then a code made from a link, any text or a Wi-Fi network.
struct QRPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var codes = QRCodes.shared
    @FocusState private var textFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("QR Code")

            scanButtons

            if !shownCodes.isEmpty {
                VStack(spacing: 2) {
                    HStack {
                        SectionLabel(codes.lastScan.isEmpty ? "Read Lately" : "Found on the Screen")
                        Button("Clear") { codes.clearRecent() }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .medium))
                            .padding(.trailing, 4)
                    }
                    ForEach(Array(shownCodes.enumerated()), id: \.offset) { _, payload in
                        ReadRow(payload: payload)
                    }
                }
            }

            PanelSeparator()

            HStack {
                SectionLabel("Make a QR Code")
                Picker("", selection: $codes.mode) {
                    ForEach(QRCodes.MakeMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            if codes.mode == .text {
                textField
            } else {
                WiFiFields(codes: codes)
            }

            MadeCode(codes: codes)
        }
        .onAppear {
            codes.panelOpened()
            model.activateForTyping()
        }
    }

    /// The last scan's codes when it found several, else the recent ones.
    private var shownCodes: [QRPayload] {
        codes.lastScan.isEmpty ? Array(codes.recent.prefix(4)) : codes.lastScan
    }

    private var scanButtons: some View {
        HStack(spacing: 8) {
            Button { model.scanQR() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "qrcode.viewfinder")
                    Text(codes.scanning ? "Reading…" : "Scan the Screen")
                }
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(Capsule().fill(Color.accentColor))
                .contentShape(Capsule())
            }
            .buttonStyle(PressDimStyle())
            .disabled(codes.scanning)
            .tip("Reads every QR code on your screens · \(ToolCatalog.qr.hotkey?.display ?? "")")

            Button { model.scanQR(area: true) } label: {
                Text("Scan an Area")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 28)
                    .background(Capsule().fill(Brand.round))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressDimStyle())
            .disabled(codes.scanning)
            .tip("Drag around a code, for one that is small or partly hidden")
        }
    }

    private var textField: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "link")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
                .padding(.top, 2)
            TextField("A link or any text", text: $codes.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .lineLimit(1...4)
                .focused($textFocused)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 28)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.round))
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if codes.text.isEmpty {
                    textFocused = true
                    NSTextInputContext.current?.activate()
                }
            }
        }
    }
}

/// A code read: what it is, its text, and Copy and Open.
private struct ReadRow: View {
    @EnvironmentObject private var model: AppModel
    let payload: QRPayload
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: payload.symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 18)
            Text(payload.title)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(symbol: payload.isWiFi ? "key" : "doc.on.doc",
                       label: payload.isWiFi ? "Copy Password" : "Copy") { model.useQR(payload) }
            if payload.opens {
                IconButton(symbol: "arrow.up.right", label: "Open") { model.openQR(payload) }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .onHover { hovering = $0 }
        .tip(payload.isWiFi ? payload.title : String(payload.text.prefix(300)))
    }
}

private extension QRPayload {
    var isWiFi: Bool {
        if case .wifi = kind { return true }
        return false
    }

    var opens: Bool {
        switch kind {
        case .link, .email, .phone: return true
        case .wifi, .text: return false
        }
    }
}

/// The network's name (with the saved networks in a menu), its password
/// (filled from the keychain on request), security and hidden.
private struct WiFiFields: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var codes: QRCodes

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            field(symbol: "wifi") {
                TextField("Network name", text: $codes.wifi.name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !codes.savedNetworks.isEmpty {
                    Menu {
                        ForEach(codes.savedNetworks, id: \.self) { name in
                            Button(name) {
                                codes.wifi.name = name
                                codes.wifi.password = ""
                                codes.passwordNote = nil
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .tip("Networks this Mac has joined")
                }
            }
            if codes.wifi.security != .none {
                field(symbol: "key") {
                    TextField("Password", text: $codes.wifi.password)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, design: .monospaced))
                    Button(codes.readingPassword ? "Asking…" : "Fill In Saved") { model.fillQRWiFiPassword() }
                        .buttonStyle(.link)
                        .font(.system(size: 11, weight: .medium))
                        .disabled(codes.wifi.name.isEmpty || codes.readingPassword)
                        .tip("The password this Mac saved; macOS asks for your Mac's password first")
                }
            }
            if let note = codes.passwordNote {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 4)
            }
            HStack(spacing: 10) {
                Picker("Security", selection: $codes.wifi.security) {
                    ForEach(WiFiCode.Security.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Toggle("Hidden network", isOn: $codes.wifi.hidden)
                    .toggleStyle(.checkbox)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
            .controlSize(.small)
            .padding(.horizontal, 4)
        }
    }

    private func field<Content: View>(symbol: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 14)
            content()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Brand.round))
    }
}

/// The code itself on white, with Copy and Save beside it. It can be
/// dragged out as a PNG into Mail, Slack or Finder.
private struct MadeCode: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var codes: QRCodes

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(codes.made == nil ? Brand.round : Color.white)
                if let image = codes.made {
                    Image(decorative: image, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .aspectRatio(1, contentMode: .fit)
                        .padding(2)
                        .onDrag { codes.madeFile().flatMap { NSItemProvider(contentsOf: $0) } ?? NSItemProvider() }
                        .accessibilityLabel("QR code for \(QRPayload(codes.makePayload).title)")
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 34, weight: .light))
                        .foregroundColor(.secondary.opacity(0.5))
                }
            }
            .frame(width: 128, height: 128)

            VStack(alignment: .leading, spacing: 8) {
                Text(caption)
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Chip("Copy", symbol: "doc.on.doc") { model.copyMadeQR() }
                    Chip("Save", symbol: "square.and.arrow.down") { model.saveMadeQR() }
                }
                .disabled(codes.made == nil)
                .opacity(codes.made == nil ? 0.45 : 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var caption: String {
        if codes.tooLong { return "Too long for one QR code. Try a shorter text." }
        guard codes.made != nil else {
            return codes.mode == .wifi
                ? "Type the network's name to make a code that joins it."
                : "Type or paste a link to make its code."
        }
        if codes.mode == .wifi {
            return "A phone's camera joins “\(codes.wifi.name)” from this code. Drag it out, copy or save it."
        }
        return "Drag it out, copy it, or save it to Downloads."
    }
}
