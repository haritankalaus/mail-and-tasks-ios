import Foundation

public enum Classifier {
    static func has(_ pattern: String, _ s: String) -> Bool {
        s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static let bill = #"\b(invoice|e-?bill|bill (is|for|from|ready|due)|(your|new|monthly|latest) [\w ]{0,30}\bbill\b|payment (is )?(due|reminder|failed|declined|overdue)|(amount|balance|minimum|rent|premium|tuition|fee|fees) due|minimum payment|past due|overdue|statement (is )?(ready|available|now)|autopay|direct debit)\b"#
    static let paid = #"\b(receipt|payment (was |has been |is )?(received|successful|confirmed|complete|completed|processed|posted)|thank you for your payment|thanks for your payment|has been paid|paid in full|refund)\b"#
    static let offer = #"\b(\d{1,2}% off|sale|save (up to )?[$€£₹]?\d+|deal|deals|coupon|promo|limited time|free shipping|last chance|shop now)\b"#

    /// Category from the headers alone. Used where the provider has no categories of its own.
    public static func category(subject: String, address: String, bulk: Bool) -> MailCategory {
        if isBill(subject) || has(paid, subject) { return .bills }
        if has(#"(facebook|facebookmail|instagram|linkedin|twitter|x|pinterest|reddit|redditmail|tiktok|nextdoor|quora|snapchat)\.com$"#, address) { return .social }
        if has(offer, subject) && bulk { return .promotions }
        if has(#"^(no-?reply|do-?not-?reply|notifications?|alerts?|support|account|accounts|security|service|billing|updates?)[^@]*@"#, address) { return .updates }
        return bulk ? .promotions : .main
    }

    public static func isBill(_ s: String) -> Bool { has(bill, s) && !has(paid, s) && !has(offer, s) }

    /// Subjects worth opening to look for a task.
    public static func mayHoldTask(_ subject: String) -> Bool {
        (isBill(subject) || has(#"\b(deadline|due (by|on|date|today|tomorrow)|respond by|reply by|rsvp|expires?|expiring|renewal|action required|final notice|appointment)\b"#, subject))
            && !has(offer, subject) && !has(paid, subject)
    }
}

/// Finds a payment or a deadline in an email.
public struct TaskFinder {
    public var calendar: Calendar
    /// Whether 3/4/2027 means 3 April.
    public var dayFirst: Bool
    /// What a bare "$" means.
    public var dollar: String

    public init(calendar: Calendar = .current, dayFirst: Bool = false, dollar: String = "USD") {
        self.calendar = calendar; self.dayFirst = dayFirst; self.dollar = dollar
    }

    public struct Found: Equatable { public var kind: TaskKind; public var due: Date?; public var amount: Decimal?; public var currency: String }

    public func find(subject: String, body: String, received: Date) -> Found? {
        guard Classifier.mayHoldTask(subject) else { return nil }
        let text = subject + "\n" + body.prefix(20_000)
        let due = dueDate(in: text, received: received)
        // Mail that has long passed is history, not a task.
        if let due, due < calendar.date(byAdding: .day, value: -30, to: received) ?? received { return nil }
        if Classifier.isBill(subject) {
            if Classifier.has(#"\b(no payment (is )?(due|required|needed)|amount due:?\s*[$€£₹]\s?0\.00)"#, text) { return nil }
            let m = amount(in: text)
            guard due != nil || m != nil else { return nil }
            return Found(kind: .payment, due: due, amount: m?.0, currency: m?.1 ?? dollar)
        }
        guard let due else { return nil }
        return Found(kind: .deadline, due: due, amount: nil, currency: dollar)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let cue = #"(?:payment due(?: date)?|due date|due(?: on| by)?|pay(?:ment)? by|deadline(?: is)?|respond by|reply by|rsvp by|expires?(?: on)?|renews?(?: on)?|before|by|on)\b[\s:,\-–]*(?:is\s+)?(?:(?:mon|tues?|wed(?:nes)?|thu(?:rs)?|fri|sat(?:ur)?|sun)(?:day)?\.?,?\s+)?(?:the\s+)?"#
    private static let monthName = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b\.?"#

    public func dueDate(in text: String, received: Date) -> Date? {
        // Clear wording ("due") is tried before weak wording ("by", "on").
        let strong = TaskFinder.cue.replacingOccurrences(of: "|before|by|on)", with: ")")
        for cue in [strong, TaskFinder.cue] {
            let patterns: [(String, ([String]) -> (Int?, Int, Int)?)] = [
                (cue + #"(\d{4})-(\d{2})-(\d{2})\b"#, { g in (Int(g[0]), Int(g[1]) ?? 0, Int(g[2]) ?? 0) }),
                (cue + TaskFinder.monthName + #"\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4})\b)?"#, { g in (Int(g[2]), month(g[0]), Int(g[1]) ?? 0) }),
                (cue + #"(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?"# + TaskFinder.monthName + #"(?:,?\s+(\d{4})\b)?"#, { g in (Int(g[2]), month(g[1]), Int(g[0]) ?? 0) }),
                (cue + #"(\d{1,2})[/.](\d{1,2})[/.](\d{4}|\d{2})\b"#, { g in
                    let a = Int(g[0]) ?? 0, b = Int(g[1]) ?? 0
                    var y = Int(g[2]) ?? 0; if y < 100 { y += 2000 }
                    let first = a > 12 || (dayFirst && b <= 12)
                    return first ? (y, b, a) : (y, a, b)
                }),
            ]
            var best: (Int, Date)?
            for (p, read) in patterns {
                for (at, g) in TaskFinder.matches(p, text) {
                    if let v = read(g), let d = date(v.0, v.1, v.2, received), best == nil || at < best!.0 { best = (at, d); break }
                }
            }
            if let best { return best.1 }
        }
        let day = calendar.startOfDay(for: received)
        if Classifier.has(#"\bdue today\b"#, text) { return day }
        if Classifier.has(#"\bdue tomorrow\b"#, text) { return calendar.date(byAdding: .day, value: 1, to: day) }
        return nil
    }

    private func month(_ s: String) -> Int { (TaskFinder.months.firstIndex(of: String(s.lowercased().prefix(3))) ?? -1) + 1 }

    private func date(_ year: Int?, _ month: Int, _ day: Int, _ received: Date) -> Date? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        func make(_ y: Int) -> Date? {
            let d = calendar.date(from: DateComponents(year: y, month: month, day: day))
            return d.flatMap { calendar.component(.day, from: $0) == day ? $0 : nil }
        }
        let now = calendar.component(.year, from: received)
        if let year { return abs(year - now) <= 5 ? make(year) : nil }
        // No year given: December mail that says "January 5" means next year.
        guard let this = make(now) else { return nil }
        let days = calendar.dateComponents([.day], from: received, to: this).day ?? 0
        return days < -180 ? make(now + 1) : this
    }

    private static let money = #"(US\$|C\$|A\$|\$|€|£|₹|Rs\.?|INR|USD|EUR|GBP|CAD|AUD)\s?(\d{1,3}(?:,\d{2,3})+(?:\.\d{1,2})?|\d+(?:\.\d{1,2})?)"#

    public func amount(in text: String) -> (Decimal, String)? {
        let gap = #"[^\d$€£₹]{0,40}?"#
        for cue in [#"(?:total amount due|amount due|balance due|total due|payment due|amount payable)"#, #"(?:invoice total|statement balance|new balance|total)"#, #"(?:minimum payment(?: due)?)"#, ""] {
            let p = cue.isEmpty ? TaskFinder.money : cue + gap + TaskFinder.money
            for (_, g) in TaskFinder.matches(p, text) {
                if let v = Decimal(string: g[1].replacingOccurrences(of: ",", with: ""), locale: Locale(identifier: "en_US_POSIX")), v > 0 { return (v, code(g[0])) }
            }
        }
        return nil
    }

    private func code(_ s: String) -> String {
        switch s.uppercased() {
        case "$": return dollar
        case "US$", "USD": return "USD"
        case "C$", "CAD": return "CAD"
        case "A$", "AUD": return "AUD"
        case "€", "EUR": return "EUR"
        case "£", "GBP": return "GBP"
        default: return "INR"
        }
    }

    static func matches(_ pattern: String, _ text: String) -> [(Int, [String])] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).prefix(40).map { m in
            (m.range.location, (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) })
        }
    }
}
