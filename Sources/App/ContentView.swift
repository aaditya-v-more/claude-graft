import AppKit
import SwiftUI

extension Notification.Name {
    /// Asks the main window for one of its pages, by its sidebar id.
    static let showPage = Notification.Name("ClaudeGraft.showPage")
}

struct ContentView: View {
    /// Stands for Claude's own profile in the sidebar, which has no shortcut.
    static let mainProfileID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    /// Stands for the artifacts of every signed-in account, which belong to no
    /// one profile.
    static let artifactsID = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    /// Every signed-in account's projects, and one search across their chats.
    static let projectsID = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    static let searchID = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    /// Every account's sessions and order, and the ones signed in through Graft.
    static let accountsID = UUID(uuidString: "00000000-0000-0000-0000-000000000005")!
    /// The one sidebar row every Claude is behind, however many there are.
    static let claudesID = UUID(uuidString: "00000000-0000-0000-0000-000000000006")!
    static let dictationID = UUID(uuidString: "00000000-0000-0000-0000-000000000007")!
    static let settingsID = UUID(uuidString: "00000000-0000-0000-0000-000000000008")!
    static let guideID = UUID(uuidString: "00000000-0000-0000-0000-000000000009")!
    /// Claude Code outside Claude, which borrows like a Claude and has no profile.
    static let commandLineID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    /// Claude Code's tokens on this Mac, by account and model.
    static let analyticsID = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
    /// Pi, the coding agent, which borrows like the command line.
    static let piID = UUID(uuidString: "00000000-0000-0000-0000-00000000000C")!

    @EnvironmentObject private var store: ShortcutStore
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var news = Shared.whatsNew
    @State private var selection: UUID? = ContentView.mainProfileID
    @State private var pendingDeletion: UUID?
    @State private var pendingDeletionIsOpen = false
    @State private var problem: String?
    @State private var problemTitle = L10n.text("The shortcut was deleted")
    @State private var columns = NavigationSplitViewVisibility.all
    /// The Claude the Claudes row goes back to.
    @State private var lastClaude = ContentView.mainProfileID
    /// Whether the sidebar is listing the Claudes rather than the pages.
    @State private var listsClaudes: Bool

    /// Nil in the app, which shows `Shared.artifacts`; the layout suite hands
    /// in sample rows, since the real list is asked of claude.ai.
    private let artifacts: ArtifactCenter?
    private let projects: ProjectCenter?
    private let tokens: TokenUsageCenter?

    init(selection: UUID? = ContentView.mainProfileID, artifacts: ArtifactCenter? = nil,
         projects: ProjectCenter? = nil, listsClaudes: Bool = false,
         tokens: TokenUsageCenter? = nil) {
        _selection = State(initialValue: selection)
        _listsClaudes = State(initialValue: listsClaudes)
        self.artifacts = artifacts
        self.projects = projects
        self.tokens = tokens
    }

