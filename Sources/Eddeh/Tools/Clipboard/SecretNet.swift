import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// A small neural network that scores how likely a piece of text is a
/// password, key or token: bardsai/password-detector's "default" model
/// (Apache-2.0, https://huggingface.co/bardsai/password-detector, revision
/// 3e552ecd), a byte-level CNN of 160,199 weights. Its weights are
/// `Resources/SecretNet.bin` (641 KB, float32, taken from the model's
/// model.onnx); the network is written out here, so Eddeh needs no ONNX or
/// Core ML runtime.
///
/// One candidate (a value inside the copy) goes in as 194 bytes: up to 64
/// bytes before it, the value (up to 96 bytes, head and tail of longer ones),
/// up to 32 bytes after it. Out: a score from 0 to 1 and a kind.
///
/// About 12 million multiply-adds a candidate; with Accelerate on Apple
/// silicon a fraction of a millisecond. It runs only when something is
/// copied, never in between, and only on the first 4 KB of a copy
/// (`SecretScan`).
final class SecretNet: @unchecked Sendable {   // immutable after init
    static let kinds = ["none", "password", "api_key", "token", "private_key", "generic"]

    static let left = 64, cand = 96, right = 32
    static let seq = left + cand + right + 2         // 194
    static let pooled = seq / 2                      // 97, after the stride-2 input conv
    static let emb = 32, ch = 96

    /// nil when the file is missing or not the expected shape.
    static let shared: SecretNet? = {
        let url = Bundle.main.url(forResource: "SecretNet", withExtension: "bin")
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
                .appendingPathComponent("SecretNet.bin")
        return (try? Data(contentsOf: url)).flatMap(SecretNet.init(data:))
    }()

    private let byteEmb, segEmb, inpW, inpB, headW, headB, outW, outB, typeW, typeB: [Float]
    private let blockW: [[Float]], blockB: [[Float]]
    static let dilations = [1, 2, 4, 8]

    init?(data: Data) {
        var tensors: [[Float]] = []
        guard data.count > 8, data.prefix(4) == Data("ESN1".utf8) else { return nil }
        var offset = 4
        func u32() -> Int? {
            guard offset + 4 <= data.count else { return nil }
            let v = data[data.startIndex + offset ..< data.startIndex + offset + 4]
                .enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            offset += 4
            return v
        }
        guard let count = u32(), count == 18 else { return nil }
        for _ in 0..<count {
            guard let n = u32(), offset + n * 4 <= data.count else { return nil }
            var a = [Float](repeating: 0, count: n)
            _ = a.withUnsafeMutableBytes { dst in
                data.copyBytes(to: dst, from: data.startIndex + offset ..< data.startIndex + offset + n * 4)
            }
            tensors.append(a.map { Float(bitPattern: $0.bitPattern.littleEndian) })
            offset += n * 4
        }
        let c = Self.ch, e = Self.emb
        let sizes = [259 * e, 4 * e, c * e * 4, c, c * c * 3, c, c * c * 3, c, c * c * 3, c, c * c * 3, c,
                     c * 3 * c, c, c, 1, 6 * c, 6]
        guard tensors.map(\.count) == sizes else { return nil }
        byteEmb = tensors[0]; segEmb = tensors[1]; inpW = tensors[2]; inpB = tensors[3]
        blockW = [tensors[4], tensors[6], tensors[8], tensors[10]]
        blockB = [tensors[5], tensors[7], tensors[9], tensors[11]]
        headW = tensors[12]; headB = tensors[13]; outW = tensors[14]; outB = tensors[15]
        typeW = tensors[16]; typeB = tensors[17]
    }

    /// The 194 byte ids and segments for the value at `range` (UTF-8 offsets).
    static func encode(_ bytes: [UInt8], _ range: Range<Int>) -> (ids: [Int], seg: [Int]) {
        var ids = [Int](repeating: 0, count: seq), seg = [Int](repeating: 0, count: seq)
        let before = bytes[max(0, range.lowerBound - left) ..< range.lowerBound]
        var value = Array(bytes[range])
        if value.count > cand { value = Array(value.prefix(cand / 2) + value.suffix(cand / 2)) }
        let after = bytes[range.upperBound ..< min(bytes.count, range.upperBound + right)]
        var i = left - before.count
        for b in before { ids[i] = Int(b) + 3; seg[i] = 1; i += 1 }
        ids[left] = 1; seg[left] = 2
        i = left + 1
        for b in value { ids[i] = Int(b) + 3; seg[i] = 2; i += 1 }
        ids[i] = 2; seg[i] = 2; i += 1
        for b in after { ids[i] = Int(b) + 3; seg[i] = 3; i += 1 }
        return (ids, seg)
    }

