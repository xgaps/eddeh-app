import AppKit
import SwiftUI

/// What removing an app takes, in the Storage panel in place of the list:
/// the app, every piece it left with a tick and its size, then one button
/// that moves what is ticked to the Trash. Nothing moves before that
/// click; after it, Undo puts everything back.
struct UninstallSection: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var uninstall = AppUninstall.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            backRow
            if let plan = uninstall.plan {
                appRow(plan)
                if let refusal = uninstall.refusal {
                    HealthDetail(refusal)
                } else if uninstall.phase == .finding {
                    HealthDetail("Looking for what it left…")
                        .frame(height: StorageLook.rowHeight)
                } else if uninstall.phase == .done, let outcome = uninstall.outcome {
                    UninstallDone(plan: plan, outcome: outcome)
                } else {
                    if uninstall.isRunning {
                        runningRow(plan)
                    }
                    UninstallList(plan: plan)
                    notes(plan)
                    buttons(plan)
                }
            }
        }
    }

    private var backRow: some View {
        HStack {
            Button { uninstall.close() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                    Text("What Takes the Space")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                .foregroundColor(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .disabled(uninstall.phase == .moving)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 24)
    }

    private func appRow(_ plan: UninstallPlan) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: FileIcons.icon(for: plan.app))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(uninstall.refusal == nil ? "Uninstall \(plan.name)" : plan.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(subtitle(plan))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .monospacedDigit()
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 4)
        .tip((plan.app as NSString).abbreviatingWithTildeInPath)
    }

    private func subtitle(_ plan: UninstallPlan) -> String {
        var parts: [String] = []
        if !plan.version.isEmpty { parts.append("Version \(plan.version)") }
        if uninstall.refusal == nil, uninstall.phase == .ready {
            let leftovers = plan.pieces.count - 1
            parts.append(leftovers == 0 ? "Nothing left outside the app"
                         : "\(leftovers) \(leftovers == 1 ? "thing" : "things") it left on this Mac")
        }
        if parts.isEmpty { parts.append((plan.app as NSString).abbreviatingWithTildeInPath) }
        return parts.joined(separator: "  ·  ")
    }

    private func runningRow(_ plan: UninstallPlan) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 11))
                .foregroundColor(.orange)
            Text("\(plan.name) is open. Quit it first.")
                .font(.system(size: 11.5))
                .foregroundColor(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            SmallButton("Quit \(plan.name)") { uninstall.quitApp() }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func notes(_ plan: UninstallPlan) -> some View {
        if plan.containersSkipped {
            HealthDetail("Without Full Disk Access, Eddeh can't look into apps' containers, so any this app has stay.")
        }
        if !plan.leftInPlace.isEmpty {
            HealthDetail("\(plan.leftInPlace.count) more \(plan.leftInPlace.count == 1 ? "is" : "are") in the Library folder for every user, which needs an administrator: Eddeh leaves \(plan.leftInPlace.count == 1 ? "it" : "them").")
                .tip(plan.leftInPlace.map { "\($0.kind): \($0.path)" }.joined(separator: "\n"))
                .contextMenu {
                    Button("Show in Finder") { StorageText.showInFinder(plan.leftInPlace[0].path) }
                }
        }
        HealthDetail("Everything goes to the Trash, so you can put it back until you empty it.")
    }

    private func buttons(_ plan: UninstallPlan) -> some View {
        HStack(spacing: 8) {
            Spacer(minLength: 4)
            SmallButton("Cancel") { uninstall.close() }
            let bytes = uninstall.tickedBytes
            UninstallButton(title: bytes.map { "Move \(Storage.bytes($0)) to the Trash" } ?? "Move to the Trash",
                            enabled: !uninstall.ticked.isEmpty && !uninstall.isRunning && uninstall.phase == .ready) {
                uninstall.moveToTrash(model: model)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 2)
    }
}

/// Every piece with its tick: what it is, where, and its size.
private struct UninstallList: View {
    @ObservedObject private var uninstall = AppUninstall.shared
    let plan: UninstallPlan
    static let visibleRows = 7

    var body: some View {
        let rows = CGFloat(min(plan.pieces.count, Self.visibleRows))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(plan.pieces) { piece in
                    UninstallRow(piece: piece, isApp: piece.path == plan.app,
                                 ticked: uninstall.ticked.contains(piece.path)) {
                        uninstall.toggle(piece)
                    }
                }
            }
        }
        .frame(height: rows * StorageLook.rowHeight + max(rows - 1, 0))
    }
}

