import SwiftUI

/// Every account in one place: which is used up first, which start their
/// sessions by themselves, and the ones signed in through Graft, with the way
/// to sign each in again or take it out of every Claude.
struct AccountsView: View {
    @ObservedObject private var pool = Shared.usagePool

    static let explanation = L10n.text("""
        An account signed in here has no Claude of its own. It answers the Code \
        tab of the Claudes that draw on it, and nothing else about it is used.

        Its usage is asked of Anthropic where its login allows that. Otherwise \
        the figures are what Anthropic said on its last answer, and Start \
        Session is the way to ask for new ones.
        """)

    static let orderExplanation = L10n.text("""
        A new Code conversation starts on the first account with room. By default \
        it stays there until the limit is reached, then stays on the next available \
        account. By weekly reset puts the account whose week ends soonest first. \
        With My order, you can switch back automatically after a reset. An account \
        you choose for a conversation takes priority until you select Automatic.

        An account with nothing left, or nothing left for the model asked for, \
        is passed over wherever it stands: a model one account has run out of \
        starts on the next, while the other models still start on the first.

        A conversation moves whole unless you choose a model to compact it first. \
        A long one is then compacted the way Claude Code compacts one that has \
        filled up: the latest messages stay as they are, and some detail of the \
        earlier ones is lost. Pi's conversations always move whole, and so do all \
        of them where Claude Code's own auto-compact is off.

        With Auto-start on, an account is sent one short message whenever its \
        five-hour window has run out, so the next window is already counting \
        when you come to use it. The keychain is never asked for it: an account \
        whose login cannot be read, or is refused, is tried again later, and its \
        row says why. Give an account times with the clock beside its switch and \
        its window is opened at those times instead, when none is open then.
        """)