    /// Score (0...1) and kind for one value inside `bytes`.
    func score(_ bytes: [UInt8], _ range: Range<Int>) -> (score: Float, kind: String) {
        scores(bytes, [range])[0]
    }

    /// Scores for several values at once: they share each matrix product,
    /// which is faster than one at a time.
    func scores(_ bytes: [UInt8], _ ranges: [Range<Int>]) -> [(score: Float, kind: String)] {
        let N = ranges.count
        guard N > 0 else { return [] }
        let encoded = ranges.map { Self.encode(bytes, $0) }
        let L0 = Self.seq, L = Self.pooled, E = Self.emb, C = Self.ch, W = L * N
        // Columns are candidate-major: column b * L + j is position j of candidate b.

        // Input conv: kernel 4, stride 2, padding 1, on the embeddings, then GELU.
        var cols = [Float](repeating: 0, count: E * 4 * W)
        for (b, (ids, seg)) in encoded.enumerated() {
            for j in 0..<L {
                for k in 0..<4 {
                    let t = 2 * j + k - 1
                    guard t >= 0 && t < L0 else { continue }
                    let byteRow = ids[t] * E, segRow = seg[t] * E
                    for ci in 0..<E { cols[(ci * 4 + k) * W + b * L + j] = byteEmb[byteRow + ci] + segEmb[segRow + ci] }
                }
            }
        }
        var x = Self.gemm(inpW, cols, m: C, k: E * 4, n: W)
        for c in 0..<C { for i in 0..<W { x[c * W + i] = Self.gelu(x[c * W + i] + inpB[c]) } }

        // Four residual blocks: kernel 3, dilation d, padding d (batch norm is folded in).
        var cols3 = [Float](repeating: 0, count: C * 3 * W)
        for (block, d) in Self.dilations.enumerated() {
            for i in cols3.indices { cols3[i] = 0 }
            for ci in 0..<C {
                for k in 0..<3 {
                    let row = (ci * 3 + k) * W, shift = (k - 1) * d
                    for b in 0..<N {
                        let base = b * L
                        for j in max(0, -shift) ..< min(L, L - shift) { cols3[row + base + j] = x[ci * W + base + j + shift] }
                    }
                }
            }
            let z = Self.gemm(blockW[block], cols3, m: C, k: C * 3, n: W)
            let bias = blockB[block]
            for c in 0..<C { for i in 0..<W { x[c * W + i] += Self.gelu(z[c * W + i] + bias[c]) } }
        }

        var results: [(score: Float, kind: String)] = []
        for (b, (_, seg)) in encoded.enumerated() {
            // Pooled masks (max over pairs): the value's columns, and every non-padding column.
            var candMask = [Float](repeating: 0, count: L), anyMask = [Float](repeating: 0, count: L)
            for j in 0..<L {
                candMask[j] = (seg[2 * j] == 2 || seg[2 * j + 1] == 2) ? 1 : 0
                anyMask[j] = (seg[2 * j] > 0 || seg[2 * j + 1] > 0) ? 1 : 0
            }
            let candCount = max(candMask.reduce(0, +), 1)
            var features = [Float](repeating: 0, count: 3 * C)
            for c in 0..<C {
                var cmax = -Float.greatestFiniteMagnitude, amax = -Float.greatestFiniteMagnitude, sum: Float = 0
                for j in 0..<L {
                    let v = x[c * W + b * L + j]
                    cmax = max(cmax, v + (1 - candMask[j]) * -1e4)
                    amax = max(amax, v + (1 - anyMask[j]) * -1e4)
                    sum += v * candMask[j]
                }
                features[c] = cmax
                features[C + c] = sum / candCount
                features[2 * C + c] = amax
            }
            // Head: 288 -> 96 with GELU, then the score and the kind.
            var h = [Float](repeating: 0, count: C)
            for o in 0..<C {
                var s = headB[o]
                for i in 0..<(3 * C) { s += headW[o * 3 * C + i] * features[i] }
                h[o] = Self.gelu(s)
            }
            var logit = outB[0]
            for i in 0..<C { logit += outW[i] * h[i] }
            var best = 0, bestValue = -Float.greatestFiniteMagnitude
            for k in 0..<6 {
                var s = typeB[k]
                for i in 0..<C { s += typeW[k * C + i] * h[i] }
                if s > bestValue { bestValue = s; best = k }
            }
            results.append((1 / (1 + exp(-logit)), Self.kinds[best]))
        }
        return results
    }

    private static func gelu(_ x: Float) -> Float { 0.5 * x * (1 + erff(x * 0.70710678)) }

