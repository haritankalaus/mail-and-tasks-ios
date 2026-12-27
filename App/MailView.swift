import SwiftUI
import MailCore

struct MailView: View {
    @EnvironmentObject var store: AppStore
    @State private var account: UUID?
    @State private var unreadOnly = false
    @State private var text = ""
    @State private var results: [MailMessage]?
    @State private var searching = false
    @State private var problem: String?
    @State private var page = 0
    @State private var selecting = false
    @State private var picked: Set<String> = []
    @State private var working = false
    @State private var asking = false

    private var shown: [MailMessage] {
        (results ?? store.saved.messages.filter { $0.category == store.category })
            .filter { (account == nil || $0.accountID == account) && (!unreadOnly || $0.unread) }
    }

    var body: some View {
        let shown = self.shown, paging = Paging(count: shown.count, page: page), visible = Array(shown[paging.range])
        let chosen = selecting ? shown.filter { picked.contains($0.id) } : []
        NavigationStack {
            ScrollViewReader { scroll in
                List {
                    if results == nil {
                        categories.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).id("top")
                    }
                    ForEach(store.saved.accounts) { a in
                        if let p = store.problems[a.id] { Label("\(a.label): \(p)", systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.red) }
                    }
                    if let problem { Text(problem).font(.subheadline).foregroundStyle(.red) }
                    if let p = store.progress { Text(p).font(.subheadline).foregroundStyle(.secondary) }
                    if !visible.isEmpty { selectPage(visible, paged: paging.pages > 1) }
                    ForEach(visible) { m in
                        row(m)
                            .swipeActions(edge: .trailing) {
                                if !selecting {
                                    Button("Trash", role: .destructive) { Task { await act([m], .trash) } }
                                    Button("Archive") { Task { await act([m], .archive) } }.tint(.gray)
                                }
                            }
                            .swipeActions(edge: .leading) {
                                if !selecting { Button(m.unread ? "Read" : "Unread") { Task { await setSeen([m], m.unread) } }.tint(.blue) }
                            }
                    }
                    if paging.pages > 1 {
                        pager(paging).listRowSeparator(.hidden)
                    }
                    if searching || (store.checking && store.saved.messages.isEmpty) { ProgressView().frame(maxWidth: .infinity) }
                    else if shown.isEmpty {
                        Text(store.saved.accounts.isEmpty ? "Add a mail account under Accounts to see your mail here."
                             : results != nil ? "No mail matches that search." : "No \(unreadOnly ? "unread " : "")mail here from the last 12 months.")
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.plain)
                .onChange(of: page) { picked = []; scroll.scrollTo(results == nil ? "top" : visible.first?.id ?? "top", anchor: .top) }
            }
            .safeAreaInset(edge: .bottom) { if selecting { selectionBar(chosen, visible: visible, shown: shown) } }
            .confirmationDialog("Move \(chosen.count.formatted()) \(chosen.count == 1 ? "email" : "emails") to trash?", isPresented: $asking, titleVisibility: .visible) {
                Button("Move to trash", role: .destructive) { run { await act(chosen, .trash) } }
            } message: {
                if chosen.count > visible.count { Text("This includes emails on pages you are not looking at.") }
            }
            .navigationTitle(selecting ? "\(chosen.count.formatted()) selected" : "Mail")
            .navigationDestination(for: MailMessage.self) { MessageView(message: $0) }
            .toolbar {
                Button(selecting ? "Cancel" : "Select") { selecting.toggle(); picked = [] }.disabled(working || (!selecting && shown.isEmpty))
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
            .onChange(of: text) { _, t in if t.isEmpty { results = nil; problem = nil; restart() } }
            .onChange(of: store.category) { restart() }
            .onChange(of: account) { restart() }
            .onChange(of: unreadOnly) { restart() }
            // For the simulator screenshots.
            .task {
                guard CommandLine.arguments.contains("-select") else { return }
                store.category = .promotions
                try? await Task.sleep(for: .seconds(1))
                selecting = true; picked = Set(self.shown.prefix(100).map(\.id))
            }
            .refreshable { await Task { await store.check() }.value }
        }
    }

    private var categories: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            let counts = CategoryCounts(store.saved.messages, account: account)
            HStack {
                ForEach(MailCategory.allCases) { c in
                    let n = counts.unread[c] ?? 0
                    Button(n > 0 ? "\(c.title) \(n)" : c.title) { store.category = c }
                        .buttonStyle(.borderedProminent)
                        .tint(c == store.category ? Color.primary : Color(.secondarySystemFill))
                        .foregroundStyle(c == store.category ? Color(.systemBackground) : Color.primary)
                        .accessibilityAddTraits(c == store.category ? .isSelected : [])
                }
            }.padding(.horizontal)
        }
    }

    private func pager(_ paging: Paging) -> some View {
        HStack {
            Button("Previous") { page = paging.page - 1 }.disabled(!paging.hasPrevious)
            Spacer()
            Text("\(paging.range.lowerBound + 1)–\(paging.range.upperBound) of \(paging.count.formatted())").font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Next") { page = paging.page + 1 }.disabled(!paging.hasNext)
        }.buttonStyle(.bordered)
    }

    /// Picks only the emails on this page, so nothing the person hasn't seen is selected.
    private func selectPage(_ visible: [MailMessage], paged: Bool) -> some View {
        let count = visible.filter { picked.contains($0.id) }.count, all = selecting && count == visible.count
        return Button { selecting = true; picked = all ? [] : Set(visible.map(\.id)) } label: {
            HStack {
                Image(systemName: all ? "checkmark.square.fill" : count > 0 ? "minus.square.fill" : "square")
                    .font(.title2).foregroundStyle(count > 0 ? Color.primary : .secondary)
                Text(paged ? "Select the \(visible.count.formatted()) on this page" : "Select all \(visible.count.formatted())")
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(working).accessibilityAddTraits(all ? .isSelected : [])
    }

    @ViewBuilder private func row(_ m: MailMessage) -> some View {
        let label = MailRow(message: m, account: store.account(m.accountID)?.label ?? "")
        if selecting {
            let on = picked.contains(m.id)
            Button { if on { picked.remove(m.id) } else { picked.insert(m.id) } } label: {
                HStack {
                    Image(systemName: on ? "checkmark.square.fill" : "square").font(.title2).foregroundStyle(on ? Color.primary : .secondary)
                    label
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(working).accessibilityAddTraits(on ? .isSelected : [])
        } else {
            NavigationLink(value: m) { label }
        }
    }

    private func selectionBar(_ chosen: [MailMessage], visible: [MailMessage], shown: [MailMessage]) -> some View {
        VStack(spacing: 10) {
            HStack {
                // Offered only once the whole page is picked, since it reaches emails on other pages.
                if shown.count > visible.count, chosen.count >= visible.count, chosen.count < shown.count {
                    Button("Select all \(shown.count.formatted()) on every page") { picked = Set(shown.map(\.id)) }
                } else { Text("\(chosen.count.formatted()) selected").foregroundStyle(.secondary) }
                Spacer()
                if working { ProgressView(); Spacer() }
                Button("Clear") { picked = [] }.disabled(chosen.isEmpty)
            }.font(.subheadline)
            HStack {
                Button { run { await setSeen(chosen, true) } } label: { Text("Read").frame(maxWidth: .infinity) }
                Button { run { await setSeen(chosen, false) } } label: { Text("Unread").frame(maxWidth: .infinity) }
                Button(role: .destructive) { asking = true } label: { Text("Delete").frame(maxWidth: .infinity) }.tint(.red)
            }.buttonStyle(.bordered).disabled(chosen.isEmpty)
        }
        .disabled(working).padding().background(.bar)
    }

    /// Runs a job on the selected mail, then leaves selection.
    private func run(_ job: @escaping () async -> Void) {
        working = true
        Task { await job(); working = false; selecting = false; picked = [] }
    }

    private func restart() { page = 0; picked = [] }

    private func act(_ list: [MailMessage], _ to: MailService.Destination) async {
        let moved = await store.act(list, to)
        results?.removeAll { moved.contains($0.id) }
    }

    private func setSeen(_ list: [MailMessage], _ seen: Bool) async {
        let changed = await store.setSeen(list, seen)
        for i in (results ?? []).indices where changed.contains(results![i].id) { results![i].unread = !seen }
    }

    private func search() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, !store.demo else { return }
        searching = true; problem = nil; results = []; restart()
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

    private var date: String {
        let cal = Calendar.current, d = message.date
        if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
        if cal.isDate(d, equalTo: Date(), toGranularity: .year) { return d.formatted(.dateTime.day().month()) }
        return d.formatted(.dateTime.day().month().year())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if message.unread { Circle().fill(.blue).frame(width: 9, height: 9).accessibilityLabel("Unread") }
                Text(message.sender).fontWeight(message.unread ? .bold : .regular).lineLimit(1)
                Spacer()
                Text(date)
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
                if message.unread { await store.setSeen([message], true) }
            } catch { problem = error.localizedDescription }
        }
    }

    private func go(_ to: MailService.Destination) { Task { await store.act([message], to); dismiss() } }
}
