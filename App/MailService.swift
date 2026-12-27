import Foundation
import MailCore

/// Every job opens its own connection and closes it again.
enum MailService {
    static let log = ActivityLog(file: URL.applicationSupportDirectory.appending(path: "activity.log"))

    static func with<T>(_ account: MailAccount, secret: String? = nil, _ job: (IMAPClient) async throws -> T) async throws -> T {
        guard let secret = secret ?? Keychain.password(for: account.id) else {
            throw MailError.signIn("The sign-in is missing. Remove the account and add it again.")
        }
        // For Outlook the stored secret is a refresh token, traded for a short-lived access token.
        let credential: IMAPClient.Credential = account.provider == .outlook
            ? .token(try await Microsoft.shared.accessToken(account.id, refresh: secret)) : .password(secret)
        let tag = "\(account.provider.rawValue) \(account.id.uuidString.prefix(4))"
        let client = IMAPClient(transport: TLSTransport(host: account.host, port: account.port)) { log.add("\(tag)  \($0)") }
        do {
            try await client.connect(username: account.username, credential: credential)
            let result = try await job(client)
            await client.logout()
            return result
        } catch {
            log.add("\(tag)  Stopped: \(error.localizedDescription)")
            client.close()
            throw error
        }
    }

    /// The app lists this much mail. The cap is for a mailbox so large that the phone would struggle.
    static let days = 365, most = 30_000

    /// Reads the last year of the inbox. `begin` gets what the server has and answers with what is already on the phone.
    /// The rest arrives through `batch`, newest first, so a long first download can be used, and stopped, at any time.
    static func inbox(_ account: MailAccount,
                      begin: @MainActor (_ validity: UInt32, _ inbox: Set<UInt32>, _ unread: Set<UInt32>) -> Set<UInt32>,
                      batch: @MainActor (_ mail: [MailMessage], _ left: Int) async throws -> Void) async throws {
        try await with(account) { (c: IMAPClient) async throws -> Void in
            let validity = try await c.select("INBOX", readOnly: true)
            let since = "SINCE " + IMAPClient.searchDate(Date().addingTimeInterval(-Double(days) * 86400))
            let uids = Array(try await c.search([.text(since)]).sorted().suffix(most))
            let unseen = Set(try await c.search([.text("UNSEEN " + since)]))
            let known = await begin(validity, Set(uids), unseen)
            let fresh = Array(uids.filter { !known.contains($0) }.reversed())
            guard !fresh.isEmpty else { return }
            let gmail = try await gmailCategories(c)
            var left = fresh.count
            for group in fresh.chunked(500) {
                let mail = try await messages(group, gmail: gmail, account: account, client: c, validity: validity)
                left -= group.count
                try await batch(mail, left)
            }
        }
    }

    private static func gmailCategories(_ c: IMAPClient) async throws -> [UInt32: MailCategory] {
        guard c.isGmail else { return [:] }
        var category: [UInt32: MailCategory] = [:]
        for (q, k) in [("updates", MailCategory.updates), ("forums", .social), ("social", .social), ("promotions", .promotions)] {
            for u in try await c.gmailSearch("in:inbox category:\(q) newer_than:\(days + 1)d") { category[u] = k }
        }
        return category
    }

    private static func messages(_ uids: [UInt32], gmail category: [UInt32: MailCategory], account: MailAccount, client c: IMAPClient,
                                 validity: UInt32) async throws -> [MailMessage] {
        guard !uids.isEmpty else { return [] }
        return try await c.envelopes(uids).map { e in
            let from = MIME.address(e.headers["from"] ?? ""), subject = MIME.decodeHeader(e.headers["subject"] ?? "")
            let bulk = isBulk(e.headers)
            var k = category[e.uid] ?? Classifier.category(subject: subject, address: from.address, bulk: bulk)
            // Gmail has no "bills" category, and files most of them under updates.
            if k != .promotions, Classifier.category(subject: subject, address: from.address, bulk: bulk) == .bills { k = .bills }
            return MailMessage(accountID: account.id, uid: e.uid, uidValidity: validity, messageID: e.headers["message-id"] ?? "",
                               fromName: from.name, fromAddress: from.address, subject: subject.isEmpty ? "(no subject)" : subject,
                               date: e.received ?? Date(), unread: !e.flags.contains { $0.lowercased() == "\\seen" }, category: k)
        }
    }

    private static func isBulk(_ h: MIME.Headers) -> Bool {
        h["list-unsubscribe"] != nil || h["list-id"] != nil || h["precedence"]?.lowercased() == "bulk"
    }

    static func search(_ account: MailAccount, _ text: String) async throws -> [MailMessage] {
        try await with(account) { c in
            let validity = try await c.select("INBOX", readOnly: true)
            let uids = c.isGmail ? try await c.gmailSearch("in:inbox " + text)
                : try await c.search([.text(text.utf8.allSatisfy { $0 < 128 } ? "TEXT " : "CHARSET UTF-8 TEXT "), .literal(Data(text.utf8))])
            return try await messages(Array(uids.sorted().suffix(100)), gmail: try await gmailCategories(c), account: account, client: c, validity: validity)
        }
    }

    static func body(_ m: MailMessage, _ account: MailAccount) async throws -> String {
        try await with(account) { c in
            try await check(c, m.uidValidity, readOnly: true)
            return MIME.text(of: try await c.raw(m.uid))
        }
    }

