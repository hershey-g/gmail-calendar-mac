import AppKit
import WebKit
import Combine

/// Which app this build is, plus how it finds its sibling. All set per bundle in Info.plist.
enum Service: String {
    case mail, calendar

    static let current: Service = (info("HGService")).flatMap(Service.init(rawValue:)) ?? .mail

    var homeTitle: String { self == .mail ? "Go to Inbox" : "Go to Today" }
    var other: Service { self == .mail ? .calendar : .mail }

    /// URL scheme this app answers to, and the sibling's.
    var scheme: String { info(self == Service.current ? "HGScheme" : "HGSiblingScheme") ?? rawValue }
    var bundleID: String? { self == Service.current ? Bundle.main.bundleIdentifier : info("HGSiblingBundleID") }
    var appName: String {
        if self == Service.current {
            return (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "Mail"
        }
        return info("HGSiblingName") ?? (self == .mail ? "Mail for Gmail" : "Calendar for Google")
    }
}

private func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

enum AlertMode: String, Codable, CaseIterable, Identifiable {
    case important, all, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .important: return "Important only"
        case .all: return "All new mail"
        case .off: return "Off"
        }
    }
}

struct Account: Codable, Identifiable, Hashable {
    var id: String
    var label: String
    var email: String
    var storeID: UUID
    var alerts: AlertMode

    init(id: String = UUID().uuidString, label: String, email: String, storeID: UUID = UUID(), alerts: AlertMode = .important) {
        self.id = id; self.label = label; self.email = email; self.storeID = storeID; self.alerts = alerts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        email = try c.decode(String.self, forKey: .email)
        storeID = try c.decode(UUID.self, forKey: .storeID)
        alerts = try c.decodeIfPresent(AlertMode.self, forKey: .alerts) ?? .important
    }

    func url(for service: Service) -> URL {
        let e = email.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? email
        switch service {
        case .mail: return URL(string: "https://mail.google.com/mail/u/0/?authuser=\(e)")!
        case .calendar: return URL(string: "https://calendar.google.com/calendar/u/0/r?authuser=\(e)")!
        }
    }

