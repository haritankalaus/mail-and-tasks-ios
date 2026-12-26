import Foundation

/// Everything the app keeps between launches, except passwords.
///
/// App updates must be able to read files written by every earlier version. So a new field here is read with
/// `decodeIfPresent`, a new field in `MailAccount`, `MailMessage` or `TaskItem` is optional, and no field is renamed.
public struct SavedData: Codable, Sendable {
    public var accounts: [MailAccount]
    public var messages: [MailMessage]
    public var tasks: [TaskItem]
    /// Emails already looked at for tasks, so a deleted task does not come back.
    public var scanned: [String]
    public var lastCheck: Date?

    public init(accounts: [MailAccount] = [], messages: [MailMessage] = [], tasks: [TaskItem] = [], scanned: [String] = [], lastCheck: Date? = nil) {
        self.accounts = accounts; self.messages = messages; self.tasks = tasks; self.scanned = scanned; self.lastCheck = lastCheck
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try c.decodeIfPresent([MailAccount].self, forKey: .accounts) ?? []
        // Mail can always be downloaded again, so a problem there must not cost the tasks.
        messages = (try? c.decodeIfPresent([MailMessage].self, forKey: .messages)) ?? []
        tasks = try c.decodeIfPresent([TaskItem].self, forKey: .tasks) ?? []
        scanned = try c.decodeIfPresent([String].self, forKey: .scanned) ?? []
        lastCheck = try c.decodeIfPresent(Date.self, forKey: .lastCheck)
    }

    /// Adds the tasks from a backup. Tasks already here are kept as they are.
    public mutating func restore(tasks backup: [TaskItem]) -> Int {
        let have = Set(tasks.map(\.id))
        let new = backup.filter { !have.contains($0.id) }
        tasks += new
        scanned += new.compactMap(\.sourceMessageID)
        return new.count
    }
}

/// Payments that are not marked done, however old they are.
public struct PendingPayments {
    public let late: [TaskItem], upcoming: [TaskItem], undated: [TaskItem]

    public init(_ tasks: [TaskItem], now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let open = tasks.filter { $0.kind == .payment && $0.stage != .done }
        let dated = open.filter { $0.due != nil }.sorted { ($0.due ?? now) < ($1.due ?? now) }
        late = dated.filter { ($0.due ?? now) < today }
        upcoming = dated.filter { ($0.due ?? now) >= today }
        undated = open.filter { $0.due == nil }
    }

    public var all: [TaskItem] { late + upcoming + undated }

    public static func totals(_ tasks: [TaskItem]) -> [(currency: String, amount: Decimal)] {
        Dictionary(grouping: tasks.filter { $0.amount != nil }, by: \.currency)
            .map { ($0.key, $0.value.reduce(Decimal(0)) { $0 + ($1.amount ?? 0) }) }.sorted { $0.0 < $1.0 }
    }
}
