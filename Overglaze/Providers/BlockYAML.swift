import Foundation

/// The block-style subset of YAML that apps write for their settings and
/// credentials: indented mappings and sequences, plain and quoted scalars,
/// comments. A value written any other way (flow collections, block scalars,
/// multi-line plain scalars, anchors, aliases, tags) reads as `unsupported`,
/// so a caller treats it as missing rather than misreading it.
nonisolated enum BlockYAML: Equatable, Sendable {
    case scalar(String)
    case mapping([String: BlockYAML])
    case sequence([BlockYAML])
    case unsupported

    subscript(key: String) -> BlockYAML? {
        if case .mapping(let entries) = self { return entries[key] }
        return nil
    }

    var string: String? {
        if case .scalar(let value) = self { return value }
        return nil
    }

    var items: [BlockYAML] {
        if case .sequence(let items) = self { return items }
        return []
    }

    /// Nil when the text is not block YAML at all.
    static func parse(_ text: String) -> BlockYAML? {
        var parser = Parser(lines: Self.lines(of: text))
        guard !parser.lines.isEmpty else { return .mapping([:]) }
        let root = parser.block(at: parser.lines[0].indent)
        return parser.index == parser.lines.count ? root : nil
    }

    // MARK: - Lines

    private struct Line { var indent: Int; var text: String }

    /// Content lines with comments and document markers removed.
    private static func lines(of text: String) -> [Line] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).compactMap { raw in
            let indent = raw.prefix { $0 == " " }.count
            let text = stripComment(String(raw.dropFirst(indent))).trimmingCharacters(in: .whitespaces)
            if text.isEmpty || text == "---" || text == "..." || text.hasPrefix("%") { return nil }
            return Line(indent: indent, text: text)
        }
    }

    /// `#` starts a comment at the line start or after whitespace, outside quotes.
    private static func stripComment(_ line: String) -> String {
        var quote: Character?
        var previous: Character = " "
        for (offset, character) in line.enumerated() {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                if previous == " " || previous == ":" || previous == "-" || offset == 0 { quote = character }
            } else if character == "#", previous == " " || previous == "\t" {
                return String(line.prefix(offset))
            }
            previous = character
        }
        return line
    }

    // MARK: - Parsing

    private struct Parser {
        var lines: [Line]
        var index = 0

        mutating func block(at indent: Int) -> BlockYAML {
            let line = lines[index]
            if line.text == "-" || line.text.hasPrefix("- ") { return sequence(at: indent) }
            if BlockYAML.splitEntry(line.text) != nil { return mapping(at: indent) }
            index += 1
            return value(line.text, indent: indent)
        }

        mutating func sequence(at indent: Int) -> BlockYAML {
            var items: [BlockYAML] = []
            while index < lines.count, lines[index].indent == indent,
                  lines[index].text == "-" || lines[index].text.hasPrefix("- ") {
                let rest = lines[index].text.dropFirst().drop { $0 == " " }
                if rest.isEmpty {
                    index += 1
                    items.append(nested(deeperThan: indent) ?? .scalar(""))
                } else {
                    // `- key: value` opens a mapping indented to where `key` starts.
                    let itemIndent = indent + lines[index].text.count - rest.count
                    lines[index] = Line(indent: itemIndent, text: String(rest))
                    items.append(block(at: itemIndent))
                }
            }
            return .sequence(items)
        }

        mutating func mapping(at indent: Int) -> BlockYAML {
            var entries: [String: BlockYAML] = [:]
            while index < lines.count, lines[index].indent == indent,
                  let (key, rest) = BlockYAML.splitEntry(lines[index].text) {
                index += 1
                if rest.isEmpty {
                    // A sequence may sit at the key's own indent.
                    if index < lines.count, lines[index].indent == indent,
                       lines[index].text == "-" || lines[index].text.hasPrefix("- ") {
                        entries[key] = sequence(at: indent)
                    } else {
                        entries[key] = nested(deeperThan: indent) ?? .scalar("")
                    }
                } else {
                    entries[key] = value(rest, indent: indent)
                }
            }
            return .mapping(entries)
        }

        /// The block indented under the current line, if any.
        mutating func nested(deeperThan indent: Int) -> BlockYAML? {
            guard index < lines.count, lines[index].indent > indent else { return nil }
            return block(at: lines[index].indent)
        }

        /// An inline value. Lines indented under it continue a multi-line
        /// scalar, which this reader does not join.
        mutating func value(_ text: String, indent: Int) -> BlockYAML {
            var continued = false
            while index < lines.count, lines[index].indent > indent {
                continued = true
                index += 1
            }
            return continued ? .unsupported : BlockYAML.parseScalar(text)
        }
    }

    // MARK: - Scalars

    /// Splits `key: value` (or `key:`) at the first `:` outside quotes that
    /// ends the line or precedes a space.
    private static func splitEntry(_ text: String) -> (key: String, rest: String)? {
        let characters = Array(text)
        var end = 0
        if let open = characters.first, open == "\"" || open == "'" {
            guard let close = characters.dropFirst().firstIndex(of: open) else { return nil }
            end = close + 1
            guard end < characters.count, characters[end] == ":" else { return nil }
        } else {
            guard let colon = characters.indices.first(where: {
                characters[$0] == ":" && ($0 + 1 == characters.count || characters[$0 + 1] == " ")
            }) else { return nil }
            end = colon
        }
        guard case .scalar(let key) = parseScalar(String(characters[..<end])) else { return nil }
        let rest = String(characters[(end + 1)...]).trimmingCharacters(in: .whitespaces)
        return (key, rest)
    }

    private static func parseScalar(_ text: String) -> BlockYAML {
        guard let first = text.first else { return .scalar("") }
        switch first {
        case "\"": return doubleQuoted(text)
        case "'":
            guard text.count >= 2, text.hasSuffix("'") else { return .unsupported }
            return .scalar(String(text.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'"))
        case "{", "[", "|", ">", "&", "*", "!", "@", "`": return .unsupported
        default: return .scalar(text)
        }
    }

    private static func doubleQuoted(_ text: String) -> BlockYAML {
        var result = ""
        var characters = text.dropFirst().makeIterator()
        while let character = characters.next() {
            switch character {
            case "\"":
                return characters.next() == nil ? .scalar(result) : .unsupported
            case "\\":
                switch characters.next() {
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                case "/": result.append("/")
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "u":
                    let hex = String((0..<4).compactMap { _ in characters.next() })
                    guard hex.count == 4, let code = UInt32(hex, radix: 16), let unicode = Unicode.Scalar(code) else {
                        return .unsupported
                    }
                    result.unicodeScalars.append(unicode)
                default: return .unsupported
                }
            default: result.append(character)
            }
        }
        return .unsupported
    }
}
