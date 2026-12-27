import SwiftUI
import BackgroundTasks
import MailCore

@main
struct MailTasksApp: App {
    static let refreshID = "app.mailtasks.refresh"
    @StateObject private var store = AppStore.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView().environmentObject(store)
                .task(id: phase) {
                    // While the app is open, look for new mail every two minutes.
                    while phase == .active, !Task.isCancelled {
                        // A check that was interrupted a moment ago may still be ending.
                        while store.checking, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
                        await store.check()
                        try? await Task.sleep(for: .seconds(120))
                    }
                }
        }
        .onChange(of: phase) { _, now in if now == .background { MailTasksApp.schedule() } }
        .backgroundTask(.appRefresh(MailTasksApp.refreshID)) {
            await MailTasksApp.schedule()
            Reminders.announce(await AppStore.shared.check())
        }
    }

    /// Asks for a check in an hour. iOS picks the real time, and skips it if the app was swiped away.
    static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: refreshID)
        r.earliestBeginDate = Date().addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(r)
    }
}

extension Color { static let sun = Color(red: 1, green: 0.847, blue: 0.29) }

struct RootView: View {
    @EnvironmentObject var store: AppStore
    var body: some View {
        TabView(selection: $store.tab) {
            HomeView().tabItem { Label("Home", systemImage: "house") }.tag("home")
            TasksView().tabItem { Label("Tasks", systemImage: "checklist") }.tag("tasks")
            MailView().tabItem { Label("Mail", systemImage: "envelope") }.tag("mail")
            CleanUpView().tabItem { Label("Clean up", systemImage: "trash") }.tag("clean")
            AccountsView().tabItem { Label("Accounts", systemImage: "person.crop.circle") }.tag("accounts")
        }
        .tint(.primary)
        .overlay(alignment: .bottom) { NoticeBar().padding(.bottom, 60) }
    }
}

struct NoticeBar: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        if let n = store.notice {
            HStack {
                Text(n.text).font(.subheadline)
                Spacer()
                if let undo = n.undo {
                    Button("Undo") {
                        store.notice = nil
                        Task { do { try await undo() } catch { store.notice = .init(text: error.localizedDescription) } }
                    }.bold()
                }
            }
            .padding()
            .foregroundStyle(Color(.systemBackground))
            .background(Color.primary, in: RoundedRectangle(cornerRadius: 12))
            .tint(Color(.systemBackground))
            .padding(.horizontal)
            .task(id: n.id) {
                try? await Task.sleep(for: .seconds(7))
                if !Task.isCancelled, store.notice?.id == n.id { store.notice = nil }
            }
        }
    }
}
