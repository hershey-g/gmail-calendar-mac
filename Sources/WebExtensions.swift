import AppKit
import SwiftUI
import WebKit

// PLACEHOLDER. Replaced by the real module from feat/web-extensions (same API) before merge.
@MainActor
final class WebExtensionsHost: NSObject {
    static let shared = WebExtensionsHost()
    var isSupported: Bool { false }
    func start() {}
    func prepare(_ config: WKWebViewConfiguration) {}
    func webViewCreated(_ webView: WKWebView) {}
    func webViewActivated(_ webView: WKWebView, in window: NSWindow?) {}
    func webViewClosed(_ webView: WKWebView) {}
    func windowCreated(_ window: NSWindow) {}
    func windowClosed(_ window: NSWindow) {}
    var toolbarItemIdentifiers: [NSToolbarItem.Identifier] { [] }
    func toolbarItem(for id: NSToolbarItem.Identifier) -> NSToolbarItem? { nil }
    var onToolbarChange: (() -> Void)?
}

struct ExtensionsSettingsView: View {
    var body: some View { Text("Extensions need macOS 15.4 or later.") }
}
