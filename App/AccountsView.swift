import SwiftUI
import MailCore
import UniformTypeIdentifiers

struct Backup: Transferable {
    let tasks: [TaskItem]
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { try JSONEncoder().encode($0.tasks) }.suggestedFileName("Mail and tasks backup.json")
    }
}

struct AccountsView: View {
    @EnvironmentObject var store: AppStore
    @State private var adding = false
    @State private var removing: MailAccount?
    @State private var restoring = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(store.saved.accounts) { a in
                        VStack(alignment: .leading) {
                            Text(a.label).font(.headline)
                            if a.label != a.email { Text(a.email).font(.subheadline).foregroundStyle(.secondary) }
                            if let p = store.problems[a.id] { Text(p).font(.subheadline).foregroundStyle(.red) }
                        }.swipeActions { Button("Remove", role: .destructive) { removing = a } }
                    }
                    Button { adding = true } label: { Label("Add account", systemImage: "plus") }
                } footer: { Text("Your mail goes straight between this iPhone and your mail provider. Passwords stay in the iPhone's Keychain.") }
                Section {
                    ShareLink("Back up tasks", item: Backup(tasks: store.saved.tasks), preview: SharePreview("Task backup"))
                    Button { restoring = true } label: { Label("Restore tasks from a backup", systemImage: "square.and.arrow.down") }
                } header: { Text("Backup") } footer: { Text("Installing an update over the app keeps everything. Deleting the app erases its tasks, so save a backup to Files first. Backups don't include passwords.") }
                Section {
                    NavigationLink("Activity log") { LogView() }
                } footer: { Text("If something fails, share this log to get help. It has no passwords, email addresses or email contents.") }
                Section("Checking for mail") {
                    Text("While the app is open, it checks every two minutes. When it is closed, it asks iOS for a check every hour, but iOS decides when that happens. Swiping the app away stops those checks until you open it again.").font(.subheadline)
                }
            }
            .navigationTitle("Accounts")
            // "-add" opens the form for the simulator screenshots.
            .task { if CommandLine.arguments.contains("-add") { adding = true } }
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.json]) { if case .success(let u) = $0 { store.restore(u) } }
            .sheet(isPresented: $adding) { AddAccountView() }
            .confirmationDialog("Remove \(removing?.label ?? "this account") from the app?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove account", role: .destructive) { if let a = removing { store.remove(a) } }
            } message: { Text("Nothing is deleted from the mailbox. Its tasks stay on your board.") }
        }
    }
}

struct LogView: View {
    @State private var text = ""

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "Nothing here yet." : text).font(.caption.monospaced()).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .defaultScrollAnchor(.bottom)
        .navigationTitle("Activity log").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Copy") { UIPasteboard.general.string = text }.disabled(text.isEmpty)
            ShareLink(item: text).disabled(text.isEmpty)
        }
        .onAppear {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
            let log = MailService.log.text
            text = log.isEmpty ? "" : log + "\nBuild \(version), iOS \(UIDevice.current.systemVersion)"
        }
    }
}

