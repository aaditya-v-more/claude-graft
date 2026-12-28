import SwiftUI

/// The accounts one Claude may draw on, in that Claude's own pane. Nothing
/// about the Claude itself changes: it keeps its account, its chats and its
/// sidebar, and only the model requests its Claude Code makes can be answered
/// by an account listed here.
struct SharedUsageSection: View {
    let claude: String

    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var usage: UsageMonitor
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var signIn = Shared.accountSignIn
    @State private var problem: String?

    static let explanation = L10n.text("""
        The Code tab in this Claude can be answered by the accounts added here. A \
        new conversation goes to the first that has room, in the order set under \
        Accounts, and by default stays on that account until it has no room left \
        or you move it. \
        Chats, artifacts, connectors and Claude in Chrome stay with this Claude's \
        own account, and the Chat tab is never shared.

        A request answered by another account carries the conversation to that \
        account. To have a long one compacted first, choose a model under Accounts.
        """)

    static let caution = L10n.text("""
        Anthropic's terms for Claude plans may not allow one person to combine \
        subscriptions this way. Read them before adding an account.
        """)

    static let commandLineExplanation = L10n.text("""
        Claude Code run in a terminal, in an editor, or by an app such as T3 Code \
        can be answered by the accounts added here. A new conversation goes to the \
        first that has room, in the order set under Accounts, and by default \
        stays on that account until it has no room left or you move it. To have a \
        long one compacted first, choose a model under Accounts.

        Graft adds two lines to the env block of ~/.claude/settings.json and takes \
        them out again when this list is empty or Graft quits. Sessions started \
        before a change keep what they started with.
        """)

    static let piExplanation = L10n.text("""
        Pi can be answered by the accounts added here. A new conversation goes to \
        the first that has room, in the order set under Accounts, and by default \
        stays on that account until it has no room left.

        Graft puts claude-graft.ts in ~/.pi/agent/extensions and takes it out when \
        this list is empty. Pi sessions started before a change keep what they \
        started with, and go straight to Anthropic whenever the relay is not running.
        """)

    static let ownExplanation = L10n.text("""
        With Use own account off, only the accounts added here answer, and nothing \
        does while all of them are full. A request tied to a file or a tool kept in \
        the signed-in account still goes to that account.
        """)

    private var isCommandLine: Bool { claude == UsagePoolController.commandLineKey }
    private var isPi: Bool { claude == UsagePoolController.piKey }

    var body: some View {
        Section {
            if let message = pool.loadProblem {
                OneLineNote(text: message, more: nil, topic: "Shared usage", attention: true, id: "shared-usage.problem")
            } else if !UsagePoolController.isSupported {
                Text("Sharing usage needs macOS 15 or later.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .identified("shared-usage.unsupported")
            } else {
                ForEach(lenders, id: \.self) { lender in
                    LenderRow(claude: claude, lender: lender,
                              entry: pool.profile(of: lender).flatMap(usage.entry(for:))
                                  ?? pool.entry(forAccount: lender))
                }
                notes
                if showsNothing {
                    Text("No accounts added")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .identified("shared-usage.none")
                }
            }
        } header: {
            // Adding is in the heading, where it belongs to the whole list
            // and costs no row of its own.
            SectionHeader(title: "Shared usage",
                          info: (isPi ? Self.piExplanation
                              : isCommandLine ? Self.commandLineExplanation : Self.explanation)
                              + "\n\n" + Self.ownExplanation,
                          id: "shared-usage-info", caution: Self.caution) {
                if UsagePoolController.isSupported && pool.loadProblem == nil { headerTrailing }
            }
        }
    }

    private var lenders: [String] { pool.lenders(of: claude) }

    /// Other Claudes and accounts already signed in elsewhere, then a new one.
    private var candidates: [String] {
        let taken = Set(lenders + [claude])
        return (pool.claudes + pool.accounts.map(\.id)).filter { !taken.contains($0) }
    }

    /// A section with nothing in it draws an empty box under its heading.
    private var showsNothing: Bool {
        lenders.isEmpty && noteLines.isEmpty
    }

    private var isSigningIn: Bool {
        if case .waiting(claude) = signIn.phase { return true }
        return false
    }

    private var addMenu: some View {
        Menu {
            ForEach(candidates, id: \.self) { key in
                Button(pool.name(of: key)) { pool.addLender(key, to: claude) }
            }
            if !candidates.isEmpty { Divider() }
            Button("Sign In to Another Account…") { signIn.start(for: claude, interactive: true) }
                .disabled(isSigningIn)
        } label: {
            Label(lenders.isEmpty ? "Add an Account" : "Add Another Account", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .identified("shared-usage.add")
    }

    /// Beside Add rather than under the list, which has no row to spare in a
    /// window at its smallest.
    private var ownAccount: some View {
        Toggle("Use own account", isOn: Binding(get: { pool.usesOwn(claude) },
                                                set: { pool.setUsesOwn($0, for: claude) }))
            .toggleStyle(.checkbox)
            .font(.callout)
            .lineLimit(1)
            .fixedSize()
            .help("Off, only the accounts below answer. Chats, artifacts and connectors stay with the signed-in account.")
            .identified("shared-usage.own")
    }

    /// A sign-in under way, or one that failed, stands where Add is while it
    /// lasts: Add has nothing to offer then, and a row of its own pushed the
    /// list past the bottom of the window.
    @ViewBuilder
    private var headerTrailing: some View {
        switch signIn.phase {
        case .waiting(claude):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Finish signing in in your browser.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .identified("shared-usage.signing-in")
                // A bare "Cancel" in a list of every control says nothing
                // about what it would stop.
                Button("Cancel") { signIn.cancel() }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("Cancel Signing In"))
                    .identified("shared-usage.cancel-sign-in")
            }
        case .failed(claude, let message):
            HStack(spacing: 6) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(message)
                    .identified("shared-usage.sign-in-failed")
                Button("OK") { signIn.dismissFailure() }
                    .controlSize(.small)
                    .identified("shared-usage.dismiss-sign-in-failure")
            }
        default:
            HStack(spacing: 12) {
                if !lenders.isEmpty { ownAccount }
                addMenu
            }
        }
    }

