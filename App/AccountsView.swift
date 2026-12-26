import SwiftUI
import MailCore

struct AccountsView: View {
    @EnvironmentObject var store: AppStore
    @State private var adding = false
    @State private var removing: MailAccount?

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
                Section("Checking for mail") {
                    Text("While the app is open, it checks every two minutes. When it is closed, it asks iOS for a check every hour, but iOS decides when that happens. Swiping the app away stops those checks until you open it again.").font(.subheadline)
                }
            }
            .navigationTitle("Accounts")
            .sheet(isPresented: $adding) { AddAccountView() }
            .confirmationDialog("Remove \(removing?.label ?? "this account") from the app?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove account", role: .destructive) { if let a = removing { store.remove(a) } }
            } message: { Text("Nothing is deleted from the mailbox. Its tasks stay on your board.") }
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
    @State private var host = ""
    @State private var username = ""
    @State private var port = "993"
    @State private var busy = false
    @State private var problem: String?

    private var help: (String, URL?) {
        switch provider {
        case .gmail: return ("Gmail needs an app password, not your normal one. Turn on 2-Step Verification for the account, then create an app password and paste it here.", URL(string: "https://myaccount.google.com/apppasswords"))
        case .icloud: return ("iCloud needs an app-specific password. Create one under Sign-In and Security.", URL(string: "https://account.apple.com"))
        case .yahoo: return ("Yahoo needs an app password. Create one under Account security.", URL(string: "https://login.yahoo.com/account/security"))
        case .other: return ("Ask your email provider or IT team for the IMAP server name. Microsoft 365 and Outlook.com accounts can't sign in this way.", nil)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Provider", selection: $provider) {
                        Text("Gmail").tag(MailProvider.gmail); Text("iCloud").tag(MailProvider.icloud)
                        Text("Yahoo").tag(MailProvider.yahoo); Text("Other").tag(MailProvider.other)
                    }
                    TextField("Email address", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(provider == .other ? "Password" : "App password", text: $password)
                    TextField("Name, such as Home or Office", text: $name)
                    if provider == .other {
                        TextField("IMAP server", text: $host).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Port", text: $port).keyboardType(.numberPad)
                        TextField("Username, if not the email address", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 8) {
                        if let problem { Text(problem).foregroundStyle(.red) }
                        Text(help.0)
                        if let u = help.1 { Link("Open the password page", destination: u).underline() }
                    }
                }
                Button { Task { await add() } } label: { if busy { HStack { ProgressView(); Text("Signing in…") } } else { Text("Sign in") } }
                    .disabled(busy || !email.contains("@") || password.isEmpty || (provider == .other && host.isEmpty))
            }
            .navigationTitle("Add account").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .interactiveDismissDisabled(busy)
        }
    }

    private func add() async {
        let mail = email.trimmingCharacters(in: .whitespaces).lowercased(), user = username.trimmingCharacters(in: .whitespaces)
        guard !store.saved.accounts.contains(where: { $0.email == mail }) else { problem = "That account is already here."; return }
        guard let p = Int(port), (1...65535).contains(p) else { problem = "Check the port. It is usually 993."; return }
        // Google shows app passwords in groups of four with spaces that are not part of them.
        let secret = provider == .other ? password : password.filter { !$0.isWhitespace }
        let a = MailAccount(name: name.trimmingCharacters(in: .whitespaces), email: mail, provider: provider,
                            host: provider == .other ? host.trimmingCharacters(in: .whitespaces) : provider.host,
                            port: provider == .other ? p : 993, username: provider == .other && !user.isEmpty ? user : mail)
        busy = true; problem = nil
        do { try await store.add(a, password: secret); await Reminders.ask(); dismiss() }
        catch { problem = error.localizedDescription }
        busy = false
    }
}
