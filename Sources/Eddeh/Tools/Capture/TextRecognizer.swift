import AppKit
import Vision

/// One line of text Vision found, in image pixels with a top-left origin.
struct OCRLine {
    var text: String
    var x: CGFloat
    var top: CGFloat
    var width: CGFloat
    var height: CGFloat

    var right: CGFloat { x + width }
    var bottom: CGFloat { top + height }
    var midY: CGFloat { top + height / 2 }
    var charWidth: CGFloat { width / CGFloat(max(text.count, 1)) }
}

/// Recognizes text on the Mac with Vision. Nothing is uploaded.
enum TextRecognizer {
    static func lines(in image: CGImage) async -> [OCRLine] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: recognize(image))
            }
        }
    }

    private static func recognize(_ image: CGImage) -> [OCRLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string
                .trimmingCharacters(in: .whitespaces), !text.isEmpty
            else { return nil }
            let box = observation.boundingBox
            return OCRLine(
                text: text, x: box.minX * width, top: (1 - box.maxY) * height,
                width: box.width * width, height: box.height * height)
        }
    }
}

/// Rebuilds the layout of recognized lines as Markdown and HTML. Vision
/// gives text and boxes, not fonts, so structure is inferred from
/// geometry: taller lines are headings, leading bullets or numbers are
/// list items (indentation nests them), gaps split paragraphs, wrapped
/// lines are joined, and text aligned in columns over several rows
/// becomes a table. Bold, italics and links can't be seen.
struct TextLayout {
    enum Block {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([ListItem])
        case table([[String]])
    }

    struct ListItem {
        var level: Int
        var ordered: Bool
        var number: Int
        var text: String
    }

    let blocks: [Block]

    init(lines: [OCRLine]) {
        blocks = Self.layout(lines)
    }

    var isEmpty: Bool { blocks.isEmpty }

    var lineCount: Int {
        blocks.reduce(0) { count, block in
            switch block {
            case .heading, .paragraph: return count + 1
            case .list(let items): return count + items.count
            case .table(let rows): return count + rows.count
            }
        }
    }

    // MARK: Output

    var markdown: String {
        blocks.map { block -> String in
            switch block {
            case .heading(let level, let text):
                return String(repeating: "#", count: level) + " " + text
            case .paragraph(let text):
                return Self.escapeLeading(text)
            case .list(let items):
                return items.map { item in
                    String(repeating: "    ", count: item.level)
                        + (item.ordered ? "\(item.number). " : "- ") + item.text
                }.joined(separator: "\n")
            case .table(let rows):
                let columns = rows.map(\.count).max() ?? 0
                func line(_ cells: [String]) -> String {
                    let padded = cells + Array(repeating: "", count: columns - cells.count)
                    return "| " + padded.map { $0.replacingOccurrences(of: "|", with: "\\|") }
                        .joined(separator: " | ") + " |"
                }
                var out = [line(rows[0]), "|" + Array(repeating: " --- |", count: columns).joined()]
                out += rows.dropFirst().map(line)
                return out.joined(separator: "\n")
            }
        }.joined(separator: "\n\n")
    }

