import XCTest
@testable import MailCore

final class InboxMergeTests: XCTestCase {
    private let a = UUID(), b = UUID()
    private func mail(_ account: UUID, _ uid: UInt32, validity: UInt32 = 1, unread: Bool = false, _ k: MailCategory = .main) -> MailMessage {
        MailMessage(accountID: account, uid: uid, uidValidity: validity, messageID: "", fromName: "", fromAddress: "", subject: "",
                    date: Date(timeIntervalSince1970: Double(uid)), unread: unread, category: k)
    }

    func testUpdateTouchesOnlyItsAccount() {
        var all = [mail(a, 1), mail(a, 2, unread: true), mail(a, 3), mail(a, 4, validity: 9), mail(b, 1, unread: true)]
        let known = InboxMerge.update(&all, account: a, validity: 1, inbox: [2, 3, 4, 5], unread: [3, 5])
        XCTAssertEqual(known, [2, 3])
        XCTAssertEqual(all.map(\.uid), [2, 3, 1]); XCTAssertEqual(all.map(\.unread), [false, true, true])
    }

    func testAddSkipsMailMovedMeanwhile() {
        var all = [mail(a, 5)]
        InboxMerge.add([mail(a, 7), mail(a, 6), mail(a, 2)], to: &all, gone: [mail(a, 6).id])
        XCTAssertEqual(all.map(\.uid), [7, 5, 2])
    }

    func testCounts() {
        let all = [mail(a, 1, unread: true), mail(a, 2), mail(b, 3, unread: true, .bills)]
        let c = CategoryCounts(all), one = CategoryCounts(all, account: a)
        XCTAssertEqual(c.unread[.main], 1); XCTAssertEqual(c.total[.main], 2); XCTAssertEqual(c.total[.bills], 1)
        XCTAssertNil(one.total[.bills])
    }

    func testAYearOfMailIsQuick() throws {
        let year = (1...40_000).map { mail(a, UInt32($0), unread: $0 % 2 == 0) }
        var all = Array(year.prefix(39_500))
        let start = Date()
        _ = InboxMerge.update(&all, account: a, validity: 1, inbox: Set(1...40_000), unread: Set(1...20_000))
        InboxMerge.add(Array(year.suffix(500)), to: &all, gone: [])
        _ = CategoryCounts(all)
        XCTAssertEqual(all.count, 40_000)
        // Debug builds are far slower than the app. This only catches work that grows with the square of the mail.
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(try JSONDecoder().decode([MailMessage].self, from: JSONEncoder().encode(all)).count, 40_000)
    }
}