    /// One line at most, whatever needs saying. Three of them under the list
    /// were three rows below the bottom of the window, so the most pressing
    /// is shown and the others wait behind its ⓘ.
    @ViewBuilder
    private var notes: some View {
        let lines = noteLines
        if let first = lines.first {
            HStack(alignment: .firstTextBaseline) {
                OneLineNote(text: first.text,
                            more: lines.count > 1 ? lines.map(\.text).joined(separator: "\n\n") : nil,
                            topic: "Shared usage", attention: first.attention, id: first.id)
                Spacer()
                // Only beside its own line: beside another, "Turn On" would
                // read as turning that on.
                if first.id == Self.openAtLoginNote {
                    Button("Turn On") { problem = settings.setOpenAtLogin(true) }
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("Turn On Open at Login"))
                        .identified("shared-usage.turn-on-open-at-login")
                }
            }
        }
    }

    private static let openAtLoginNote = "shared-usage.open-at-login"

    /// Most pressing first: something wrong, then what this Claude is waiting
    /// on, then the reminder.
    private var noteLines: [(text: String, attention: Bool, id: String)] {
        var lines: [(text: String, attention: Bool, id: String)] = []
        if let problem = pool.saveProblem ?? (lenders.isEmpty ? nil : problem ?? pool.problem) {
            lines.append((problem, true, "shared-usage.problem"))
        }
        if pool.nobodyAnswers(claude) {
            lines.append((L10n.text("No account here can answer, and the signed-in one is turned off"), true,
                          "shared-usage.nobody"))
        }
        if let line = environmentLine {
            lines.append((line.text, line.attention, "shared-usage.environment"))
        }
        // The relay is what a connected Claude Code sends everything through,
        // so after a restart it has to be back before that Claude is used.
        if !lenders.isEmpty, !settings.openAtLogin {
            lines.append((L10n.text("Open at Login keeps this working after a restart"), false, Self.openAtLoginNote))
        }
        return lines.filter(\.attention) + lines.filter { !$0.attention }
    }

    private var environmentLine: (text: String, attention: Bool)? {
        if isCommandLine { return commandLineLine }
        if isPi { return piLine }
        switch pool.environment[claude] {
        case .waiting:
            return (L10n.text("Starts the next time this Claude opens."), false)
        case .leaving:
            return (L10n.text("Stops when this Claude next closes."), false)
        case .conflict(let name, _):
            return (L10n.format("Not shared: this Claude already sets %@", name), true)
        case .unreadable:
            return (L10n.text("Not shared: this Claude's Code environment is unreadable"), true)
        case .on, .off, nil:
            return nil
        }
    }

    private var piLine: (text: String, attention: Bool)? {
        guard !lenders.isEmpty else { return nil }
        switch pool.piState {
        case .waiting:
            return (L10n.text("Starts once the relay is running."), false)
        case .needsShaping:
            return (L10n.text("Not shared: Pi needs @gotgenes/pi-anthropic-auth"), true)
        case .unwritable:
            return (L10n.text("Not shared: ~/.pi/agent/extensions could not be written"), true)
        case .on, .off:
            return nil
        }
    }

    private var commandLineLine: (text: String, attention: Bool)? {
        guard !lenders.isEmpty else { return nil }
        switch pool.commandLineState {
        case .waiting:
            return (L10n.text("Starts once the relay is running."), false)
        case .conflict(let name):
            return (L10n.format("Not shared: Claude Code's settings already set %@", name), true)
        case .unreadable:
            return (L10n.text("Not shared: ~/.claude/settings.json could not be read"), true)
        case .on, .off:
            return nil
        }
    }
}

