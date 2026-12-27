import SwiftUI
import MailCore
import UserNotifications

@MainActor
final class AppStore: ObservableObject {
    static let shared = AppStore()

    @Published private(set) var saved = SavedData()
    @Published private(set) var checking = false
    /// How much older mail is still to be downloaded, while that is happening.
    @Published private(set) var progress: String?
    @Published private(set) var problems: [UUID: String] = [:]
    @Published var notice: Notice?
    @Published var tab: String = {
        let a = ProcessInfo.processInfo.arguments
        guard let i = a.firstIndex(of: "-tab"), i + 1 < a.count else { return "home" }
        return a[i + 1]
    }()
    @Published var category: MailCategory = .main
    let demo = ProcessInfo.processInfo.arguments.contains("-demo")

    struct Notice: Identifiable { let id = UUID(); let text: String; var undo: (() async throws -> Void)? }

    private let file: URL = {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "store.json")
    }()
    /// Set when the saved file exists but can't be read, so that it is never overwritten with an empty one.
    private var locked = false
    private var changing = 0
    /// Mail is kept in its own file, because a year of it is large and tasks are saved often.
    private let mailFile = URL.applicationSupportDirectory.appending(path: "mail.json")
    private static let disk = DispatchQueue(label: "mail.disk", qos: .utility)
    private var reading: Task<Void, Never>?
    /// Mail moved away since the running check began, which that check must not bring back.
    private var gone: Set<String> = []

    init() {
        if demo { saved = Demo.data; return }
        load()
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { saved = try JSONDecoder().decode(SavedData.self, from: Data(contentsOf: file)); locked = false; loadMail() }
        catch is DecodingError {
            try? FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appending(path: "store-\(Int(Date().timeIntervalSince1970)).bad"))
            notice = Notice(text: "Saved tasks could not be read. A copy was kept.")
        } catch { locked = true }
    }

    private func persist() {
        guard !demo, !locked else { return }
        var rest = saved
        rest.messages = []
        do { try JSONEncoder().encode(rest).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { notice = Notice(text: "Could not save. Is the iPhone's storage full?") }
    }

    private func loadMail() {
        // Versions before the mail file kept mail with the tasks.
        guard saved.messages.isEmpty else { persistMail(); return }
        let file = mailFile
        reading = Task {
            let read = Task.detached(priority: .userInitiated) { () -> [MailMessage] in
                guard let data = try? Data(contentsOf: file) else { return [] }
                return (try? JSONDecoder().decode([MailMessage].self, from: data)) ?? []
            }
            let mail = await read.value, accounts = Set(saved.accounts.map(\.id))
            if saved.messages.isEmpty { saved.messages = mail.filter { accounts.contains($0.accountID) } }
            reading = nil
        }
    }

    private func persistMail() {
        guard !demo, !locked else { return }
        let mail = saved.messages, file = mailFile
        AppStore.disk.async {
            // If this fails, the mail is downloaded again.
            try? JSONEncoder().encode(mail).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    func account(_ id: UUID) -> MailAccount? { saved.accounts.first { $0.id == id } }

    // MARK: Accounts

    func add(_ account: MailAccount, secret: String) async throws {
        // Sign in once before saving anything.
        try await MailService.with(account, secret: secret) { c in _ = try await c.select("INBOX", readOnly: true) }
        // Microsoft may already have replaced the refresh token during that sign-in, and saved the new one.
        if account.provider != .outlook || Keychain.password(for: account.id) == nil { try Keychain.save(secret, for: account.id) }
        saved.accounts.append(account)
        persist()
        Task { await check() }
    }

    func remove(_ account: MailAccount) {
        Keychain.delete(account.id)
        saved.accounts.removeAll { $0.id == account.id }
        saved.messages.removeAll { $0.accountID == account.id }
        problems[account.id] = nil
        persist()
        persistMail()
    }

    // MARK: Checking mail

    /// A check that goes on even if the pull-to-refresh that started it is cancelled.
    func refresh() async {
        let job = Task<Void, Never> { _ = await self.check() }
        await job.value
    }

    /// Checks every account and turns new bills and deadlines into tasks. Returns the tasks it added.
    @discardableResult
    func check() async -> [TaskItem] {
        if locked { load() }
        // Reading and changing the same mailbox at once gives the server more reason to refuse.
        guard !demo, !checking, !locked, changing == 0, !saved.accounts.isEmpty else { return [] }
        checking = true
        gone = []
        var keptAwake = false
        defer {
            checking = false; progress = nil
            if keptAwake { UIApplication.shared.isIdleTimerDisabled = false }
        }
        await reading?.value
        var added: [TaskItem] = [], anyWorked = false
        for a in saved.accounts {
            // Tasks come from the last 30 days only. A year of old bills would all show up as past due.
            let recent = Date().addingTimeInterval(-30 * 86400)
            var looked = false, batches = 0
            func look() async throws {
                looked = true
                added += try await findTasks(in: saved.messages.filter { $0.accountID == a.id && $0.date > recent }, a)
            }
            do {
                try await MailService.inbox(a) { validity, inbox, unread in
                    InboxMerge.update(&saved.messages, account: a.id, validity: validity, inbox: inbox, unread: unread)
                } batch: { mail, left in
                    guard account(a.id) != nil else { throw CancellationError() }
                    InboxMerge.add(mail, to: &saved.messages, gone: gone)
                    progress = left > 0 ? "Loading older mail from \(a.label): \(left.formatted()) to go" : nil
                    batches += 1
                    // The first download of a year can take minutes, and stops if the iPhone locks itself.
                    if left > 0, !keptAwake { keptAwake = true; UIApplication.shared.isIdleTimerDisabled = true }
                    if batches % 4 == 0 { persistMail() }
                    if !looked, let last = mail.last, last.date < recent { try await look() }
                }
                guard account(a.id) != nil else { continue }
                if !looked { try await look() }
                problems[a.id] = nil
                anyWorked = true
            } catch {
                if Task.isCancelled { break }
                if account(a.id) != nil, !(error is CancellationError) { problems[a.id] = error.localizedDescription }
            }
        }
        if anyWorked { saved.lastCheck = Date() }
        persist()
        persistMail()
        if !added.isEmpty { Reminders.reschedule(saved.tasks) }
        return added
    }

    private func key(_ m: MailMessage) -> String { m.messageID.isEmpty ? m.id : m.messageID }

    private func findTasks(in list: [MailMessage], _ a: MailAccount) async throws -> [TaskItem] {
        let seen = Set(saved.scanned)
        let look = list.filter { !seen.contains(key($0)) && $0.category != .promotions && $0.category != .social && Classifier.mayHoldTask($0.subject) }.prefix(40)
        guard !look.isEmpty else { return [] }
        let bodies = try await MailService.bodies(Array(look), a)
        let finder = AppStore.finder
        var added: [TaskItem] = []
        for m in look {
            guard let body = bodies[m.id], !saved.scanned.contains(key(m)) else { continue }
            saved.scanned.append(key(m))
            guard let f = finder.find(subject: m.subject, body: body, received: m.date) else { continue }
            added.append(TaskItem(title: m.subject, kind: f.kind, due: f.due, amount: f.amount, currency: f.currency,
                                  account: a.label, note: "From \(m.sender)", sourceMessageID: key(m)))
        }
        saved.scanned = Array(saved.scanned.suffix(4000))
        saved.tasks += added
        return added
    }

    static var finder: TaskFinder {
        let order = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: .current) ?? "M/d"
        let local = Locale.current.currency?.identifier ?? "USD"
        return TaskFinder(dayFirst: (order.firstIndex(of: "d") ?? order.endIndex) < (order.firstIndex(of: "M") ?? order.endIndex),
                          dollar: ["USD", "CAD", "AUD", "NZD", "SGD", "HKD"].contains(local) ? local : "USD")
    }

    // MARK: Mail actions

    /// One group for each connection a job needs.
    private func groups(_ list: [MailMessage]) -> [(account: MailAccount, validity: UInt32, mail: [MailMessage])] {
        struct Key: Hashable { let account: UUID, validity: UInt32 }
        var out: [(account: MailAccount, validity: UInt32, mail: [MailMessage])] = []
        for (k, mail) in Dictionary(grouping: list, by: { Key(account: $0.accountID, validity: $0.uidValidity) }) {
            if let a = account(k.account) { out.append((account: a, validity: k.validity, mail: mail)) }
        }
        return out
    }

    /// Moves mail in one or more accounts, and returns the ids of what was moved.
    @discardableResult
    func act(_ list: [MailMessage], _ to: MailService.Destination) async -> Set<String> {
        guard !demo else { return [] }
        changing += 1
        var moves: [(IMAPClient.Move, MailAccount)] = [], moved: Set<String> = [], failed: String?
        for g in groups(list) {
            do {
                let move = try await MailService.move(g.mail.map(\.uid), validity: g.validity, to: to, g.account), left = Set(move.left)
                if move.count > 0 { moves.append((move, g.account)) }
                moved.formUnion(g.mail.filter { !left.contains($0.uid) }.map(\.id))
                if !left.isEmpty { failed = "\(left.count.formatted()) not moved, try them again later. \(move.problem ?? "")" }
            } catch { failed = "\(g.account.label): \(error.localizedDescription)" }
        }
        changing -= 1
        if !moved.isEmpty { forget(moved) }
        if moved.isEmpty { if let failed { notice = Notice(text: failed) } }
        else {
            let done = moves, what = moved.count == 1 ? "" : "\(moved.count.formatted()) emails "
            let text = to == .trash ? "\(what)moved to trash" : "\(what)archived"
            var words = text.prefix(1).uppercased() + String(text.dropFirst())
            if let failed { words += ". " + failed }
            notice = Notice(text: words) { [weak self] in
                for (move, a) in done { try await MailService.undo(move, a) }
                await self?.check()
            }
        }
        return moved
    }

    /// Marks mail as read or unread, and returns the ids of what was changed.
    @discardableResult
    func setSeen(_ list: [MailMessage], _ seen: Bool) async -> Set<String> {
        guard !demo else { return [] }
        var changed: Set<String> = []
        for g in groups(list) {
            do {
                try await MailService.setSeen(g.mail.map(\.uid), validity: g.validity, seen, g.account)
                changed.formUnion(g.mail.map(\.id))
            } catch { notice = Notice(text: "\(g.account.label): \(error.localizedDescription)") }
        }
        if !changed.isEmpty {
            // Changed in a copy, because every write to `saved` copies the whole list.
            var mail = saved.messages
            for i in mail.indices where changed.contains(mail[i].id) { mail[i].unread = !seen }
            saved.messages = mail
            persistMail()
        }
        return changed
    }

    func forget(_ ids: Set<String>) {
        if checking { gone.formUnion(ids) }
        saved.messages.removeAll { ids.contains($0.id) }
        persistMail()
    }

    // MARK: Tasks

    func save(_ t: TaskItem) {
        var t = t
        if t.stage == .done { t.doneAt = t.doneAt ?? Date() } else { t.doneAt = nil }
        if let i = saved.tasks.firstIndex(where: { $0.id == t.id }) { saved.tasks[i] = t } else { saved.tasks.append(t) }
        if let s = t.sourceMessageID, !saved.scanned.contains(s) { saved.scanned.append(s) }
        persist()
        Reminders.reschedule(saved.tasks)
    }

    func move(_ t: TaskItem, to stage: TaskStage) {
        var n = t; n.stage = stage
        save(n)
        notice = Notice(text: "Moved to \(stage.title)") { [weak self] in self?.save(t) }
    }

    func delete(_ t: TaskItem) {
        saved.tasks.removeAll { $0.id == t.id }
        persist()
        Reminders.reschedule(saved.tasks)
        notice = Notice(text: "Task deleted") { [weak self] in self?.save(t) }
    }

    func restore(_ url: URL) {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        do {
            let n = saved.restore(tasks: try JSONDecoder().decode([TaskItem].self, from: Data(contentsOf: url)))
            persist()
            Reminders.reschedule(saved.tasks)
            notice = Notice(text: n == 1 ? "1 task restored" : "\(n) tasks restored")
        } catch { notice = Notice(text: "That file is not a task backup.") }
    }

    func task(from m: MailMessage, body: String?) -> TaskItem {
        if let old = saved.tasks.first(where: { $0.sourceMessageID == key(m) }) { return old }
        let f = AppStore.finder.find(subject: m.subject, body: body ?? "", received: m.date)
        return TaskItem(title: m.subject, kind: f?.kind ?? (Classifier.isBill(m.subject) ? .payment : .other), due: f?.due, amount: f?.amount,
                        currency: f?.currency ?? Locale.current.currency?.identifier ?? "USD", account: account(m.accountID)?.label ?? "",
                        note: "From \(m.sender)", sourceMessageID: key(m))
    }
}

/// Reminders at 9 in the morning, the day before and the day a task is due.
enum Reminders {
    static func ask() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }

    static func reschedule(_ tasks: [TaskItem]) {
        let center = UNUserNotificationCenter.current(), cal = Calendar.current
        center.removeAllPendingNotificationRequests()
        var all: [(Date, UNNotificationRequest)] = []
        for t in tasks where t.stage != .done {
            guard let due = t.due else { continue }
            for (back, word) in [(1, "Due tomorrow"), (0, "Due today")] {
                guard let day = cal.date(byAdding: .day, value: -back, to: due),
                      let at = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day), at > Date() else { continue }
                let c = UNMutableNotificationContent()
                c.title = word; c.body = t.title; c.sound = .default
                let trigger = UNCalendarNotificationTrigger(dateMatching: cal.dateComponents([.year, .month, .day, .hour, .minute], from: at), repeats: false)
                all.append((at, UNNotificationRequest(identifier: "\(t.id)-\(back)", content: c, trigger: trigger)))
            }
        }
        // iOS keeps at most 64 pending reminders for an app.
        for (_, r) in all.sorted(by: { $0.0 < $1.0 }).prefix(60) { center.add(r) }
    }

    static func announce(_ added: [TaskItem]) {
        guard let first = added.first else { return }
        let c = UNMutableNotificationContent()
        c.title = added.count == 1 ? (first.kind == .payment ? "New payment due" : "New deadline") : "\(added.count) new tasks from your mail"
        c.body = first.title; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// Made-up data for screenshots. Used only when the app is started with `-demo`.
enum Demo {
    static var data: SavedData {
        let home = MailAccount(name: "Home", email: "sam@example.com", provider: .gmail, host: "imap.gmail.com", username: "sam@example.com")
        let work = MailAccount(name: "Office", email: "sam@work.example", provider: .other, host: "imap.work.example", username: "sam@work.example")
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today)! }
        func mail(_ i: UInt32, _ a: MailAccount, _ f: String, _ s: String, _ k: MailCategory, _ unread: Bool) -> MailMessage {
            MailMessage(accountID: a.id, uid: i, uidValidity: 1, messageID: "<\(i)@example>", fromName: f, fromAddress: "hello@example.com", subject: s,
                        date: Date().addingTimeInterval(-Double(i) * 5400), unread: unread, category: k)
        }
        let sale = (10..<240).map { mail(UInt32($0), home, "Shoe Shop", "Offer \($0 - 9): 30% off", .promotions, $0 % 3 == 0) }
        return .init(accounts: [home, work], messages: [
            mail(1, work, "Priya Shah", "January schedule: can you confirm?", .main, true),
            mail(2, home, "City Power", "Your electricity bill is ready", .bills, true),
            mail(3, home, "Alex Moreno", "Dinner on Saturday", .main, false),
            mail(4, work, "Facilities", "Office closed on January 1", .main, false),
            mail(5, home, "Shoe Shop", "30% off this weekend", .promotions, true),
        ] + sale, tasks: [
            TaskItem(title: "Your electricity bill is ready", kind: .payment, due: day(2), amount: 84.2, account: "Home", note: "From City Power"),
            TaskItem(title: "Credit card payment", kind: .payment, due: day(6), amount: 312.5, account: "Home"),
            TaskItem(title: "Water bill", kind: .payment, due: day(-2), amount: 41.75, account: "Home"),
            TaskItem(title: "Send signed contract", kind: .deadline, due: day(-1), account: "Office"),
            TaskItem(title: "Confirm January schedule", kind: .reply, due: day(0), account: "Office"),
            TaskItem(title: "Car insurance renewal", kind: .payment, stage: .doing, due: day(12), amount: 148, account: "Home"),
            TaskItem(title: "Internet bill", kind: .payment, stage: .done, due: day(-3), amount: 60, account: "Home", doneAt: Date()),
        ], lastCheck: Date())
    }
}
