import XCTest
@testable import MailCore

/// Plays a Gmail-like server that refuses some moves.
final class FakeServer: MailTransport, @unchecked Sendable {
    var inbox: Set<UInt32>
    /// Answers whether to refuse a move, and which of its messages to move all the same.
    var refuse: ([UInt32]) -> (Bool, [UInt32]) = { _ in (false, []) }
    var refuseStores = 0
    var closeOnMove = false
    private(set) var moves: [Int] = []
    private var out = Data()

    init(_ n: UInt32) { inbox = Set(1...n) }
    func open() async throws { say("* OK ready") }
    func close() {}
    func receive() async throws -> Data? { defer { out = Data() }; return out.isEmpty ? nil : out }
    private func say(_ s: String) { out.append(Data((s + "\r\n").utf8)) }

    func send(_ data: Data) async throws {
        let w = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: " ")
        let tag = w[0]
        switch w[1] + (w[1] == "UID" ? " " + w[2] : "") {
        case "CAPABILITY": say("* CAPABILITY IMAP4rev1 UIDPLUS MOVE X-GM-EXT-1"); say(tag + " OK done")
        case "UID MOVE":
            if closeOnMove { return }
            let uids = UIDSet.parse(w[3]); moves.append(uids.count)
            let (no, anyway) = refuse(uids)
            let gone = no ? anyway : uids
            inbox.subtract(gone)
            if no { say(tag + " NO System Error (Failure)") }
            else { say("* OK [COPYUID 1 \(w[3]) \(UIDSet.format(gone.map { $0 + 1000 }))] Moved"); say(tag + " OK Success") }
        case "UID SEARCH":
            say("* SEARCH " + UIDSet.parse(w[4]).filter { inbox.contains($0) }.map(String.init).joined(separator: " ")); say(tag + " OK done")
        case "UID STORE":
            if refuseStores > 0 { refuseStores -= 1; say(tag + " NO System Error (Failure)") } else { say(tag + " OK done") }
        default: say(tag + " OK done")
        }
    }
}

final class MoveTests: XCTestCase {
    private func client(_ s: FakeServer, log: (@Sendable (String) -> Void)? = nil) async throws -> IMAPClient {
        let c = IMAPClient(transport: s, retryDelay: 0.001, log: log)
        try await c.connect(username: "sam@example.com", credential: .password("secret-word"))
        return c
    }

    func testPassingErrorIsRetriedInSmallerGroups() async throws {
        let s = FakeServer(120)
        s.refuse = { ($0.count > 20, []) }
        let m = try await client(s).move(Array(1...120), from: "INBOX", to: "[Gmail]/Trash")
        XCTAssertEqual(m.count, 120); XCTAssertEqual(m.left, []); XCTAssertNil(m.problem)
        XCTAssertEqual(Set(m.newUIDs).count, 120); XCTAssertTrue(s.inbox.isEmpty)
        XCTAssertEqual(s.moves.first, 50)
    }

    func testMailMovedBeforeTheErrorIsNotLost() async throws {
        let s = FakeServer(50)
        var first = true
        s.refuse = { u in defer { first = false }; return (first, Array(u.prefix(30))) }
        let m = try await client(s).move(Array(1...50), from: "INBOX", to: "Trash")
        XCTAssertEqual(m.count, 50); XCTAssertEqual(m.left, []); XCTAssertTrue(s.inbox.isEmpty)
    }

    func testOneBadMessageDoesNotStopTheRest() async throws {
        let s = FakeServer(100)
        s.refuse = { ($0.contains(37), []) }
        let m = try await client(s).move(Array(1...100), from: "INBOX", to: "Trash")
        XCTAssertEqual(m.left, [37]); XCTAssertEqual(m.count, 99); XCTAssertEqual(m.problem, "System Error"); XCTAssertEqual(s.inbox, [37])
    }

    func testServerThatRefusesEverythingGivesUp() async throws {
        let s = FakeServer(100)
        s.refuse = { _ in (true, []) }
        let m = try await client(s).move(Array(1...100), from: "INBOX", to: "Trash")
        XCTAssertEqual(m.count, 0); XCTAssertEqual(Set(m.left).count, 100); XCTAssertFalse(m.lostConnection); XCTAssertLessThan(s.moves.count, 20)
    }

    func testLostConnectionReportsWhatIsLeft() async throws {
        let s = FakeServer(10)
        let c = try await client(s)
        s.closeOnMove = true
        let m = try await c.move(Array(1...10), from: "INBOX", to: "Trash")
        XCTAssertTrue(m.lostConnection); XCTAssertEqual(m.left.count, 10)
    }

    func testMarkingReadIsRetried() async throws {
        let s = FakeServer(10)
        s.refuseStores = 2
        try await client(s).setSeen([1, 2, 3], true)
        XCTAssertEqual(s.refuseStores, 0)
    }

    func testLogHoldsNoSecrets() async throws {
        let s = FakeServer(10), log = ActivityLog(file: nil)
        var first = true
        s.refuse = { _ in defer { first = false }; return (first, []) }
        _ = try await client(s, log: { log.add($0) }).move(Array(1...10), from: "INBOX", to: "Trash")
        XCTAssertTrue(log.text.contains("LOGIN: OK")); XCTAssertTrue(log.text.contains("UID MOVE (10): FAILED"))
        XCTAssertTrue(log.text.contains("System Error"))
        XCTAssertFalse(log.text.contains("secret-word")); XCTAssertFalse(log.text.contains("sam@"))
        XCTAssertEqual(ActivityLog.clean("Too many logins for sam.x@example.com now"), "Too many logins for (address) now")
    }

    func testLogKeepsTheNewestLinesAcrossRestarts() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let log = ActivityLog(file: file, limit: 3)
        for i in 1...5 { log.add("line \(i)") }
        let again = ActivityLog(file: file, limit: 3).text
        XCTAssertFalse(again.contains("line 2")); XCTAssertTrue(again.contains("line 3")); XCTAssertTrue(again.contains("line 5"))
    }
}