    static func defaultLabel(for email: String) -> String {
        let domain = email.split(separator: "@").last.map(String.init)?.lowercased() ?? ""
        if domain.isEmpty || domain == "gmail.com" || domain == "googlemail.com" { return "Gmail" }
        let name = domain.split(separator: ".").first.map(String.init) ?? domain
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// Accounts live in a preferences suite both apps share, so adding one in either app adds it to both.
@MainActor
final class AccountStore: ObservableObject {
    static let shared = AccountStore()
    static let changed = Notification.Name("com.hersheyg.googleapps.accountsChanged")

    let defaults: UserDefaults
    @Published private(set) var accounts: [Account] = []

    private init() {
        let suite = info("HGSharedSuite") ?? "com.hersheyg.googleapps"
        defaults = UserDefaults(suiteName: suite) ?? .standard
        load()
        DistributedNotificationCenter.default().addObserver(forName: Self.changed, object: nil, queue: .main) { [weak self] n in
            guard (n.object as? String) != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.load() }
        }
    }

    func find(_ id: String) -> Account? { accounts.first { $0.id == id } }

    func load() {
        defaults.synchronize()
        guard let data = defaults.data(forKey: "accounts"),
              let list = try? JSONDecoder().decode([Account].self, from: data) else { accounts = []; return }
        if list != accounts { accounts = list }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(accounts) { defaults.set(data, forKey: "accounts") }
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(Self.changed, object: Bundle.main.bundleIdentifier,
                                                                     userInfo: nil, deliverImmediately: true)
    }

    @discardableResult
    func add(email raw: String, label rawLabel: String) -> Account? {
        let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@") else { return nil }
        if let existing = accounts.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame }) { return existing }
        let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let a = Account(label: label.isEmpty ? Account.defaultLabel(for: email) : label, email: email)
        accounts.append(a)
        save()
        return a
    }

    func update(_ a: Account) {
        guard let i = accounts.firstIndex(where: { $0.id == a.id }), accounts[i] != a else { return }
        accounts[i] = a
        save()
    }

    /// Sign-ins to wipe. Kept in the shared suite so the other app wipes its own copy too,
    /// even if it wasn't running when the account was removed.
    var removedStores: [UUID] {
        (defaults.stringArray(forKey: "removedStores") ?? []).compactMap(UUID.init(uuidString:))
    }

    func remove(_ id: String) {
        if let a = find(id) {
            let list = Set((defaults.stringArray(forKey: "removedStores") ?? []) + [a.storeID.uuidString])
            defaults.set(Array(list), forKey: "removedStores")
        }
        accounts.removeAll { $0.id == id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        save()
    }
}

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let service = Service.current
    let store = AccountStore.shared
    @Published var accountID: String? {
        didSet { UserDefaults.standard.set(accountID, forKey: "account") }
    }
    /// Unread inbox count per account id (mail app only).
    @Published private(set) var unread: [String: Int] = [:]
    @Published private(set) var panes: [String: WebPane] = [:]
    private var cancellables = Set<AnyCancellable>()

    private init() {
        accountID = UserDefaults.standard.string(forKey: "account")
    }

    var isReady = false
    var currentPane: WebPane? { accountID.flatMap { panes[$0] } }
    var accounts: [Account] { store.accounts }

    func bootstrap() {
        isReady = true
        syncPanes(store.accounts)
        purgeRemovedStores()
        store.$accounts
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] list in self?.syncPanes(list); self?.purgeRemovedStores() }
            .store(in: &cancellables)
    }

    /// Clears cookies and site data for removed accounts, then deletes the store.
    /// removeData works while a store is still referenced; remove(forIdentifier:) needs it unused, so retry it.
    static func wipe(_ store: WKWebsiteDataStore, id: UUID) async {
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        for attempt in 0..<5 {
            try? await Task.sleep(for: .seconds(2 + attempt * 3))
            if (try? await WKWebsiteDataStore.remove(forIdentifier: id)) != nil { return }
        }
    }

    private func purgeRemovedStores() {
        let live = Set(store.accounts.map(\.storeID))
        for id in store.removedStores where !live.contains(id) {
            Task {
                let existing = await WKWebsiteDataStore.allDataStoreIdentifiers
                guard existing.contains(id) else { return }
                await Self.wipe(WKWebsiteDataStore(forIdentifier: id), id: id)
            }
        }
    }

    /// Keeps one live web view per account; tears down (and forgets the sign-in of) removed accounts.
    private func syncPanes(_ list: [Account]) {
        let ids = Set(list.map(\.id))
        for (id, pane) in panes where !ids.contains(id) {
            Popup.closeAll(account: id)
            pane.webView.stopLoading()
            pane.webView.removeFromSuperview()
            panes[id] = nil
            unread[id] = nil
            let dataStore = pane.webView.configuration.websiteDataStore
            let storeID = pane.account.storeID
            Task { await Self.wipe(dataStore, id: storeID) }
        }
        for a in list where panes[a.id] == nil {
            panes[a.id] = WebPane(service: service, account: a, store: WKWebsiteDataStore(forIdentifier: a.storeID))
        }
        if accountID.map({ ids.contains($0) }) != true { accountID = list.first?.id }
        refreshBadge()
    }

    func select(_ id: String) {
        if accountID != id, panes[id] != nil { accountID = id }
    }

    func setUnread(_ n: Int, for account: String) {
        guard unread[account] != n else { return }
        unread[account] = n
        refreshBadge()
    }

    private func refreshBadge() {
        let total = unread.filter { panes[$0.key] != nil }.values.reduce(0, +)
        NSApp.dockTile.badgeLabel = total > 0 ? "\(total)" : nil
    }

    /// After signing in somewhere for an account, bring its pane back home if it's stranded.
    func sessionChanged(account: String) {
        guard let p = panes[account] else { return }
        if p.webView.url.flatMap(Links.service(for:)) != service && !p.webView.isLoading { p.reloadHome() }
    }

    /// Opens a Gmail/Calendar URL: here if it's ours, otherwise hands it to the sibling app.
    func route(_ url: URL, account: String, service target: Service) {
        guard target == service else {
            Sibling.open(url, account: account, service: target)
            return
        }
        select(account)
        panes[account]?.webView.load(URLRequest(url: url))
        (NSApp.delegate as? AppDelegate)?.showMain()
    }

    /// <scheme>://open?account=<id>&url=<encoded google url>
    func handleIncoming(_ url: URL) {
        guard url.scheme == service.scheme else { return }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let acct = items.first { $0.name == "account" }?.value.flatMap { store.find($0)?.id } ?? accountID
        guard let acct else { (NSApp.delegate as? AppDelegate)?.showMain(); return }
        if let raw = items.first(where: { $0.name == "url" })?.value, let target = URL(string: raw),
           target.scheme?.lowercased() == "https", Links.service(for: target) == service {
            route(target, account: acct, service: service)
        } else {
            select(acct)
            (NSApp.delegate as? AppDelegate)?.showMain()
        }
    }

    func openMessage(account: String, messageID: String) {
        select(account)
        let safe = messageID.filter { $0.isHexDigit }
        guard let wv = panes[account]?.webView, !safe.isEmpty else { return }
        if wv.url?.host == "mail.google.com" {
            wv.evaluateJavaScript("location.hash = '#all/\(safe)'")
        } else {
            wv.load(URLRequest(url: URL(string: "https://mail.google.com/mail/u/0/#all/\(safe)")!))
        }
    }
}

/// Hand-off between the mail and calendar apps.
@MainActor
enum Sibling {
    static func appURL(_ service: Service) -> URL? {
        service.bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    static func open(_ url: URL, account: String, service: Service) {
        let enc = url.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let acct = account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account
        guard let app = appURL(service), let link = URL(string: "\(service.scheme)://open?account=\(acct)&url=\(enc)") else {
            NSWorkspace.shared.open(url)
            return
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open([link], withApplicationAt: app, configuration: cfg)
    }

    static func launch(_ service: Service, account: String?) {
        let fallback = account.flatMap { AccountStore.shared.find($0) }?.url(for: service)
            ?? URL(string: service == .mail ? "https://mail.google.com" : "https://calendar.google.com")!
        guard let app = appURL(service) else { NSWorkspace.shared.open(fallback); return }
        let acct = (account ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open([URL(string: "\(service.scheme)://open?account=\(acct)")!], withApplicationAt: app, configuration: cfg)
    }
}
