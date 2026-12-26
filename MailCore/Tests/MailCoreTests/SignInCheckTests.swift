import XCTest
@testable import MailCore

final class SignInCheckTests: XCTestCase {
    func testGmail() {
        func check(_ email: String, _ password: String) -> String? { SignInCheck.missing(provider: .gmail, email: email, password: password) }
        XCTAssertEqual(check("", ""), "Enter your email address.")
        XCTAssertEqual(check("name", "abcd efgh ijkl mnop"), "Enter the full email address, such as name@example.com.")
        XCTAssertEqual(check("name@", "abcd efgh ijkl mnop"), "Enter the full email address, such as name@example.com.")
        XCTAssertTrue(check("name@example.com", " ")!.hasPrefix("Paste the app password"))
        XCTAssertTrue(check("name@example.com", "normal-password")!.hasPrefix("That is not a Google app password"))
        XCTAssertNil(check(" name@example.com ", "abcd efgh ijkl mnop"))
        XCTAssertNil(check("name@example.com", "abcdefghijklmnop\n"))
    }

    func testOthers() {
        XCTAssertNotNil(SignInCheck.missing(provider: .outlook, email: "", password: ""))
        XCTAssertNil(SignInCheck.missing(provider: .outlook, email: "", password: "", appID: "id"))
        XCTAssertEqual(SignInCheck.missing(provider: .other, email: "a@b.c", password: "x"), "Enter the IMAP server name.")
        XCTAssertNil(SignInCheck.missing(provider: .other, email: "a@b.c", password: "x", host: "mail.b.c"))
    }
}
