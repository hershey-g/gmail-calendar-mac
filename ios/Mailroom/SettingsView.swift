import SwiftUI
import UserNotifications

struct SettingsView: View {
    @ObservedObject private var store = AccountStore.shared
    @ObservedObject private var push = PushClient.shared
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(store.accounts) { a in
                        NavigationLink(value: a.id) {
                            HStack(spacing: 12) {
                                AccountBadge(account: a, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(a.label)
                                    Text(a.email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onMove { store.move(from: $0, to: $1) }
                    Button {
                        adding = true
                    } label: {
                        Label("Add account", systemImage: "plus")
                    }
                } header: {
                    Text("Accounts")
                } footer: {
                    Text("Each account has its own sign-in. Drag to reorder (tap Edit).")
                }

                AlertsSection()

                Section {
                    Link(destination: URL(string: "https://hersheyg.com/?ref=mailroom-ios")!) {
                        Label("Built by Hersheyg", systemImage: "sparkles")
                    }
                } footer: {
                    Text("Mailroom \(version). Not affiliated with Google or Microsoft.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { id in AccountDetailView(accountID: id) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(isPresented: $adding) { AddAccountView() }
        }
    }
}

/// Pairing with the push server, notification permission, and per-account alerts.
private struct AlertsSection: View {
    @ObservedObject private var store = AccountStore.shared
    @ObservedObject private var push = PushClient.shared
    @State private var code = ""

    private var google: [Account] { store.accounts.filter(\.supportsPush) }

    var body: some View {
        Section {
            TextField("Server", text: $push.serverURL, prompt: Text(PushClient.defaultServer))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.URL)

            if !push.isPaired {
                HStack {
                    TextField("Pairing code", text: $code, prompt: Text("XXXX-XXXX-XXXX"))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Button("Pair") {
                        Task {
                            await push.pair(code: code)
                            if push.isPaired { code = "" }
                        }
                    }
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty || push.busy)
                }
            } else {
                permissionRow
                ForEach(google) { a in AccountAlertRow(account: a) }
                Button("Unpair this iPhone", role: .destructive) {
                    Task { await push.unpair() }
                }
            }

            if let m = push.message {
                Text(m).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Alerts")
        } footer: {
            if push.isPaired {
                Text("Alerts come for new unread mail in Primary only. The badge is your Primary unread count. Google accounts only.")
            } else {
                Text("To pair, run npm run pair-code in the push folder on your Mac and type the code here.")
            }
        }
    }

    @ViewBuilder private var permissionRow: some View {
        switch push.permission {
        case .denied:
            Button("Turn on notifications in iOS Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .notDetermined:
            Button("Allow notifications") { Task { await push.enableNotifications() } }
        default:
            EmptyView()
        }
    }
}

private struct AccountAlertRow: View {
    let account: Account
    @ObservedObject private var push = PushClient.shared

    private var alerts: Binding<Bool> {
        Binding(get: { AccountStore.shared.find(account.id)?.alerts ?? account.alerts },
                set: { on in
                    guard var a = AccountStore.shared.find(account.id) else { return }
                    a.alerts = on
                    AccountStore.shared.update(a)
                })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: alerts) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.label)
                    Text(statusText).font(.caption).foregroundStyle(statusColor)
                }
            }
            if push.status(for: account) != .connected {
                Button(push.status(for: account) == .reconnect ? "Reconnect alerts" : "Connect alerts") {
                    Task { await push.connect(account) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(push.busy)
            }
        }
        .padding(.vertical, 2)
    }

    private var statusText: String {
        switch push.status(for: account) {
        case .connected: return account.alerts ? "Connected" : "Connected, alerts off"
        case .reconnect: return "Google stopped access. Reconnect."
        case .notConnected: return "Not connected"
        }
    }

    private var statusColor: Color {
        switch push.status(for: account) {
        case .connected: return .secondary
        case .reconnect: return .orange
        case .notConnected: return .secondary
        }
    }
}

struct AccountDetailView: View {
    let accountID: String
    @ObservedObject private var store = AccountStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRemove = false

    private var account: Account? { store.find(accountID) }

    private func binding<T>(_ path: WritableKeyPath<Account, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { store.find(accountID)?[keyPath: path] ?? fallback },
                set: { v in
                    guard var a = store.find(accountID) else { return }
                    a[keyPath: path] = v
                    store.update(a)
                })
    }

    var body: some View {
        Form {
            if let a = account {
                Section {
                    TextField("Label", text: binding(\.label, a.label))
                    LabeledContent("Email", value: a.email)
                    LabeledContent("Type", value: a.provider.short)
                } footer: {
                    Text("The label shows in the account menu and on alerts.")
                }
                if a.supportsPush {
                    Section {
                        Toggle("Alerts", isOn: binding(\.alerts, a.alerts))
                    }
                }
                Section {
                    Button("Remove account", role: .destructive) { confirmRemove = true }
                } footer: {
                    Text("Signs this account out on this iPhone and deletes its data here. Nothing changes in the account itself.")
                }
            }
        }
        .navigationTitle(account?.label ?? "Account")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove \(account?.label ?? "this account")?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                store.remove(accountID)
                dismiss()
            }
        }
    }
}

struct AddAccountView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var label = ""
    @State private var provider: Provider = .google
    @State private var pickedByHand = false

    private var valid: Bool {
        let e = email.trimmingCharacters(in: .whitespaces)
        return e.contains("@") && e.contains(".") && !e.contains(" ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Email address", text: $email)
                        .keyboardType(.emailAddress)
                        .textContentType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Label", text: $label, prompt: Text(valid ? Account.defaultLabel(for: email) : "Work, Personal..."))
                }
                Section {
                    Picker("Type", selection: Binding(get: { provider }, set: { provider = $0; pickedByHand = true })) {
                        ForEach(Provider.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("Account type")
                } footer: {
                    Text("You'll sign in on Google's or Microsoft's own page next.")
                }
            }
            .navigationTitle("Add account")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: email) { _, new in
                if !pickedByHand, let guess = Provider.guess(for: new) { provider = guess }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        if let a = AccountStore.shared.add(email: email, label: label, provider: provider) {
                            AppModel.shared.select(a.id)
                            AppModel.shared.show(.mail, for: a.id)
                        }
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}
