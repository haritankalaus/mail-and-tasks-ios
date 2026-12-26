import Foundation

public enum MailError: LocalizedError, Equatable {
    case signIn(String), server(String), connection(String), timeout, noTrash, cannotMove

    public var errorDescription: String? {
        switch self {
        case .signIn(let t): return "Sign-in was refused. \(t)"
        case .server(let t): return "The mail server said: \(t)"
        case .connection(let t): return "Could not reach the mail server. \(t)"
        case .timeout: return "The mail server took too long to answer. Try again."
        case .noTrash: return "This account has no trash folder that the app can find, so nothing was moved."
        case .cannotMove: return "This mail server does not let apps move mail safely, so nothing was changed."
        }
    }
}

public protocol MailTransport: Sendable {
    func open() async throws
    func send(_ data: Data) async throws
    /// The next bytes, or nil once the server has closed the connection.
    func receive() async throws -> Data?
    func close()
}

/// A small IMAP client. One instance is one connection, used for one job at a time.
public final class IMAPClient: @unchecked Sendable {
    public enum Credential: Sendable {
        case password(String)
        /// An OAuth access token, which Microsoft requires in place of a password.
        case token(String)
    }

    public enum Part { case text(String), literal(Data) }

    /// Where moved mail came from and went, so that a move can be undone.
    public struct Move: Sendable {
        public let from: String, to: String
        public let newUIDs: [UInt32]
        /// Message count, which can be known even when the server does not report the new UIDs.
        public let count: Int
    }

    private let transport: MailTransport
    private let timeout: TimeInterval
    private var buffer = Data()
    private var tagNumber = 0
    public private(set) var capabilities: Set<String> = []
    public private(set) var uidValidity: UInt32 = 0
    private var folders: [String: String]?

    public init(transport: MailTransport, timeout: TimeInterval = 40) { self.transport = transport; self.timeout = timeout }

    public var isGmail: Bool { capabilities.contains("X-GM-EXT-1") }

    // MARK: Session

    public func connect(username: String, credential: Credential) async throws {
        try await limited { try await self.transport.open() }
        let hello = try await limited { try await self.readResponse() }
        guard hello.kind == "OK" || hello.kind == "PREAUTH" else { throw MailError.connection(hello.text) }
        if hello.kind != "PREAUTH" {
            do {
                switch credential {
                case .password(let p):
                    try await command([.text("LOGIN ")] + quoted(username) + [.text(" ")] + quoted(p))
                case .token(let t):
                    let sasl = Data("user=\(username)\u{1}auth=Bearer \(t)\u{1}\u{1}".utf8).base64EncodedString()
                    try await command([.text("AUTHENTICATE XOAUTH2 " + sasl)], answerPrompts: true)
                }
            } catch MailError.server(let text) { throw MailError.signIn(IMAPClient.readable(text)) }
        }
        for r in try await command([.text("CAPABILITY")]).untagged where r.kind == "CAPABILITY" {
            capabilities = Set(r.values.compactMap { $0.text?.uppercased() })
        }
    }

    public func logout() async {
        _ = try? await command([.text("LOGOUT")])
        transport.close()
    }

    public func close() { transport.close() }

    // MARK: Reading

    @discardableResult
    public func select(_ mailbox: String, readOnly: Bool = false) async throws -> UInt32 {
        let r = try await command([.text(readOnly ? "EXAMINE " : "SELECT ")] + quoted(mailbox))
        for u in r.untagged { if let v = u.code("UIDVALIDITY"), let n = UInt32(v) { uidValidity = n } }
        return uidValidity
    }

    public func search(_ parts: [Part]) async throws -> [UInt32] {
        try await command([.text("UID SEARCH ")] + parts).untagged
            .filter { $0.kind == "SEARCH" }.flatMap { $0.values.compactMap { $0.text.flatMap { UInt32($0) } } }
    }

    /// Searches with Gmail's own search language, such as `category:promotions is:unread`.
    public func gmailSearch(_ query: String) async throws -> [UInt32] {
        try await search([.text("CHARSET UTF-8 X-GM-RAW ")] + quoted(query))
    }

    public struct Envelope: Sendable {
        public let uid: UInt32
        public let flags: [String]
        public let received: Date?
        public let headers: MIME.Headers
    }