private struct LenderRow: View {
    let claude: String
    let lender: String
    let entry: UsageMonitor.Entry?
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var signIn = Shared.accountSignIn
    @State private var askingToRemove = false

    var body: some View {
        let name = pool.name(of: lender)
        let activity = pool.activity(of: lender)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // Name and state are one element, and the button beside them is
            // another: spoken over the whole row, the button took the row's
            // name and VoiceOver said the account twice and the action never.
            HStack(alignment: .center, spacing: 8) {
                // The colour it wears in the menu bar, which is how a
                // lit icon there is matched to an account here.
                if let icon = FrontIcon.image(for: pool.preset(of: lender)) {
                    Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        .accessibilityHidden(true)
                }
                Text(name).fontWeight(.medium).lineLimit(1)
                    .layoutPriority(1)
                Text(state)
                    .font(.caption)
                    .foregroundStyle(attention ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .help(state)
            }
            .spoken(name, value: state)
            .identified("lender.\(token)")
            Spacer(minLength: 8)
            if entry?.usage != nil || activity.limits != nil {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    if let figures = activity.figures(live: entry?.usage, now: context.date) {
                        let five = figures.fiveHour.map {
                            timed(L10n.format("5h %ld%%", $0), figures.fiveHourReset, now: context.date)
                        }
                        let week = timed(L10n.format("Week %ld%%", figures.week), figures.weekReset, now: context.date)
                        HStack(spacing: 8) {
                            if let five, let used = figures.fiveHour { meter(five, used: used) }
                            meter(week, used: figures.week)
                        }
                        .foregroundStyle(entry?.isDimmed == true ? Color.secondary.opacity(0.6) : Color.secondary)
                        .help(figuresHelp(figures))
                        .spoken([five, week].compactMap { $0 }.joined(separator: " · "), value: "")
                        .identified("lender.\(token).usage")
                    }
                }
            }
            LastUsedButton(name: name, date: activity.lastUsed)
                .identified("lender.\(token).last-used")
            if pool.needsSignIn(lender) {
                Button("Sign In Again") { signIn.renew(lender, at: claude, interactive: true) }
                    .controlSize(.small)
                    .disabled(signIn.phase != .idle)
                    .accessibilityLabel(L10n.format("Sign in to %@ again", name))
                    .identified("lender.\(token).sign-in-again")
            }
            Button {
                askingToRemove = true
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .help("Stop drawing on this account")
            .accessibilityLabel(L10n.format("Stop drawing on %@", name))
            .identified("lender.\(token).remove")
            .confirmationDialog(L10n.format("Stop drawing on %@?", name), isPresented: $askingToRemove,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) { pool.removeLender(lender, from: claude) }
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                if isAccount && pool.borrowers(of: lender).count == 1 {
                    Text("This is the last place using this login. Removing it deletes the login from this Mac. You can sign in again later.")
                } else {
                    Text(L10n.format("Only %@ will stop drawing on this account. Its login stays on this Mac.", pool.name(of: claude)))
                }
            }
        }
        .padding(.vertical, 2)
    }

    // Both bars fit in the height of the icon so two lenders still fit the smallest window.
    private func meter(_ label: String, used: Int) -> some View {
        let color = Color(nsColor: pool.preset(of: lender).accentColor)
        return Text(label)
            .font(.caption.monospacedDigit())
            .lineLimit(1)
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) {
                GeometryReader { box in
                    Capsule().fill(color.opacity(0.20))
                    Capsule().fill(color).frame(width: box.size.width * CGFloat(min(100, max(0, used))) / 100)
                }
                .frame(height: 2)
            }
    }

    private func timed(_ figure: String, _ reset: Date?, now: Date) -> String {
        reset.flatMap { Graft.countdown(to: $0, from: now) }.map { "\(figure) (\($0))" } ?? figure
    }

    private func figuresHelp(_ figures: Graft.Usage) -> String {
        [figures.fiveHourReset.map { L10n.format("5 hours reset %@", UsageMonitor.clock($0)) },
         figures.weekReset.map { L10n.format("Week resets %@", UsageMonitor.clock($0)) }]
            .compactMap { $0 }.joined(separator: "\n")
    }

    private var isAccount: Bool { lender.hasPrefix(UsagePoolController.accountPrefix) }

    /// A Claude goes by its profile folder, as every other control naming a
    /// profile does, and an account by the id it was saved under, which is the
    /// same in every language where the email on screen may not be unique.
    private var token: String {
        if let profile = pool.profile(of: lender) { return profile.lastPathComponent }
        return isAccount ? String(lender.dropFirst(UsagePoolController.accountPrefix.count)) : lender
    }

    private var sameAsBorrower: Bool {
        guard let own = pool.accountUuid(of: claude) else { return false }
        return pool.accountUuid(of: lender) == own
    }

    private var attention: Bool { sameAsBorrower || pool.needsAttention(lender) }

    private var state: String {
        var parts: [String] = []
        if sameAsBorrower {
            parts.append(claude == UsagePoolController.commandLineKey ? L10n.text("Same account as the command line")
                         : claude == UsagePoolController.piKey ? L10n.text("Same account as Pi")
                         : L10n.text("Same account as this Claude"))
        } else if let other = pool.sameAccount(as: lender, besides: claude) {
            parts.append(L10n.format("Same account as %@", pool.name(of: other)))
        }
        parts.append(pool.condition(of: lender))
        return parts.joined(separator: " · ")
    }
}

