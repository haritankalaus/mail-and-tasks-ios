import Foundation

/// Says what is still missing on the Add account form, so that Sign in can always be tapped.
public enum SignInCheck {
    public static func missing(provider: MailProvider, email: String, password: String, appID: String = "", host: String = "") -> String? {
        if provider == .outlook {
            return blank(appID) ? "Enter the Microsoft app ID from your registration with Microsoft." : nil
        }
        if blank(email) { return "Enter your email address." }
        let parts = email.trimmingCharacters(in: .whitespaces).split(separator: "@", omittingEmptySubsequences: false)
        if parts.count != 2 || parts.contains("") { return "Enter the full email address, such as name@example.com." }
        if blank(password) {
            return provider == .other ? "Enter the password." : "Paste the app password from the password page into the App password field."
        }
        if provider == .gmail, password.filter({ !$0.isWhitespace }).count != 16 {
            return "That is not a Google app password. Google's app passwords have 16 letters. Your normal Gmail password doesn't work here."
        }
        if provider == .other, blank(host) { return "Enter the IMAP server name." }
        return nil
    }

    private static func blank(_ s: String) -> Bool { s.allSatisfy(\.isWhitespace) }
}