    public func envelopes(_ uids: [UInt32], fields: String = "FROM SUBJECT DATE MESSAGE-ID LIST-UNSUBSCRIBE LIST-ID PRECEDENCE",
                          progress: (@Sendable (Int) -> Void)? = nil) async throws -> [Envelope] {
        var out: [Envelope] = []
        for chunk in uids.chunked(250) {
            let r = try await command([.text("UID FETCH \(UIDSet.format(chunk)) (UID FLAGS INTERNALDATE BODY.PEEK[HEADER.FIELDS (\(fields))])")])
            for u in r.untagged where u.kind == "FETCH" {
                guard let a = attributes(u), let uid = a["UID"]?.text.flatMap({ UInt32($0) }) else { continue }
                let head = a.first { $0.key.hasPrefix("BODY[") }?.value.data ?? Data()
                out.append(Envelope(uid: uid, flags: a["FLAGS"]?.items?.compactMap { $0.text } ?? [],
                                    received: a["INTERNALDATE"]?.text.flatMap(IMAPClient.internalDate), headers: MIME.Headers(head)))
            }
            progress?(out.count)
        }
        return out
    }

    /// The first part of a raw message. Enough for the text without downloading attachments.
    public func raw(_ uid: UInt32, limit: Int = 600_000) async throws -> Data {
        let r = try await command([.text("UID FETCH \(uid) (UID BODY.PEEK[]<0.\(limit)>)")])
        for u in r.untagged where u.kind == "FETCH" {
            if let d = attributes(u)?.first(where: { $0.key.hasPrefix("BODY[") })?.value.data { return d }
        }
        throw MailError.server("That email is no longer in the inbox.")
    }

    private func attributes(_ r: IMAPResponse) -> [String: IMAPValue]? {
        guard let l = r.values.first?.items else { return nil }
        var out: [String: IMAPValue] = [:]
        var i = 0
        while i + 1 < l.count { if let k = l[i].text { out[k.uppercased()] = l[i + 1] }; i += 2 }
        return out
    }

    // MARK: Changing

    public func setSeen(_ uids: [UInt32], _ seen: Bool) async throws {
        for c in uids.chunked(250) { try await command([.text("UID STORE \(UIDSet.format(c)) \(seen ? "+" : "-")FLAGS.SILENT (\\Seen)")]) }
    }

    /// Finds a folder by its role (`\Trash`, `\All`, `\Archive`), since names differ by language and provider.
    public func folder(_ role: String) async throws -> String? {
        if folders == nil {
            var found: [String: String] = [:]
            let list = try await command([.text("LIST \"\" \"*\"")]).untagged.filter { $0.kind == "LIST" }
            let names = ["trash": "\\TRASH", "deleted items": "\\TRASH", "deleted messages": "\\TRASH", "inbox.trash": "\\TRASH",
                         "archive": "\\ARCHIVE", "inbox.archive": "\\ARCHIVE"]
            for r in list where r.values.count >= 3 {
                guard let name = r.values[2].text else { continue }
                for f in r.values[0].items ?? [] { if let f = f.text?.uppercased() { found[f] = name } }
            }
            for r in list where r.values.count >= 3 {
                if let name = r.values[2].text, let role = names[name.lowercased()], found[role] == nil { found[role] = name }
            }
            folders = found
        }
        return folders?[role.uppercased()]
    }

    /// Moves mail out of the selected folder. Uses only commands that touch the given messages.
    public func move(_ uids: [UInt32], from: String, to: String, progress: (@Sendable (Int) -> Void)? = nil) async throws -> Move {
        guard capabilities.contains("MOVE") || capabilities.contains("UIDPLUS") else { throw MailError.cannotMove }
        var new: [UInt32] = [], done = 0
        for c in uids.chunked(200) {
            let set = UIDSet.format(c)
            let r: Reply
            if capabilities.contains("MOVE") {
                r = try await command([.text("UID MOVE \(set) ")] + quoted(to))
            } else {
                r = try await command([.text("UID COPY \(set) ")] + quoted(to))
                try await command([.text("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")])
                try await command([.text("UID EXPUNGE \(set)")])
            }
            for reply in r.untagged + [r.status] {
                if let code = reply.code("COPYUID"), let last = code.split(separator: " ").last { new += UIDSet.parse(String(last)) }
            }
            done += c.count
            progress?(done)
        }
        return Move(from: from, to: to, newUIDs: new, count: done)
    }

