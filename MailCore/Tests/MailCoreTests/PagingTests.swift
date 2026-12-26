import XCTest
@testable import MailCore

final class PagingTests: XCTestCase {
    func testPages() {
        let empty = Paging(count: 0, page: 3)
        XCTAssertEqual(empty.pages, 1); XCTAssertEqual(empty.range, 0..<0); XCTAssertFalse(empty.hasNext)
        XCTAssertEqual(Paging(count: 100, page: 0).pages, 1)
        XCTAssertEqual(Paging(count: 101, page: 0).pages, 2)
        let last = Paging(count: 230, page: 2)
        XCTAssertEqual(last.range, 200..<230); XCTAssertTrue(last.hasPrevious); XCTAssertFalse(last.hasNext)
        // Deleting everything on the last page shows the page before it.
        XCTAssertEqual(Paging(count: 200, page: 2).range, 100..<200)
        XCTAssertEqual(Paging(count: 5, page: -1).page, 0)
    }
}
