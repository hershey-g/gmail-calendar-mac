import AppKit
import WebKit
import UserNotifications

struct FeedEntry {
    let id: String
    let subject: String
    let summary: String
    let author: String
    let messageID: String?
}

enum AtomFeed {
    static func parse(_ xml: String) -> (fullcount: Int?, entries: [FeedEntry])? {
        guard xml.contains("<feed"), let doc = try? XMLDocument(xmlString: xml, options: []),
              let root = doc.rootElement() else { return nil }
        func kids(_ e: XMLElement, _ name: String) -> [XMLElement] {
            (e.children ?? []).compactMap { $0 as? XMLElement }.filter { ($0.localName ?? $0.name) == name }
        }
        func text(_ e: XMLElement, _ name: String) -> String {
            kids(e, name).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let entries = kids(root, "entry").map { e -> FeedEntry in
            let author = kids(e, "author").first.map { a -> String in
                let n = text(a, "name"); return n.isEmpty ? text(a, "email") : n
            } ?? ""
            let href = kids(e, "link").first?.attribute(forName: "href")?.stringValue
            let mid = href.flatMap { URLComponents(string: $0)?.queryItems?.first(where: { $0.name == "message_id" })?.value }
            return FeedEntry(id: text(e, "id"), subject: text(e, "title"), summary: text(e, "summary"),
                             author: author, messageID: mid)
        }
        return (Int(text(root, "fullcount")), entries)
    }
}

/// Watches one account's mail with that account's own signed-in session.
/// Gmail: the Atom feed. Outlook: the Outlook module (cached token, then page fallbacks).
/// Drives the unread badge and the new-mail alerts (Important/Focused only, all, or off, per account).
@MainActor
final class MailWatcher {
    let accountID: String
    let pane: WebPane
    private var timer: Timer?
    private var polling = false
    private var lastPoll = Date.distantPast
    private var importantPath = "/mail/u/0/feed/atom/%5Eiim"   // ^iim = Gmail's Important marker
    private let primaryPath = "/mail/u/0/feed/atom/%5Esmartlabel_personal"   // the Primary tab
    /// Outlook only: whether the message list route works. When it doesn't, Outlook's own web notifications stand in.
    private(set) var outlookListWorks = false

    init(pane: WebPane) {
        self.pane = pane
        self.accountID = pane.account.id
    }

    private var account: Account? { AccountStore.shared.find(accountID) }

