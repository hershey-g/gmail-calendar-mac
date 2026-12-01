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

/// Watches one account's mail through Gmail's Atom feed, using the web view's own signed-in session.
/// Drives the unread badge and the new-mail alerts (Important only, all, or off, per account).
@MainActor
final class MailWatcher {
    let accountID: String
    let pane: WebPane
    private var timer: Timer?
    private var polling = false
    private var lastPoll = Date.distantPast
    private var importantPath = "/mail/u/0/feed/atom/%5Eiim"   // ^iim = Gmail's Important marker

    init(pane: WebPane) {
        self.pane = pane
        self.accountID = pane.account.id
    }

    private var account: Account? { AccountStore.shared.find(accountID) }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trigger() }
        }
        // Gmail retitles the page "Inbox (13) - ..." whenever unread changes. That number is the badge.
        pane.onTitleChange = { [weak self] in
            guard let self else { return }
            if let n = Self.inboxCount(fromTitle: self.pane.webView.title) {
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

    func poll() async {
        guard !polling, let account, pane.webView.url?.host == "mail.google.com" else { return }
        polling = true
        lastPoll = Date()
        defer { polling = false }

        let mode = account.alerts
        let titleCount = Self.inboxCount(fromTitle: pane.webView.title)
        // The inbox feed is needed for the badge when Gmail isn't on the inbox, and for "all new mail" alerts.
        let inbox = (titleCount == nil || mode == .all) ? await fetch("/mail/u/0/feed/atom").flatMap(AtomFeed.parse) : nil
        if let n = titleCount ?? inbox?.fullcount { AppModel.shared.setUnread(n, for: accountID) }

        let feed: (fullcount: Int?, entries: [FeedEntry])?
        switch mode {
        case .off: return
        case .important: feed = await importantFeed()
        case .all: feed = inbox
        }
        guard let feed else { return }

        // Seen-list per mode, so switching modes never replays old mail.
        let key = mode == .important ? "seenImportant.\(accountID)" : "seenAll.\(accountID)"
        // Coming back to a mode after a while: start its seen-list fresh instead of replaying old mail.
        let modeKey = "alertMode.\(accountID)"
        if UserDefaults.standard.string(forKey: modeKey) != mode.rawValue {
            UserDefaults.standard.removeObject(forKey: key)
            UserDefaults.standard.set(mode.rawValue, forKey: modeKey)
        }
        let stored = UserDefaults.standard.stringArray(forKey: key)
        var seen = Set(stored ?? [])
        let ids = feed.entries.map(\.id)
        defer { UserDefaults.standard.set(Array(seen), forKey: key) }
        guard stored != nil else { seen = Set(ids); return }       // first run: learn what's there, don't spam

        let fresh = feed.entries.filter { !seen.contains($0.id) }
        seen.formUnion(ids)
        if seen.count > 500 { seen = Set(ids) }
        if !fresh.isEmpty { notify(fresh, account: account, important: mode == .important) }
    }

    private func notify(_ entries: [FeedEntry], account: Account, important: Bool) {
        let center = UNUserNotificationCenter.current()
        let tag = AppModel.shared.accounts.count > 1 ? " · \(account.label)" : ""
        if entries.count > 4 {
            let c = UNMutableNotificationContent()
            c.title = "\(entries.count) \(important ? "important" : "new") emails\(tag)"
            c.body = Array(Set(entries.map(\.author))).prefix(5).joined(separator: ", ")
            c.sound = .default
            c.threadIdentifier = account.id
            c.userInfo = ["account": account.id, "message": ""]
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
            return
        }
        for e in entries {
            let c = UNMutableNotificationContent()
            c.title = (e.author.isEmpty ? "New email" : e.author) + tag
            c.subtitle = e.subject.isEmpty ? "(no subject)" : e.subject
            c.body = e.summary
            c.sound = .default
            c.threadIdentifier = account.id
            c.userInfo = ["account": account.id, "message": e.messageID ?? ""]
            center.add(UNNotificationRequest(identifier: "\(account.id)-\(e.id)", content: c, trigger: nil))
        }
    }
}
