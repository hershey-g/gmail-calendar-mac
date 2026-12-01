import AppKit
import WebKit

// PLACEHOLDER. Replaced by the real module from feat/outlook-module (same API) before merge.
@MainActor
enum Outlook {
    struct Message { let id: String; let sender: String; let subject: String; let preview: String; let important: Bool; let link: URL? }
    static func isOutlookHost(_ url: URL) -> Bool { Links.isOutlookHost(url) }
    static func configure(_ config: WKWebViewConfiguration, accountID: String) {}
    static var onWebNotification: ((_ accountID: String, _ title: String, _ body: String, _ tag: String?) -> Void)?
    static func unreadCount(in webView: WKWebView) async -> Int? { nil }
    static func recentUnread(in webView: WKWebView, max: Int) async -> [Message]? { nil }
    static func events(in webView: WKWebView, from: Date, to: Date, accountID: String) async -> Result<[CalEvent], Error> {
        .failure(NSError(domain: "Outlook", code: 0, userInfo: [NSLocalizedDescriptionKey: "not implemented"]))
    }
    static func status(_ accountID: String) -> String? { nil }
}
