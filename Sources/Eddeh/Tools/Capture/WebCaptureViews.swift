import SwiftUI

/// The Web page panel. Address: an address, a width, and one button; the
/// page is loaded and scrolled out of sight. Browser: a page open in one
/// of the person's browsers, signed in, scrolled in front of them. Either
/// way it is saved to history and copied.
struct WebCapturePanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var web: WebCaptureController
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Web Page")

            Picker("", selection: $web.source) {
                Text("Address").tag(WebSource.address)
                Text("Open in a Browser").tag(WebSource.browser)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(web.isBusy)
            .padding(.horizontal, 2)

            if web.source == .address {
                addressPart
            } else {
                BrowserWindowList(web: web)
            }

            if let progress = web.progress {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                    HStack {
                        Text(web.stage + "…")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Cancel") { web.cancel() }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .medium))
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
            } else {
                Button { web.source == .address ? web.start() : web.startBrowser() } label: {
                    Text(web.source == .address ? "Capture Whole Page" : "Capture This Page")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 28)
                        .background(Capsule().fill(Color.accentColor))
                        .contentShape(Capsule())
                }
                .buttonStyle(PressDimStyle())
                .disabled(web.source == .browser && web.selectedWindow == nil)
                .opacity(web.source == .browser && web.selectedWindow == nil ? 0.5 : 1)
                .tip(ToolCatalog.web.helpText)
                .frame(height: 34)
            }

            Text(web.status ?? (web.source == .address
                ? "Eddeh scrolls the page out of sight and joins it into one image."
                : "The browser comes to the front and scrolls. Switch apps to stop."))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .onAppear { sourceShown(web.source) }
        .onChange(of: web.source) { sourceShown($0) }
        .task(id: web.source) {
            // The list follows windows opening, closing and changing pages.
            while web.source == .browser && !Task.isCancelled {
                web.refreshWindows()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    private func sourceShown(_ source: WebSource) {
        guard source == .address else {
            web.refreshWindows()
            return
        }
        web.prefillFromClipboard()
        model.activateForTyping()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            addressFocused = true
            NSTextInputContext.current?.activate()
        }
    }

    @ViewBuilder
    private var addressPart: some View {
        HStack(spacing: 6) {
            Image(systemName: "globe")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
            TextField("Web address", text: $web.address)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($addressFocused)
                .disabled(web.isBusy)
                .onSubmit { web.start() }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Brand.round))

        HStack(spacing: 8) {
            Picker("", selection: $web.device) {
                ForEach(WebDevice.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(web.isBusy)
            Spacer(minLength: 4)
            Text("\(Int(web.device.width)) px wide")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 2)
    }
}

/// The browsers' open windows, front first: a click picks one.
private struct BrowserWindowList: View {
    @ObservedObject var web: WebCaptureController
    private let rowHeight: CGFloat = 30

    var body: some View {
        if web.windows.isEmpty {
            Text("Open a page in Safari, Chrome, Edge, Brave or Firefox, and it shows here.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .center)
                .multilineTextAlignment(.center)
        } else if web.windows.count > 5 {
            ScrollView { rows }
                .frame(height: rowHeight * 5 + 8)
        } else {
            rows
        }
    }

    private var rows: some View {
        VStack(spacing: 2) {
            ForEach(web.windows) { window in
                let selected = window.id == web.selectedWindowID
                Button { web.selectedWindowID = window.id } label: {
                    HStack(spacing: 8) {
                        if let icon = window.browser.icon {
                            Image(nsImage: icon)
                                .resizable()
                                .frame(width: 18, height: 18)
                        } else {
                            Image(systemName: "globe")
                                .frame(width: 18, height: 18)
                        }
                        Text(window.title)
                            .font(.system(size: 12.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(window.browser.name)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: rowHeight)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(selected ? Color.accentColor.opacity(0.28) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(web.isBusy)
            }
        }
    }
}