/// Conversations in the dropdown, each with the account answering it and a
/// menu to move it, and the account the next one in the Claude in front starts
/// on. Only conversations from a Claude that has accounts to draw on are
/// listed, the one in front first.
struct SharedChats: View {
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var frontmost = Shared.frontmost

    var body: some View {
        let front = pool.claudeKey(for: frontmost.profile)
        ConversationList(chats: pool.chats(front: frontmost.profile), front: front,
                         next: pool.nextConversation(in: front))
    }
}

/// The dropdown's word that the relay is carrying on with the logins it was
/// last given, because this Graft cannot read the key to give it current ones.
/// Every update arrives under a signature the keychain item has never seen,
/// and nothing else said why lending had stopped following the logins.
struct LendingPausedNotice: View {
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        if pool.lendingPaused {
            Button { pool.openKeychain(interactive: true) } label: {
                Label("Lending paused · open the keychain", systemImage: "lock")
                    .font(.callout)
            }
            .buttonStyle(.link)
            .help("Graft cannot read Claude's logins until macOS lets it into the keychain, so it cannot hand them to the relay. macOS asks once; choose Always Allow.")
            .identified("lending-paused")
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }
}

/// Apart from where the list comes from, so the layout suite can draw it from
/// figures: in there no relay has carried anything.
///
/// The conversation in front comes first and on its own, since it is the one
/// whose account the menu bar lights and the one somebody opening the dropdown
/// is asking about. The rest wait behind a line that says how many there are:
/// five rows of other conversations pushed the figures out of a short screen.
struct ConversationList: View {
    let chats: [UsagePoolController.Chat]
    var front: String? = nil
    /// Nil where the Claude in front draws on nobody.
    var next: UsagePoolController.NextConversation? = nil
    @State private var othersShown: Bool

    init(chats: [UsagePoolController.Chat], front: String? = nil,
         next: UsagePoolController.NextConversation? = nil, othersShown: Bool = false) {
        self.chats = chats
        self.front = front
        self.next = next
        _othersShown = State(initialValue: othersShown)
    }

    private var inFront: UsagePoolController.Chat? {
        chats.first.flatMap { $0.claude == front ? $0 : nil }
    }

