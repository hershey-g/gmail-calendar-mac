import AppKit
import UserNotifications

/// Picks one-time sign-in codes out of new mail, the way Apple Mail does for its own accounts:
/// copies the code to the clipboard and shows it in an alert with a Copy button.
/// Apple's own "fill from Mail" AutoFill only reads Apple Mail, so this is the closest an app can get.
enum CodeMode: String, CaseIterable, Identifiable {
    case copy, notify, off
    var id: String { rawValue }
    var title: String {
        switch self {
        case .copy: return "Copy to clipboard and show it"
        case .notify: return "Show it with a Copy button"
        case .off: return "Off"
        }
    }
}

@MainActor
enum VerificationCodes {
    static let category = "code"
    static let copyAction = "code.copy"
    static let modeKey = "verificationCodes"

    static var mode: CodeMode {
        CodeMode(rawValue: AccountStore.shared.defaults.string(forKey: modeKey) ?? "") ?? .copy
    }
    static func setMode(_ m: CodeMode) { AccountStore.shared.defaults.set(m.rawValue, forKey: modeKey) }

    static var notificationCategory: UNNotificationCategory {
        UNNotificationCategory(identifier: category,
                               actions: [UNNotificationAction(identifier: copyAction, title: "Copy Code", options: [])],
                               intentIdentifiers: [])
    }

    /// Handles a new email. Returns true when it carried a code (so the normal new-mail alert is skipped).
    static func handle(sender: String, subject: String, preview: String, accountID: String, accountLabel: String?) -> Bool {
        let m = mode
        guard m != .off, let code = CodeFinder.find(subject: subject, body: preview) else { return false }
        if m == .copy { copy(code) }
        let c = UNMutableNotificationContent()
        c.title = "\(code)"
        c.subtitle = [sender.isEmpty ? "Verification code" : sender, accountLabel].compactMap { $0 }.joined(separator: " · ")
        c.body = m == .copy ? "Copied. Paste it with ⌘V." : (subject.isEmpty ? "Verification code" : subject)
        c.sound = .default
        c.categoryIdentifier = category
        c.threadIdentifier = "codes"
        c.userInfo = ["code": code, "account": accountID]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "code-\(UUID().uuidString)", content: c, trigger: nil))
        return true
    }

    /// Copies the code, and clears it after 3 minutes if it's still the last thing copied.
    static func copy(_ code: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)
        let stamp = pb.changeCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) {
            if pb.changeCount == stamp, pb.string(forType: .string) == code { pb.clearContents() }
        }
    }
}

/// Finds a one-time code in an email's subject and first lines. Conservative: needs a code word nearby,
/// and skips things that look like years, prices, times, dates or phone numbers.
enum CodeFinder {
    private static let keywords = [
        "verification code", "verify", "verification", "one-time", "one time", "otp", "passcode", "security code",
        "sign-in code", "sign in code", "login code", "log in code", "log-in code", "access code", "auth code",
        "authentication", "confirmation code", "confirm", "2fa", "two-factor", "two factor", "code", "pin",
        "código", "kod", "code de",
    ]

    static func find(subject: String, body: String) -> String? {
        let text = subject + "\n" + body
        let lower = text.lowercased()
        guard keywords.contains(where: { lower.contains($0) }) else { return nil }
        // Subject first: "123456 is your code", "Your code: 123456".
        if let c = candidates(in: subject).first { return c }
        let all = candidates(in: body)
        guard !all.isEmpty else { return nil }
        // Prefer the candidate closest after a code word.
        let ns = body as NSString
        let lowBody = body.lowercased() as NSString
        var best: (String, Int)?
        for c in all {
            let r = ns.range(of: c)
            guard r.location != NSNotFound else { continue }
            for k in keywords {
                let kr = lowBody.range(of: k, options: .backwards, range: NSRange(location: 0, length: r.location))
                guard kr.location != NSNotFound else { continue }
                let d = r.location - (kr.location + kr.length)
                if d <= 80, best == nil || d < best!.1 { best = (c, d) }
            }
        }
        if let best { return best.0 }
        return all.count == 1 ? all[0] : nil
    }

    private static let pattern = try! NSRegularExpression(pattern:
        #"(?<![\w$€£.,:/#-])(?:[A-Z]{1,3}-)?(\d{3}[ -]\d{3}|\d{4,8}|(?=[A-Z0-9]{6,8}\b)(?=[A-Z0-9]*\d)(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8})(?![\w%$€£]|[.,:/]\d)"#)

    static func candidates(in s: String) -> [String] {
        let ns = s as NSString
        return pattern.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            let raw = ns.substring(with: m.range(at: 1))
            let code = raw.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
            if code.allSatisfy(\.isNumber) {
                if code.count == 4, let n = Int(code), (1900...2100).contains(n) { return nil }   // a year
            }
            return code
        }
    }
}
