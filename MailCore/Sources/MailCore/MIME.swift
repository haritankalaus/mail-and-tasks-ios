import Foundation

public enum MIME {
    public struct Headers: Sendable {
        private var fields: [(String, String)] = []

        public init(_ data: Data) {
            let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
            var name = "", value = ""
            func push(_ f: inout [(String, String)]) {
                if !name.isEmpty { f.append((name.lowercased(), value.trimmingCharacters(in: .whitespacesAndNewlines))) }
            }
            for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
                if let c = line.first, c == " " || c == "\t" { value += " " + line.trimmingCharacters(in: .whitespaces); continue }
                push(&fields); name = ""; value = ""
                guard let colon = line.firstIndex(of: ":") else { continue }
                name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
                value = String(line[line.index(after: colon)...])
            }
            push(&fields)
        }

        public subscript(_ name: String) -> String? { fields.first { $0.0 == name.lowercased() }?.1 }
    }

    public static func decode(_ data: Data, charset: String?) -> String {
        let name = (charset ?? "utf-8").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
        switch name {
        case "", "utf-8", "utf8", "us-ascii", "ascii": break
        case "iso-8859-1", "latin1", "windows-1252", "cp1252":
            if let s = String(data: data, encoding: .windowsCP1252) { return s }
        default:
            #if canImport(Darwin)
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId,
               let s = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return s }
            #endif
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    public static func quotedPrintable(_ data: Data, underscoreIsSpace: Bool = false) -> Data {
        let b = [UInt8](data)
        var out = Data(), i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: return c - 48; case 65...70: return c - 55; case 97...102: return c - 87; default: return nil }
        }
        while i < b.count {
            if b[i] == 61 {
                if i + 2 < b.count + 0, let h = hex(b[i + 1]), let l = hex(b[i + 2]) { out.append(h << 4 | l); i += 3; continue }
                if i + 1 < b.count, b[i + 1] == 10 { i += 2; continue }
                if i + 2 < b.count, b[i + 1] == 13, b[i + 2] == 10 { i += 3; continue }
            }
            out.append(underscoreIsSpace && b[i] == 95 ? 32 : b[i])
            i += 1
        }
        return out
    }

    /// Decodes RFC 2047 words such as `=?UTF-8?B?…?=` in a header.
    public static func decodeHeader(_ s: String) -> String {
        guard s.contains("=?"),
              let re = try? NSRegularExpression(pattern: #"=\?([^?\s]+)\?([bBqQ])\?([^?]*)\?="#) else { return s }
        let ns = s as NSString
        var out = "", last = 0, pending = Data(), pendingCharset: String?
        func flush() { if let c = pendingCharset { out += decode(pending, charset: c) }; pending = Data(); pendingCharset = nil }
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let gap = ns.substring(with: NSRange(location: last, length: m.range.location - last))
            // Blank space between two encoded words is not part of the text.
            if pendingCharset == nil || !gap.trimmingCharacters(in: .whitespaces).isEmpty { flush(); out += gap }
            let charset = String(ns.substring(with: m.range(at: 1)).split(separator: "*").first ?? "utf-8").lowercased()
            let body = ns.substring(with: m.range(at: 3))
            let bytes = ns.substring(with: m.range(at: 2)).lowercased() == "b"
                ? Data(base64Encoded: body, options: .ignoreUnknownCharacters) ?? Data()
                : quotedPrintable(Data(body.utf8), underscoreIsSpace: true)
            if pendingCharset != charset { flush(); pendingCharset = charset }
            pending.append(bytes)
            last = m.range.location + m.range.length
        }
        flush()
        return out + ns.substring(from: last)
    }

    public static func address(_ header: String) -> (name: String, address: String) {
        guard let open = header.lastIndex(of: "<"), let close = header[open...].firstIndex(of: ">") else {
            return ("", decodeHeader(header).trimmingCharacters(in: .whitespaces).lowercased())
        }
        let name = decodeHeader(String(header[..<open])).trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
        return (name, String(header[header.index(after: open)..<close]).trimmingCharacters(in: .whitespaces).lowercased())
    }

    static func parameter(_ name: String, in header: String) -> String? {
        for part in header.split(separator: ";").dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0].lowercased() == name { return kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return nil
    }

    /// The readable text of a raw email: its plain part, or its HTML part with the tags removed.
    public static func text(of raw: Data) -> String {
        let found = parts(raw, depth: 0)
        if let plain = found.first(where: { !$0.html && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return tidy(plain.text)
        }
        return found.first(where: { $0.html }).map { stripHTML($0.text) } ?? ""
    }

    private static func split(_ raw: Data) -> (Headers, Data) {
        for sep in ["\r\n\r\n", "\n\n"] {
            if let r = raw.range(of: Data(sep.utf8)) {
                return (Headers(raw.subdata(in: raw.startIndex..<r.lowerBound)), raw.subdata(in: r.upperBound..<raw.endIndex))
            }
        }
        return (Headers(raw), Data())
    }

    private static func parts(_ raw: Data, depth: Int) -> [(html: Bool, text: String)] {
        guard depth < 12 else { return [] }
        let (h, body) = split(raw)
        let type = h["content-type"] ?? "text/plain"
        let kind = type.lowercased()
        if kind.hasPrefix("multipart/") {
            guard let boundary = parameter("boundary", in: type), !boundary.isEmpty else { return [] }
            let mark = Data(("--" + boundary).utf8)
            var out: [(html: Bool, text: String)] = []
            var start = body.range(of: mark)?.upperBound
            while let s = start, s < body.endIndex {
                let next = body.range(of: mark, in: s..<body.endIndex)
                if body[s] == UInt8(ascii: "-") { break }
                // Skip the line break that ends the boundary line.
                var from = s
                while from < body.endIndex, body[from] != 10 { from += 1 }
                let end = next?.lowerBound ?? body.endIndex
                if from + 1 <= end { out += parts(body.subdata(in: (from + 1 <= end ? from + 1 : end)..<end), depth: depth + 1) }
                start = next?.upperBound
            }
            return out
        }
        if kind.hasPrefix("message/rfc822") { return parts(body, depth: depth + 1) }
        guard kind.hasPrefix("text/"), !(h["content-disposition"] ?? "").lowercased().hasPrefix("attachment") else { return [] }
        let bytes: Data
        switch (h["content-transfer-encoding"] ?? "").lowercased() {
        case "base64":
            var clean = body.filter { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 43 || $0 == 47 }
            // A download that was cut short can end inside a group of four.
            if clean.count % 4 == 1 { clean.removeLast() }
            while clean.count % 4 != 0 { clean.append(61) }
            bytes = Data(base64Encoded: clean) ?? Data()
        case "quoted-printable": bytes = quotedPrintable(body)
        default: bytes = body
        }
        return [(kind.hasPrefix("text/html"), decode(bytes, charset: parameter("charset", in: type)))]
    }

    public static func stripHTML(_ html: String) -> String {
        var s = html
        func sub(_ p: String, _ r: String) { s = s.replacingOccurrences(of: p, with: r, options: [.regularExpression, .caseInsensitive]) }
        sub(#"<!--[\s\S]*?-->"#, "")
        sub(#"<(script|style|head|title)\b[\s\S]*?</\1\s*>"#, "")
        sub(#"\s+"#, " ")
        sub(#"<(br|/p|/div|/tr|/li|/h[1-6]|/table)\b[^>]*>"#, "\n")
        sub(#"</t[dh]\s*>"#, " ")
        sub(#"<[^>]*>"#, "")
        return tidy(entities(s))
    }

    static func entities(_ s: String) -> String {
        guard s.contains("&"), let re = try? NSRegularExpression(pattern: "&(#x?[0-9a-fA-F]{1,6}|[a-zA-Z]{2,8});") else { return s }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "euro": "€", "pound": "£", "yen": "¥",
                     "cent": "¢", "copy": "©", "reg": "®", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "ndash": "–", "mdash": "—",
                     "hellip": "…", "bull": "•", "middot": "·", "zwnj": "", "zwj": "", "shy": ""]
        let ns = s as NSString
        var out = "", last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let e = ns.substring(with: m.range(at: 1))
            if e.hasPrefix("#") {
                let hex = e.lowercased().hasPrefix("#x")
                if let v = UInt32(e.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) }
            } else { out += named[e.lowercased()] ?? ns.substring(with: m.range) }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func tidy(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "[\u{00AD}\u{034F}\u{200B}-\u{200F}\u{2800}\u{FEFF}]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "[ \t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ?\n ?", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
