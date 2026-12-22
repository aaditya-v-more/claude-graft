import Foundation

/// Everything the relay knows, which is only what Graft last told it and what
/// the service has said since. Nothing here is written to disk: tokens least
/// of all, and a restarted relay passes every request through untouched until
/// Graft has told it again.
actor PoolState {
    struct Attempt: Equatable {
        /// Nil for a request from nobody in the pool, which goes out as sent.
        var member: String?
        /// Nil means the token the request arrived with.
        var token: String?
        /// The sender asked only because nobody else is left: it had no room.
        var lastResort = false
    }

    private struct Runtime {
        var served = 0
        var lastServed: Date?
        var lastSeen: Date?
        /// Digest of the lent token the service refused. Lending stops until
        /// Graft hands over a different one, which is what a renewed login is.
        var refusedToken: String?
    }

    private struct Conversation {
        var from: String
        var servedBy: String?
        var lastAt: Date
        var requests = 0
        var model: String?
        var passedOver: [PoolPass] = []
        /// Set by the first answer to a request carrying a thread. From then
        /// on only such answers say where the conversation is: a title asked
        /// for beside it, answered by another account, holds none of it, and
        /// letting it move `servedBy` sent the next turn to an account that
        /// answered `thread_not_found` and named the wrong one in the dropdown.
        var threaded = false
        var startedAt: Date?
        var promptedAt: Date?
        /// Who last answered a turn of the conversation itself. A subagent
        /// answered by another account takes none of it along.
        var turnsBy: String?
    }

    private enum Compacting { case asked, writing }

    /// Long enough for the menu to go on naming a conversation somebody stepped
    /// away from for the afternoon, short enough that the list stays the day's.
    static let conversationMemory: TimeInterval = 24 * 60 * 60

    private var configuration: PoolConfiguration?
    private var memberByDigest: [String: String] = [:]
    private var piDigests: Set<String> = []
    private var lendingDigest: [String: String] = [:]
    private var runtime: [String: Runtime] = [:]
    /// By account rather than by member: two members on one account are one
    /// allowance, and what the service says about either is true of both.
    private var limits: [String: PoolLimits] = [:]
    /// Accounts that said no to one family of models, by account and family,
    /// until when: a week of it spent, or for an hour a plan without it.
    private var shut: [String: [String: Date]] = [:]
    private var conversations: [String: Conversation] = [:]
    /// The sessions each one was started from, by session; see `PoolLineage`.
    private var launchers: [String: [String]] = [:]
    /// The session each `PoolConfiguration.next` choice went to, by choice.
    /// Kept while Graft still sends the choice, which it stops doing once it
    /// has made the choice that conversation's own.
    private var taken: [String: String] = [:]
    private var recent: [PoolRouting] = []
    private var active = 0
    /// Conversations asked to compact for a move that has not been answered
    /// yet. Each is asked once, so that one that cannot still moves, whole.
    private var compacting: [String: Compacting] = [:]
    /// Claudes whose Claude Code showed the refusal instead of compacting,
    /// and until when they are left alone.
    private var unwilling: [String: Date] = [:]

    private func accountKey(_ id: String) -> String {
        configuration?.members.first { $0.id == id }?.account ?? id
    }

    func configure(_ new: PoolConfiguration, now: Date = Date()) {
        let previous = configuration
        configuration = new
        memberByDigest = [:]
        piDigests.removeAll(keepingCapacity: true)
        lendingDigest = [:]
        var kept: [String: Runtime] = [:]
        for member in new.members {
            if member.id == UsagePool.piKey { piDigests.formUnion(member.identify) }
            for digest in member.identify where memberByDigest[digest] == nil {
                memberByDigest[digest] = member.id
            }
            var state = runtime[member.id] ?? Runtime()
            if previous?.members.first(where: { $0.id == member.id })?.account != member.account {
                state.lastServed = nil
            }
            if let token = member.token {
                let digest = UsagePool.digest(token)
                lendingDigest[member.id] = digest
                if memberByDigest[digest] == nil { memberByDigest[digest] = member.id }
                if state.refusedToken != digest { state.refusedToken = nil }
            }
            // The service's own headers are fresher than any poll while the
            // account is in use, and a poll is fresher once it has gone quiet.
            let key = member.account ?? member.id
            if let pushed = member.limits, pushed.observed > (limits[key]?.observed ?? .distantPast) {
                let refused = limits[key]?.refusedUntil
                limits[key] = pushed
                if let refused, refused > now { limits[key]?.refusedUntil = refused }
            }
            if let models = member.limits?.models { limits[key]?.models = models }
            kept[member.id] = state
        }
        runtime = kept
        // An account nobody names any more is forgotten with its members, so
        // what is held stays the size of what Graft describes.
        let named = Set(new.members.map { $0.account ?? $0.id })
        limits = limits.filter { named.contains($0.key) }
        shut = shut.filter { named.contains($0.key) }
        let offered = Set((new.next ?? []).map(\.id))
        taken = taken.filter { offered.contains($0.key) }
    }

    /// Which member a token belongs to. Every request carrying one counts as
    /// that Claude being connected, whatever the request was for.
    func member(for bearer: String, atPiDoor: Bool, now: Date = Date()) -> String? {
        let digest = UsagePool.digest(bearer)
        // Pi can use a saved account's exact token. Its door distinguishes the borrower, not the credential.
        let member = atPiDoor ? (piDigests.contains(digest) ? UsagePool.piKey : nil) : memberByDigest[digest]
        guard let id = member else { return nil }
        runtime[id, default: Runtime()].lastSeen = now
        return id
    }

    /// The sender first, then the accounts it was given, each account once. A
    /// lender on the sender's own account is no lender at all: borrowing from
    /// it spends the very allowance the request was going to spend anyway.
    /// An account given under two names is counted under the first that can
    /// lend: a Claude's own login lapses while it stays closed, and the same
    /// account signed in through Graft lasts a year.
    static func candidates(for sender: PoolMember, in members: [PoolMember],
                           canLend: (PoolMember) -> Bool = { $0.token != nil }) -> [PoolMember] {
        var out = [sender]
        var place: [String: Int] = [sender.account ?? sender.id: 0]
        for id in sender.borrowsFrom ?? [] {
            guard id != sender.id, let lender = members.first(where: { $0.id == id }) else { continue }
            let account = lender.account ?? lender.id
            if let index = place[account] {
                if index > 0, !canLend(out[index]), canLend(lender) { out[index] = lender }
            } else {
                place[account] = out.count
                out.append(lender)
            }
        }
        return out
    }

    /// `bound` is a request only the account that last answered the
    /// conversation can take as it stands: one carrying reasoning that account
    /// wrote (`PoolRequest.carriesBoundReasoning`), or continuing a thread
    /// stored there (`PoolRequest.continuesThread`). `begins` is a request
    /// with no answer in it yet (`PoolRequest.startsConversation`). Empty when
    /// the sender's own account is turned off and no other can be asked.
    func plan(own: String, session: String?, pinned: Bool, bound: Bool = false,
              family: String? = nil, begins: Bool = false, now: Date = Date()) -> [Attempt] {
        let asSent = [Attempt(member: own, token: nil)]
        guard let configuration, configuration.enabled, !pinned,
              let sender = configuration.members.first(where: { $0.id == own })
        else { return asSent }
        func canLend(_ member: PoolMember) -> Bool {
            member.token != nil && runtime[member.id]?.refusedToken != lendingDigest[member.id]
        }
        let candidates = Self.candidates(for: sender, in: configuration.members, canLend: canLend)
        let ownOff = sender.ownOff == true && sender.borrowsFrom?.isEmpty == false
        guard candidates.count > 1 || ownOff else { return asSent }
        // One account is one candidate whichever name it came under, so a
        // name the relay did not count stands for the one it did: a choice
        // made in the dropdown, and equally the name that last answered, once
        // a Claude's own login lapsed and the same account signed in here took
        // its place.
        func counted(_ id: String) -> String? {
            let account = configuration.members.first { $0.id == id }.map { $0.account ?? $0.id } ?? id
            return candidates.first { ($0.account ?? $0.id) == account }?.id
        }
        var chosen: String?
        var holder: String?
        let first = (configuration.first ?? []).compactMap(counted)
        var returnOrder = [String]()
        if let session {
            chosen = configuration.assignments?[session].flatMap(counted)
                ?? chosenNext(for: session, own: own, begins: begins, bound: bound, now: now, counted: counted)
            // By default, stay with the last answer to keep its cache and
            // reasoning. Only a known conversation can opt back into the order.
            let existing = (conversations[session]?.servedBy ?? configuration.holders?[session]).flatMap(counted)
            if existing != nil, configuration.returnToPreferred == true, (conversations[session]?.from ?? own) == own {
                returnOrder = first
            }
            holder = existing
                // A side chat carries the conversation it was asked beside,
                // reasoning and cache with it, so it begins where that one
                // is answered.
                ?? launchers[session]?.compactMap { origin in
                    (self.conversations[origin]?.servedBy ?? configuration.holders?[origin]
                        ?? configuration.assignments?[origin]).flatMap(counted)
                }.first
        }
        let accounts = candidates.map { member in
            let key = member.account ?? member.id
            // Unknown bound reasoning may belong to the sender. A target
            // alone isn't reason to switch it to a different account.
            let keepSender = member.id == own && bound && holder == nil
            return PoolPolicy.Account(id: member.id, limits: limits[key],
                                      usable: member.id == own ? !ownOff : canLend(member),
                                      shut: family.flatMap { shut[key]?[$0] }.map { $0 > now } ?? false,
                                      weeklyTarget: keepSender ? nil : member.weeklyTarget)
        }
        let prefer = PoolPolicy.preferred(assigned: chosen, holder: holder, bound: bound, own: own,
                                          returnOrder: returnOrder)
        var ids = PoolPolicy.order(own: own, accounts: accounts, prefer: prefer,
                                   first: first,
                                   ownFirst: configuration.ownFirst ?? false,
                                   family: family, now: now)
        if ownOff {
            ids.removeAll { $0 == own }
            if ids.isEmpty, let soonest = PoolPolicy.soonest(accounts, family: family, now: now) { ids = [soonest] }
            return ids.map { id in Attempt(member: id, token: candidates.first { $0.id == id }?.token) }
        }
        // The last word is always the sender's own account, asked again if it
        // was asked already: whatever the lent accounts answered last — a
        // refused login, a plan without the model, a limit with their own
        // reset times — is about a login Claude Code never sent.
        let roomy = accounts.contains {
            $0.id == own && !$0.shut && PoolPolicy.hasRoom($0.limits, family: family, now: now)
        }
        if ids.last != own { ids.append(own) }
        return ids.enumerated().map { index, id in
            id == own ? Attempt(member: own, token: nil, lastResort: !roomy && index == ids.count - 1)
                : Attempt(member: id, token: candidates.first { $0.id == id }?.token)
        }
    }

    /// The account chosen for the next conversation `own` begins, given to
    /// `session` if this request begins it: nothing is known of the session
    /// and the request carries no answer. A side chat or a fork carries its
    /// conversation's turns, so it never takes the choice from the
    /// conversation somebody is about to start.
    private func chosenNext(for session: String, own: String, begins: Bool, bound: Bool, now: Date,
                            counted: (String) -> String?) -> String? {
        guard let configuration, let next = configuration.next else { return nil }
        if let id = taken.first(where: { $0.value == session })?.key {
            return next.first { $0.id == id }.flatMap { counted($0.to) }
        }
        // A continued thread sends only the turns since its last answer, so it
        // carries no answer either, and it is a conversation under way.
        guard begins, !bound, conversations[session] == nil, launchers[session] == nil,
              configuration.holders?[session] == nil, configuration.assignments?[session] == nil,
              let choice = next.first(where: { $0.claude == own && $0.until > now && taken[$0.id] == nil }),
              let account = counted(choice.to) else { return nil }
        taken[choice.id] = session
        Diagnostics.note("relay next conversation", ["session": String(session.prefix(8)), "to": choice.to])
        return account
    }

    /// True until something says where `session` is answered or what started
    /// it, which is as long as its transcript is worth a look.
    func wantsLaunchers(of session: String) -> Bool {
        conversations[session] == nil && launchers[session] == nil && configuration?.holders?[session] == nil
    }

    func learn(launchers ids: [String], of session: String) { launchers[session] = ids }

    /// Whether `member` answering `session` takes it to an account that holds
    /// none of it and has room, with nobody asked yet to compact it for that.
    func moves(_ session: String, from own: String, to member: String, family: String?, now: Date = Date()) -> Bool {
        guard let configuration, configuration.enabled, configuration.compactModel != nil else { return false }
        // Asked, and here is its next turn with no summary wanted in between.
        if compacting[session] == .asked, unwilling[own] == nil {
            unwilling[own] = now.addingTimeInterval(Self.conversationMemory)
            Diagnostics.note("relay compaction ignored", ["session": String(session.prefix(8)), "from": own])
        }
        guard (unwilling[own] ?? .distantPast) <= now, compacting[session] == nil,
              let holder = conversations[session]?.turnsBy ?? configuration.holders?[session]
                ?? (launchers[session] == nil ? own : nil) else { return false }
        unwilling[own] = nil
        let key = accountKey(member)
        let refuses = family.flatMap { shut[key]?[$0] }.map { $0 > now } ?? false
        return accountKey(holder) != key && !refuses && PoolPolicy.hasRoom(limits[key], family: family, now: now)
    }

    func askedToCompact(_ session: String) { compacting[session] = .asked }

    /// The model to write the summary a conversation was asked for. Only the
    /// first time: one asked for again goes out as Claude Code wrote it.
    func summaryModel(for session: String) -> String? {
        guard compacting[session] == .asked else { return nil }
        compacting[session] = .writing
        return configuration?.compactModel
    }

    func observe(_ member: String, _ headers: [(String, String)], now: Date = Date()) {
        let key = accountKey(member)
        guard var parsed = PoolLimits.parse(headers, now: now, keeping: limits[key]) else { return }
        // An answer's headers say nothing of the windows one model has.
        parsed.models = limits[key]?.models
        limits[key] = parsed
    }

    /// How long a plan found without a model is taken to be without it.
    static let refusalMemory: TimeInterval = 60 * 60

    /// `family` is the model the request asked for, where what the account
    /// said is about that model alone; nil leaves a refusal unremembered.
    func apply(_ outcome: PoolPolicy.Outcome, to member: String, family: String? = nil,
               token: String? = nil, now: Date = Date()) {
        let key = accountKey(member)
        switch outcome {
        case .deliver:
            break
        case .refusedForAccount:
            if let family { shut[key, default: [:]][family] = now.addingTimeInterval(Self.refusalMemory) }
        case .modelExhausted(let until):
            if let family { shut[key, default: [:]][family] = until }
        case .exhausted(let until):
            var known = limits[key]
                ?? PoolLimits(fiveHour: 0, fiveHourReset: nil, week: 0, weekReset: nil,
                              refusedUntil: nil, observed: now)
            if limits[key] == nil { known.hasWeek = false }
            known.refusedUntil = until
            limits[key] = known
        case .loginRefused:
            // The token that was sent, which Graft may have replaced since.
            runtime[member, default: Runtime()].refusedToken = token.map(UsagePool.digest) ?? lendingDigest[member]
        }
    }

    func served(by member: String, from own: String, session: String?, status: Int,
                passedOver: [PoolPass], model: String?, threaded: Bool = false,
                starts: Bool = false, prompted: Bool = false, moves: Bool = true,
                turn: Bool = false, now: Date = Date()) {
        runtime[member, default: Runtime()].served += 1
        runtime[member, default: Runtime()].lastServed = now
        if (200..<300).contains(status), let family = PoolRequest.family(of: model) {
            shut[accountKey(member)]?[family] = nil
        }
        if let session {
            var held = conversations[session]
                ?? Conversation(from: own, lastAt: now, startedAt: starts ? now : nil)
            held.from = own
            held.requests += 1
            if prompted { held.promptedAt = now }
            if turn, moves, (200..<300).contains(status) {
                held.turnsBy = member
                compacting[session] = nil
            }
            if threaded || !held.threaded {
                held.lastAt = now
                held.model = model ?? held.model
                held.passedOver = passedOver
                // A failed answer wrote no cache anywhere, so it moves nothing,
                // and nor does one found elsewhere while its account was only
                // out of reach.
                if (200..<300).contains(status) {
                    if moves || held.servedBy == nil { held.servedBy = member }
                    held.threaded = held.threaded || threaded
                }
            }
            conversations[session] = held
            if conversations.count > 256 {
                conversations = conversations.filter {
                    now.timeIntervalSince($0.value.lastAt) < Self.conversationMemory
                }
                launchers = launchers.filter { conversations[$0.key] != nil }
                compacting = compacting.filter { conversations[$0.key] != nil }
            }
        }
        recent.append(PoolRouting(at: now, from: own, servedBy: member, status: status,
                                  passedOver: passedOver, model: model, session: session))
        if recent.count > 40 { recent.removeFirst(recent.count - 40) }
    }

    func began() { active += 1 }
    func ended() { active -= 1 }
    var inFlight: Int { active }

    func status(binary: String, pid: Int32, started: Date, now: Date = Date()) -> PoolStatus {
        let members = (configuration?.members ?? []).map { member in
            let state = runtime[member.id]
            return PoolMemberStatus(id: member.id, limits: limits[member.account ?? member.id],
                                    served: state?.served ?? 0, lastServed: state?.lastServed,
                                    lastSeen: state?.lastSeen,
                                    tokenRefused: state?.refusedToken != nil)
        }
        let sessions = conversations
            .filter { now.timeIntervalSince($0.value.lastAt) < Self.conversationMemory }
            .sorted { $0.value.lastAt > $1.value.lastAt }
            .prefix(64)
            .map { id, held in
                PoolSession(id: id, from: held.from, servedBy: held.servedBy, lastAt: held.lastAt,
                            requests: held.requests, model: held.model,
                            passedOver: held.passedOver, startedAt: held.startedAt,
                            promptedAt: held.promptedAt)
            }
        return PoolStatus(binary: binary, pid: pid, started: started,
                          enabled: configuration?.enabled ?? false,
                          configured: configuration != nil, members: members,
                          recent: recent, sessions: Array(sessions), openExchanges: active,
                          taken: taken.isEmpty ? nil : taken)
    }
}