    var body: some View {
        // A real sidebar: full height under the titlebar, in the sidebar's
        // own material, with the title and toolbar reading as one piece over
        // the detail. A notice sits inside the detail column, never above the
        // split view: below anything, the split view draws a second titlebar
        // backdrop over the first section of the form.
        NavigationSplitView(columnVisibility: $columns) {
            // Under the list, never laid over it: an inset has no backdrop
            // of its own here, and a list long enough to scroll showed
            // through the foot.
            VStack(spacing: 0) {
                sidebar
                    .listStyle(.sidebar)
                sidebarFooter
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            VStack(spacing: 0) {
                UpdateRecoveryNotice()
                profileDetail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .onAppear {
            if let message = store.loadProblem {
                problemTitle = L10n.text("The shortcut list could not be read")
                problem = message
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: add) {
                    Label("New Shortcut", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .help("New shortcut")
                .identified("new-shortcut")
            }
        }
        .confirmationDialog(deletionTitle,
                            isPresented: Binding(get: { pendingDeletion != nil },
                                                 set: { if !$0 { pendingDeletion = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Shortcut Only") { delete(alsoProfile: false) }
            if !pendingDeletionIsOpen, let pendingDeletion, store.shortcut(pendingDeletion)?.profileBase == nil {
                Button("Delete Shortcut and Profile", role: .destructive) { delete(alsoProfile: true) }
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text(deletionMessage)
        }
        .alert(problemTitle, isPresented: Binding(get: { problem != nil },
                                                               set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: {
            Text(problem ?? "")
        }
        .onReceive(store.saveFailed) { message in
            problemTitle = L10n.text("The shortcut list could not be saved")
            problem = message
        }
        .onChange(of: selection) { chosen in
            if let chosen, showsClaude { lastClaude = chosen }
        }
        .onReceive(NotificationCenter.default.publisher(for: .showPage)) { note in
            guard let page = note.object as? UUID else { return }
            listsClaudes = false
            selection = page
        }
        .sheet(item: $news.showing, onDismiss: { news.listClosed() }) { release in
            WhatsNewView(release: release)
                .environment(\.controlSurface, ControlSurface.window)
        }
        .sheet(isPresented: $news.asking) {
            DonateView()
                .environment(\.controlSurface, ControlSurface.window)
        }
        // Last, so the toolbar and the dialogs hanging off this view are
        // inside it too.
        .environment(\.controlSurface, ControlSurface.window)
    }

    @ViewBuilder
    private var profileDetail: some View {
        if selection == Self.artifactsID {
            ArtifactsView(center: artifacts ?? Shared.artifacts)
        } else if selection == Self.projectsID {
            ProjectsView(center: projects ?? Shared.projects)
        } else if selection == Self.searchID {
            ChatSearchView(center: projects ?? Shared.projects)
        } else if selection == Self.accountsID {
            AccountsView()
        } else if selection == Self.dictationID {
            DictationView()
        } else if selection == Self.settingsID {
            SettingsView(asPage: true)
        } else if selection == Self.guideID {
            GuideView()
        } else if selection == Self.commandLineID {
            CommandLineView(showPage: { selection = $0 })
        } else if selection == Self.analyticsID {
            TokenUsageView(center: tokens ?? Shared.tokenUsage)
        } else if selection == Self.piID {
            PiView(showPage: { selection = $0 })
        } else if let selection, let index = store.shortcuts.firstIndex(where: { $0.id == selection }) {
            ShortcutDetail(shortcut: $store.shortcuts[index],
                           requestDelete: { requestDeletion(of: selection) })
                .id(selection)
        } else {
            MainProfileDetail()
        }
    }

    private var showsClaude: Bool {
        selection == Self.mainProfileID || store.shortcuts.contains { $0.id == selection }
    }

    /// Among the pages every Claude is one row, so any of them lights it.
    private var pageSelection: Binding<UUID?> {
        Binding(get: { showsClaude ? Self.claudesID : selection },
                set: { chosen in
                    // A row clicked away from still has its page showing.
                    guard let chosen else { return }
                    if chosen == Self.claudesID { listClaudes() } else { selection = chosen }
                })
    }

    /// Into the list of Claudes, on the one last looked at.
    private func listClaudes() {
        if !showsClaude {
            selection = store.shortcut(lastClaude) == nil ? Self.mainProfileID : lastClaude
        }
        listsClaudes = true
    }

    /// A shortcut that was never created holds nothing, so it just goes.
    private func requestDeletion(of id: UUID) {
        guard id != Self.mainProfileID, let shortcut = store.shortcut(id) else { return }
        if store.isDraft(shortcut) {
            store.shortcuts.removeAll { $0.id == id }
            if selection == id, store.shortcut(id) == nil { selection = Self.mainProfileID }
            return
        }
        // Asked before the question, so it never offers what would leave the
        // shortcut gone and its folder stranded behind a running Claude.
        pendingDeletionIsOpen = Graft.isRunning(profile: shortcut.profileDir)
        pendingDeletion = id
    }

    private func delete(alsoProfile: Bool) {
        guard let pendingDeletion, let shortcut = store.shortcut(pendingDeletion) else { return }
        self.pendingDeletion = nil
        // Asked again: the Claude may have opened while the question was up.
        if let refusal = store.deletionRefusal(of: shortcut, deletingProfile: alsoProfile,
                                               isOpen: alsoProfile && Graft.isRunning(profile: shortcut.profileDir)) {
            problemTitle = L10n.text("Nothing was deleted")
            problem = refusal
            return
        }
        let message = store.delete(pendingDeletion, deletingProfile: alsoProfile)
        guard store.shortcut(pendingDeletion) == nil else {
            problemTitle = L10n.text("Nothing was deleted")
            problem = message
            return
        }
        if selection == pendingDeletion { selection = Self.mainProfileID }
        problemTitle = L10n.text("The shortcut was deleted")
        problem = message
        Shared.manualUpdates.shortcutsChanged()
    }

    private var deletionMessage: String {
        guard let pendingDeletion, let shortcut = store.shortcut(pendingDeletion) else { return "" }
        if shortcut.profileBase != nil {
            return L10n.format("Only the shortcut will be removed. Your custom profile and chats will stay at %@.", shortcut.profileDir.path)
        }
        return L10n.format("""
            The app is removed from %@ either way.

            Its profile folder, %@, holds that account's login and chat history. \
            Deleting it cannot be undone.
            """, Installer.installDirectory.path, shortcut.folder)
            + (pendingDeletionIsOpen
               ? "\n\n" + L10n.format("“%@” is open, so its profile cannot be deleted now. Quit it first to delete the profile too.",
                                      shortcut.name)
               : "")
    }

    private var deletionTitle: String {
        guard let pendingDeletion, let shortcut = store.shortcut(pendingDeletion) else {
            return L10n.text("Delete this shortcut?")
        }
        return L10n.format("Delete “%@”?", shortcut.name)
    }

    /// The pages, or the Claudes in a list of their own that the Claudes row
    /// opens: listed among the pages, ten of them left no room for the pages.
    @ViewBuilder
    private var sidebar: some View {
        if listsClaudes { claudeList } else { pageList }
    }

    private var pageList: some View {
        List(selection: pageSelection) {
            Section("Claude") {
                HStack(spacing: 4) {
                    Label {
                        Text("Claudes")
                    } icon: {
                        Image(systemName: "rectangle.stack")
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text("\(store.shortcuts.count + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                // The row already lit says nothing when it is clicked again.
                .contentShape(Rectangle())
                .onTapGesture(perform: listClaudes)
                .spoken(L10n.text("Claudes"), value: L10n.text("Every Claude on this Mac"))
                .accessibilityAction(.default, listClaudes)
                .identified("sidebar.claudes")
                .tag(Self.claudesID)
                page("Claude Code CLI", icon: "terminal", id: "command-line", tag: Self.commandLineID,
                     value: "Claude Code in a terminal, an editor or T3 Code")
                // Nobody without Pi has any use for the row.
                if PiHarness.isInstalled || !pool.lenders(of: UsagePoolController.piKey).isEmpty {
                    page("Pi", icon: PiView.symbol, id: "pi", tag: Self.piID, value: "The Pi coding agent")
                }
            }

            // One line each under a heading that says it once: a caption on
            // every row was four lines the shortcuts above had no room for.
            Section("Every account") {
                page("Artifacts", icon: "square.on.square", id: "artifacts", tag: Self.artifactsID)
                page("Projects", icon: "folder", id: "projects", tag: Self.projectsID)
                page("Search Chats", icon: "magnifyingglass", id: "search", tag: Self.searchID)
                page("Accounts", icon: "person.2", id: "accounts", tag: Self.accountsID,
                     value: "Sessions, order and sign-ins")
                page("Analytics", icon: "chart.bar", id: "analytics", tag: Self.analyticsID,
                     value: "Tokens and API cost")
            }

            Section("Claude Graft") {
                page("Dictation", icon: "mic", id: "dictation", tag: Self.dictationID,
                     value: "Claude's built-in dictation, in any app")
                page("Settings", icon: "gearshape", id: "settings", tag: Self.settingsID,
                     value: "Menu bar, updates and login")
                page("How to Use Graft", icon: "book", id: "guide", tag: Self.guideID,
                     value: "A guide in pictures")
            }
        }
    }

    private var claudeList: some View {
        List(selection: Binding(get: { selection }, set: { if let chosen = $0 { selection = chosen } })) {
            Section {
                claudeRow("Claude", preset: .original, value: L10n.text("Installed normally"),
                          profile: Graft.mainProfile)
                    .tag(Self.mainProfileID)
                ForEach(store.shortcuts) { shortcut in
                    claudeRow(shortcut.name, preset: shortcut.iconPreset, value: sidebarValue(for: shortcut),
                              profile: shortcut.profileDir)
                        .tag(shortcut.id)
                        .contextMenu {
                            Button(L10n.text(store.isDraft(shortcut) ? "Discard" : "Delete Shortcut…"),
                                   role: .destructive) {
                                requestDeletion(of: shortcut.id)
                            }
                        }
                }
                Button(action: add) {
                    Label("New Shortcut", systemImage: "plus")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .identified("sidebar.new-shortcut")
            } header: {
                // The heading is the way back: a row of its own for it was
                // the row ten Claudes had no room for in Russian.
                Button { listsClaudes = false } label: {
                    Label("All Pages", systemImage: "chevron.backward")
                }
                .buttonStyle(.plain)
                .identified("sidebar.back")
            }
        }
        .onDeleteCommand { if let selection { requestDeletion(of: selection) } }
    }

    /// One line to a Claude, so ten fit without scrolling; what its second
    /// line used to say is its tooltip and what is read out.
    private func claudeRow(_ name: String, preset: Shortcut.IconPreset, value: String, profile: URL) -> some View {
        Label {
            Text(name).lineLimit(1)
        } icon: {
            if let image = FrontIcon.image(for: preset) {
                Image(nsImage: image).resizable().frame(width: 16, height: 16)
            } else {
                Image(systemName: "app.dashed").foregroundStyle(.secondary)
            }
        }
        .help(value)
        .spoken(name, value: value)
        .identified("sidebar.\(profile.lastPathComponent)")
    }

    private func page(_ title: String, icon: String, id: String, tag: UUID,
                      value: String = "Every account") -> some View {
        Label {
            Text(L10n.text(title))
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
        }
        .spoken(L10n.text(title), value: L10n.text(value))
        .identified("sidebar.\(id)")
        .tag(tag)
    }

    /// The foot of the sidebar. There is no About panel and no preferences
    /// window worth opening, so this is the app's only standing place to say
    /// where it came from and who pays for it — the dropdown item is seen only
    /// by people who are already in the menu bar.
    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            // Here rather than across the top of the window, where one line
            // about Claude's version took the full width above every profile.
            ClaudeUpdateStatus(stacked: true)
            Divider()
            // Side by side where both fit, one above the other where they don't:
            // in Russian a narrow sidebar broke Пожертвовать mid-word.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    donateLink
                    Spacer(minLength: 8)
                    sourceLink
                }
                VStack(alignment: .leading, spacing: 6) {
                    donateLink
                    sourceLink
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private var donateLink: some View {
        FooterLink("Donate", icon: "heart.fill", iconTint: .donateHeart, url: Links.support,
                   help: "Claude Graft is free. A tip on Ko-fi is what keeps it worked on.")
            .identified("support")
    }

    private var sourceLink: some View {
        FooterLink("Source", icon: "chevron.left.forwardslash.chevron.right", url: Links.source,
                   help: Links.source.absoluteString)
            .identified("source")
    }

    /// What the line under the name and the symbol beside it say between
    /// them, the symbol being the only thing that marks a borrowed history.
    private func sidebarValue(for shortcut: Shortcut) -> String {
        if shortcut.installedName == nil { return L10n.text("Not created yet") }
        if shortcut.source == .own { return store.label(for: .own) }
        return L10n.format("Reads chats from %@", store.label(for: shortcut.source))
    }

    /// A new Claude starts with chats of its own, since lending usage
    /// belongs to the pool now and needs no shared history; borrowing another
    /// Claude's chats is a choice made afterwards in its detail. Only here:
    /// `Shortcut`'s own default stays `.main`, which is what every list saved
    /// before this change means by a Claude with no source written down, so
    /// none of those changes what it reads.
    private func add() {
        if let message = store.loadProblem {
            problemTitle = L10n.text("The shortcut list could not be read")
            problem = message
            return
        }
        var shortcut = Shortcut(name: store.uniqueName(), source: .own)
        // Set once, here: an existing Claude keeps the colour it has, so
        // nobody's Dock changes under them when this rule arrived.
        shortcut.iconPreset = Shortcut.IconPreset.next(besides: Shared.usagePool.coloursInUse)
        store.shortcuts.append(shortcut)
        guard store.shortcut(shortcut.id) != nil else { return }
        selection = shortcut.id
        listsClaudes = true
    }
}
