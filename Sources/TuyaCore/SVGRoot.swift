import Foundation
import CoreGraphics

/// Reads only the document root's lexical attributes, leaving all interior XML
/// bytes (including text, CDATA, CSS, scripts and nested SVG) unchanged.
struct SVGRoot {
    let source: String
    let nameEnd: String.Index
    let values: [String: Range<String.Index>]
    let headerComments: [Range<String.Index>]

    init?(_ source: String) {
        self.source = source
        var i = source.startIndex
        let end = source.endIndex
        var comments: [Range<String.Index>] = []
        func starts(_ token: String) -> Bool { source[i...].hasPrefix(token) }
        func whitespace() {
            while i < end && (source[i].isWhitespace || source[i] == "\u{FEFF}") {
                i = source.index(after: i)
            }
        }
        func skip(until token: String) -> Bool {
            guard let range = source.range(of: token, range: i..<end) else { return false }
            i = range.upperBound
            return true
        }
        // Do not mistake markup in XML comments, processing instructions or
        // declarations for the root. Never resolve an external entity.
        while true {
            whitespace()
            if i == end { return nil }
            if starts("<?") {
                guard skip(until: "?>") else { return nil }
            } else if starts("<!--") {
                let start = i
                guard skip(until: "-->") else { return nil }
                comments.append(start..<i)
            } else if starts("<!DOCTYPE") {
                var quote: Character?
                var brackets = 0
                var complete = false
                while i < end {
                    let c = source[i]
                    i = source.index(after: i)
                    if let q = quote { if c == q { quote = nil }; continue }
                    if c == "\"" || c == "'" { quote = c }
                    else if c == "[" { brackets += 1 }
                    else if c == "]" { brackets = max(0, brackets - 1) }
                    else if c == ">" && brackets == 0 { complete = true; break }
                }
                guard complete else { return nil }
            } else { break }
        }
        guard i < end, source[i] == "<" else { return nil }
        i = source.index(after: i)
        let nameStart = i
        while i < end && !source[i].isWhitespace && source[i] != "/" && source[i] != ">" {
            i = source.index(after: i)
        }
        let rootName = String(source[nameStart..<i])
        guard rootName == "svg" || rootName.split(separator: ":").last == "svg" else { return nil }
        let rootNameEnd = i
        var attributes: [String: Range<String.Index>] = [:]
        while i < end {
            whitespace()
            guard i < end else { return nil }
            if source[i] == ">" || (source[i] == "/" && source[i...].hasPrefix("/>")) {
                self.nameEnd = rootNameEnd
                self.values = attributes
                self.headerComments = comments
                return
            }
            let attrStart = i
            while i < end && !source[i].isWhitespace && source[i] != "=" && source[i] != ">" {
                i = source.index(after: i)
            }
            let attrName = String(source[attrStart..<i])
            guard !attrName.isEmpty else { return nil }
            whitespace()
            guard i < end && source[i] == "=" else { return nil }
            i = source.index(after: i)
            whitespace()
            guard i < end else { return nil }
            let quote = source[i]
            guard quote == "\"" || quote == "'" else { return nil }
            i = source.index(after: i)
            let start = i
            while i < end && source[i] != quote { i = source.index(after: i) }
            guard i < end, attributes[attrName] == nil else { return nil }
            attributes[attrName] = start..<i
            i = source.index(after: i)
        }
        return nil
    }

    private func value(_ name: String) -> String? {
        values[name].map { String(source[$0]) }
    }

    private func pixels(_ name: String) -> CGFloat? {
        guard var raw = value(name)?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if raw.hasSuffix("px") { raw.removeLast(2) }
        guard let number = Double(raw), number.isFinite, number > 0, number <= Double(Int32.max) else { return nil }
        return CGFloat(number)
    }

    var viewBoxSize: CGSize? {
        guard let raw = value("viewBox") else { return nil }
        let parts = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," })
        let numbers = parts.compactMap { Double($0) }
        guard parts.count == 4, numbers.count == 4, numbers.allSatisfy(\.isFinite),
              numbers[2] > 0, numbers[3] > 0,
              numbers[2] <= Double(Int32.max), numbers[3] <= Double(Int32.max) else { return nil }
        return CGSize(width: numbers[2], height: numbers[3])
    }

    var canvasSize: CGSize? {
        let w = pixels("width"), h = pixels("height")
        if let w, let h { return CGSize(width: w, height: h) }
        guard let box = viewBoxSize else { return nil }
        if let w {
            let h = w * box.height / box.width
            return h.isFinite && h > 0 && h <= CGFloat(Int32.max) ? CGSize(width: w, height: h) : nil
        }
        if let h {
            let w = h * box.width / box.height
            return w.isFinite && w > 0 && w <= CGFloat(Int32.max) ? CGSize(width: w, height: h) : nil
        }
        return box
    }

    func optimized(resizingTo target: CGSize?) -> String {
        // Trim only outer whitespace and comments before the document element.
        // A CDATA block or whitespace between <tspan> nodes is content.
        var changes: [(Range<String.Index>, String)] = headerComments.map { ($0, "") }
        var missing: [String] = []
        if let target, let original = canvasSize {
            let w = max(1, Int(target.width.rounded())), h = max(1, Int(target.height.rounded()))
            var updates = [("width", String(w)), ("height", String(h))]
            // Without a viewBox, simply changing width/height clips the SVG.
            if values["viewBox"] == nil {
                updates.append(("viewBox", "0 0 \(original.width) \(original.height)"))
            }
            for (key, newValue) in updates {
                if let range = values[key] { changes.append((range, newValue)) }
                else { missing.append(" \(key)=\"\(newValue)\"") }
            }
        }
        if !missing.isEmpty { changes.append((nameEnd..<nameEnd, missing.joined())) }
        var output = source
        for (range, replacement) in changes.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
            output.replaceSubrange(range, with: replacement)
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
