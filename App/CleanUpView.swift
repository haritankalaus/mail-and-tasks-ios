import SwiftUI
import MailCore

struct CleanUpView: View {
    @EnvironmentObject var store: AppStore
    @State private var account: UUID?
    @State private var months = 6
    @State private var unreadOnly = true
    @State private var social = false
    @State private var scan: MailService.Scan?
    @State private var scanned: MailAccount?
    @State private var keep: Set<String> = []
    @State private var busy: String?
    @State private var problem: String?
    @State private var asking = false
    @State private var job: Task<Void, Never>?

    private var chosen: MailAccount? { store.saved.accounts.first { $0.id == account } ?? store.saved.accounts.first }
    private var going: [MailService.Sender] { scan?.senders.filter { !keep.contains($0.id) } ?? [] }
    private var total: Int { going.reduce(0) { $0 + $1.uids.count } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let c = chosen {
                        Picker("Account", selection: Binding(get: { c.id }, set: { account = $0 })) { ForEach(store.saved.accounts) { Text($0.label).tag($0.id) } }
                        Picker("From the last", selection: $months) { Text("Month").tag(1); Text("6 months").tag(6); Text("Year").tag(12); Text("5 years").tag(60) }
                        Toggle("Unread mail only", isOn: $unreadOnly)
                        Toggle("Include social mail", isOn: $social)
                        Button("Find promotions") { find(c) }.disabled(busy != nil || store.demo)
                    } else { Text("Add a mail account under Accounts first.").foregroundStyle(.secondary) }
                } footer: { Text("Finding promotions changes nothing. Starred mail and anything that looks like a bill are always kept.") }

                if let busy { Section { HStack { ProgressView(); Text(busy) }; Button("Stop") { job?.cancel() } } }
                if let problem { Section { Text(problem).foregroundStyle(.red) } }

                if let scan, let a = scanned {
                    if scan.senders.isEmpty { Section { Text("No promotions found in \(a.label).") } }
                    else {
                        Section {
                            Button("Move \(total.formatted()) to trash", role: .destructive) { asking = true }.disabled(total == 0 || busy != nil)
                        } footer: { if scan.kept > 0 { Text("\(scan.kept.formatted()) that look like bills or account mail are kept.") } }
                        Section("Senders in \(a.label). Turn off the ones to keep.") {
                            ForEach(scan.senders) { s in
                                Toggle(isOn: Binding(get: { !keep.contains(s.id) }, set: { if $0 { keep.remove(s.id) } else { keep.insert(s.id) } })) {
                                    Text(s.name).lineLimit(1)
                                    Text("\(s.uids.count.formatted()) from \(s.address)").lineLimit(1)
                                }.disabled(busy != nil)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Clean up")
            .onChange(of: chosen?.id) { scan = nil; keep = [] }
            .confirmationDialog("Move \(total.formatted()) emails to trash?", isPresented: $asking, titleVisibility: .visible) {
                Button("Move to trash", role: .destructive) { trash() }
            } message: { Text("They stay in the account's trash until your mail provider empties it. Gmail does that after 30 days.") }
        }
    }

    private func find(_ a: MailAccount) {
        scan = nil; keep = []; problem = nil; busy = "Looking for promotions…"
        job = Task {
            do {
                let s = try await MailService.scan(a, months: months, unreadOnly: unreadOnly, social: social) { n in Task { @MainActor in if busy != nil { busy = "Read \(n.formatted()) senders…" } } }
                scan = s; scanned = a
            } catch { problem = Task.isCancelled ? "Stopped. Nothing was changed." : error.localizedDescription }
            busy = nil
        }
    }

    private func trash() {
        guard let a = scanned, let scan else { return }
        let uids = going.flatMap(\.uids), gone = Set(uids)
        problem = nil; busy = "Moving 0 of \(uids.count.formatted())…"
        UIApplication.shared.isIdleTimerDisabled = true
        job = Task {
            do {
                let move = try await MailService.move(uids, validity: scan.validity, to: .trash, a) { n in Task { @MainActor in if busy != nil { busy = "Moving \(n.formatted()) of \(uids.count.formatted())…" } } }
                let left = Set(move.left)
                store.forget(Set(store.saved.messages.filter { $0.accountID == a.id && gone.contains($0.uid) && !left.contains($0.uid) }.map(\.id)))
                if move.count > 0 { store.notice = .init(text: "Moved \(move.count.formatted()) to trash") { try await MailService.undo(move, a); await store.check() } }
                if !left.isEmpty {
                    problem = Task.isCancelled ? "Stopped. \(left.count.formatted()) emails were not moved."
                        : "\(left.count.formatted()) emails were not moved. Find promotions again to move them. \(move.problem ?? "")"
                }
                self.scan = nil
            } catch {
                problem = Task.isCancelled ? "Stopped. Nothing was moved." : error.localizedDescription
                self.scan = nil
                await store.check()
            }
            busy = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
