import XCTest
@testable import MailCore

final class SavedDataTests: XCTestCase {
    /// A file as version 1.0 wrote it. Never change this text: it stands for data on people's phones.
    let v1 = #"{"accounts":[{"id":"6F1C2C7E-0B0A-4B7E-9C39-0D3B1E1C0A11","name":"Home","email":"a@example.com","provider":"gmail","host":"imap.gmail.com","port":993,"username":"a@example.com"}],"messages":[],"tasks":[{"id":"t1","title":"Water bill","kind":"payment","stage":"todo","due":800000000,"amount":40.5,"currency":"USD","account":"Home","note":"","sourceMessageID":"<1@x>","createdAt":799000000}],"scanned":["<1@x>"],"lastCheck":799000000}"#

    func testReadsVersionOneFiles() throws {
        let d = try JSONDecoder().decode(SavedData.self, from: Data(v1.utf8))
        XCTAssertEqual(d.accounts.first?.email, "a@example.com")
        XCTAssertEqual(d.tasks.first?.amount, Decimal(string: "40.5"))
        XCTAssertEqual(try JSONDecoder().decode(SavedData.self, from: JSONEncoder().encode(d)).tasks, d.tasks)
    }
    func testDamagedMailDoesNotLoseTasks() throws {
        let d = try JSONDecoder().decode(SavedData.self, from: Data(v1.replacingOccurrences(of: #""messages":[]"#, with: #""messages":[{"uid":1}]"#).utf8))
        XCTAssertEqual(d.tasks.count, 1); XCTAssertTrue(d.messages.isEmpty)
    }
    func testRestoreSkipsWhatIsThere() {
        var d = SavedData(tasks: [TaskItem(id: "a", title: "mine")])
        XCTAssertEqual(d.restore(tasks: [TaskItem(id: "a", title: "old"), TaskItem(id: "b", title: "new")]), 1)
        XCTAssertEqual(d.tasks.map(\.title), ["mine", "new"])
    }
    func testPendingPaymentsStayUntilDone() {
        let now = Date()
        func t(_ id: String, _ days: Double?, _ s: TaskStage = .todo, _ k: TaskKind = .payment) -> TaskItem {
            TaskItem(id: id, title: id, kind: k, stage: s, due: days.map { now.addingTimeInterval($0 * 86400) }, amount: 10)
        }
        let p = PendingPayments([t("soon", 3), t("ancient", -400), t("late", -2, .doing), t("paid", -2, .done), t("far", 200), t("none", nil), t("rsvp", 1, .todo, .deadline)], now: now)
        XCTAssertEqual(p.late.map(\.id), ["ancient", "late"])
        XCTAssertEqual(p.upcoming.map(\.id), ["soon", "far"])
        XCTAssertEqual(p.undated.map(\.id), ["none"])
        XCTAssertEqual(PendingPayments.totals(p.all).first?.amount, 50)
    }
}