    static func bodies(_ list: [MailMessage], _ account: MailAccount) async throws -> [String: String] {
        try await with(account) { c in
            _ = try await c.select("INBOX", readOnly: true)
            var out: [String: String] = [:]
            for m in list where m.uidValidity == c.uidValidity { if let raw = try? await c.raw(m.uid, limit: 200_000) { out[m.id] = MIME.text(of: raw) } }
            return out
        }
    }

    static func setSeen(_ uids: [UInt32], validity: UInt32, _ seen: Bool, _ account: MailAccount) async throws {
        try await with(account) { c in try await check(c, validity); try await c.setSeen(uids, seen) }
    }

    /// A server can renumber a folder. The old numbers would then point at other mail.
    private static func check(_ c: IMAPClient, _ validity: UInt32, readOnly: Bool = false) async throws {
        guard try await c.select("INBOX", readOnly: readOnly) == validity else { throw MailError.server("The inbox changed. Refresh and try again.") }
    }

    enum Destination { case trash, archive }

    /// Moves mail, on a new connection if one is lost. Throws only if nothing was tried: otherwise the result says what is left.
    static func move(_ uids: [UInt32], validity: UInt32, to: Destination, _ account: MailAccount,
                     progress: (@Sendable (Int) -> Void)? = nil) async throws -> IMAPClient.Move {
        var left = uids, new: [UInt32] = [], last: IMAPClient.Move?
        for attempt in 0..<3 {
            let todo = left
            do {
                let m = try await with(account) { c in
                    try await check(c, validity)
                    var folder = try await c.folder(to == .trash ? "\\Trash" : "\\Archive")
                    if to == .archive, folder == nil || c.isGmail { folder = try await c.folder("\\All") ?? folder }
                    guard let folder else {
                        throw to == .trash ? MailError.noTrash : MailError.server("This account has no archive folder.")
                    }
                    var now = todo
                    if attempt > 0 {
                        // The last group may have moved just before the connection ended.
                        let here = Set(try await c.search([.text("UID 1:*")]))
                        now = todo.filter { here.contains($0) }
                    }
                    let before = uids.count - now.count
                    return try await c.move(now, from: "INBOX", to: folder) { progress?(before + $0) }
                }
                left = m.left; new += m.newUIDs; last = m
                if left.isEmpty || !m.lostConnection || Task.isCancelled { break }
            } catch {
                guard let l = last else { throw error }
                last = .init(from: l.from, to: l.to, newUIDs: [], count: 0, problem: error.localizedDescription)
                if Task.isCancelled { break }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        return .init(from: "INBOX", to: last?.to ?? "", newUIDs: new, count: uids.count - left.count, left: left,
                     problem: left.isEmpty ? nil : last?.problem)
    }

    static func undo(_ move: IMAPClient.Move, _ account: MailAccount) async throws {
        guard !move.newUIDs.isEmpty else { throw MailError.server("Undo isn't available here. The mail is in \(move.to).") }
        let back = try await with(account) { c in
            _ = try await c.select(move.to)
            return try await c.move(move.newUIDs, from: move.to, to: "INBOX")
        }
        if !back.left.isEmpty { throw MailError.server("\(back.left.count) emails are still in \(move.to). \(back.problem ?? "")") }
    }

    // MARK: Clean up

    struct Sender: Identifiable, Sendable {
        let address: String, name: String
        let uids: [UInt32]
        var id: String { address }
    }
    struct Scan: Sendable { let senders: [Sender]; let validity: UInt32; let kept: Int }

    /// Finds bulk mail without changing anything. Starred, important and bill-like mail is left out.
    static func scan(_ account: MailAccount, months: Int, unreadOnly: Bool, social: Bool, progress: @escaping @Sendable (Int) -> Void) async throws -> Scan {
        try await with(account) { c in
            let validity = try await c.select("INBOX", readOnly: true)
            let uids: [UInt32]
            if c.isGmail {
                let what = social ? "{category:promotions category:social}" : "category:promotions"
                uids = try await c.gmailSearch("in:inbox \(what) newer_than:\(months)m -is:starred -is:important" + (unreadOnly ? " is:unread" : ""))
            } else {
                let since = IMAPClient.searchDate(Calendar.current.date(byAdding: .month, value: -months, to: Date()) ?? Date())
                uids = try await c.search([.text("UNFLAGGED SINCE \(since)" + (unreadOnly ? " UNSEEN" : ""))])
            }
            var groups: [String: (String, [UInt32])] = [:], kept = 0
            for e in try await c.envelopes(uids, fields: "FROM SUBJECT LIST-UNSUBSCRIBE LIST-ID PRECEDENCE", progress: progress) {
                // Other providers can't search for bulk mail reliably, so it is picked out here by its headers.
                if !c.isGmail, !isBulk(e.headers) { continue }
                let from = MIME.address(e.headers["from"] ?? ""), subject = MIME.decodeHeader(e.headers["subject"] ?? "")
                let k = Classifier.category(subject: subject, address: from.address, bulk: true)
                if k == .bills || (!c.isGmail && (k == .updates || (k == .social && !social))) { kept += 1; continue }
                groups[from.address, default: (from.name, [])].1.append(e.uid)
            }
            return Scan(senders: groups.map { Sender(address: $0.key, name: $0.value.0.isEmpty ? $0.key : $0.value.0, uids: $0.value.1) }
                .sorted { ($1.uids.count, $0.address) < ($0.uids.count, $1.address) }, validity: validity, kept: kept)
        }
    }
}