struct AddAccountView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var provider: MailProvider = .gmail
    @State private var email = ""
    @State private var name = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var host = ""
    @State private var username = ""
    @State private var port = "993"
    @AppStorage("microsoftAppID") private var appID = ""
    @State private var busy = false
    @State private var problem: String?

    private var help: (String, URL?) {
        switch provider {
        case .gmail: return ("Gmail needs an app password, not your normal one. Turn on 2-Step Verification for the account, then create an app password. Google shows a 16-letter code. Copy it, come back here and paste it.", URL(string: "https://myaccount.google.com/apppasswords"))
        case .outlook: return ("Works for personal Outlook.com and work Microsoft 365 accounts. Microsoft shows its own sign-in page. The app ID comes from your one-time registration with Microsoft, and is the same for every Outlook account. Your company may need to approve the app.", nil)
        case .icloud: return ("iCloud needs an app-specific password. Create one under Sign-In and Security.", URL(string: "https://account.apple.com"))
        case .yahoo: return ("Yahoo needs an app password. Create one under Account security.", URL(string: "https://login.yahoo.com/account/security"))
        case .other: return ("Ask your email provider or IT team for the IMAP server name. For Microsoft 365 and Outlook.com, choose Outlook instead.", nil)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Provider", selection: $provider) {
                        Text("Gmail").tag(MailProvider.gmail); Text("Outlook").tag(MailProvider.outlook); Text("iCloud").tag(MailProvider.icloud)
                        Text("Yahoo").tag(MailProvider.yahoo); Text("Other").tag(MailProvider.other)
                    }
                    if provider == .outlook {
                        TextField("Microsoft app ID", text: $appID).textInputAutocapitalization(.never).autocorrectionDisabled()
                    } else {
                    TextField("Email address", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Group {
                            if showPassword { TextField(passwordLabel, text: $password) } else { SecureField(passwordLabel, text: $password) }
                        }.textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button(showPassword ? "Hide" : "Show") { showPassword.toggle() }.buttonStyle(.borderless)
                    }
                    PasteButton(payloadType: String.self) { copied in
                        guard let text = copied.first else { return }
                        Task { @MainActor in password = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                    }
                    }
                    TextField("Name, such as Home or Office", text: $name)
                    if provider == .other {
                        TextField("IMAP server", text: $host).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Port", text: $port).keyboardType(.numberPad)
                        TextField("Username, if not the email address", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(help.0)
                        if let u = help.1 { Link("Open the password page", destination: u).underline() }
                    }
                }
                Section {
                    Button { Task { await add() } } label: { if busy { HStack { ProgressView(); Text("Signing in…") } } else { Text("Sign in") } }
                        .disabled(busy)
                } footer: { if let problem { Text(problem).font(.subheadline).foregroundStyle(.red) } }
            }
            .navigationTitle("Add account").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .interactiveDismissDisabled(busy)
        }
    }

    private var passwordLabel: String { provider == .other ? "Password" : "App password" }

    private func add() async {
        if let missing = SignInCheck.missing(provider: provider, email: email, password: password, appID: appID, host: host) { problem = missing; return }
        if provider == .outlook { return await addOutlook() }
        let mail = email.trimmingCharacters(in: .whitespaces).lowercased(), user = username.trimmingCharacters(in: .whitespaces)
        guard !store.saved.accounts.contains(where: { $0.email == mail }) else { problem = "That account is already here."; return }
        guard let p = Int(port), (1...65535).contains(p) else { problem = "Check the port. It is usually 993."; return }
        // Google shows app passwords in groups of four with spaces that are not part of them.
        let secret = provider == .other ? password : password.filter { !$0.isWhitespace }
        let a = MailAccount(name: name.trimmingCharacters(in: .whitespaces), email: mail, provider: provider,
                            host: provider == .other ? host.trimmingCharacters(in: .whitespaces) : provider.host,
                            port: provider == .other ? p : 993, username: provider == .other && !user.isEmpty ? user : mail)
        busy = true; problem = nil
        do { try await store.add(a, secret: secret); await Reminders.ask(); dismiss() }
        catch { problem = error.localizedDescription }
        busy = false
    }

    private func addOutlook() async {
        busy = true; problem = nil
        defer { busy = false }
        do {
            let id = UUID()
            let signIn = try await Microsoft.shared.signIn(id, clientID: appID.trimmingCharacters(in: .whitespaces))
            guard !store.saved.accounts.contains(where: { $0.email == signIn.email }) else { problem = "\(signIn.email) is already here."; return }
            try await store.add(MailAccount(id: id, name: name.trimmingCharacters(in: .whitespaces), email: signIn.email, provider: .outlook,
                                            host: MailProvider.outlook.host, username: signIn.email), secret: signIn.refresh)
            await Reminders.ask()
            dismiss()
        } catch is CancellationError { problem = nil }
        catch { problem = error.localizedDescription }
    }
}