    var body: some View {
        if !chats.isEmpty || next != nil {
            let others = chats.filter { $0.id != inFront?.id }
            let showClaude = Set(chats.map(\.claude)).count > 1
            VStack(alignment: .leading, spacing: 5) {
                // The count shares the heading's line: under the conversation
                // in front it was a third line for a section of one row.
                HStack(spacing: 6) {
                    Text("Claude Code")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                        .identified("conversations")
                    Spacer(minLength: 6)
                    if inFront != nil, !others.isEmpty {
                        Button {
                            othersShown.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                Text(L10n.format("Other conversations · %ld", others.count))
                                    .font(.subheadline)
                                Image(systemName: othersShown ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.format("Other conversations · %ld", others.count))
                        .accessibilityValue(othersShown ? L10n.text("Shown") : L10n.text("Hidden"))
                        .identified("conversations.others")
                    }
                }
                if let inFront {
                    ChatRow(chat: inFront, showClaude: false, inFront: true)
                }
                if inFront == nil || othersShown {
                    ForEach(others) { chat in
                        ChatRow(chat: chat, showClaude: showClaude, inFront: false)
                    }
                }
                if let next {
                    NextChatRow(next: next)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 2)
        }
    }
}

/// Where the next conversation begun in the Claude in front starts, for that
/// one conversation: the first to begin takes the choice, and it runs out
/// unused after `UsagePoolController.nextWindow` or at sleep.
private struct NextChatRow: View {
    let next: UsagePoolController.NextConversation
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        let title = L10n.text("Next conversation")
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1)
                if let until {
                    Text(until)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .spoken(title, value: until ?? "")
            .identified("next-conversation")
            Spacer(minLength: 4)
            if next.chosen != nil {
                Button { pool.startNext(in: next.claude, on: nil) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Go by the order again")
                .accessibilityLabel(L10n.text("Cancel the choice for the next conversation"))
                .identified("next-conversation.cancel")
            }
            Menu {
                Picker(selection: Binding(get: { next.chosen ?? "" },
                                          set: { pool.startNext(in: next.claude, on: $0.isEmpty ? nil : $0) })) {
                    Text("Automatic").tag("")
                    ForEach(next.choices, id: \.self) { choice in
                        Text(pool.roomTitle(of: choice)).tag(choice)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    if let key = next.chosen, let icon = FrontIcon.image(for: pool.preset(of: key)) {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                    }
                    Text(chosen).font(.callout)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Which account the next conversation in this Claude starts on")
            .accessibilityLabel(L10n.text("Account the next conversation starts on"))
            .accessibilityValue(chosen)
            .identified("next-conversation.account")
        }
    }

    private var chosen: String { next.chosen.map(pool.name(of:)) ?? L10n.text("Automatic") }

    private var until: String? {
        next.until.map { L10n.format("Until %@", $0.formatted(date: .omitted, time: .shortened)) }
    }
}

private struct ChatRow: View {
    let chat: UsagePoolController.Chat
    let showClaude: Bool
    var inFront = false
    @ObservedObject private var pool = Shared.usagePool

    var body: some View {
        let title = chat.title ?? L10n.text("Untitled conversation")
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                // Which Claude it is in rides on the title's line; only an
                // account that could not take it earns a line of its own.
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(title)
                        .fontWeight(inFront ? .medium : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if showClaude, !chat.passedOver {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if chat.passedOver {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
            .spoken(title, value: showsDetail ? detail : "")
            .identified("conversation.\(chat.id)")
            Spacer(minLength: 4)
            Menu {
                // A picker, because a menu draws a picker's choice with the
                // checkmark it draws for any menu item that is on. A label
                // carrying a checkmark symbol was dropped as an icon, and the
                // menu showed no choice at all.
                Picker(selection: Binding(get: { chat.assigned ?? "" },
                                          set: { pool.assign(chat.id, to: $0.isEmpty ? nil : $0) })) {
                    Text(pool.automaticTitle(chat)).tag("")
                    ForEach(chat.choices, id: \.self) { choice in
                        Text(pool.roomTitle(of: choice)).tag(choice)
                    }
                } label: {
                    EmptyView()
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                // The same picture the menu bar lights, so the two are read
                // as one fact.
                HStack(spacing: 4) {
                    if let key = answeringKey, let icon = FrontIcon.image(for: pool.preset(of: key)) {
                        Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                    }
                    Text(answering).font(.callout)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Which account answers this conversation")
            // The menu shows only the account, and five of them reading
            // "Claude 2" would not say which conversation each one moves.
            .accessibilityLabel(L10n.format("Account answering “%@”", title))
            .accessibilityValue(answering)
            .identified("conversation.\(chat.id).account")
        }
    }

    private var showsDetail: Bool { showClaude || chat.passedOver }

    private var answeringKey: String? { UsagePoolController.answeringKey(chat) }

    /// Who answered last, or who it was moved to and has not answered yet,
    /// and whether that was chosen or left to the ranking: with "Auto" in
    /// front it may move on its own, without it it stays where it was put.
    private var answering: String {
        guard let key = answeringKey else { return L10n.text("Automatic") }
        return chat.assigned == nil ? L10n.format("Auto · %@", pool.name(of: key)) : pool.name(of: key)
    }

    private var detail: String {
        if chat.passedOver, let assigned = chat.assigned {
            return L10n.format("%@ had no room", pool.name(of: assigned))
        }
        return L10n.format("in %@", pool.name(of: chat.claude))
    }
}