    var body: some View {
        let order = pool.order()
        Form {
            Section {
                ForEach(Array(order.enumerated()), id: \.element) { place, key in
                    OrderRow(key: key, place: place, count: order.count)
                        .controls(key: key, pool: pool)
                }
                if pool.orderIsSet && order.count > 1 {
                    Toggle(isOn: Binding(get: { pool.sharing.returnToPreferred == true },
                                         set: { pool.setReturnToPreferred($0) })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Return to the preferred account")
                            Text("When an account higher in My order has room again, use it on the next turn. Switching may lose cached prompts and earlier reasoning.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityAction { pool.setReturnToPreferred(pool.sharing.returnToPreferred != true) }
                    .identified("order.return")
                }
                if pool.sharesAnything {
                    Picker(selection: Binding(get: { pool.sharing.compactor }, set: { pool.setCompactor($0) })) {
                        Text("Off").tag(PoolCompaction.Writer.off)
                        Text(verbatim: "Haiku").tag(PoolCompaction.Writer.haiku)
                        Text(verbatim: "Sonnet").tag(PoolCompaction.Writer.sonnet)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Compact before changing accounts")
                            Text("The model you choose summarizes a long conversation before another account answers it, so less of that account is used. Some earlier detail is lost.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .pickerStyle(.menu)
                    .identified("order.compact")
                }
            } header: {
                SectionHeader(title: "Order of use", info: Self.orderExplanation, id: "order-info") {
                    if order.count > 1 {
                        Picker(L10n.text("Order of use"), selection: Binding(
                            get: { pool.orderIsSet },
                            set: { pool.setOrder($0 ? order : []) })) {
                            Text("By weekly reset").tag(false)
                            Text("My order").tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .fixedSize()
                        .identified("order.mode")
                    }
                }
            }
            if pool.accounts.isEmpty {
                Section {
                    Text("No accounts are signed in. Add one from a Claude's Shared usage.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .identified("accounts.none")
                }
            }
            ForEach(pool.accounts) { account in
                AccountSection(account: account)
                    .controls(account: account.id)
            }
        }
        .formStyle(.grouped)
        .navigationSubtitle(L10n.text("Sessions, order and sign-ins"))
        .onAppear { pool.askSignIns() }
    }
}

private extension View {
    /// A row about a Claude or an account, whichever the key names.
    @ViewBuilder
    func controls(key: String, pool: UsagePoolController) -> some View {
        if let profile = pool.profile(of: key) { controls(profile: profile) } else { controls(account: key) }
    }
}

/// One account's switch for sessions that start by themselves.
struct AutoSessionToggle: View {
    let key: String
    let name: String
    @ObservedObject private var sessions = Shared.autoSessions

    var body: some View {
        Toggle(L10n.text("Auto-start"), isOn: Binding(get: { sessions.isOn(key) },
                                                      set: { sessions.set(key, on: $0) }))
            .help(sessions.state(of: key)
                  ?? L10n.text("Starts this account's next five-hour window by itself when the last one runs out"))
            .accessibilityLabel(L10n.format("Start sessions automatically for %@", name))
            // On macOS 27.2 the switch reached assistive apps with its value and no press.
            .accessibilityAction { sessions.set(key, on: !sessions.isOn(key)) }
            .identified("auto-session")
    }
}

/// Opens the times an account's sessions start at, beside its switch.
struct AutoSessionTimesButton: View {
    let key: String
    let name: String
    @ObservedObject private var sessions = Shared.autoSessions
    @State private var shown = false

    var body: some View {
        let timed = !sessions.times(of: key).isEmpty
        Button { shown = true } label: {
            Label(L10n.format("Times %@ starts its sessions at", name),
                  systemImage: timed ? "clock.fill" : "clock")
                .labelStyle(.iconOnly)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(timed ? Color.accentColor : Color.secondary)
        .help(timed ? L10n.text("Starts its sessions at set times") : L10n.text("Start its sessions at set times instead"))
        .identified("auto-session-times")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            AutoSessionTimes(key: key, name: name)
        }
    }
}

/// The times themselves: each can go, and another can be added.
struct AutoSessionTimes: View {
    let key: String
    let name: String
    @ObservedObject private var sessions = Shared.autoSessions
    @State private var adding = Calendar.current.date(bySettingHour: 6, minute: 0, second: 0, of: Date()) ?? Date()

    private static func clock(_ minute: Int) -> String {
        let day = Calendar.current.startOfDay(for: Date())
        let moment = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) ?? day
        return moment.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        let times = sessions.times(of: key)
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.format("When %@ starts a session", name)).font(.headline)
            if times.isEmpty {
                Text("Whenever the last one runs out")
                    .foregroundStyle(.secondary)
                    .identified("auto-session-times.none")
            }
            ForEach(times, id: \.self) { minute in
                let clock = Self.clock(minute)
                HStack {
                    Text(clock).monospacedDigit()
                    Spacer()
                    Button { sessions.remove(minute, from: key) } label: {
                        Label(L10n.format("Remove %@", clock), systemImage: "minus.circle")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                    .identified("auto-session-times.\(minute).remove")
                }
            }
            HStack {
                DatePicker(L10n.text("Start at"), selection: $adding, displayedComponents: .hourAndMinute)
                    // The stepper style's arrows reach assistive apps with no name.
                    .datePickerStyle(.field)
                    .fixedSize()
                    .identified("auto-session-times.at")
                Spacer()
                Button("Add Time") {
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: adding)
                    sessions.add((parts.hour ?? 0) * 60 + (parts.minute ?? 0), to: key)
                }
                .identified("auto-session-times.add")
            }
            Text("With times set, a five-hour window is opened at each of them if none is open then, and at no other time. A time this Mac sleeps through is acted on for half an hour after it. Adding one turns Auto-start on.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 300)
    }
}

/// The same history beside the account and wherever it lends.
struct LastUsedButton: View {
    let name: String
    let date: Date?
    @State private var shown = false

    var body: some View {
        let title = L10n.format("Last answer from %@", name)
        let when = date?.formatted(date: .abbreviated, time: .shortened)
            ?? L10n.text("No answers seen by Graft yet")
        Button { shown = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "clock.arrow.circlepath")
                if let date {
                    Text(Calendar.current.isDateInToday(date)
                         ? date.formatted(date: .omitted, time: .shortened)
                         : date.formatted(date: .numeric, time: .omitted))
                }
            }
            .font(.caption.monospacedDigit())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .fixedSize()
        .help(title + ": " + when)
        .accessibilityLabel(title)
        .accessibilityValue(when)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(when)
                Text("The last answer Graft relayed on this Mac, in local time. Chats on the web, phone and cloud routines aren't counted.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(width: 270, alignment: .leading)
        }
    }
}

private struct WeeklyTargetButton: View {
    let key: String
    let name: String
    @ObservedObject private var pool = Shared.usagePool
    @State private var shown = false

    var body: some View {
        let target = pool.weeklyTarget(of: key)
        let title = L10n.format("Weekly switch point for %@", name)
        Button { shown = true } label: {
            HStack(spacing: 3) {
                Image(systemName: "arrow.left.arrow.right")
                Text("\(target)%")
            }
            .font(.caption.monospacedDigit())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(target == PoolPolicy.weeklyRange.upperBound ? Color.secondary : Color.accentColor)
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue("\(target)%")
        .identified("order.weekly-target")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.headline)
                Stepper(L10n.format("Switch at %ld%%", target), value: Binding(
                    get: { pool.weeklyTarget(of: key) }, set: { pool.setWeeklyTarget($0, for: key) }
                ), in: PoolPolicy.weeklyRange)
                .identified("weekly-target.percent")
                Text("At this much weekly usage, Graft tries other accounts first. This one can still answer if none has room. Five-hour and model limits don't change. After a reset, existing chats normally stay where they moved.")
                    .font(.caption).foregroundStyle(.secondary)
                Button(L10n.format("Reset to %ld%%", PoolPolicy.weeklyRange.upperBound)) {
                    pool.setWeeklyTarget(PoolPolicy.weeklyRange.upperBound, for: key)
                }
                .disabled(target == PoolPolicy.weeklyRange.upperBound)
                .identified("weekly-target.reset")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(14)
            .frame(width: 290, alignment: .leading)
        }
    }
}

/// One account: its place, what its week has left, and its controls.
private struct OrderRow: View {
    let key: String
    let place: Int
    let count: Int

    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var sessions = Shared.autoSessions

    var body: some View {
        let name = pool.name(of: key)
        HStack(spacing: 8) {
            if count > 1 {
                Text("\(place + 1)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 18, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            if let image = FrontIcon.image(for: pool.preset(of: key)) {
                Image(nsImage: image).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
            }
            Text(name).lineLimit(1).layoutPriority(1).identified("order.name")
            Spacer(minLength: 8)
            // On a clock of its own: a countdown no figure changes for.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let line = line(now: context.date)
                Text(line.text)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(line.failed ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .help(line.text)
                    .identified("order.state")
            }
            LastUsedButton(name: name, date: pool.activity(of: key).lastUsed)
                .identified("order.last-used")
            WeeklyTargetButton(key: key, name: name)
                .disabled(pool.allowance(of: key) == nil)
            if count > 1 {
                Menu {
                    Button("Use First") { pool.move(key, to: 0) }.disabled(place == 0)
                    Button("Move Up") { pool.move(key, to: place - 1) }.disabled(place == 0)
                    Button("Move Down") { pool.move(key, to: place + 1) }.disabled(place == count - 1)
                } label: {
                    Label(L10n.format("Move %@", name), systemImage: "arrow.up.arrow.down")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Change its place in the order")
                .identified("order.move")
            }
            if key != UsagePoolController.commandLineKey && key != UsagePoolController.piKey {
                // A switch in a form takes the whole row for its label and leaves the name none.
                Text("Auto-start")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityHidden(true)
                AutoSessionTimesButton(key: pool.autoStartKey(of: key), name: name)
                AutoSessionToggle(key: pool.autoStartKey(of: key), name: name)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }
        }
    }

    /// Why its sessions are not starting, when they are not; otherwise its week.
    private func line(now: Date) -> (text: String, failed: Bool) {
        if sessions.failed(key, now: now), let state = sessions.state(of: key, now: now) { return (state, true) }
        guard let figures = pool.activity(of: key).figures(live: pool.figures(of: key), now: now)
        else { return (L10n.text("No usage reported yet"), false) }
        let week = L10n.format("Week %ld%%", figures.week)
        return (figures.weekReset.flatMap { Graft.countdown(to: $0, from: now) }.map { "\(week) (\($0))" } ?? week, false)
    }
}

private struct AccountSection: View {
    let account: PoolAccount

    @EnvironmentObject private var store: ShortcutStore
    @EnvironmentObject private var usage: UsageMonitor
    @ObservedObject private var pool = Shared.usagePool
    @ObservedObject private var signIn = Shared.accountSignIn
    @State private var name = ""
    @FocusState private var naming: Bool
    @State private var choosingColour = false
    @State private var starting = false
    @State private var problem: String?
    @State private var askingToRemove = false

    private var id: String { account.id }
    private var entry: UsageMonitor.Entry? { pool.entry(forAccount: id) }
    private var shownName: String { pool.name(of: id) }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                colourButton
                TextField(L10n.text("Name"), text: $name, prompt: Text(account.email ?? ""))
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .focused($naming)
                    .onSubmit { pool.rename(id, to: name) }
                    // Kept on the way out as well: a name typed and left for
                    // another field is a name meant.
                    .onChange(of: naming) { editing in
                        if !editing { pool.rename(id, to: name) }
                    }
                    .identified("name")
                Spacer(minLength: 8)
                Text(state)
                    .font(.caption)
                    .foregroundStyle(pool.needsAttention(id) ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .help(state)
                    .identified("state")
            }
            // On one row, not the section, whose modifiers land on every row.
            .onAppear { name = account.name ?? "" }
            .confirmationDialog(L10n.format("Remove “%@”?", shownName), isPresented: $askingToRemove,
                                titleVisibility: .visible) {
                Button("Remove Account", role: .destructive) { pool.remove(account: id) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(L10n.format("""
                    It is taken out of %@, and its login is deleted from this Mac. \
                    Signing in again brings it back.
                    """, borrowers))
            }
            .alert("Could not start a session", isPresented: .constant(problem != nil)) {
                Button("OK") { problem = nil }
            } message: {
                Text(problem ?? "")
            }
            UsageSummary(entry: entry)
            HStack(spacing: 8) {
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(details)
                    .identified("details")
                Spacer(minLength: 8)
                actions
            }
        } header: {
            SectionHeader(title: shownName, info: AccountsView.explanation, id: "account-info") {
                if let entry, asksAnthropic {
                    UsageFreshness(entry: entry) {
                        usage.refresh(store, interactive: true, account: id)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else if let entry, entry.refreshed != nil {
                    Text(entry.freshness())
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .identified("freshness")
                }
            }
        }
    }

    /// The usage endpoint answers only a login allowed to read the profile.
    private var asksAnthropic: Bool { account.scopes.contains(ClaudeCredentials.usageScope) }

    private var borrowers: String {
        pool.borrowers(of: id).map(pool.name(of:)).joined(separator: ", ")
    }

    private var state: String {
        var parts: [String] = []
        if let claude = pool.claude(sameAccountAs: id) {
            parts.append(L10n.format("Same account as %@", pool.name(of: claude)))
        }
        parts.append(pool.condition(of: id))
        return parts.joined(separator: " · ")
    }

    /// Whose address it is, once it goes by another name, then who draws on
    /// it and how long its login lasts.
    private var details: String {
        var parts: [String] = []
        if account.name != nil, let email = account.email { parts.append(email) }
        parts.append(L10n.format("Used by %@", borrowers))
        parts.append(L10n.format("Login lasts until %@",
                                 account.expires.formatted(date: .abbreviated, time: .omitted)))
        return parts.joined(separator: " · ")
    }

    /// A sign-in under way, or one that failed, stands where the buttons are
    /// while it lasts, as it does in a Claude's own list.
    @ViewBuilder
    private var actions: some View {
        switch signIn.phase {
        case .waiting(id):
            ProgressView().controlSize(.small)
            Text("Finish signing in in your browser.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .identified("signing-in")
            Button("Cancel") { signIn.cancel() }
                .controlSize(.small)
                .accessibilityLabel(L10n.text("Cancel Signing In"))
                .identified("cancel-sign-in")
        case .failed(id, let message):
            Text(message)
                .font(.caption)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .help(message)
                .identified("sign-in-failed")
            Button("OK") { signIn.dismissFailure() }
                .controlSize(.small)
                .identified("dismiss-sign-in-failure")
        default:
            if pool.lending[id] == .ready, entry?.mayStartSession ?? true {
                Button(action: start) {
                    if starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Start Session")
                    }
                }
                .controlSize(.small)
                .disabled(starting)
                .help("Sends one short message to this account to open its five-hour window")
                .accessibilityLabel(L10n.format("Start Session for %@", shownName))
                .identified("start-session")
            }
            Button("Sign In Again") { signIn.renew(id, at: id, interactive: true) }
                .controlSize(.small)
                .disabled(signIn.phase != .idle)
                .help("Replaces this account's login with a new one, for another year")
                .accessibilityLabel(L10n.format("Sign in to %@ again", shownName))
                .identified("sign-in-again")
            Button("Remove…") { askingToRemove = true }
                .controlSize(.small)
                .accessibilityLabel(L10n.format("Remove %@", shownName))
                .identified("remove")
        }
    }

    private func start() {
        guard !starting else { return }
        starting = true
        pool.startSession(account: id) { failure in
            starting = false
            problem = failure
        }
    }

    /// An account that is also a Claude here wears that Claude's colour, which
    /// is changed on that Claude.
    private var colourButton: some View {
        let worn = pool.preset(of: id)
        let fixed = pool.claude(sameAccountAs: id)
        return Button { choosingColour.toggle() } label: {
            icon(worn).frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .disabled(fixed != nil)
        .help(fixed.map { L10n.format("Same account as %@", pool.name(of: $0)) } ?? L10n.text("Account colour"))
        .accessibilityLabel(L10n.text("Account colour"))
        .accessibilityValue(Text(worn.title))
        .identified("colour")
        .popover(isPresented: $choosingColour, arrowEdge: .bottom) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(46), spacing: 6), count: 6), spacing: 6) {
                ForEach(Shortcut.IconPreset.allCases) { preset in
                    Button {
                        pool.recolour(id, to: preset)
                        choosingColour = false
                    } label: {
                        icon(preset)
                            .frame(width: 38, height: 38)
                            .padding(4)
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(preset == worn ? Color.accentColor : Color.secondary.opacity(0.2),
                                        lineWidth: preset == worn ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .help(preset.title)
                    .accessibilityLabel(Text(preset.title))
                    .accessibilityValue(Text(preset == worn ? L10n.text("Selected") : ""))
                    .identified("colour.\(preset.rawValue)")
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func icon(_ preset: Shortcut.IconPreset) -> some View {
        if let image = FrontIcon.image(for: preset) {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "app.dashed").resizable().scaledToFit().padding(4)
        }
    }
}
