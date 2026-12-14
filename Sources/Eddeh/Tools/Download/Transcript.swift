import Foundation
import Speech

/// Turns a captions file (WebVTT or SRT) into readable paragraphs.
///
/// YouTube's automatic captions roll: each cue repeats the line before it
/// and adds a few words, with word timings in tags. Tags are dropped and a
/// line already written in the last two lines is skipped, which leaves
/// each sentence once. A pause of 2.5 s or more, or about 80 words, starts
/// a new paragraph.
enum Transcript {
    static func text(fromCaptions raw: String) -> String {
        var paragraphs: [[String]] = []
        var current: [String] = []
        var recent: [String] = []
        var lastEnd: Double?
        var cueStart: Double?
        var words = 0
        var inHeaderBlock = false

        for rawLine in raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                inHeaderBlock = false
                continue
            }
            if line.hasPrefix("WEBVTT") || line.hasPrefix("NOTE") || line.hasPrefix("STYLE") || line.hasPrefix("REGION") {
                inHeaderBlock = true
                continue
            }
            if inHeaderBlock { continue }
            if line.contains("-->") {
                let times = line.components(separatedBy: "-->").map { seconds($0) }
                cueStart = times.first ?? nil
                if let start = cueStart, let end = lastEnd, start - end >= 2.5, !current.isEmpty {
                    paragraphs.append(current)
                    current = []
                    words = 0
                }
                if let end = times.count > 1 ? times[1] : nil { lastEnd = end }
                continue
            }
            // SRT cue numbers.
            if Int(line) != nil { continue }
            let clean = decode(stripTags(line)).trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty, !recent.contains(clean) else { continue }
            recent = Array((recent + [clean]).suffix(2))
            current.append(clean)
            words += clean.split(separator: " ").count
            if words >= 80, clean.hasSuffix(".") || clean.hasSuffix("?") || clean.hasSuffix("!") {
                paragraphs.append(current)
                current = []
                words = 0
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
            .map { $0.joined(separator: " ").replacingOccurrences(of: "  ", with: " ") }
            .joined(separator: "\n\n")
    }

    /// "00:01:02.500" or "01:02,500" → seconds.
    private static func seconds(_ text: String) -> Double? {
        let stamp = text.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        let parts = stamp.replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    private static func stripTags(_ line: String) -> String {
        line.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
    }

    private static func decode(_ line: String) -> String {
        var text = line
        for (entity, value) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "), ("&quot;", "\""),
                                ("&#39;", "'"), ("&apos;", "'"), ("&lrm;", ""), ("&rlm;", "")] {
            text = text.replacingOccurrences(of: entity, with: value)
        }
        return text
    }

    /// The file saved beside downloads: title, link, then the text.
    static func document(title: String, url: String, body: String, note: String? = nil) -> String {
        ([title, url] + (note.map { [$0] } ?? [])).joined(separator: "\n") + "\n\n" + body + "\n"
    }
}

/// On-device speech recognition, for videos without captions. Nothing
/// leaves the Mac (`requiresOnDeviceRecognition`).
enum SpeechTranscriber {
    enum Failure: LocalizedError {
        case notAllowed, unavailable(String), failed(String)

        var errorDescription: String? {
            switch self {
            case .notAllowed: return "Allow Speech Recognition for Eddeh to transcribe videos without captions."
            case .unavailable(let language):
                return "No captions, and this Mac can't transcribe \(language) on its own."
            case .failed(let message): return "Transcription didn't work: \(message)"
            }
        }
    }

    static func transcribe(_ file: URL, language: String?, duration: Double?,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard status == .authorized else { throw Failure.notAllowed }
        let recognizer = recognizer(for: language)
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            let name = language.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? "this language"
            throw Failure.unavailable(name)
        }
        let request = SFSpeechURLRecognitionRequest(url: file)
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
        request.shouldReportPartialResults = true
        request.taskHint = .dictation

        let box = RecognitionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    if let result {
                        let text = result.bestTranscription.formattedString
                        if let duration, duration > 0, let last = result.bestTranscription.segments.last {
                            progress(min(1, (last.timestamp + last.duration) / duration))
                        }
                        box.update(text)
                        if result.isFinal { box.finish(continuation, error: nil) }
                    } else if let error {
                        box.finish(continuation, error: error)
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }

    private static func recognizer(for language: String?) -> SFSpeechRecognizer? {
        guard let language else { return SFSpeechRecognizer() }
        let code = language.split(separator: "-").first.map(String.init) ?? language
        if let exact = SFSpeechRecognizer(locale: Locale(identifier: language)), exact.supportsOnDeviceRecognition {
            return exact
        }
        // "en" → the Mac's own region if it fits, else the first on offer.
        let supported = SFSpeechRecognizer.supportedLocales()
        let current = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        let match = supported.first { $0.identifier.replacingOccurrences(of: "_", with: "-") == current
            && $0.identifier.hasPrefix(code) }
            ?? supported.sorted { $0.identifier < $1.identifier }.first { $0.identifier.hasPrefix(code + "-")
                || $0.identifier.hasPrefix(code + "_") }
        return match.flatMap { SFSpeechRecognizer(locale: $0) }
    }

    /// Long recordings come back in stretches: after a pause the partial
    /// result can start over with only the new words. A result much
    /// shorter than the last that doesn't continue it closes a stretch.
    private final class RecognitionBox: @unchecked Sendable {
        var task: SFSpeechRecognitionTask?
        private let lock = NSLock()
        private var stretches: [String] = []
        private var current = ""
        private var done = false

        func update(_ text: String) {
            lock.lock()
            defer { lock.unlock() }
            if !current.isEmpty, text.count < current.count / 2, !text.hasPrefix(current.prefix(20)) {
                stretches.append(current)
            }
            current = text
        }

        func finish(_ continuation: CheckedContinuation<String, Error>, error: Error?) {
            lock.lock()
            guard !done else { lock.unlock(); return }
            done = true
            let text = (stretches + [current]).filter { !$0.isEmpty }.joined(separator: "\n\n")
            lock.unlock()
            if let error, text.isEmpty {
                continuation.resume(throwing: Failure.failed(error.localizedDescription))
            } else {
                continuation.resume(returning: text)
            }
        }
    }
}
