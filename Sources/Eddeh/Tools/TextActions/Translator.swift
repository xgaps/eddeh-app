import Foundation
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Languages for "Translate to", and the translation itself with Apple's
/// on-device Translation framework (nothing leaves the Mac).
///
/// - macOS 15 and later: `TranslationSession` through `.translationTask`,
///   shown in Eddeh's own small panel, into the chosen language.
/// - macOS 14.4 to 14.x: only Apple's Translate popover exists
///   (`.translationPresentation`); it picks its own target language.
/// - Earlier: no Translate button.
enum Translator {
    enum Support { case inline, systemPopover, unavailable }

    static var support: Support {
        #if canImport(Translation)
        if #available(macOS 15.0, *) { return .inline }
        if #available(macOS 14.4, *) { return .systemPopover }
        #endif
        return .unavailable
    }

    /// The languages Apple's Translate offers (macOS 15). Region matters
    /// only for English and Portuguese, script only for Chinese.
    static let languages: [String] = [
        "ar", "zh-Hans", "zh-Hant", "nl", "en-US", "en-GB", "fr", "de", "hi", "id", "it", "ja",
        "ko", "pl", "pt-BR", "ru", "es", "th", "tr", "uk", "vi",
    ]

    static func name(_ identifier: String) -> String {
        Locale.current.localizedString(forIdentifier: identifier) ?? identifier
    }

    /// The Mac's first preferred language, matched to an entry of `languages`.
    static var systemLanguage: String {
        let preferred = Locale.Language(identifier: Locale.preferredLanguages.first ?? "en-US")
        return match(preferred) ?? "en-US"
    }

    static func match(_ language: Locale.Language) -> String? {
        guard let code = language.languageCode?.identifier else { return nil }
        let candidates = languages.filter { Locale.Language(identifier: $0).languageCode?.identifier == code }
        if candidates.count <= 1 { return candidates.first }
        if code == "zh" {
            return language.script?.identifier == "Hant" || ["TW", "HK", "MO"].contains(language.region?.identifier ?? "")
                ? "zh-Hant" : "zh-Hans"
        }
        if code == "en" { return language.region?.identifier == "GB" ? "en-GB" : "en-US" }
        return candidates.first
    }

    /// The text's language, if NaturalLanguage is fairly sure of it.
    static func detect(_ text: String) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).max(by: { $0.value < $1.value }),
              best.value >= 0.5, best.key != .undetermined
        else { return nil }
        return Locale.Language(identifier: best.key.rawValue)
    }

    static func sameLanguage(_ a: Locale.Language, _ b: Locale.Language) -> Bool {
        guard a.languageCode == b.languageCode else { return false }
        // Simplified and Traditional Chinese are different languages here.
        if a.languageCode?.identifier == "zh" { return (a.script ?? .init("Hans")) == (b.script ?? .init("Hans")) }
        return true
    }
}

/// One translation shown in the panel.
@MainActor
final class TranslationJob: ObservableObject {
    enum Phase: Equatable {
        case working
        case done(String)
        /// The text is already in the target language.
        case same
        case failed(String)
        /// The languages aren't downloaded and macOS didn't offer to.
        case needsLanguages
    }

    let text: String
    let target: String
    @Published var phase: Phase = .working
    /// The source language, detected before or reported by Translation.
    @Published var source: Locale.Language?

    init(text: String, target: String) {
        self.text = text
        self.target = target
        source = Translator.detect(text)
        if let source, Translator.sameLanguage(source, Locale.Language(identifier: target)) {
            phase = .same
        }
    }

    var sourceName: String? {
        guard let source else { return nil }
        return Translator.name(Translator.match(source) ?? source.minimalIdentifier)
    }

    var targetName: String { Translator.name(target) }
}

#if canImport(Translation)
/// Runs the job's translation while it's on screen (macOS 15).
@available(macOS 15.0, *)
struct TranslationRunner: ViewModifier {
    @ObservedObject var job: TranslationJob
    @State private var configuration: TranslationSession.Configuration?

    func body(content: Content) -> some View {
        content
            .translationTask(configuration) { session in
                await run(session)
            }
            .task {
                guard job.phase == .working else { return }
                let target = Locale.Language(identifier: job.target)
                if let source = job.source {
                    let status = await LanguageAvailability().status(from: source, to: target)
                    if status == .unsupported {
                        job.phase = .failed("Translate can't go from \(job.sourceName ?? "this language") to \(job.targetName).")
                        return
                    }
                }
                configuration = TranslationSession.Configuration(source: job.source, target: target)
            }
    }

    @MainActor
    private func run(_ session: TranslationSession) async {
        do {
            let response = try await session.translate(job.text)
            job.source = response.sourceLanguage
            if Translator.sameLanguage(response.sourceLanguage, response.targetLanguage) {
                job.phase = .same
            } else {
                job.phase = .done(response.targetText)
            }
            DebugHooks.note("translate: \(response.sourceLanguage.minimalIdentifier) → \(response.targetLanguage.minimalIdentifier): \(response.targetText)")
        } catch {
            // TranslationError isn't matched by case: referring to its
            // members crashed some OS versions (Apple forums 761682).
            DebugHooks.note("translate failed: \(error)")
            let target = Locale.Language(identifier: job.target)
            if let source = job.source,
               await LanguageAvailability().status(from: source, to: target) == .supported {
                job.phase = .needsLanguages
            } else if job.source == nil {
                job.phase = .failed("Couldn't tell which language this is.")
            } else {
                job.phase = .failed("Couldn't translate this.")
            }
        }
    }
}
#endif

extension View {
    /// Translates the job's text while this view shows (macOS 15), else
    /// does nothing.
    @ViewBuilder
    func runsTranslation(_ job: TranslationJob) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            modifier(TranslationRunner(job: job))
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Apple's Translate popover over this view (macOS 14.4 to 14.x).
    @ViewBuilder
    func systemTranslation(isPresented: Binding<Bool>, text: String) -> some View {
        #if canImport(Translation)
        if #available(macOS 14.4, *) {
            translationPresentation(isPresented: isPresented, text: text)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
