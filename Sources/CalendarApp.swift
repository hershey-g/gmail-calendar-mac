import AppKit

/// "Calendar as its own app": Mailroom carries a copy of Dayroom inside its bundle and installs it next to itself on request.
/// One switch in Settings turns it on or off; updates to Mailroom keep the installed copy in step.
@MainActor
enum CalendarApp {
    static var embedded: URL? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Calendar/\(AppRole.calendarAppName).app")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Installed next to Mailroom (normally /Applications), falling back to ~/Applications.
    static var installed: URL? {
        let candidates = [
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("\(AppRole.calendarAppName).app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(AppRole.calendarAppName).app"),
        ]
        return candidates.first { isOurs($0) }
    }

    static var isAvailable: Bool { embedded != nil || installed != nil }

    private static func isOurs(_ url: URL) -> Bool {
        guard let b = Bundle(url: url) else { return false }
        return b.bundleIdentifier != nil && b.bundleIdentifier == AppRole.calendarBundleID
    }

    private static func version(_ url: URL) -> String? {
        Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }

    private static func running() -> [NSRunningApplication] {
        guard let id = AppRole.calendarBundleID else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
    }

    /// Copies the embedded app into place (replacing an older copy). Returns where it went.
    @discardableResult
    static func install() throws -> URL {
        guard let src = embedded else {
            if let i = installed { return i }
            throw NSError(domain: "Mailroom", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(AppRole.calendarAppName) isn't included in this build."])
        }
        let fm = FileManager.default
        let targets = [
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("\(AppRole.calendarAppName).app"),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(AppRole.calendarAppName).app"),
        ]
        var lastError: Error?
        for dest in targets {
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: dest.path) {
                    guard isOurs(dest) else { continue }          // never overwrite someone else's app
                    if version(dest) == version(src) { return dest }
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: src, to: dest)
                NSWorkspace.shared.noteFileSystemChanged(dest.path)
                return dest
            } catch {
                lastError = error
            }
        }
        throw lastError ?? NSError(domain: "Mailroom", code: 2, userInfo: [NSLocalizedDescriptionKey: "Couldn't install \(AppRole.calendarAppName)."])
    }

    static func enable() {
        do {
            try install()
            AccountStore.shared.setSeparateCalendar(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                Sibling.launch(.calendar, account: AppModel.shared.accountID)
            }
        } catch {
            let a = NSAlert(error: error)
            a.runModal()
        }
    }

    static func disable() {
        AccountStore.shared.setSeparateCalendar(false)
        running().forEach { $0.terminate() }
        // Move our installed copy to the Trash after it quits. Only ever our own bundle id.
        if let url = installed, embedded != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSWorkspace.shared.recycle([url]) { _, _ in }
            }
        }
    }

    /// After Mailroom updates, bring the installed calendar app to the same version.
    static func keepInSync() {
        guard AccountStore.shared.separateCalendar, let src = embedded, let dest = installed,
              version(src) != version(dest) else { return }
        let wasRunning = !running().isEmpty
        running().forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if (try? install()) != nil, wasRunning {
                NSWorkspace.shared.openApplication(at: dest, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }
}