private struct UninstallRow: View {
    let piece: UninstallPiece
    let isApp: Bool
    let ticked: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: ticked ? "checkmark.square.fill" : "square")
                .font(.system(size: 13))
                .foregroundColor(ticked ? Color.accentColor : .secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(isApp ? piece.kind : name)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .truncationMode(.middle)
                Text(isApp ? folder : "\(piece.kind)  ·  \(folder)")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .truncationMode(.head)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if hovering {
                IconButton(symbol: "magnifyingglass", label: "Show in Finder") { StorageText.showInFinder(piece.path) }
            }
            Text(piece.bytes.map { Storage.bytes($0) } ?? "…")
                .font(.system(size: 12))
                .foregroundColor(ticked ? .primary : .secondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(height: StorageLook.rowHeight)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
        .contentShape(Rectangle())
        .onTapGesture { toggle() }
        .onHover { hovering = $0 }
        .tip(piece.byDefault ? piece.path
             : "\(piece.path)\nOutside the Library folder: another tool may use it too, so it stays unless you tick it.")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(ticked ? "Will go to the Trash" : "Stays")
        .contextMenu {
            Button("Show in Finder") { StorageText.showInFinder(piece.path) }
            Button("Copy Path") { StorageText.copy(piece.path) }
        }
    }

    private var name: String { (piece.path as NSString).lastPathComponent }
    private var folder: String {
        ((piece.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
    }
}

/// After the move: what went, what didn't and why, and Undo.
private struct UninstallDone: View {
    @ObservedObject private var uninstall = AppUninstall.shared
    let plan: UninstallPlan
    let outcome: AppUninstall.Outcome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: outcome.undone ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundColor(outcome.undone ? .secondary : Brand.green)
                Text(headline)
                    .font(.system(size: 11.5))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 4)
            if !outcome.failed.isEmpty {
                ForEach(Array(outcome.failed.prefix(4).enumerated()), id: \.offset) { _, failure in
                    HealthDetail("\((failure.path as NSString).lastPathComponent): \(failure.reason)")
                        .lineLimit(2)
                        .tip(failure.path)
                }
                if outcome.failed.count > 4 {
                    HealthDetail("and \(outcome.failed.count - 4) more")
                }
            }
            if outcome.needsAppManagement, !outcome.undone {
                HealthDetail("macOS asks before an app removes another one. Turn Eddeh on under App Management in System Settings, then try again, or drag the app to the Trash in Finder.")
            }
            HStack(spacing: 8) {
                Spacer(minLength: 4)
                if outcome.needsAppManagement, !outcome.undone {
                    SmallButton("Show in Finder") { StorageText.showInFinder(plan.app) }
                    SmallButton("App Management…") { uninstall.openAppManagement() }
                }
                if !outcome.moved.isEmpty, !outcome.undone {
                    SmallButton("Undo") { uninstall.undo() }
                }
                SmallButton("Done") { uninstall.close() }
            }
            .padding(.horizontal, 4)
        }
    }

    private var headline: String {
        let count = outcome.moved.count
        let bytes = Storage.bytes(outcome.moved.reduce(Int64(0)) { $0 + $1.bytes })
        if outcome.undone {
            return outcome.failed.isEmpty ? "Put back where it was." : "Put back, except what is listed."
        }
        let appWent = outcome.moved.contains { $0.original == plan.app }
        if count == 0 { return "Nothing was moved." }
        let leftovers = count - (appWent ? 1 : 0)
        let what: String
        if appWent {
            what = leftovers == 0 ? plan.name : "\(plan.name) and \(leftovers) \(leftovers == 1 ? "thing" : "things") it left"
        } else {
            what = "\(leftovers) \(leftovers == 1 ? "thing" : "things") \(plan.name) left"
        }
        return "Moved \(what), \(bytes), to the Trash. Empty the Trash to free the space."
    }
}

/// The one button that moves things: red, as macOS marks a step that
/// removes.
private struct UninstallButton: View {
    let title: String
    let enabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.white)
                .monospacedDigit()
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(Color.red.opacity(enabled ? (hovering ? 1 : 0.85) : 0.35)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .fixedSize()
    }
}
