import AppKit
import SwiftUI

@main
struct ClaudeGraftApp: App {
    static let mainWindowID = "graft-main"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Held outside the App value. Observing them here would invalidate the
    /// whole scene on every usage poll, and rebuilding the scene rebuilds the
    /// main menu, which invalidates it again.
    private var store: ShortcutStore { Shared.store }
    private var settings: AppSettings { Shared.settings }
    private var usage: UsageMonitor { Shared.usage }

    var body: some Scene {
        WindowGroup("Claude Graft", id: Self.mainWindowID) {
            ContentView()
                .environmentObject(store)
                .environmentObject(settings)
                .environmentObject(usage)
                .modifier(SmallestWindow())
                .onAppear {
                    // Not while starting hidden: the delegate is about to close
                    // this window, and showing a Dock icon would undo that.
                    if !Shared.startHidden { NSApp.setActivationPolicy(.regular) }
                }
        }
        .defaultSize(width: 820, height: 560)
        .commands {
            CommandGroup(replacing: .newItem) {}
            // View › Show/Hide Sidebar, with the shortcut every Mac sidebar has.
            SidebarCommands()
            GraftHelpCommands()
        }

        Settings {
            SettingsView()
                .environmentObject(settings)
        }
    }
}

/// Long-lived objects, kept off the App value so scene rebuilds cannot
/// multiply them or be triggered by them.
enum Shared {
    /// Set at launch when the window was closed the last time the app quit.
    static var startHidden = false
    static let store = ShortcutStore()
    static let settings = AppSettings()
    static let usage = UsageMonitor()
    static let frontmost = FrontmostClaude()
    static let updater = Updater()
    static let sessionRecords = SessionRecords()
    static let updateRecovery = UpdateRecoveryMonitor()
    static let manualUpdates = ManualUpdateSettings()
    static let claudeUpdates = ClaudeDesktopUpdater()
    static let usagePool = UsagePoolController()
    static let accountSignIn = AccountSignIn(pool: usagePool)
    static let autoSessions = AutoSessions()
    static let whatsNew = WhatsNewPresenter()
    static let dictation = DictationController()
    static let dictationHistory = DictationHistory()
    static let tokenUsage = TokenUsageCenter()
    @MainActor static let artifacts = ArtifactCenter()
    @MainActor static let projects = ProjectCenter(accounts: artifacts)
    @MainActor static let webUsage = WebUsageReader()
}

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @ObservedObject private var pool = Shared.usagePool
    @State private var problem: String?
    /// The same rows as a page of the main window, which sizes itself.
    var asPage = false

    var body: some View {
        if asPage {
            rows.navigationSubtitle(L10n.text("Settings"))
        } else {
            // A grouped form scrolls, so it asks for no height of its own and a
            // window sized from it opens as a titlebar; held to its rows, the
            // window is exactly as tall as what is in it.
            rows.fixedSize(horizontal: false, vertical: true)
                .frame(width: 420)
                .environment(\.controlSurface, ControlSurface.settings)
        }
    }

    private var rows: some View {
        Form {
            Section {
                Toggle("Open at Login", isOn: Binding(
                    get: { settings.openAtLogin },
                    set: { problem = settings.setOpenAtLogin($0) }))
                    .identified("open-at-login")
                Toggle("Show in Menu Bar", isOn: $settings.showInMenuBar)
                    .identified("show-in-menu-bar")
                FrontClaudeControl()
                    .disabled(!settings.showInMenuBar)
                Toggle("Show Conversations in Menu Bar", isOn: $settings.showConversations)
                    .help("Speech bubbles at the end of Graft's item that list recent conversations and the account answering each, while any Claude or the command line draws on another account.")
                    .disabled(!settings.showInMenuBar)
                    .identified("show-conversations")
                ManualUpdateControl()
                HoldUpdatesControl()
            } footer: {
                Text(problem ?? L10n.text("""
                     The menu bar item keeps reporting usage after this window is \
                     closed. Quit it from the menu bar itself.
                     """))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
        }
        .formStyle(.grouped)
        .onAppear { settings.refreshLoginItem() }
    }
}

