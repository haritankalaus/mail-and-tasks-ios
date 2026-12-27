import Foundation

/// Brings the mail kept on the phone in line with what the server says is in one account's inbox.
public enum InboxMerge {
    /// Drops mail that has left the inbox and updates what is unread. Returns the numbers already on the phone.
    public static func update(_ messages: inout [MailMessage], account: UUID, validity: UInt32, inbox: Set<UInt32>, unread: Set<UInt32>) -> Set<UInt32> {
        var known: Set<UInt32> = []
        messages.removeAll { $0.accountID == account && ($0.uidValidity != validity || !inbox.contains($0.uid)) }
        for i in messages.indices where messages[i].accountID == account {
            known.insert(messages[i].uid)
            let u = unread.contains(messages[i].uid)
            if messages[i].unread != u { messages[i].unread = u }
        }
        return known
    }

    /// Adds newly downloaded mail, newest first. `gone` is mail that was moved away while it was downloading.
    public static func add(_ new: [MailMessage], to messages: inout [MailMessage], gone: Set<String>) {
        messages += new.filter { !gone.contains($0.id) }
        messages.sort { $0.date > $1.date }
    }
}

/// Unread and total mail for each category, counted in one pass because there can be tens of thousands.
public struct CategoryCounts: Sendable {
    public private(set) var unread: [MailCategory: Int] = [:], total: [MailCategory: Int] = [:]

    public init(_ messages: [MailMessage], account: UUID? = nil) {
        for m in messages where account == nil || m.accountID == account {
            total[m.category, default: 0] += 1
            if m.unread { unread[m.category, default: 0] += 1 }
        }
    }
}
