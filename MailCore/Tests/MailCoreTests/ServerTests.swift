import XCTest
@testable import MailCore
#if canImport(Glibc)
import Glibc

/// Talks to the throwaway server that ci/imap-server.sh starts.
final class SocketTransport: MailTransport, @unchecked Sendable {
    private var fd: Int32 = -1
    func open() async throws {
        fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(10143).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if r != 0 { throw MailError.connection("connect") }
    }
    func send(_ data: Data) async throws {
        _ = data.withUnsafeBytes { Glibc.send(fd, $0.baseAddress, $0.count, 0) }
    }
    func receive() async throws -> Data? {
        var b = [UInt8](repeating: 0, count: 65536)
        let n = recv(fd, &b, b.count, 0)
        return n > 0 ? Data(b[0..<n]) : nil
    }
    func close() { shutdown(fd, Int32(SHUT_RDWR)) }
}

final class ServerTests: XCTestCase {
    func testWholeSessionAgainstDovecot() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["IMAP_SERVER"] == nil, "no server")
        let c = IMAPClient(transport: SocketTransport())
        try await c.connect(username: "tester", credential: .password("secret"))
        XCTAssertFalse(c.isGmail)
        try await c.select("INBOX")
        let uids = try await c.search([.text("SINCE " + IMAPClient.searchDate(Date().addingTimeInterval(-86400 * 2)))])
        XCTAssertEqual(uids.count, 400)
        let all = try await c.envelopes(uids)
        XCTAssertEqual(all.count, 400)
        XCTAssertTrue(all.allSatisfy { $0.received != nil })
        let promos = all.filter { $0.headers["list-unsubscribe"] != nil }
        XCTAssertEqual(promos.count, 300)
        XCTAssertTrue(MIME.address(promos[0].headers["from"] ?? "").name.hasPrefix("Café"))

        let bill = try XCTUnwrap(all.first { $0.headers["list-unsubscribe"] == nil })
        let text = MIME.text(of: try await c.raw(bill.uid))
        XCTAssertEqual(text, "Amount due: $84.20\nDue January 5")
        try await c.setSeen([bill.uid], true)
        let unseen = try await c.search([.text("UNSEEN")])
        XCTAssertEqual(unseen.count, 399)
        let none = try await c.search([.text("CHARSET UTF-8 TEXT "), .literal(Data("zürich".utf8))])
        XCTAssertEqual(none, [])

        let found = try await c.folder("\\Trash")
        let trash = try XCTUnwrap(found)
        XCTAssertEqual(trash, "Corbeille")
        let move = try await c.move(promos.map(\.uid), from: "INBOX", to: trash)
        XCTAssertEqual(move.count, 300); XCTAssertEqual(move.newUIDs.count, 300)
        let left = try await c.search([.text("ALL")])
        XCTAssertEqual(left.count, 100)

        try await c.select(trash)
        _ = try await c.move(move.newUIDs, from: trash, to: "INBOX")
        try await c.select("INBOX")
        let back = try await c.search([.text("ALL")])
        XCTAssertEqual(back.count, 400)
        await c.logout()
    }

    func testWrongPassword() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["IMAP_SERVER"] == nil, "no server")
        let c = IMAPClient(transport: SocketTransport())
        do { try await c.connect(username: "tester", credential: .password("wrong")); XCTFail("signed in") }
        catch MailError.signIn { }
    }
}
#endif

#if canImport(Network)
final class ReachTests: XCTestCase {
    /// Opens a real TLS connection to each provider and reads its greeting. Signs in to nothing.
    func testProvidersAnswer() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["REACH"] == nil, "offline")
        for p in MailProvider.allCases where p != .other {
            let t = TLSTransport(host: p.host, port: 993)
            try await t.open()
            let hello = try await t.receive()
            XCTAssertTrue(String(decoding: hello ?? Data(), as: UTF8.self).hasPrefix("* OK"), p.rawValue)
            t.close()
        }
    }
}
#endif