    func start() {
        // Every 20s, so sign-in codes arrive quickly.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trigger() }
        }
        // Gmail retitles the page "Inbox (13) - ..." whenever unread changes. That number is the badge.
        pane.onTitleChange = { [weak self] in
            guard let self else { return }
            if self.pane.account.provider == .google, let n = Self.inboxCount(fromTitle: self.pane.webView.title) {
                AppModel.shared.setUnread(n, for: self.accountID)
            }
            if Date().timeIntervalSince(self.lastPoll) > 4 { self.trigger() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in self?.trigger() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pane.onTitleChange = nil
    }

    func trigger() { Task { await poll() } }

    /// "Inbox (1,204) - x@y.com - Gmail" -> 1204, "Inbox - ..." -> 0, anything else -> nil.
    static func inboxCount(fromTitle title: String?) -> Int? {
        // Only the inbox view's own title, never an email whose subject happens to start with "Inbox".
        guard let first = title?.components(separatedBy: " - ").first else { return nil }
        if first == "Inbox" { return 0 }
        guard first.hasPrefix("Inbox ("), first.hasSuffix(")") else { return nil }
        let digits = first.dropFirst("Inbox (".count).dropLast()
        guard !digits.isEmpty, digits.allSatisfy({ $0.isNumber || $0 == "," }) else { return nil }
        return Int(digits.filter(\.isNumber))
    }

    private func fetch(_ path: String) async -> String? {
        let js = """
        const r = await fetch(path, {credentials: 'include', cache: 'no-store'});
        if (!r.ok) return null;
        return await r.text();
        """
        let result = try? await pane.webView.callAsyncJavaScript(js, arguments: ["path": path], in: nil, contentWorld: .defaultClient)
        return result as? String
    }

    private func importantFeed() async -> (fullcount: Int?, entries: [FeedEntry])? {
        if let f = await fetch(importantPath).flatMap(AtomFeed.parse) { return f }
        guard importantPath.hasSuffix("%5Eiim") else { return nil }
        importantPath = "/mail/u/0/feed/atom/important"
        return await fetch(importantPath).flatMap(AtomFeed.parse)
    }

    /// One shape for both providers.
    struct Item { let id: String; let sender: String; let subject: String; let preview: String; let messageID: String?; let link: URL? }

    func poll() async {
        guard !polling, let account else { return }
        let host = pane.webView.url?.host ?? ""
        let signedIn = account.provider == .google ? host == "mail.google.com" : pane.webView.url.map(Links.isOutlookHost) == true
        guard signedIn else { return }
        polling = true
        lastPoll = Date()
        defer { polling = false }

        let mode = account.alerts
        var items: [Item]?
        var codeIDs = Set<String>()
        if account.provider == .google {
            // Badge: unread in the Primary tab only (Gmail's "^smartlabel_personal" label).
            let primary = await fetch(primaryPath).flatMap(AtomFeed.parse)
            // Gmail's own "Inbox (15)" title counts unread Primary conversations in the inbox (or the whole
            // inbox when tabs are off). The Primary feed's count also includes archived mail, so it's the fallback.
            if let n = Self.inboxCount(fromTitle: pane.webView.title) {
                AppModel.shared.setUnread(n, for: accountID)
            } else if let n = primary?.fullcount {
                AppModel.shared.setUnread(n, for: accountID)
            }
            // The whole inbox (every tab): sign-in codes often land in Updates, not Primary.
            let inbox = await fetch("/mail/u/0/feed/atom").flatMap(AtomFeed.parse)
            if let inbox {
                codeIDs = scanForCodes(inbox.entries.map { Item(id: $0.id, sender: $0.author, subject: $0.subject,
                                                                 preview: $0.summary, messageID: $0.messageID, link: nil) },
                                       account: account)
            }
            let feed: (fullcount: Int?, entries: [FeedEntry])?
            switch mode {
            case .off: feed = nil
            case .primary: feed = primary ?? inbox
            case .important: feed = await importantFeed()
            case .all: feed = inbox
            }
            items = feed?.entries.map { Item(id: $0.id, sender: $0.author, subject: $0.subject, preview: $0.summary,
                                             messageID: $0.messageID, link: nil) }
        } else {
            if let n = await Outlook.unreadCount(in: pane.webView) { AppModel.shared.setUnread(n, for: accountID) }
            let list = await Outlook.recentUnread(in: pane.webView, max: 25)
            outlookListWorks = list != nil
            if let list {
                codeIDs = scanForCodes(list.map { Item(id: $0.id, sender: $0.sender, subject: $0.subject, preview: $0.preview,
                                                       messageID: nil, link: $0.link) }, account: account)
            }
            if mode != .off {
                items = list?.filter { !mode.isFiltered || $0.important }.map {
                    Item(id: $0.id, sender: $0.sender, subject: $0.subject, preview: $0.preview, messageID: nil, link: $0.link)
                }
            }
        }
        guard mode != .off, let items else { return }

        // Seen-list per mode, so switching modes never replays old mail.
        let key = "seen\(mode.rawValue.capitalized).\(accountID)"
        let modeKey = "alertMode.\(accountID)"
        if UserDefaults.standard.string(forKey: modeKey) != mode.rawValue {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.set(mode.rawValue, forKey: modeKey)
        }
        let stored = UserDefaults.standard.stringArray(forKey: key)
        var seen = Set(stored ?? [])
        let ids = items.map(\.id)
        defer { UserDefaults.standard.set(Array(seen), forKey: key) }
        guard stored != nil else { seen = Set(ids); return }       // first run: learn what's there, don't spam

        let fresh = items.filter { !seen.contains($0.id) && !codeIDs.contains($0.id) }   // a code email already alerted
        seen.formUnion(ids)
        if seen.count > 500 { seen = Set(ids) }
        if !fresh.isEmpty { notify(fresh, account: account, mode: mode) }
    }

    /// New emails carrying a sign-in code: copied and alerted, whatever this account's alert setting.
    /// Returns the ids of those emails so the normal new-mail alert skips them.
    private func scanForCodes(_ items: [Item], account: Account) -> Set<String> {
        let key = "seenCodes.\(accountID)"
        let stored = UserDefaults.standard.stringArray(forKey: key)
        let ids = items.map(\.id)
        defer {
            let now = Set(ids)
            UserDefaults.standard.set(Array((ids + (stored ?? []).filter { !now.contains($0) }).prefix(300)), forKey: key)
        }
        guard let stored else { return [] }                       // first run: only mail that arrives from now on
        let seen = Set(stored)
        let tag = AppModel.shared.accounts.count > 1 ? account.label : nil
        var hits = Set<String>()
        for item in items where !seen.contains(item.id) {
            if VerificationCodes.handle(sender: item.sender, subject: item.subject, preview: item.preview,
                                        accountID: account.id, accountLabel: tag) {
                hits.insert(item.id)
            }
        }
        return hits
    }

    private func notify(_ entries: [Item], account: Account, mode: AlertMode) {
        let center = UNUserNotificationCenter.current()
        let tag = AppModel.shared.accounts.count > 1 ? " · \(account.label)" : ""
        if entries.count > 4 {
            let c = UNMutableNotificationContent()
            let what = account.provider.isMicrosoft ? (mode.isFiltered ? "focused" : "new")
                : (mode == .important ? "important" : "new")
            c.title = "\(entries.count) \(what) emails\(tag)"
            c.body = Array(Set(entries.map(\.sender))).prefix(5).joined(separator: ", ")
            c.sound = .default
            c.threadIdentifier = account.id
            c.userInfo = ["account": account.id, "message": ""]
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            return
        }
        for e in entries {
            let c = UNMutableNotificationContent()
            c.title = (e.sender.isEmpty ? "New email" : e.sender) + tag
            c.subtitle = e.subject.isEmpty ? "(no subject)" : e.subject
            c.body = e.preview
            c.sound = .default
            c.threadIdentifier = account.id
            c.userInfo = ["account": account.id, "message": e.messageID ?? "", "link": e.link?.absoluteString ?? ""]
            center.add(UNNotificationRequest(identifier: "\(account.id)-\(e.id)", content: c, trigger: nil))
        }
    }
}