/// Closing the window is not quitting: the status item carries on. The Dock
/// icon goes with the window so it behaves like the utility it is.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private var conversationsBar: ConversationsBarController?
    /// Guards against hiding the app before its first window ever appears.
    private var hasShownWindow = false
    /// Set by Quit in the dropdown, and by nothing else. See `applicationShouldTerminate`.
    private static var quitWasAskedFor = false
    /// Set once a terminate has been allowed through. Window bookkeeping stops
    /// there: windows closing on the way out are the app shutting down, not
    /// someone putting the window away, and recording it as the latter brings
    /// the next launch up hidden. An update relaunch made that visible — the
    /// new version would arrive with no window and no way to tell why.
    private static var isTerminating = false
    private var systemIsGoingDown = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let lastWindow = UserDefaults.standard.object(forKey: Self.windowOpenKey) as? Bool
        Shared.whatsNew.start(usedBefore: lastWindow != nil)
        Links.showWhatsNew = { Shared.whatsNew.showAgain() }
        // An update with something to show opens the window once, however it
        // was left: the sheet has nowhere else to appear.
        Shared.startHidden = lastWindow == false && Shared.settings.showInMenuBar
            && Shared.whatsNew.showing == nil
        // A login launch puts nothing on screen, so there is nobody to read a
        // keychain dialog; the first poll stays quiet and the prompt waits for
        // the window or the dropdown.
        Shared.usage.mayPromptUnasked = !Shared.startHidden
        // Up to 2.0.0 the usage request went through the shared session, whose
        // cache kept the bearer token it carried on disk. Nothing borrowed goes
        // through that cache now, so emptying it takes the last one with it.
        DispatchQueue.global(qos: .utility).async { URLCache.shared.removeAllCachedResponses() }
        Shared.usage.start(watching: Shared.store)
        Shared.frontmost.onActivation = { profile in
            Shared.usage.claudeCameForward(profile, store: Shared.store)
        }
        Shared.frontmost.start(watching: Shared.store)
        Shared.manualUpdates.start(watching: Shared.store)
        Shared.updateRecovery.start(watching: Shared.store)
        Shared.claudeUpdates.start()
        // Before anything that might wait on the network: a Claude connected to
        // the pool after a restart has no Claude Code until the relay is back.
        Shared.usagePool.start(store: Shared.store, usage: Shared.usage)
        Shared.autoSessions.start(store: Shared.store, usage: Shared.usage, pool: Shared.usagePool)
        Shared.updater.start(holding: Shared.settings)
        Shared.dictation.start(settings: Shared.settings)
        // No prompts, no windows: filing records is a thing the menu bar
        // does on its own whether anyone is looking or not. Once, here —
        // the pass that matters runs in a shortcut's launcher, on its way
        // to opening the Claude that will read what it files.
        Shared.sessionRecords.sweep(Shared.store)
        Shared.sessionRecords.watchForClaudeQuitting(Shared.store)
        // A shortcut goes on behaving like the Graft that built it until its
        // launcher is replaced, and the update that replaced this app never
        // touched them. Off the main thread: this copies binaries and runs
        // codesign, once per shortcut left behind by an older version.
        // Sources resolved here rather than in the closure: the store belongs
        // to the main thread and this runs off it.
        let shortcuts = Shared.store.shortcuts.map {
            (shortcut: $0, sourceDir: Shared.store.sourceDir(for: $0))
        }
        DispatchQueue.global(qos: .utility).async {
            Installer.refreshLaunchers(in: shortcuts)
        }
        let conversationsBar = ConversationsBarController(settings: Shared.settings) { [weak self] page in
            self?.showMainWindow()
            guard let page else { return }
            // A window opened afresh builds its view first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                NotificationCenter.default.post(name: .showPage, object: page)
            }
        }
        self.conversationsBar = conversationsBar
        menuBar = MenuBarController(store: Shared.store,
                                    settings: Shared.settings,
                                    usage: Shared.usage,
                                    conversations: conversationsBar,
                                    openMainWindow: { [weak self] in self?.showMainWindow() })
        watchForWindowClose()
        watchForShutdown()
        watchForClaudeQuitting()
        DispatchQueue.global(qos: .utility).async {
            SidebarSync.withLaunchLock { SidebarSync.clearOldHelpers() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Claude Code reads its settings as it starts, so one started after a
    /// restart, before Graft and its relay are back, would reach nothing. The
    /// lines go back in once this Graft is running again.
    func applicationWillTerminate(_ notification: Notification) {
        CommandLineEnvironment.takeOut()
    }

    /// Quit in the dropdown, and nothing else. Every other route to terminate
    /// reaches `applicationShouldTerminate` without this flag set, which is how
    /// that method tells a deliberate quit from a reflex.
    static func quit() {
        quitWasAskedFor = true
        NSApp.terminate(nil)
    }

    /// An unasked-for terminate — ⌘Q, the app menu, the Dock — puts the window
    /// away instead and leaves the status item reporting. `QuitPolicy` says
    /// which is which, and `isShowing` is asked rather than the setting: the
    /// setting says what was wanted, not whether the bar had room.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if QuitPolicy.endsTheApp(askedFor: Self.quitWasAskedFor,
                                 installingUpdate: Updater.isRelaunchingForUpdate,
                                 systemGoingDown: systemIsGoingDown,
                                 menuBarShowing: menuBar?.isShowing == true) {
            Self.isTerminating = true
            Shared.updateRecovery.stop()
            return .terminateNow
        }
        hideToMenuBar()
        return .terminateCancel
    }

    /// Comes back the way it was left. Closing the window and quitting means
    /// the next launch — a login item among them — stays in the menu bar
    /// instead of putting a window in front of whatever is being done.
    ///
    /// The launch notification does carry a "was this a default launch" flag,
    /// but it reads false for an ordinary `open` from a shell too, so it cannot
    /// tell a login launch apart from a deliberate one.
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Shared.startHidden else { return }
        DispatchQueue.main.async {
            NSApp.windows.filter(\.canBecomeMain).forEach { $0.close() }
            NSApp.setActivationPolicy(.accessory)
            // Everything after launch behaves normally.
            Shared.startHidden = false
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + WindowPolicy.placementGrace) { [weak self] in
            guard let self,
                  WindowPolicy.showsWindowAfterHiddenLaunch(menuBarShowing: self.menuBar?.isShowing == true,
                                                            hasWindow: Self.hasVisibleWindow)
            else { return }
            Diagnostics.note("window.shown", ["reason": "status item out of reach after a hidden launch"])
            self.showMainWindow()
        }
    }

    private static var hasVisibleWindow: Bool {
        NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized }
    }

    static let windowOpenKey = "mainWindowOpen"

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.setActivationPolicy(.regular)
        return true
    }

    func showMainWindow() {
        Shared.usage.mayPromptUnasked = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            // Nothing left to raise: a reopen makes SwiftUI build one again.
            NSWorkspace.shared.open(Bundle.main.bundleURL)
        }
    }

    /// Claude opened from the Dock runs no launcher, so the moment the last
    /// Claude closes is the only time left to carry a reordered sidebar to the
    /// other accounts before one of them opens. The order is read from copies;
    /// the real database is opened only to write, and only while no Claude runs.
    private func watchForClaudeQuitting() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == "com.anthropic.claudefordesktop" else { return }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
                SidebarSync.withLaunchLock {
                    guard Graft.runningClaudes().isEmpty else { return }
                    SidebarSync.synchronizeEveryProjectOrder()
                }
            }
        }
    }

    /// ⌘Q by hand is one thing; a logout or a restart is macOS closing the app
    /// on its way past, and refusing that stalls the shutdown on a dialog.
    private func watchForShutdown() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil, queue: .main) { [weak self] _ in self?.systemIsGoingDown = true }
    }

    /// What ⌘Q does instead of quitting: the same state closing the window by
    /// hand leaves behind, so the next launch comes back the way it was left.
    private func hideToMenuBar() {
        NSApp.windows.filter { $0.isVisible && $0.canBecomeMain }.forEach { $0.close() }
        UserDefaults.standard.set(false, forKey: Self.windowOpenKey)
        NSApp.setActivationPolicy(.accessory)
    }

    /// Only when a window actually closes. Doing this on resign-active hid the
    /// app the moment it launched behind something else.
    private func watchForWindowClose() {
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            guard !Shared.startHidden, !Self.isTerminating else { return }
            Shared.usage.mayPromptUnasked = true
            self?.hasShownWindow = true
            UserDefaults.standard.set(true, forKey: Self.windowOpenKey)
        }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.hideDockIconIfWindowless() }
        }
    }

    @MainActor private func hideDockIconIfWindowless() {
        guard !Self.isTerminating else { return }
        // Out of reach, the window is left as though it were still open, so the
        // next launch brings one up rather than starting hidden behind nothing.
        guard WindowPolicy.hidesDockIcon(showInMenuBar: Shared.settings.showInMenuBar,
                                         hasShownWindow: hasShownWindow,
                                         hasWindow: Self.hasVisibleWindow,
                                         menuBarShowing: menuBar?.isShowing == true)
        else { return }
        UserDefaults.standard.set(false, forKey: Self.windowOpenKey)
        NSApp.setActivationPolicy(.accessory)
    }
}

