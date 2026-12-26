import SwiftUI
import MailCore

func daysAway(_ d: Date) -> Int {
    let c = Calendar.current
    return c.dateComponents([.day], from: c.startOfDay(for: Date()), to: c.startOfDay(for: d)).day ?? 0
}

func dueText(_ d: Date) -> String {
    switch daysAway(d) {
    case ..<(-1): return "\(-daysAway(d)) days late"
    case -1: return "1 day late"
    case 0: return "Due today"
    case 1: return "Due tomorrow"
    case 2...7: return "Due in \(daysAway(d)) days"
    default: return "Due " + d.formatted(.dateTime.day().month())
    }
}

struct TasksView: View {
    @EnvironmentObject var store: AppStore
    @State private var stage: TaskStage = .todo
    @State private var kind: TaskKind?
    @State private var editing: TaskItem?

    private var shown: [TaskItem] {
        let l = store.saved.tasks.filter { $0.stage == stage && (kind == nil || $0.kind == kind) }
        return stage == .done ? l.sorted { ($0.doneAt ?? .distantPast) > ($1.doneAt ?? .distantPast) }
            : l.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }
    private func count(_ s: TaskStage) -> Int { store.saved.tasks.filter { $0.stage == s && (kind == nil || $0.kind == kind) }.count }

    var body: some View {
        NavigationStack {
            List {
                Section { DueBanner(tasks: store.saved.tasks) }
                    .listRowBackground(Color.sun)
                Section {
                    Picker("Stage", selection: $stage) {
                        ForEach(TaskStage.allCases) { Text("\($0.title) \(count($0))").tag($0) }
                    }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                Section {
                    ForEach(shown) { t in
                        TaskRow(task: t).contentShape(Rectangle()).onTapGesture { editing = t }
                            .accessibilityAddTraits(.isButton)
                            .swipeActions(edge: .trailing) { Button("Delete", role: .destructive) { store.delete(t) } }
                            .swipeActions(edge: .leading) {
                                if t.stage != .done { Button(t.kind == .payment ? "Paid" : "Done") { store.move(t, to: .done) }.tint(.green) }
                                if t.stage != .todo { Button("To do") { store.move(t, to: .todo) } }
                            }
                    }
                    if shown.isEmpty {
                        Text(store.saved.tasks.isEmpty ? "Bills and deadlines found in your mail show up here. You can also add your own."
                             : stage == .todo ? "Nothing to do here." : stage == .doing ? "Nothing in progress." : "Nothing finished yet.")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if let d = store.saved.lastCheck { Text("Mail last checked \(d.formatted(date: .abbreviated, time: .shortened))") }
                }
            }
            .navigationTitle("Tasks")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Category", selection: $kind) {
                            Text("All tasks").tag(TaskKind?.none)
                            ForEach(TaskKind.allCases) { Text($0.title).tag(TaskKind?.some($0)) }
                        }
                    } label: { Label(kind?.title ?? "All", systemImage: "line.3.horizontal.decrease").labelStyle(.titleAndIcon) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { editing = TaskItem(title: "", kind: kind ?? .other, currency: Locale.current.currency?.identifier ?? "USD") } label: { Label("Add task", systemImage: "plus") }
                }
            }
            .refreshable { await store.check() }
            .sheet(item: $editing) { TaskEditor(task: $0) }
        }
    }
}

struct DueBanner: View {
    let tasks: [TaskItem]

    var body: some View {
        let pays = tasks.filter { $0.kind == .payment && $0.stage != .done && $0.due.map { daysAway($0) <= 30 } == true }
            .sorted { $0.due! < $1.due! }
        let sums = Dictionary(grouping: pays.filter { $0.amount != nil }, by: \.currency)
            .map { c, l in l.reduce(Decimal(0)) { $0 + ($1.amount ?? 0) }.formatted(.currency(code: c)) }.sorted()
        let blank = pays.filter { $0.amount == nil }.count
        VStack(alignment: .leading, spacing: 4) {
            Text("Payments due in 30 days").font(.subheadline)
            Text(sums.isEmpty ? (pays.isEmpty ? "None" : "\(pays.count)") : sums.joined(separator: " + "))
                .font(.system(size: 42, weight: .heavy)).minimumScaleFactor(0.5).lineLimit(2)
            if let n = pays.first, let d = n.due {
                Text("Next: \(n.title). \(dueText(d))." + (blank > 0 && !sums.isEmpty ? " \(blank) without an amount." : "")).font(.subheadline)
            }
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct TaskRow: View {
    @EnvironmentObject var store: AppStore
    let task: TaskItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.title).font(.headline)
            HStack(spacing: 10) {
                if let a = task.amount { Text(a.formatted(.currency(code: task.currency))).bold() }
                if let d = task.due {
                    Text(task.stage == .done ? "Was due " + d.formatted(.dateTime.day().month()) : dueText(d))
                        .foregroundStyle(task.stage != .done && daysAway(d) < 0 ? Color.red : .secondary)
                }
                Text(task.account.isEmpty ? task.kind.title : task.account).foregroundStyle(.secondary).lineLimit(1)
            }.font(.subheadline)
            HStack {
                if task.stage == .todo { Button("Start") { store.move(task, to: .doing) }.buttonStyle(.bordered) }
                if task.stage != .done {
                    Button(task.kind == .payment ? "Paid" : "Done") { store.move(task, to: .done) }
                        .buttonStyle(.borderedProminent).tint(.primary).foregroundStyle(Color(.systemBackground))
                } else { Button("Reopen") { store.move(task, to: .todo) }.buttonStyle(.bordered) }
            }
        }.padding(.vertical, 4)
    }
}

struct TaskEditor: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State var task: TaskItem
    @State private var amount = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Task", text: $task.title, axis: .vertical)
                    Picker("Category", selection: $task.kind) { ForEach(TaskKind.allCases) { Text($0.title).tag($0) } }
                    Picker("Stage", selection: $task.stage) { ForEach(TaskStage.allCases) { Text($0.title).tag($0) } }
                }
                Section {
                    Toggle("Due date", isOn: Binding(get: { task.due != nil }, set: { task.due = $0 ? Calendar.current.startOfDay(for: Date()) : nil }))
                    if let d = task.due { DatePicker("Due", selection: Binding(get: { d }, set: { task.due = $0 }), displayedComponents: .date) }
                    HStack {
                        TextField("Amount", text: $amount).keyboardType(.decimalPad)
                        TextField("USD", text: $task.currency).frame(width: 64).textInputAutocapitalization(.characters).autocorrectionDisabled()
                    }
                } footer: { if let problem { Text(problem).foregroundStyle(.red) } }
                Section { TextField("Account", text: $task.account); TextField("Notes", text: $task.note, axis: .vertical) }
                if store.saved.tasks.contains(where: { $0.id == task.id }) {
                    Button("Delete task", role: .destructive) { store.delete(task); dismiss() }
                }
            }
            .navigationTitle("Task").navigationBarTitleDisplayMode(.inline)
            .onAppear { amount = task.amount.map { $0.formatted(.number.grouping(.never)) } ?? "" }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(task.title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func save() {
        let raw = amount.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { task.amount = nil } else if let v = try? Decimal(raw, format: .number), v >= 0 { task.amount = v } else { problem = "Enter the amount as a number."; return }
        task.currency = task.currency.uppercased()
        guard task.currency.range(of: "^[A-Z]{3}$", options: .regularExpression) != nil else { problem = "Use a three-letter currency, such as USD."; return }
        store.save(task)
        dismiss()
    }
}
