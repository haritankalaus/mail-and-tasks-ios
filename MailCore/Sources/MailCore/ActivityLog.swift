import Foundation

/// A short record of what the app asked the mail servers and how they answered, for finding problems.
/// It is meant to be shared, so it never holds passwords, addresses, or anything from an email.
public final class ActivityLog: @unchecked Sendable {
    private let file: URL?
    private let limit: Int
    private let lock = NSLock()
    private var lines: [String]

    public init(file: URL?, limit: Int = 600) {
        self.file = file; self.limit = limit
        lines = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.split(separator: "\n").map(String.init) ?? []
    }

    public func add(_ text: String) {
        lock.lock(); defer { lock.unlock() }
        let f = ISO8601DateFormatter()
        lines.append(f.string(from: Date()) + "  " + ActivityLog.clean(text))
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        if let file { try? Data(lines.joined(separator: "\n").utf8).write(to: file, options: .atomic) }
    }

    public var text: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }

    /// Hides anything that looks like an email address, and keeps each entry on one line.
    static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: #"[^\s<>()\[\]"',;:]+@[^\s<>()\[\]"',;:]+"#, with: "(address)", options: .regularExpression)
            .replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
    }

    /// The command's name, such as "UID MOVE (50)", without its arguments. The number is how many messages it covers.
    static func commandName(_ parts: [IMAPClient.Part]) -> String {
        guard case .text(let t)? = parts.first else { return "command" }
        let words = t.split(separator: " ").map(String.init)
        guard let first = words.first else { return "command" }
        guard first == "UID", words.count > 1 else { return first }
        guard words.count > 2, ["MOVE", "COPY", "STORE", "FETCH", "EXPUNGE"].contains(words[1]) else { return "UID " + words[1] }
        return "UID \(words[1]) (\(UIDSet.parse(words[2]).count))"
    }
}
