import AppKit
import SwiftUI
import WebKit
import Combine
import UserNotifications

final class ContainerViewController: NSViewController {
    private weak var current: NSView?

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 880)) }

    func show(_ v: NSView) {
        guard v !== current else { return }
        current?.removeFromSuperview()
        v.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            v.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            v.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
        current = v
        view.window?.makeFirstResponder(v)
    }
}

private extension NSToolbarItem.Identifier {
    static let back = NSToolbarItem.Identifier("back")
    static let forward = NSToolbarItem.Identifier("forward")
    static let reload = NSToolbarItem.Identifier("reload")
    static let accounts = NSToolbarItem.Identifier("accounts")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, UNUserNotificationCenterDelegate {
    let model = AppModel.shared
    private var service: Service { model.service }
    private var window: NSWindow!
    private var settingsWindow: NSWindow?
    private let container = ContainerViewController()
    private lazy var onboarding = NSHostingView(rootView: AddAccountView())
    private let accountSwitch = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
    private let accountsMenu = NSMenu(title: "Accounts")
    private var watchers: [String: MailWatcher] = [:]
    private var reminders: MeetingReminders?
    private var pendingURLs: [URL] = []
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        model.bootstrap()
        buildWindow()

        model.$accountID
            .receive(on: RunLoop.main)
            .sink { [weak self] id in self?.showAccount(id) }
            .store(in: &cancellables)
        model.$panes
            .receive(on: RunLoop.main)
            .sink { [weak self] panes in self?.panesChanged(panes) }
            .store(in: &cancellables)
        model.store.$accounts
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.accountsChanged() }
            .store(in: &cancellables)
        model.$unread
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateSwitch() }
            .store(in: &cancellables)
        showAccount(model.accountID)
        showMain()

        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Task { @MainActor in await Notifs.warnIfOff() } }
        }

        if service == .calendar {
            let r = MeetingReminders()
            r.start()
            reminders = r
            refreshCalendarIcon()
            NotificationCenter.default.addObserver(self, selector: #selector(refreshCalendarIcon),
                                                   name: .NSCalendarDayChanged, object: nil)
        }
        Updater.shared.start()

        pendingURLs.forEach(model.handleIncoming)
        pendingURLs.removeAll()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if model.isReady { urls.forEach(model.handleIncoming) } else { pendingURLs += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMain()
        return true
    }

    /// Calendar's Dock icon shows today's date while it runs.
    @objc private func refreshCalendarIcon() {
        NSApp.applicationIconImage = IconArt.calendar(date: Date())
    }

    // MARK: Accounts

    private func panesChanged(_ panes: [String: WebPane]) {
        guard service == .mail else { return }
        for (id, w) in watchers where panes[id] == nil { w.stop(); watchers[id] = nil }
        for (id, pane) in panes where watchers[id] == nil {
            let w = MailWatcher(pane: pane)
            w.start()
            watchers[id] = w
        }
    }

    private func accountsChanged() {
        updateSwitch()
        rebuildAccountsMenu()
        showAccount(model.accountID)
    }

    private func updateSwitch() {
        let list = model.accounts
        accountSwitch.segmentCount = list.count
        for (i, a) in list.enumerated() {
            let n = service == .mail ? (model.unread[a.id] ?? 0) : 0
            accountSwitch.setLabel(n > 0 ? "\(a.label)  \(n)" : a.label, forSegment: i)
            accountSwitch.setToolTip(a.email.lowercased(), forSegment: i)
        }
        if let id = model.accountID, let i = list.firstIndex(where: { $0.id == id }) { accountSwitch.selectedSegment = i }
        accountSwitch.isHidden = list.count < 2
        accountSwitch.sizeToFit()
    }

    private func rebuildAccountsMenu() {
        accountsMenu.removeAllItems()
        for (i, a) in model.accounts.enumerated() {
            let item = NSMenuItem(title: "\(a.label) (\(a.email.lowercased()))", action: #selector(selectAccount(_:)),
                                  keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.target = self
            item.tag = i
            accountsMenu.addItem(item)
        }
        if !model.accounts.isEmpty { accountsMenu.addItem(.separator()) }
        let add = NSMenuItem(title: "Add Account…", action: #selector(openSettings), keyEquivalent: "")
        add.target = self
        accountsMenu.addItem(add)
    }

    // MARK: Window

    private func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.contentViewController = container
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 820, height: 560)
        window.title = service.appName
        // When the app shows its window (notification click, Dock), bring it to the desktop you're on
        // instead of yanking you to whichever desktop it was last on.
        window.collectionBehavior.insert(.moveToActiveSpace)

        accountSwitch.target = self
        accountSwitch.action = #selector(accountSwitched(_:))
        accountSwitch.segmentDistribution = .fit

        let toolbar = NSToolbar(identifier: "HGToolbar.\(service.rawValue)")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified

        let frameName = "Main.\(service.rawValue)"
        if !window.setFrameUsingName(frameName) {
            window.setContentSize(NSSize(width: 1400, height: 900))
            window.center()
        }
        window.setFrameAutosaveName(frameName)
    }

    func showMain() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func showAccount(_ id: String?) {
        guard let id, let pane = model.panes[id] else {
            container.show(onboarding)
            window.subtitle = ""
            return
        }
        container.show(pane.webView)
        window.subtitle = pane.account.email.lowercased()
        updateSwitch()
    }

    @objc private func accountSwitched(_ sender: NSSegmentedControl) {
        let list = model.accounts
        guard list.indices.contains(sender.selectedSegment) else { return }
        model.select(list[sender.selectedSegment].id)
    }

    /// Closing the window just hides it, so alerts keep working.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === window else { return true }
        sender.orderOut(nil)
        return false
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "\(service.appName) Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.collectionBehavior.insert(.moveToActiveSpace)
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.back, .forward, .flexibleSpace, .accounts, .flexibleSpace, .reload]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == .accounts {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Account"
            item.view = accountSwitch
            item.visibilityPriority = .high
            return item
        }
        let spec: (String, String, Selector)
        switch id {
        case .back: spec = ("Back", "chevron.left", #selector(goBack))
        case .forward: spec = ("Forward", "chevron.right", #selector(goForward))
        case .reload: spec = ("Reload", "arrow.clockwise", #selector(reloadPage))
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.0
        item.toolTip = spec.0
        item.image = NSImage(systemSymbolName: spec.1, accessibilityDescription: spec.0)
        item.target = self
        item.action = spec.2
        item.isBordered = true
        return item
    }

    // MARK: Actions

    @objc func goBack() { model.currentPane?.webView.goBack() }
    @objc func goForward() { model.currentPane?.webView.goForward() }
    @objc func reloadPage() { model.currentPane?.webView.reload() }
    @objc func goHome() { model.currentPane?.reloadHome() }
    @objc func zoomIn() { if let w = model.currentPane?.webView { w.pageZoom = min(w.pageZoom + 0.1, 3) } }
    @objc func zoomOut() { if let w = model.currentPane?.webView { w.pageZoom = max(w.pageZoom - 0.1, 0.5) } }
    @objc func zoomReset() { model.currentPane?.webView.pageZoom = 1 }
    @objc func showMainWindow() { showMain() }
    @objc func openSibling() { Sibling.launch(service.other, account: model.accountID) }
    @objc func checkForUpdates() { Task { await Updater.shared.check(silent: false) } }
    @objc func openProjectPage() { NSWorkspace.shared.open(projectPage) }
    @objc func openAuthorPage() { NSWorkspace.shared.open(authorPage) }
    @objc func openSource() { NSWorkspace.shared.open(sourcePage) }
    @objc func reportIssue() { NSWorkspace.shared.open(sourcePage.appendingPathComponent("issues/new")) }

    @objc func showAbout() {
        let credits = NSMutableAttributedString(string: "Built by Hersheyg", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .link: authorPage,
        ])
        credits.append(NSAttributedString(string: "\n"))
        credits.append(NSAttributedString(string: "hersheyg.com", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .link: authorPage,
        ]))
        credits.append(NSAttributedString(string: "\n\nNot affiliated with Google.", attributes: [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        credits.addAttribute(.paragraphStyle, value: para, range: NSRange(location: 0, length: credits.length))
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .applicationName: service.appName])
    }

    @objc func selectAccount(_ sender: NSMenuItem) {
        let list = model.accounts
        guard list.indices.contains(sender.tag) else { return }
        model.select(list[sender.tag].id)
        showMain()
    }

    @objc func printPage() {
        // Print whatever window is in front: a pop-out or preview, or the main pane.
        if let wv = NSApp.keyWindow?.contentView as? WKWebView {
            UI.print(wv)
        } else if let wv = model.currentPane?.webView {
            UI.print(wv)
        }
    }

    // MARK: Notifications

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let account = info["account"] as? String ?? ""
        let message = info["message"] as? String ?? ""
        let zoom = (info["zoom"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let link = (info["link"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }
        let kind = info["kind"] as? String
        let action = response.actionIdentifier
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let model = AppModel.shared
                // Meeting alerts: "Join Zoom" (or tapping the starting-now alert) goes straight into Zoom.
                if kind != nil {
                    if let zoom, action == MeetingReminders.joinAction || kind == "now" {
                        Links.openExternally(zoom)
                    } else if let link, model.panes[account] != nil {
                        model.route(link, account: account, service: .calendar)   // opens the event
                    } else {
                        model.select(account)
                        (NSApp.delegate as? AppDelegate)?.showMain()
                    }
                    return
                }
                (NSApp.delegate as? AppDelegate)?.showMain()
                if message.isEmpty {
                    model.select(account)
                } else {
                    model.openMessage(account: account, messageID: message)
                }
            }
        }
        completionHandler()
    }

    // MARK: Menu bar

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        let name = service.appName

        func add(_ menu: NSMenu, _ title: String, _ sel: Selector?, _ key: String = "",
                 _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            menu.addItem(i)
        }
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }

        let appMenu = submenu(name)
        add(appMenu, "About \(name)", #selector(showAbout), target: self)
        if Updater.enabled { add(appMenu, "Check for Updates…", #selector(checkForUpdates), target: self) }
        appMenu.addItem(.separator())
        add(appMenu, "Settings…", #selector(openSettings), ",", target: self)
        add(appMenu, "Open \(service.other.appName)", #selector(openSibling), "o", [.command, .shift], target: self)
        appMenu.addItem(.separator())
        add(appMenu, "Hide \(name)", #selector(NSApplication.hide(_:)), "h")
        add(appMenu, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(appMenu, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        appMenu.addItem(.separator())
        add(appMenu, "Quit \(name)", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        add(file, "Print…", #selector(printPage), "p", target: self)
        file.addItem(.separator())
        add(file, "Close Window", #selector(NSWindow.performClose(_:)), "w")

        let edit = submenu("Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
        add(edit, "Delete", #selector(NSText.delete(_:)))
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")

        let view = submenu("View")
        let accountsItem = NSMenuItem(title: "Accounts", action: nil, keyEquivalent: "")
        accountsItem.submenu = accountsMenu
        view.addItem(accountsItem)
        rebuildAccountsMenu()
        view.addItem(.separator())
        add(view, "Back", #selector(goBack), "[", target: self)
        add(view, "Forward", #selector(goForward), "]", target: self)
        add(view, "Reload", #selector(reloadPage), "r", target: self)
        add(view, service.homeTitle, #selector(goHome), "r", [.command, .shift], target: self)
        view.addItem(.separator())
        add(view, "Actual Size", #selector(zoomReset), "0", target: self)
        add(view, "Zoom In", #selector(zoomIn), "+", target: self)
        add(view, "Zoom Out", #selector(zoomOut), "-", target: self)
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let windowMenu = submenu("Window")
        add(windowMenu, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(windowMenu, "Zoom", #selector(NSWindow.performZoom(_:)))
        windowMenu.addItem(.separator())
        add(windowMenu, name, #selector(showMainWindow), "0", [.command, .option], target: self)
        add(windowMenu, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = windowMenu

        let help = submenu("Help")
        add(help, "\(name) on hersheyg.com", #selector(openProjectPage), target: self)
        add(help, "Source Code on GitHub", #selector(openSource), target: self)
        add(help, "Report an Issue…", #selector(reportIssue), target: self)
        help.addItem(.separator())
        let credit = NSMenuItem(title: "Built by Hersheyg", action: #selector(openAuthorPage), keyEquivalent: "")
        credit.target = self
        help.addItem(credit)
        NSApp.helpMenu = help

        return main
    }
}