    var html: String {
        var out = ""
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                out += "<h\(level)>\(Self.escape(text))</h\(level)>\n"
            case .paragraph(let text):
                out += "<p>\(Self.escape(text))</p>\n"
            case .list(let items):
                out += Self.htmlList(items)
            case .table(let rows):
                out += "<table border=\"1\" cellspacing=\"0\" cellpadding=\"4\">\n"
                for (index, row) in rows.enumerated() {
                    let tag = index == 0 ? "th" : "td"
                    out += "<tr>" + row.map { "<\(tag)>\(Self.escape($0))</\(tag)>" }.joined() + "</tr>\n"
                }
                out += "</table>\n"
            }
        }
        return "<html><head><meta charset=\"utf-8\"></head>"
            + "<body style=\"font-family: -apple-system, 'Helvetica Neue', sans-serif\">\n"
            + out + "</body></html>"
    }

    private static func htmlList(_ items: [ListItem]) -> String {
        var out = ""
        var open: [Bool] = []  // ordered?, one per open list
        for item in items {
            let level = min(item.level, open.count)
            while open.count > level + 1 { out += open.removeLast() ? "</li></ol>" : "</li></ul>" }
            if open.count == level + 1 {
                if open[level] != item.ordered {
                    out += open.removeLast() ? "</li></ol>" : "</li></ul>"
                    open.append(item.ordered)
                    out += item.ordered ? "<ol>" : "<ul>"
                } else {
                    out += "</li>"
                }
            } else {
                open.append(item.ordered)
                out += item.ordered ? "<ol start=\"\(item.number)\">" : "<ul>"
            }
            out += "<li>" + escape(item.text)
        }
        while !open.isEmpty { out += open.removeLast() ? "</li></ol>" : "</li></ul>" }
        return out + "\n"
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Text that would read as Markdown syntax at the start of a paragraph.
    private static func escapeLeading(_ text: String) -> String {
        if text.hasPrefix("#") || text.hasPrefix(">") { return "\\" + text }
        return text
    }

    // MARK: Layout

    /// Sizes the whole selection shares: the body text's line height and
    /// average character width, and the heading sizes, largest first.
    struct Metrics {
        var body: CGFloat
        var charWidth: CGFloat
        var headingSizes: [CGFloat]

        init(_ lines: [OCRLine]) {
            let body = TextLayout.median(lines.map(\.height))
            let wordy = lines.filter { $0.text.count >= 10 }
            let charWidth = TextLayout.median((wordy.isEmpty ? lines : wordy).map(\.charWidth))
            self.body = body
            self.charWidth = charWidth
            // Cluster heading sizes; each step down is the next level.
            var sizes: [CGFloat] = []
            for size in lines.compactMap({ Self.headingSize($0, body: body, charWidth: charWidth) })
                .sorted(by: >) where sizes.last.map({ size < $0 * 0.88 }) ?? true {
                sizes.append(size)
            }
            headingSizes = sizes
        }

        /// A heading is both taller and wider per character than the body
        /// text. Vision sometimes gives one body line a taller box, so
        /// height alone isn't enough.
        static func headingSize(_ line: OCRLine, body: CGFloat, charWidth: CGFloat) -> CGFloat? {
            guard line.text.count <= 120, body > 0, charWidth > 0,
                  line.height / body >= 1.25, line.charWidth / charWidth >= 1.25
            else { return nil }
            return line.charWidth
        }

        func headingLevel(_ line: OCRLine) -> Int? {
            guard let size = Self.headingSize(line, body: body, charWidth: charWidth) else { return nil }
            let index = headingSizes.firstIndex { size >= $0 * 0.88 } ?? headingSizes.count - 1
            return min(index + 1, 6)
        }
    }

    fileprivate static func median(_ values: [CGFloat]) -> CGFloat {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    private static func layout(_ lines: [OCRLine]) -> [Block] {
        guard !lines.isEmpty else { return [] }
        let metrics = Metrics(lines)
        var out: [Block] = []
        for group in columns(lines, metrics: metrics, depth: 0) {
            var next = blocks(of: group, metrics: metrics)
            // A sentence that runs on from the foot of one column to the
            // top of the next is one paragraph.
            if case .paragraph(let end)? = out.last, case .paragraph(let start)? = next.first,
               let last = end.last, !".!?:;\"”)".contains(last),
               let first = start.first, first.isLowercase {
                out[out.count - 1] = .paragraph(end + " " + start)
                next.removeFirst()
            }
            out += next
        }
        return out
    }

    /// Splits text set in columns into groups read one after the other:
    /// lines that cross the gutter (a title) stay in place, and between
    /// them the left column is read before the right. Columns whose lines
    /// sit side by side on shared baselines (a table, a form) are left
    /// together for the row and table logic.
    private static func columns(_ lines: [OCRLine], metrics: Metrics, depth: Int) -> [[OCRLine]] {
        guard depth < 3, lines.count >= 4,
              let left = lines.map(\.x).min(), let right = lines.map(\.right).max(), right > left
        else { return [lines] }
        let bins = 120
        let binWidth = (right - left) / CGFloat(bins)
        var coverage = [Int](repeating: 0, count: bins)
        for line in lines {
            let a = max(0, Int((line.x - left) / binWidth))
            let b = min(bins - 1, Int((line.right - left) / binWidth))
            if a <= b { for i in a...b { coverage[i] += 1 } }
        }
        // The least covered run of bins in the middle 70%.
        let range = Int(Double(bins) * 0.15)..<Int(Double(bins) * 0.85)
        guard let low = range.map({ coverage[$0] }).min(),
              low <= max(1, lines.count / 4)
        else { return [lines] }
        var best: (start: Int, end: Int)?
        var i = range.lowerBound
        while i < range.upperBound {
            guard coverage[i] == low else { i += 1; continue }
            var j = i
            while j + 1 < range.upperBound, coverage[j + 1] == low { j += 1 }
            if best.map({ j - i > $0.end - $0.start }) ?? true { best = (i, j) }
            i = j + 1
        }
        guard let gutter = best, CGFloat(gutter.end - gutter.start + 1) * binWidth >= metrics.body
        else { return [lines] }
        let gutterLeft = left + CGFloat(gutter.start) * binWidth
        let gutterRight = left + CGFloat(gutter.end + 1) * binWidth

        // Groups in reading order; consecutive groups that weren't split
        // are merged back, so a paragraph next to a column stays whole.
        var groups: [[OCRLine]] = []
        var split = false
        var plain: [OCRLine] = []
        var band: [OCRLine] = []
        func endBand() {
            defer { band = [] }
            let leftSide = band.filter { $0.right <= gutterRight }
            let rightSide = band.filter { $0.right > gutterRight }
            guard leftSide.count >= 2, rightSide.count >= 2, !sideBySide(leftSide, rightSide) else {
                plain += band
                return
            }
            if !plain.isEmpty { groups.append(plain); plain = [] }
            groups += columns(leftSide, metrics: metrics, depth: depth + 1)
            groups += columns(rightSide, metrics: metrics, depth: depth + 1)
            split = true
        }
        for line in lines.sorted(by: { $0.top < $1.top }) {
            if line.x < gutterLeft && line.right > gutterRight {
                endBand()
                plain.append(line)
            } else {
                band.append(line)
            }
        }
        endBand()
        if !plain.isEmpty { groups.append(plain) }
        return split ? groups : [lines]
    }

    /// True when most lines on the left have a partner on the right that
    /// shares their baseline, as in a table or a form.
    private static func sideBySide(_ left: [OCRLine], _ right: [OCRLine]) -> Bool {
        let paired = left.filter { a in
            right.contains { b in
                min(a.bottom, b.bottom) - max(a.top, b.top) > min(a.height, b.height) * 0.5
            }
        }
        return paired.count * 2 >= left.count
    }

    private static func blocks(of lines: [OCRLine], metrics: Metrics) -> [Block] {
        let body = metrics.body
        let rows = makeRows(lines)
        var blocks: [Block] = []
        var flow: [OCRLine] = []
        var index = 0
        func flush() {
            blocks += Flow(lines: flow, metrics: metrics).blocks
            flow = []
        }
        while index < rows.count {
            let run = alignedRun(rows, from: index, body: body)
            if run.rows.count >= 2 {
                flush()
                let cells = run.rows.flatMap { $0.compactMap { $0 } }
                let long = median(cells.map { CGFloat($0.text.count) }) > 40
                if long {
                    // Columns of prose, not a table: read each column down.
                    for column in 0..<run.columns {
                        blocks += Flow(lines: run.rows.compactMap { $0[column] }, metrics: metrics).blocks
                    }
                } else {
                    blocks.append(.table(run.rows.map { $0.map { $0?.text ?? "" } }))
                }
                index += run.rows.count
            } else {
                flow.append(join(rows[index], body: body))
                index += 1
            }
        }
        flush()
        return blocks
    }

    /// Groups lines that share a baseline into rows, left to right.
    private static func makeRows(_ lines: [OCRLine]) -> [[OCRLine]] {
        var rows: [[OCRLine]] = []
        for line in lines.sorted(by: { $0.top < $1.top }) {
            if let last = rows.indices.last {
                let top = rows[last].map(\.top).min()!
                let bottom = rows[last].map(\.bottom).max()!
                let overlap = min(bottom, line.bottom) - max(top, line.top)
                let shortest = min(bottom - top, line.height)
                if overlap > shortest * 0.5 {
                    rows[last].append(line)
                    continue
                }
            }
            rows.append([line])
        }
        return rows.map { $0.sorted { $0.x < $1.x } }
    }

    /// The cells of a row separated by wide gaps; narrow gaps join, since
    /// Vision can split one line of text into pieces.
    private static func cells(_ row: [OCRLine], body: CGFloat) -> [OCRLine] {
        var out: [OCRLine] = []
        for line in row {
            if var last = out.last, line.x - last.right < body * 1.5 {
                let right = max(last.right, line.right)
                let top = min(last.top, line.top)
                last.text += " " + line.text
                last.width = right - last.x
                last.height = max(last.bottom, line.bottom) - top
                last.top = top
                out[out.count - 1] = last
            } else {
                out.append(line)
            }
        }
        return out
    }

    private static func join(_ row: [OCRLine], body: CGFloat) -> OCRLine {
        var line = row[0]
        for next in row.dropFirst() {
            let top = min(line.top, next.top)
            line.text += " " + next.text
            line.width = max(line.right, next.right) - line.x
            line.height = max(line.bottom, next.bottom) - top
            line.top = top
        }
        return line
    }

    /// Consecutive rows of two or more cells that line up in columns.
    /// Rows may leave a column empty; each cell must fall in its own column.
    private static func alignedRun(_ rows: [[OCRLine]], from start: Int, body: CGFloat)
        -> (rows: [[OCRLine?]], columns: Int)
    {
        let first = cells(rows[start], body: body)
        guard first.count >= 2 else { return ([], 0) }
        var spans = first.map { ($0.x, $0.right) }
        var out: [[OCRLine?]] = [first.map { Optional($0) }]
        var lastBottom = first.map(\.bottom).max()!
        var index = start + 1
        while index < rows.count {
            let row = cells(rows[index], body: body)
            guard row.count >= 2, row.count <= spans.count else { break }
            guard row.map(\.top).min()! - lastBottom < body * 2.5 else { break }
            var placed: [OCRLine?] = Array(repeating: nil, count: spans.count)
            var ok = true
            for cell in row {
                let matches = spans.indices.filter { min(spans[$0].1, cell.right) - max(spans[$0].0, cell.x) > 0 }
                guard matches.count == 1, placed[matches[0]] == nil else { ok = false; break }
                placed[matches[0]] = cell
            }
            guard ok else { break }
            for (column, cell) in placed.enumerated() {
                if let cell { spans[column] = (min(spans[column].0, cell.x), max(spans[column].1, cell.right)) }
            }
            out.append(placed)
            lastBottom = row.map(\.bottom).max()!
            index += 1
        }
        return (out, spans.count)
    }
}

/// Lines read top to bottom, turned into headings, lists and paragraphs.
private struct Flow {
    var blocks: [TextLayout.Block] = []

    private static let bullet = try! NSRegularExpression(
        pattern: "^([•●○◦▪▫■□‣⁃∙·\\-–—*+✓✔→➢►▸]|\\d{1,3}[.)])\\s+")

    init(lines: [OCRLine], metrics: TextLayout.Metrics) {
        let body = metrics.body
        guard !lines.isEmpty else { return }
        var blocks: [TextLayout.Block] = []
        let leftEdge = lines.map(\.x).min()!
        let rightEdge = lines.map(\.right).max()!
        let normalGap = Self.normalGap(lines, body: body)

        var paragraph: [OCRLine] = []
        var heading: (level: Int, lines: [OCRLine])?
        var items: [TextLayout.ListItem] = []
        var itemLines: [OCRLine] = []  // first line of each item, for indents
        var previous: OCRLine?

        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            blocks.append(.paragraph(Self.joinWrapped(paragraph.map(\.text))))
            paragraph = []
        }
        func endHeading() {
            guard let current = heading else { return }
            blocks.append(.heading(level: current.level, text: current.lines.map(\.text).joined(separator: " ")))
            heading = nil
        }
        func endList() {
            guard !items.isEmpty else { return }
            let base = itemLines.map(\.x).min()!
            let step = max(body * 1.2, 8)
            var levels: [Int] = []
            for (index, line) in itemLines.enumerated() {
                let level = Int(((line.x - base) / step).rounded())
                // Nest at most one level deeper than the item above.
                let limit = (levels.last ?? -1) + 1
                levels.append(max(0, min(level, limit, 4)))
                items[index].level = levels[index]
            }
            blocks.append(.list(items))
            items = []
            itemLines = []
        }

        for line in lines {
            let gap = previous.map { line.top - $0.bottom } ?? 0
            let bigGap = previous != nil && gap > max(normalGap * 1.8, normalGap + body * 0.5)
            let level = metrics.headingLevel(line)

            if let level {
                endParagraph()
                endList()
                if let current = heading, current.level == level, !bigGap {
                    heading?.lines.append(line)
                } else {
                    endHeading()
                    heading = (level, [line])
                }
                previous = line
                continue
            }
            endHeading()

            let text = line.text as NSString
            if let match = Self.bullet.firstMatch(in: line.text, range: NSRange(location: 0, length: text.length)) {
                endParagraph()
                let marker = text.substring(with: match.range(at: 1))
                let rest = text.substring(from: match.range.upperBound)
                let number = Int(marker.dropLast())
                items.append(.init(level: 0, ordered: number != nil, number: number ?? 1, text: rest))
                itemLines.append(line)
                previous = line
                continue
            }

            // A wrapped line of the last list item: indented past its marker.
            if let last = itemLines.last, !items.isEmpty, !bigGap, line.x > last.x + body * 0.4 {
                items[items.count - 1].text = Self.joinWrapped([items[items.count - 1].text, line.text])
                previous = line
                continue
            }
            endList()

            if let prev = paragraph.last {
                let shortPrevious = prev.right < leftEdge + (rightEdge - leftEdge) * 0.7
                let shifted = abs(line.x - paragraph[0].x) > body * 0.8
                if bigGap || shortPrevious || shifted { endParagraph() }
            }
            paragraph.append(line)
            previous = line
        }
        endParagraph()
        endHeading()
        endList()
        self.blocks = blocks
    }

    /// The usual space between lines of running text.
    private static func normalGap(_ lines: [OCRLine], body: CGFloat) -> CGFloat {
        var gaps: [CGFloat] = []
        for (a, b) in zip(lines, lines.dropFirst()) {
            let gap = b.top - a.bottom
            if gap >= 0, gap < body * 3 { gaps.append(gap) }
        }
        guard !gaps.isEmpty else { return body * 0.4 }
        return gaps.sorted()[gaps.count / 3]  // lower third: within-paragraph spacing
    }

    /// Joins wrapped lines with spaces; a hyphen at a line end before a
    /// lowercase letter was a word break.
    private static func joinWrapped(_ parts: [String]) -> String {
        var out = ""
        for part in parts {
            if out.isEmpty { out = part; continue }
            if out.hasSuffix("-"), let first = part.first, first.isLowercase,
               out.dropLast().last?.isLetter == true {
                out.removeLast()
                out += part
            } else {
                out += " " + part
            }
        }
        return out
    }
}
