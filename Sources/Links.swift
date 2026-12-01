import AppKit

enum Links {
    static let authHosts: Set<String> = ["accounts.google.com", "accounts.youtube.com", "consent.google.com"]

    /// True for the domain itself or a real subdomain of it (never "evil-google.com").
    static func host(_ url: URL, is domain: String) -> Bool {
        let h = url.host?.lowercased() ?? ""
        return h == domain || h.hasSuffix("." + domain)
    }

    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }
    static func isInternal(_ url: URL) -> Bool { ["about", "blob", "data", "javascript"].contains(url.scheme?.lowercased() ?? "") }

    static func service(for url: URL) -> Service? {
        switch url.host?.lowercased() {
        case "mail.google.com": return .mail
        case "calendar.google.com": return .calendar
        default: return nil
        }
    }

    static func isAuth(_ url: URL) -> Bool { authHosts.contains(url.host?.lowercased() ?? "") }

    static func isGoogleContent(_ url: URL) -> Bool {
        host(url, is: "googleusercontent.com")
    }

    /// Gmail wraps outbound links as https://www.google.com/url?q=<target>. Unwrap to the real target.
    static func unwrapGoogleRedirect(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(), host == "www.google.com" || host == "google.com",
              url.path == "/url",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let q = comps.queryItems?.first(where: { $0.name == "q" || $0.name == "url" })?.value,
              let target = URL(string: q), isWeb(target) else { return url }
        return target
    }

    /// https://us02web.zoom.us/j/123?pwd=abc  ->  zoommtg://zoom.us/join?action=join&confno=123&pwd=abc
    static func zoomAppURL(_ url: URL) -> URL? {
        guard let host = url.host?.lowercased(), host == "zoom.us" || host.hasSuffix(".zoom.us") else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 2, parts[0] == "j" || parts[0] == "w" else { return nil }
        let confno = parts[1].filter(\.isNumber)
        guard !confno.isEmpty else { return nil }
        var c = URLComponents()
        c.scheme = "zoommtg"; c.host = "zoom.us"; c.path = "/join"
        var items = [URLQueryItem(name: "action", value: "join"), URLQueryItem(name: "confno", value: confno)]
        if let pwd = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "pwd" })?.value {
            items.append(URLQueryItem(name: "pwd", value: pwd))
        }
        c.queryItems = items
        return c.url
    }

    static func isZoom(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased() else { return false }
        return h == "zoom.us" || h.hasSuffix(".zoom.us")
    }

    static func firstZoomLink(in text: String?) -> URL? {
        guard let text, !text.isEmpty,
              let re = try? NSRegularExpression(pattern: #"https?://[A-Za-z0-9.-]*zoom\.us/[^\s"'<>)\]]+"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for m in re.matches(in: text, range: range) {
            if let r = Range(m.range, in: text), let u = URL(string: String(text[r])), isZoom(u) { return u }
        }
        return nil
    }

    /// Opens a link outside the app. Zoom meeting links go straight into the Zoom app.
    static func openExternally(_ raw: URL) {
        let url = isWeb(raw) ? unwrapGoogleRedirect(raw) : raw
        if let z = zoomAppURL(url), NSWorkspace.shared.urlForApplication(toOpen: z) != nil {
            NSWorkspace.shared.open(z)
            return
        }
        NSWorkspace.shared.open(url)
    }
}