    /// a (m×k) · b (k×n), row-major.
    private static func gemm(_ a: [Float], _ b: [Float], m: Int, k: Int, n: Int) -> [Float] {
        var c = [Float](repeating: 0, count: m * n)
        #if canImport(Accelerate)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(m), Int32(n), Int32(k),
                    1, a, Int32(k), b, Int32(n), 0, &c, Int32(n))
        #else
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                c.withUnsafeMutableBufferPointer { c in
                    for i in 0..<m {
                        for p in 0..<k {
                            let av = a[i * k + p]
                            if av == 0 { continue }
                            let bRow = p * n, cRow = i * n
                            for j in 0..<n { c[cRow + j] += av * b[bRow + j] }
                        }
                    }
                }
            }
        }
        #endif
        return c
    }
}

/// Finds the values inside a copy worth asking `SecretNet` about: quoted
/// strings, what follows `=` or `:`, `Bearer ...`, a link's password,
/// private key blocks and single words, and the whole copy itself. Only the
/// first 4 KB of a copy and at most 32 values, so a big copy costs no more
/// than a small one.
enum SecretScan {
    static let maxBytes = 4096
    static let maxCandidates = 32
    static let threshold: Float = 0.5

    private static let patterns: [NSRegularExpression] = [
        #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]{16,4000}?-----END [A-Z0-9 ]*PRIVATE KEY(?: BLOCK)?-----"#,
        #""((?:[^"\\\n]|\\.){4,512})""#, #"'((?:[^'\\\n]|\\.){4,512})'"#, #"`((?:[^`\\\n]|\\.){4,512})`"#,
        #"[a-zA-Z][a-zA-Z0-9+.-]{0,30}://[^\s:/@]+:([^\s@/]+)@"#,
        #"(?:[=:]|:=|=>|->)\s*([^\s"'`,;<>(){}\[\]]{4,512})"#,
        #"(?i)\b(?:bearer|basic|token|apikey)\s+([A-Za-z0-9._~+/=-]{8,512})"#,
    ].map { try! NSRegularExpression(pattern: $0) }
    private static let word = try! NSRegularExpression(pattern: #"[^\s"'`<>()\[\]{},;=|\\]{4,512}"#)
    private static let numberLike = try! NSRegularExpression(pattern: #"^[\d.,:/+-]+$"#)
    private static let shortWord = try! NSRegularExpression(pattern: #"^[a-z]{1,5}[.,!?]?$"#)

    struct Hit { let value: String; let score: Float; let kind: String }

    /// The value the network scores highest, if it is over the threshold.
    static func best(in raw: String, net: SecretNet) -> Hit? {
        // A character cut in half at the end becomes one replacement character.
        let text = raw.utf8.count > maxBytes ? String(decoding: Array(raw.utf8.prefix(maxBytes)), as: UTF8.self) : raw
        let bytes = Array(text.utf8)
        var spans: [Range<Int>] = []
        var seen = Set<Range<Int>>()
        func offset(_ index: String.Index) -> Int { text.utf8.distance(from: text.utf8.startIndex, to: index) }
        func add(_ range: NSRange, strict: Bool) {
            guard spans.count < maxCandidates, let r = Range(range, in: text) else { return }
            var lower = r.lowerBound, upper = r.upperBound
            while upper > lower, ".,:?)".contains(text[text.index(before: upper)]) { upper = text.index(before: upper) }
            let value = String(text[lower..<upper])
            guard value.utf8.count >= 4 else { return }
            if strict {
                let whole = NSRange(value.startIndex..., in: value)
                if value.utf8.count < 12, numberLike.firstMatch(in: value, range: whole) != nil { return }
                if shortWord.firstMatch(in: value, range: whole) != nil { return }
            }
            while lower < upper, text[lower].isWhitespace { lower = text.index(after: lower) }
            let span = offset(lower) ..< offset(upper)
            if seen.insert(span).inserted { spans.append(span) }
        }
        let all = NSRange(text.startIndex..., in: text)
        // The whole copy first when it is one word: most copies are one value.
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), let r = text.range(of: trimmed) {
            add(NSRange(r, in: text), strict: false)
        }
        for pattern in patterns {
            for m in pattern.matches(in: text, range: all) {
                add(m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range, strict: false)
            }
        }
        for m in word.matches(in: text, range: all) {
            guard let r = Range(m.range, in: text), !text[r].contains("://") else { continue }
            add(m.range, strict: true)
            if let colon = text[r].lastIndex(of: ":") {
                add(NSRange(text.index(after: colon) ..< r.upperBound, in: text), strict: true)
            }
        }
        var best: Hit?
        for (span, (score, kind)) in zip(spans, net.scores(bytes, spans)) {
            guard score >= threshold, score > (best?.score ?? 0) else { continue }
            let value = String(decoding: bytes[span], as: UTF8.self)
            best = Hit(value: value, score: score, kind: kind)
        }
        return best
    }
}
