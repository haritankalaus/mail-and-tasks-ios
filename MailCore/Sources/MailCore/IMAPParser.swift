import Foundation

public indirect enum IMAPValue: Equatable, Sendable {
    case atom(String)
    case string(Data)
    case list([IMAPValue])
    case none

    public var text: String? {
        switch self {
        case .atom(let s): return s
        case .string(let d): return String(decoding: d, as: UTF8.self)
        default: return nil
        }
    }
    public var items: [IMAPValue]? { if case .list(let l) = self { return l }; return nil }
    public var data: Data? {
        switch self {
        case .string(let d): return d
        case .atom(let s): return Data(s.utf8)
        default: return nil
        }
    }
}

/// One complete server response, with any literals already read in.
public struct IMAPResponse: Sendable {
    public let tag: String
    /// OK, NO, BAD, BYE, SEARCH, LIST… or the word after the number ("FETCH", "EXISTS").
    public let kind: String
    public let number: UInt32?
    /// Human-readable remainder, for status responses.
    public let text: String
    public let values: [IMAPValue]

    static let statusKinds: Set<String> = ["OK", "NO", "BAD", "BYE", "PREAUTH"]

    public init?(raw: Data) {
        var p = IMAPTokenizer(raw)
        guard let tag = p.word() else { return nil }
        self.tag = tag
        if tag == "+" {
            kind = "+"; number = nil; text = p.rest(); values = []
            return
        }
        guard var word = p.word() else { return nil }
        var n: UInt32?
        if let v = UInt32(word), let next = p.word() { n = v; word = next }
        number = n
        kind = word.uppercased()
        if IMAPResponse.statusKinds.contains(kind) {
            text = p.rest(); values = []
        } else {
            text = ""; values = p.values()
        }
    }

    /// Reads a bracketed response code such as `[UIDVALIDITY 7]`, returning what follows the name.
    public func code(_ name: String) -> String? {
        guard let open = text.range(of: "[" + name + " ", options: .caseInsensitive),
              let close = text.range(of: "]", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }
}

struct IMAPTokenizer {
    private let bytes: [UInt8]
    private var i = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    private mutating func skipSpaces() {
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0D || bytes[i] == 0x0A { i += 1 }
    }

    mutating func word() -> String? {
        skipSpaces()
        let start = i
        while i < bytes.count, bytes[i] != 0x20, bytes[i] != 0x0D, bytes[i] != 0x0A { i += 1 }
        return i > start ? String(decoding: bytes[start..<i], as: UTF8.self) : nil
    }

    mutating func rest() -> String {
        defer { i = bytes.count }
        return String(decoding: bytes[min(i, bytes.count)...], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reads values until the end, or until the parenthesis that closes the current list.
    mutating func values(depth: Int = 0) -> [IMAPValue] {
        var out: [IMAPValue] = []
        while true {
            skipSpaces()
            guard i < bytes.count else { return out }
            switch bytes[i] {
            case UInt8(ascii: ")"):
                i += 1
                if depth > 0 { return out }
            case UInt8(ascii: "("):
                i += 1
                // A hostile server must not be able to exhaust the stack.
                guard depth < 60 else { i = bytes.count; return out }
                out.append(.list(values(depth: depth + 1)))
            case UInt8(ascii: "\""):
                out.append(.string(quoted()))
            case UInt8(ascii: "{"):
                out.append(literal())
            default:
                let a = atom()
                out.append(a.uppercased() == "NIL" ? .none : .atom(a))
            }
        }
    }

    private mutating func quoted() -> Data {
        i += 1
        var d = Data()
        while i < bytes.count, bytes[i] != UInt8(ascii: "\"") {
            if bytes[i] == UInt8(ascii: "\\"), i + 1 < bytes.count { i += 1 }
            d.append(bytes[i])
            i += 1
        }
        i += 1
        return d
    }

    private mutating func literal() -> IMAPValue {
        var j = i + 1, n = 0
        while j < bytes.count, bytes[j] >= 0x30, bytes[j] <= 0x39, n < 1 << 30 { n = n * 10 + Int(bytes[j] - 0x30); j += 1 }
        guard j + 2 < bytes.count + 1, j < bytes.count, bytes[j] == UInt8(ascii: "}") else { return .atom(atom()) }
        let start = min(j + 3, bytes.count), end = min(start + n, bytes.count)
        i = end
        return .string(Data(bytes[start..<end]))
    }

    /// Atoms may hold a bracketed section with spaces: `BODY[HEADER.FIELDS (FROM)]`.
    private mutating func atom() -> String {
        let start = i
        var bracket = false
        while i < bytes.count {
            let b = bytes[i]
            if b == UInt8(ascii: "[") { bracket = true } else if b == UInt8(ascii: "]") { bracket = false }
            if b == 0x0D || b == 0x0A { break }
            if !bracket, b == 0x20 || b == UInt8(ascii: ")") || (b == UInt8(ascii: "(") && i > start) { break }
            i += 1
        }
        if i == start { i += 1 }
        return String(decoding: bytes[start..<min(i, bytes.count)], as: UTF8.self)
    }
}

public enum UIDSet {
    /// `[1,2,3,7]` becomes `1:3,7`.
    public static func format(_ uids: [UInt32]) -> String {
        var parts: [String] = []
        let s = Array(Set(uids)).sorted()
        var i = 0
        while i < s.count {
            var j = i
            while j + 1 < s.count, s[j + 1] == s[j] + 1 { j += 1 }
            parts.append(i == j ? "\(s[i])" : "\(s[i]):\(s[j])")
            i = j + 1
        }
        return parts.joined(separator: ",")
    }

    public static func parse(_ text: String) -> [UInt32] {
        var out: [UInt32] = []
        for part in text.split(separator: ",") {
            let ends = part.split(separator: ":").compactMap { UInt32($0) }
            if ends.count == 1 { out.append(ends[0]) }
            if ends.count == 2 {
                let lo = min(ends[0], ends[1]), hi = max(ends[0], ends[1])
                guard hi - lo < 200_000 else { return [] }
                out.append(contentsOf: lo...hi)
            }
        }
        return out
    }
}
