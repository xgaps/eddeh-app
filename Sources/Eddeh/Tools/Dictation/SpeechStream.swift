import AVFoundation
import Foundation
import Speech

/// One dictation: microphone audio streams into Apple's on-device speech
/// recognizer while you talk, so when you stop, most of the work is done
/// and the last words come back in a fraction of a second. Nothing leaves
/// the Mac (`requiresOnDeviceRecognition`).
///
/// Not tied to the main actor: the audio tap and the recognizer call back
/// on their own threads. Text and level go out through the two callbacks.
final class SpeechStream: @unchecked Sendable {
    enum Failure: Error {
        case noMicrophone
    }

    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private let engine = AVAudioEngine()
    private var task: SFSpeechRecognitionTask?
    private let onText: @Sendable (String) -> Void
    private let onLevel: @Sendable (Float) -> Void

    private let lock = NSLock()
    private var stretches: [String] = []
    private var current = ""
    private var finished = false
    private var micRunning = false
    private var failure: Error?

    init(recognizer: SFSpeechRecognizer, onText: @escaping @Sendable (String) -> Void,
         onLevel: @escaping @Sendable (Float) -> Void) {
        self.recognizer = recognizer
        self.onText = onText
        self.onLevel = onLevel
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
    }

    /// Starts the recognizer. Audio appended before it's ready is queued
    /// by the request, so no words are lost while the model loads.
    func start() {
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                self.update(result.bestTranscription.formattedString)
                if result.isFinal { self.markFinished() }
            }
            if let error {
                self.lock.lock()
                self.failure = error
                self.lock.unlock()
                self.markFinished()
            }
        }
    }

    /// The default input device, through AVAudioEngine.
    func startMicrophone() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noMicrophone }
        let request = self.request
        let onLevel = self.onLevel
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            onLevel(Self.level(of: buffer))
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        lock.lock()
        micRunning = true
        lock.unlock()
    }

    /// For tests: an audio file instead of the microphone, at real-time
    /// pace so partial results arrive as they would while talking.
    func feed(file url: URL) async throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let chunk: AVAudioFrameCount = 2048
        while file.framePosition < file.length {
            guard !isFinished, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
            try file.read(into: buffer, frameCount: chunk)
            guard buffer.frameLength > 0 else { break }
            request.append(buffer)
            onLevel(Self.level(of: buffer))
            try? await Task.sleep(nanoseconds: UInt64(Double(buffer.frameLength) / format.sampleRate * 1_000_000_000))
        }
    }

    /// Stops listening and waits for the recognizer's last word, at most
    /// `timeout` seconds; then it takes what it has.
    func finish(timeout: TimeInterval) async -> String {
        stopMicrophone()
        request.endAudio()
        let deadline = Date().addingTimeInterval(timeout)
        while !isFinished, Date() < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        if !isFinished { task?.cancel() }
        return text
    }

    func cancel() {
        stopMicrophone()
        task?.cancel()
        request.endAudio()
        markFinished()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return Self.join(stretches + [current])
    }

    /// The recognizer's error, if it stopped with one.
    var error: Error? {
        lock.lock()
        defer { lock.unlock() }
        return failure
    }

    private var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    private func stopMicrophone() {
        lock.lock()
        let running = micRunning
        micRunning = false
        lock.unlock()
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    private func markFinished() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    /// After a pause, the on-device recognizer can start its result over
    /// with only the new words. A result much shorter than the last that
    /// starts with a different word closes a stretch; a result that
    /// repeats the earlier stretches (the whole text again) replaces them.
    private func update(_ new: String) {
        lock.lock()
        if !current.isEmpty, Double(new.count) < Double(current.count) * 0.6,
           Self.firstWord(new) != Self.firstWord(current) {
            stretches.append(current)
        } else if let first = stretches.first {
            let earlier = Self.normalized(first)
            if !earlier.isEmpty, Self.normalized(new).hasPrefix(String(earlier.prefix(24))) {
                stretches.removeAll()
            }
        }
        current = new
        let text = Self.join(stretches + [current])
        lock.unlock()
        onText(text)
    }

    private static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func firstWord(_ text: String) -> String {
        normalized(text).split(separator: " ").first.map(String.init) ?? ""
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " }
    }

    /// 0...1 from the buffer's loudness: -50 dB is silence, -12 dB is loud.
    private static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for index in 0..<count { sum += samples[index] * samples[index] }
        let rms = (sum / Float(count)).squareRoot()
        let decibels = 20 * log10(max(rms, 1e-7))
        return min(max((decibels + 50) / 38, 0), 1)
    }
}
