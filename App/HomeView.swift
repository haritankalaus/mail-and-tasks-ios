import SwiftUI
import MailCore

struct HomeView: View {
    @EnvironmentObject var store: AppStore
    @State private var editing: TaskItem?

    var body: some View {
        let pay = PendingPayments(store.saved.tasks)
        NavigationStack {
            List {
                Section { PendingBanner(pay: pay) }.listRowBackground(Color.sun)
                if pay.all.isEmpty {
                    Section { Text("No pending payments. Bills found in your mail show up here until you mark them paid.").foregroundStyle(.secondary) }
                }
                payments("Past due", pay.late)
                payments("Upcoming", pay.upcoming)
                payments("No due date", pay.undated)
                Section {
                    let counts = CategoryCounts(store.saved.messages)
                    ForEach(MailCategory.allCases) { c in
                        let total = counts.total[c] ?? 0, unread = counts.unread[c] ?? 0
                        Button { store.category = c; store.tab = "mail" } label: {
                            HStack {
                                Text(c.title).foregroundStyle(.primary)
                                Spacer()
                                Text("\(unread.formatted()) unread").bold(unread > 0)
                                Text("of \(total.formatted())").foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                } header: { Text("Mail in the last 12 months") } footer: {
                    if let p = store.progress { Text(p) }
                    else if store.checking { Text("Checking mail…") }
                    else if let d = store.saved.lastCheck { Text("Last checked \(d.formatted(date: .abbreviated, time: .shortened))") }
                    else { Text("Add a mail account under Accounts to fill this in.") }
                }
            }
            .navigationTitle("Home")
            .refreshable { await Task { await store.check() }.value }
            .sheet(item: $editing) { TaskEditor(task: $0) }
        }
    }

    @ViewBuilder private func payments(_ title: String, _ list: [TaskItem]) -> some View {
        if !list.isEmpty {
            Section(title) {
                ForEach(list) { t in
                    TaskRow(task: t).contentShape(Rectangle()).onTapGesture { editing = t }.accessibilityAddTraits(.isButton)
                }
            }
        }
    }
}

struct PendingBanner: View {
    let pay: PendingPayments

    private func money(_ l: [TaskItem]) -> String {
        PendingPayments.totals(l).map { $0.amount.formatted(.currency(code: $0.currency)) }.joined(separator: " + ")
    }

    var body: some View {
        let sum = money(pay.all), late = money(pay.late), blank = pay.all.filter { $0.amount == nil }.count
        VStack(alignment: .leading, spacing: 4) {
            Text("Pending payments").font(.subheadline)
            Text(!sum.isEmpty ? sum : pay.all.isEmpty ? "None" : "\(pay.all.count)")
                .font(.system(size: 42, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(2)
            if !pay.late.isEmpty { Text("\(pay.late.count) past due" + (late.isEmpty ? "" : ", \(late)")).font(.subheadline.bold()) }
            if blank > 0, !sum.isEmpty { Text("\(blank) without an amount").font(.subheadline) }
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
