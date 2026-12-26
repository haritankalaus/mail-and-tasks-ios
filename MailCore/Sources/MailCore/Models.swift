import Foundation

public enum MailProvider: String, Codable, CaseIterable, Sendable {
    case gmail, outlook, icloud, yahoo, other

    public var host: String {
        switch self {
        case .gmail: return "imap.gmail.com"
        case .outlook: return "outlook.office365.com"
        case .icloud: return "imap.mail.me.com"
        case .yahoo: return "imap.mail.yahoo.com"
        case .other: return ""
        }
    }
}

public struct MailAccount: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var email: String
    public var provider: MailProvider
    public var host: String
    public var port: Int
    public var username: String

    public init(id: UUID = UUID(), name: String, email: String, provider: MailProvider,
                host: String, port: Int = 993, username: String) {
        self.id = id; self.name = name; self.email = email; self.provider = provider
        self.host = host; self.port = port; self.username = username
    }

    public var label: String { name.isEmpty ? email : name }
}

public enum MailCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case main, bills, updates, promotions, social
    public var id: String { rawValue }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public struct MailMessage: Codable, Identifiable, Hashable, Sendable {
    public var accountID: UUID
    public var uid: UInt32
    public var uidValidity: UInt32
    public var messageID: String
    public var fromName: String
    public var fromAddress: String
    public var subject: String
    public var date: Date
    public var unread: Bool
    public var category: MailCategory

    public var id: String { "\(accountID.uuidString)-\(uidValidity)-\(uid)" }
    public var sender: String { fromName.isEmpty ? fromAddress : fromName }

    public init(accountID: UUID, uid: UInt32, uidValidity: UInt32, messageID: String, fromName: String,
                fromAddress: String, subject: String, date: Date, unread: Bool, category: MailCategory) {
        self.accountID = accountID; self.uid = uid; self.uidValidity = uidValidity
        self.messageID = messageID; self.fromName = fromName; self.fromAddress = fromAddress
        self.subject = subject; self.date = date; self.unread = unread; self.category = category
    }
}

public enum TaskKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case payment, deadline, reply, other
    public var id: String { rawValue }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum TaskStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case todo, doing, done
    public var id: String { rawValue }
    public var title: String {
        switch self { case .todo: return "To do"; case .doing: return "Doing"; case .done: return "Done" }
    }
}

public struct TaskItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var kind: TaskKind
    public var stage: TaskStage
    public var due: Date?
    public var amount: Decimal?
    public var currency: String
    public var account: String
    public var note: String
    /// Message-ID of the email this came from, so the same email never makes two tasks.
    public var sourceMessageID: String?
    public var createdAt: Date
    public var doneAt: Date?

    public init(id: String = UUID().uuidString, title: String, kind: TaskKind = .other, stage: TaskStage = .todo,
                due: Date? = nil, amount: Decimal? = nil, currency: String = "USD", account: String = "",
                note: String = "", sourceMessageID: String? = nil, createdAt: Date = Date(), doneAt: Date? = nil) {
        self.id = id; self.title = title; self.kind = kind; self.stage = stage; self.due = due
        self.amount = amount; self.currency = currency; self.account = account; self.note = note
        self.sourceMessageID = sourceMessageID; self.createdAt = createdAt; self.doneAt = doneAt
    }
}
