import XCTest
@testable import MailCore

/// Plays back a server. Each step waits for a client line and answers it.
final class ScriptedTransport: MailTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var out: [Data]
    private var steps: [(String, String)]
    private(set) var sent: [String] = []
    let chunk: Int

    init(_ steps: [(String, String)], chunk: Int = 7) { out = [Data("* OK ready\r\n".utf8)]; self.steps = steps; self.chunk = chunk }

    func open() async throws {}
    func close() {}
    func send(_ data: Data) async throws {
        lock.withLock {
            let line = String(decoding: data, as: UTF8.self)
            sent.append(line)
            guard !steps.isEmpty else { return }
            let (expect, reply) = steps.removeFirst()
            XCTAssertTrue(line.contains(expect), "expected \(expect), got \(line)")
            let tag = line.split(separator: " ").first.map(String.init) ?? ""
            out.append(Data(reply.replacingOccurrences(of: "TAG", with: tag).replacingOccurrences(of: "\n", with: "\r\n").utf8))
        }
    }
    func receive() async throws -> Data? {
        lock.withLock {
            guard !out.isEmpty else { return nil }
            let d = out.removeFirst()
            if d.count > chunk { out.insert(d.subdata(in: chunk..<d.count), at: 0); return d.subdata(in: 0..<chunk) }
            return d
        }
    }
}

final class IMAPTests: XCTestCase {
    let login = ("LOGIN \"me@example.com\" \"a\\\"b\"", "TAG OK in\n")
    let caps = ("CAPABILITY", "* CAPABILITY IMAP4rev1 MOVE UIDPLUS X-GM-EXT-1\nTAG OK\n")

    func client(_ steps: [(String, String)]) async throws -> (IMAPClient, ScriptedTransport) {
        let t = ScriptedTransport([login, caps] + steps)
        let c = IMAPClient(transport: t, timeout: 5)
        try await c.connect(username: "me@example.com", credential: .password("a\"b"))
        return (c, t)
    }

    func testFetchWithLiteralsSplitAcrossReads() async throws {
        let head = "From: =?UTF-8?Q?Caf=C3=A9_Power?= <Bills@Power.example>\r\nSubject: Your bill\r\n is ready\r\n\r\n"
        let (c, _) = try await client([
            ("SELECT \"INBOX\"", "* 2 EXISTS\n* OK [UIDVALIDITY 77] ok\nTAG OK [READ-WRITE] done\n"),
            ("UID FETCH 5:6", "* 1 FETCH (UID 5 FLAGS (\\Seen) INTERNALDATE \"26-Dec-2026 16:42:09 +0000\" BODY[HEADER.FIELDS (FROM SUBJECT)] {\(head.utf8.count)}\n"
                + head.replacingOccurrences(of: "\r\n", with: "\n") + ")\n* 2 FETCH (UID 6 FLAGS () INTERNALDATE \" 1-Dec-2026 01:00:00 +0000\" BODY[HEADER.FIELDS (FROM SUBJECT)] {2}\n\n)\nTAG OK\n"),
        ])
        let validity = try await c.select("INBOX")
        XCTAssertEqual(validity, 77)
        let e = try await c.envelopes([6, 5])
        XCTAssertEqual(e.map(\.uid), [5, 6])
        XCTAssertEqual(e[0].flags, ["\\Seen"])
        XCTAssertEqual(e[0].headers["subject"], "Your bill is ready")
        let from = MIME.address(e[0].headers["From"] ?? "")
        XCTAssertEqual(from.name, "Café Power"); XCTAssertEqual(from.address, "bills@power.example")
        XCTAssertEqual(e[0].received, Date(timeIntervalSince1970: 1_798_303_329))
        XCTAssertNotNil(e[1].received)
    }

    func testMoveReportsNewUIDs() async throws {
        let (c, t) = try await client([
            ("LIST", "* LIST (\\HasNoChildren \\Trash) \"/\" \"[Gmail]/Corbeille\"\n* LIST (\\All) \"/\" \"[Gmail]/Tous les messages\"\nTAG OK\n"),
            ("UID MOVE 1:3,9 \"[Gmail]/Corbeille\"", "* OK [COPYUID 5 1:3,9 20:23] moved\n* 1 EXPUNGE\nTAG OK\n"),
        ])
        let trash = try await c.folder("\\Trash")
        let m = try await c.move([9, 1, 2, 3], from: "INBOX", to: try XCTUnwrap(trash))
        XCTAssertEqual(m.newUIDs, [20, 21, 22, 23]); XCTAssertEqual(m.count, 4)
        XCTAssertFalse(t.sent.contains { $0.contains("EXPUNGE") })
    }

    func testNonASCIISearchUsesLiteral() async throws {
        let (c, _) = try await client([("X-GM-RAW {5}", "+ go\n"), ("café", "* SEARCH 4 8\nA3 OK\n")])
        let r = try await c.gmailSearch("café")
        XCTAssertEqual(r, [4, 8])
    }

    func testBadPassword() async throws {
        let c = IMAPClient(transport: ScriptedTransport([("LOGIN", "TAG NO [AUTHENTICATIONFAILED] Invalid credentials (Failure)\n")]), timeout: 5)
        do { try await c.connect(username: "a", credential: .password("b")); XCTFail("signed in") }
        catch { XCTAssertEqual(error as? MailError, .signIn("Invalid credentials")) }
    }

