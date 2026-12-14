import SwiftUI

/// The switch card beside Text actions and Keep awake: the round button
/// turns voice typing on and off. No panel.
struct VoiceTypingModule: View {
    @ObservedObject private var dictation = Dictation.shared

    private var detail: String {
        guard dictation.isOn else { return "Off" }
        return dictation.phase == .idle ? "Hold fn" : "Listening…"
    }

    var body: some View {
        SwitchCard(tool: ToolCatalog.dictation, isOn: dictation.isOn, detail: detail) {
            dictation.isOn.toggle()
        }
    }
}
