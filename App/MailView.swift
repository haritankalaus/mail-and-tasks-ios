import SwiftUI
import MailCore

struct MailView: View {
    @EnvironmentObject var store: AppStore
    @State private var category: MailCategory = .main
    @State private var account: UUID?
    @State private var unreadOnly = false
    @State private var text = ""
    @State private var results: [MailMessage]?
    @State private var searching = false
    @State private var problem: String?

    private var shown: [MailMessage] {
        (results ?? store.saved.messages.filter { $0.category == category })
            .filter { (account == nil || $0.accountID == account) && (!unreadOnly || $0.unread) }
    }

    var body: some View {
        NavigationStack {
            List {
                if results == nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(MailCategory.allCases) { c in
                                let n = store.saved.messages.filter { $0.category == c && $0.unread && (account == nil || $0.accountID == account) }.count
                                Button(n > 0 ? "\(c.title) \(n)" : c.title) { category = c }
                                    .buttonStyle(.borderedProminent)
                                    .tint(c == category ? Color.primary : Color(.secondarySystemFill))
                                    .foregroundStyle(c == category ? Color(.systemBackground) : Color.primary)
                                    .accessibilityAddTraits(c == category ? .isSelected : [])
                            }
                        }.padding(.horizontal)
                    }.listRowInsets(EdgeInsets()).listRowSeparator(.hidden)
                }
                ForEach(store.saved.accounts) { a in
                    if let p = store.problems[a.id] { Label("\(a.label): \(p)", systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.red) }
                }
                if let problem { Text(problem).font(.subheadline).foregroundStyle(.red) }
                ForEach(shown) { m in
                    NavigationLink(value: m) { MailRow(message: m, account: store.account(m.accountID)?.label ?? "") }
                        .swipeActions(edge: .trailing) {
                            Button("Trash", role: .destructive) { act(m, .trash) }
                            Button("Archive") { act(m, .archive) }.tint(.gray)
                        }
                        .swipeActions(edge: .leading) { Button(m.unread ? "Read" : "Unread") { Task { await store.setSeen(m, m.unread) } }.tint(.blue) }
                }
                if searching || (store.checking && store.saved.messages.isEmpty) { ProgressView().frame(maxWidth: .infinity) }
                else if shown.isEmpty {
                    Text(store.saved.accounts.isEmpty ? "Add a mail account under Accounts to see your mail here."
                         : results != nil ? "No mail matches that search." : "No \(unreadOnly ? "unread " : "")mail here from the last 30 days.")
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.plain)
            .navigationTitle("Mail")
            .navigationDestination(for: MailMessage.self) { MessageView(message: $0) }
            .toolbar {
                Menu {
                    Picker("Account", selection: $account) {
                        Text("All accounts").tag(UUID?.none)
                        ForEach(store.saved.accounts) { Text($0.label).tag(UUID?.some($0.id)) }
                    }
                    Toggle("Unread only", isOn: $unreadOnly)
                } label: { Label(account.flatMap { store.account($0)?.label } ?? "All accounts", systemImage: "line.3.horizontal.decrease").labelStyle(.titleAndIcon) }
            }
            .searchable(text: $text, prompt: "Search all mail in the inbox")
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: text) { _, t in if t.isEmpty { results = nil; problem = nil } }
            .refreshable { await store.check() }
        }
    }

    private func act(_ m: MailMessage, _ to: MailService.Destination) {
        Task { await store.act(m, to); if !store.demo { results?.removeAll { $0.id == m.id } } }
    }

    private func search() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !store.demo else { return }
        searching = true; problem = nil; results = []
        for a in store.saved.accounts {
            do {
                let found = try await MailService.search(a, q)
                guard text.trimmingCharacters(in: .whitespaces) == q else { searching = false; return }
                results = ((results ?? []) + found).sorted { $0.date > $1.date }
            } catch { problem = "\(a.label): \(error.localizedDescription)" }
        }
        searching = false
    }
}

struct MailRow: View {
    let message: MailMessage
    let account: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if message.unread { Circle().fill(.blue).frame(width: 9, height: 9).accessibilityLabel("Unread") }
                Text(message.sender).fontWeight(message.unread ? .bold : .regular).lineLimit(1)
                Spacer()
                Text(Calendar.current.isDateInToday(message.date) ? message.date.formatted(date: .omitted, time: .shortened) : message.date.formatted(.dateTime.day().month()))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Text(message.subject).fontWeight(message.unread ? .semibold : .regular).lineLimit(2)
            Text(account).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct MessageView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let message: MailMessage
    @State private var text: String?
    @State private var problem: String?
    @State private var editing: TaskItem?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(message.subject).font(.title2.bold())
                Text("\(message.sender) (\(message.fromAddress))\n\(message.date.formatted())").font(.subheadline).foregroundStyle(.secondary)
                Button("Make task") { editing = store.task(from: message, body: text) }
                    .buttonStyle(.borderedProminent).foregroundStyle(Color(.systemBackground))
                Divider()
                if let problem { Text(problem).foregroundStyle(.red) }
                else if let text { Text(text.isEmpty ? "This email has no text." : text).textSelection(.enabled) }
                else { ProgressView() }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { go(.archive) } label: { Label("Archive", systemImage: "archivebox") }
            Button { go(.trash) } label: { Label("Move to trash", systemImage: "trash") }
        }
        .sheet(item: $editing) { TaskEditor(task: $0) }
        .task {
            if store.demo { text = "This is a made-up email."; return }
            guard text == nil, let a = store.account(message.accountID) else { return }
            do {
                text = try await MailService.body(message, a)
                if message.unread { await store.setSeen(message, true) }
            } catch { problem = error.localizedDescription }
        }
    }

    private func go(_ to: MailService.Destination) { Task { await store.act(message, to); dismiss() } }
}