/// The window goes no smaller than the size every page is laid out for.
///
/// The limit SwiftUI takes from a view is the view's, and the root view does
/// not span the window: the titlebar and toolbar sit outside it by an amount
/// that is not this app's to know in advance. A plain 820 by 560 frame made the
/// window taller than that by the toolbar, and the old 720 by 460 let it be
/// dragged to 777 by 519 with the pages cut off. So the difference between the
/// window and the root is measured, and the limit is the window size less it.
struct SmallestWindow: ViewModifier {
    static let size = CGSize(width: 820, height: 560)
    @State private var chrome: CGSize?

    func body(content: Content) -> some View {
        content
            // Until the window has been measured, a limit below the smallest
            // size, so the first layout cannot push a saved 820 by 560 frame
            // any larger.
            .frame(minWidth: chrome.map { Self.size.width - $0.width } ?? 720,
                   minHeight: chrome.map { Self.size.height - $0.height } ?? 460)
            .background(WindowChrome { chrome = $0 })
    }
}

private struct WindowChrome: NSViewRepresentable {
    let measured: (CGSize) -> Void

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.measured = measured
        return probe
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.measured = measured
    }

    final class Probe: NSView {
        var measured: ((CGSize) -> Void)?
        private var last: CGSize?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }

        override func layout() {
            super.layout()
            report()
        }

        private func report() {
            guard let window, bounds.width > 0, bounds.height > 0 else { return }
            let chrome = CGSize(width: max(0, (window.frame.width - bounds.width).rounded()),
                                height: max(0, (window.frame.height - bounds.height).rounded()))
            guard chrome != last else { return }
            last = chrome
            // Not inside layout: the answer changes state that lays this out.
            DispatchQueue.main.async { [measured] in measured?(chrome) }
        }
    }
}