    func testTokenSignIn() async throws {
        let sasl = Data("user=a@b.c\u{1}auth=Bearer tok\u{1}\u{1}".utf8).base64EncodedString()
        let good = IMAPClient(transport: ScriptedTransport([("AUTHENTICATE XOAUTH2 " + sasl, "TAG OK in\n"), caps]), timeout: 5)
        try await good.connect(username: "a@b.c", credential: .token("tok"))
        XCTAssertTrue(good.capabilities.contains("MOVE"))
        let bad = IMAPClient(transport: ScriptedTransport([("AUTHENTICATE", "+ eyJ9\n"), ("\r\n", "A1 NO AUTHENTICATE failed.\n")]), timeout: 5)
        do { try await bad.connect(username: "a@b.c", credential: .token("old")); XCTFail("signed in") }
        catch { XCTAssertEqual(error as? MailError, .signIn("AUTHENTICATE failed.")) }
    }

    func testClosedConnectionFails() async throws {
        let (c, _) = try await client([])
        do { try await c.select("INBOX"); XCTFail("answered") } catch { XCTAssertEqual(error as? MailError, .connection("The connection closed.")) }
    }

    func testUIDSets() {
        XCTAssertEqual(UIDSet.format([3, 1, 2, 9]), "1:3,9")
        XCTAssertEqual(UIDSet.parse("1:3,9"), [1, 2, 3, 9])
    }
}

final class MIMETests: XCTestCase {
    func testMultipartPrefersPlainText() {
        let raw = "Content-Type: multipart/alternative; boundary=\"b1\"\r\n\r\n--b1\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: quoted-printable\r\n\r\nPay =E2=82=AC5 =\r\nnow\r\n--b1\r\nContent-Type: text/html\r\n\r\n<p>no</p>\r\n--b1--\r\n"
        XCTAssertEqual(MIME.text(of: Data(raw.utf8)), "Pay €5 now")
    }
    func testHTMLOnlyAndTruncatedBase64() {
        let html = "<style>x{}</style><p>Amount due:&nbsp;<b>$84.20</b></p><p>Due Jan 5 &amp; not later</p>"
        let b64 = Data(html.utf8).base64EncodedString()
        let raw = "Content-Type: text/html\nContent-Transfer-Encoding: base64\n\n" + b64
        XCTAssertEqual(MIME.text(of: Data(raw.utf8)), "Amount due: $84.20\nDue Jan 5 & not later")
        XCTAssertTrue(MIME.text(of: Data(raw.dropLast(9).utf8)).hasPrefix("Amount due: $84.20"))
    }
    func testSplitEncodedWords() {
        XCTAssertEqual(MIME.decodeHeader("=?utf-8?B?4oI=?= =?utf-8?B?rDU=?= off"), "€5 off")
        XCTAssertEqual(MIME.decodeHeader("plain"), "plain")
    }
}

final class TaskFinderTests: XCTestCase {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
    func find(_ s: String, _ b: String, dayFirst: Bool = false) -> TaskFinder.Found? {
        TaskFinder(calendar: cal, dayFirst: dayFirst).find(subject: s, body: b, received: day(2026, 12, 26))
    }

    func testBill() {
        let f = find("Your electricity bill is ready", "Last payment $60.00 on December 1.\nTotal amount due: $1,284.20\nPayment due date: January 5")
        XCTAssertEqual(f, .init(kind: .payment, due: day(2027, 1, 5), amount: Decimal(string: "1284.20"), currency: "USD"))
    }
    func testOtherFormats() {
        XCTAssertEqual(find("Invoice 118 from Acme", "Balance due £40 by 7th January 2027")?.due, day(2027, 1, 7))
        XCTAssertEqual(find("Invoice 118 from Acme", "Balance due £40 by 7th January 2027")?.currency, "GBP")
        XCTAssertEqual(find("Payment due", "Due 03/01/2027 INR 1,20,000", dayFirst: true)?.due, day(2027, 1, 3))
        XCTAssertEqual(find("Payment due", "Due 03/01/2027 INR 1,20,000")?.amount, 120000)
        XCTAssertEqual(find("Payment due", "Due 12/30/26, $5")?.due, day(2026, 12, 30))
        XCTAssertEqual(find("Payment due", "Amount $5, due on Friday, Jan 1, 2027")?.due, day(2027, 1, 1))
    }
    func testDeadline() {
        XCTAssertEqual(find("RSVP by Friday", "Please RSVP by January 2")?.kind, .deadline)
        XCTAssertNil(find("RSVP soon", "We hope to see you"))
    }
    func testIgnored() {
        XCTAssertNil(find("Payment received", "Thank you for your payment of $50 on Dec 20"))
        XCTAssertNil(find("40% off sale, invoice deals", "Pay $5 by Jan 3"))
        XCTAssertNil(find("Lunch?", "Are you free on Jan 3 for $5"))
        XCTAssertNil(find("Your statement is ready", "No payment is due. Balance $0.00"))
        XCTAssertNil(find("Your bill is ready", "Amount due $9 due by March 1, 2026"))
    }
    func testCategories() {
        func c(_ s: String, _ a: String, _ bulk: Bool) -> MailCategory { Classifier.category(subject: s, address: a, bulk: bulk) }
        XCTAssertEqual(c("Your bill is ready", "no-reply@power.example", true), .bills)
        XCTAssertEqual(c("New post", "updates@linkedin.com", true), .social)
        XCTAssertEqual(c("50% off today", "news@shop.example", true), .promotions)
        XCTAssertEqual(c("Security alert", "no-reply@accounts.example", false), .updates)
        XCTAssertEqual(c("Lunch?", "sam@example.com", false), .main)
        XCTAssertEqual(c("Weekly digest", "hello@blog.example", true), .promotions)
    }
}