    // MARK: Protocol

    struct Reply { let untagged: [IMAPResponse]; let status: IMAPResponse }

    @discardableResult
    func command(_ parts: [Part], answerPrompts: Bool = false) async throws -> Reply {
        try await limited {
            self.tagNumber += 1
            let tag = "A\(self.tagNumber)"
            var line = Data((tag + " ").utf8), untagged: [IMAPResponse] = []
            for p in parts {
                switch p {
                case .text(let s): line.append(Data(s.utf8))
                case .literal(let d):
                    line.append(Data("{\(d.count)}\r\n".utf8))
                    try await self.transport.send(line)
                    line = Data()
                    while true {
                        let r = try await self.readResponse()
                        if r.kind == "+" { break }
                        if r.tag == tag { throw MailError.server(r.text) }
                        untagged.append(r)
                    }
                    line.append(d)
                }
            }
            line.append(Data("\r\n".utf8))
            try await self.transport.send(line)
            while true {
                let r = try await self.readResponse()
                if r.tag == tag {
                    guard r.kind == "OK" else {
                        if r.text.localizedCaseInsensitiveContains("authenticated but not connected") {
                            throw MailError.server("IMAP is turned off for this mailbox. Turn it on in Outlook's settings, or ask your IT team.")
                        }
                        throw MailError.server(r.text)
                    }
                    return Reply(untagged: untagged, status: r)
                }
                if r.kind != "+" { untagged.append(r) }
                // A refused token comes back as a prompt, and the server waits for an empty line before it says no.
                else if answerPrompts { try await self.transport.send(Data("\r\n".utf8)) }
            }
        }
    }

    private func readResponse() async throws -> IMAPResponse {
        while true {
            let raw = try await readRaw()
            if let r = IMAPResponse(raw: raw) { return r }
        }
    }

    /// Reads one line and every literal it announces.
    private func readRaw() async throws -> Data {
        var scanned = 0
        while true {
            if let nl = buffer.range(of: Data([13, 10]), in: buffer.startIndex + scanned..<buffer.endIndex) {
                let line = buffer.subdata(in: buffer.startIndex + scanned..<nl.lowerBound)
                let end = nl.upperBound - buffer.startIndex
                if let n = IMAPClient.literalLength(line) {
                    guard n < 50_000_000 else { throw MailError.server("That email is too large to open.") }
                    while buffer.count < end + n { try await fill() }
                    scanned = end + n
                    continue
                }
                let raw = buffer.subdata(in: buffer.startIndex..<buffer.startIndex + end)
                buffer = buffer.subdata(in: buffer.startIndex + end..<buffer.endIndex)
                return raw
            }
            try await fill()
        }
    }

    private func fill() async throws {
        guard let d = try await transport.receive() else { throw MailError.connection("The connection closed.") }
        buffer.append(d)
    }

    static func literalLength(_ line: Data) -> Int? {
        guard line.last == UInt8(ascii: "}"), let open = line.lastIndex(of: UInt8(ascii: "{")) else { return nil }
        return Int(String(decoding: line[line.index(after: open)..<line.index(before: line.endIndex)], as: UTF8.self))
    }

    func quoted(_ s: String) -> [Part] {
        let plain = s.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 127 }
        if !plain { return [.literal(Data(s.utf8))] }
        return [.text("\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"")]
    }

    /// Runs a step with a time limit. Closing the connection is what ends a stuck read.
    private func limited<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let transport = self.transport, seconds = timeout
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: T?.self) { group in
                group.addTask { try await work() }
                group.addTask { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
                defer { group.cancelAll() }
                guard let first = try await group.next(), let value = first else { transport.close(); throw MailError.timeout }
                return value
            }
        } onCancel: { transport.close() }
    }

    static func readable(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\[[^\]]*\]\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\(Failure\)$"#, with: "", options: .regularExpression)
    }

    static func internalDate(_ s: String) -> Date? { formatter("d-MMM-yyyy HH:mm:ss Z").date(from: s.trimmingCharacters(in: .whitespaces)) }
    public static func searchDate(_ d: Date) -> String { formatter("d-MMM-yyyy").string(from: d) }

    private static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX"); d.timeZone = TimeZone(identifier: "UTC"); d.dateFormat = f
        return d
    }
}

extension Array {
    public func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
