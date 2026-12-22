namespace ClaudeGraft.Core;

/// <summary>
/// Everything the relay knows: what Graft last told it and what the service
/// has said since. Nothing is written to disk, tokens least of all.
/// </summary>
public sealed class PoolState
{
    /// Member null is a request from nobody in the pool; token null is the
    /// token the request arrived with.
    public sealed record Attempt(string? Member, string? Token, string? Allowance = null, bool LastResort = false);

    private sealed class Runtime
    {
        public int Served;
        public DateTimeOffset? LastServed;
        public DateTimeOffset? LastSeen;
        /// Digest of the lent token the service refused; lending stops until
        /// Graft hands over a different one, which is what a renewed login is.
        public string? RefusedToken;
    }

    private sealed class Conversation
    {
        public required string From;
        public string? ServedBy;
        public ConversationHolder? Holder;
        public DateTimeOffset LastAt;
        public int Requests;
        public string? Model;
        public TimeSpan CacheLifetime = PoolPolicy.ShortCache;
        public IReadOnlyList<PoolPass> PassedOver = [];
        /// Once an answer to a request carrying a thread arrives, only such
        /// answers say where the conversation is; a title answered elsewhere
        /// holds none of it.
        public bool Threaded;
        public DateTimeOffset? StartedAt;
        public DateTimeOffset? PromptedAt;
        /// The account that last answered a turn of the conversation itself. A
        /// subagent answered by another takes none of it along.
        public string? TurnsBy;
    }

    /// Long enough to go on naming a conversation left for the afternoon,
    /// short enough that the list stays the day's.
    public static readonly TimeSpan ConversationMemory = TimeSpan.FromHours(24);

    private readonly object _gate = new();
    private PoolConfiguration? _configuration;
    private Dictionary<string, string> _memberByDigest = new();
    private Dictionary<string, HashSet<string>> _borrowerDigests = new();
    private Dictionary<string, string> _lendingDigest = new();
    private Dictionary<string, Runtime> _runtime = new();
    /// By account: two members on one account are one allowance.
    private Dictionary<string, PoolLimits> _limits = new();
    private readonly Dictionary<(string Account, string Family), DateTimeOffset> _modelRefusals = new();
    private Dictionary<string, Conversation> _conversations = new();
    private readonly List<PoolRouting> _recent = new();
    private int _active;
    private readonly Dictionary<string, NextAccount> _next = new();
    private readonly Dictionary<string, (string Sender, string Account, DateTimeOffset Until)> _claimed = new();
    private ulong _lastSleep;
    private enum Compacting { Asked, Writing }
    /// Conversations asked to compact for a move that has not been answered yet.
    /// Each is asked once, so that one that cannot still moves, whole.
    private readonly Dictionary<string, Compacting> _compacting = new();
    /// Claudes whose Claude Code showed the refusal instead of compacting, and
    /// until when they are left alone.
    private readonly Dictionary<string, DateTimeOffset> _unwilling = new();

    [System.Runtime.InteropServices.DllImport("powrprof.dll")]
    private static extern uint CallNtPowerInformation(int level, IntPtr input, uint inputLength, out ulong output, uint outputLength);

    private void ExpireChoices(DateTimeOffset now)
    {
        // SystemLastSleepTime changes even when a short sleep falls within the ten-minute choice.
        if (OperatingSystem.IsWindows() && CallNtPowerInformation(15, IntPtr.Zero, 0, out var sleep, 8) == 0)
        {
            if (sleep != _lastSleep) _next.Clear();
            _lastSleep = sleep;
        }
        foreach (var key in _next.Where(p => p.Value.Until <= now).Select(p => p.Key).ToList()) _next.Remove(key);
        foreach (var key in _claimed.Where(p => p.Value.Until <= now).Select(p => p.Key).ToList()) _claimed.Remove(key);
    }

    public void ChooseNext(string sender, string? account, DateTimeOffset now)
    {
        lock (_gate)
        {
            ExpireChoices(now);
            _next.Remove(sender);
            if (account != null && _configuration?.Members.FirstOrDefault(m => m.Id == sender) is { } member &&
                member.BorrowsFrom is { Count: > 0 } lenders && (account == sender ? !member.OwnOff : lenders.Contains(account)))
                _next[sender] = new(sender, account, now.AddMinutes(10));
        }
    }

    public void ClearNext() { lock (_gate) _next.Clear(); }

    public bool NeedsParents(string session)
    {
        lock (_gate) return !_conversations.ContainsKey(session);
    }


    private string AccountKey(string id) => _configuration?.Members.FirstOrDefault(m => m.Id == id)?.AccountKey ?? id;

    public void Configure(PoolConfiguration configuration, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            _memberByDigest = new();
            _borrowerDigests = new();
            _lendingDigest = new();
            var kept = new Dictionary<string, Runtime>();
            foreach (var member in configuration.Members)
            {
                if (UsageSharing.IsExternal(member.Id)) _borrowerDigests[member.Id] = member.Identify.ToHashSet();
                else foreach (var digest in member.Identify) _memberByDigest.TryAdd(digest, member.Id);
                var state = _runtime.GetValueOrDefault(member.Id) ?? new Runtime();
                if (AccountKey(member.Id) != member.AccountKey)
                {
                    state.Served = 0;
                    state.LastServed = null;
                }
                if (member.Token is string token)
                {
                    var digest = PoolRequest.Digest(token);
                    _lendingDigest[member.Id] = digest;
                    _memberByDigest.TryAdd(digest, member.Id);
                    if (state.RefusedToken != digest) state.RefusedToken = null;
                }
                // The service's headers are fresher than any poll while the
                // account is in use, and a poll is fresher once it goes quiet.
                var key = member.AccountKey;
                if (member.Limits is { } pushed && pushed.Observed > (_limits.GetValueOrDefault(key)?.Observed ?? DateTimeOffset.MinValue))
                {
                    var refused = _limits.GetValueOrDefault(key)?.RefusedUntil;
                    _limits[key] = refused > now ? pushed with { RefusedUntil = refused } : pushed;
                }
                else if (member.Limits?.Models is { } models && _limits.TryGetValue(key, out var known))
                    _limits[key] = known with { Models = models };
                kept[member.Id] = state;
            }
            _configuration = configuration;
            _runtime = kept;
            var named = configuration.Members.Select(m => m.AccountKey).ToHashSet();
            _limits = _limits.Where(l => named.Contains(l.Key)).ToDictionary();
            foreach (var pair in _modelRefusals.Where(p => !named.Contains(p.Key.Account) || p.Value <= now).ToList())
                _modelRefusals.Remove(pair.Key);
            // The next conversation cannot start on an account since turned off.
            foreach (var member in configuration.Members.Where(m => m.OwnOff))
                if (_next.GetValueOrDefault(member.Id)?.Account == member.Id) _next.Remove(member.Id);
        }
    }

    /// Which member a token belongs to; any request carrying one counts as that
    /// Claude being connected.
    public string? MemberFor(string bearer, DateTimeOffset? at = null, string? external = null)
    {
        lock (_gate)
        {
            var digest = PoolRequest.Digest(bearer);
            var id = external is null ? _memberByDigest.GetValueOrDefault(digest)
                : _borrowerDigests.GetValueOrDefault(external)?.Contains(digest) == true ? external : null;
            if (id is null) return null;
            (_runtime.TryGetValue(id, out var r) ? r : _runtime[id] = new Runtime()).LastSeen = at ?? DateTimeOffset.UtcNow;
            return id;
        }
    }

    /// The sender first, then the accounts it was given, each account once.
    /// A lender on the sender's own account lends nothing. An account given
    /// under two names counts under the first that can lend.
    public static List<PoolMember> Candidates(PoolMember sender, IReadOnlyList<PoolMember> members, Func<PoolMember, bool>? canLend = null)
    {
        canLend ??= m => m.Token is not null;
        var result = new List<PoolMember> { sender };
        foreach (var id in sender.BorrowsFrom ?? [])
        {
            if (id == sender.Id || members.FirstOrDefault(m => m.Id == id) is not { } lender) continue;
            var index = result.FindIndex(m => m.SameAllowance(lender));
            if (index >= 0)
            {
                if (index > 0 && !canLend(result[index]) && canLend(lender)) result[index] = lender;
            }
            else result.Add(lender);
        }
        return result;
    }

    /// bound is a request only the account that last answered can take as it
    /// stands: reasoning that account wrote, or a thread stored there. Empty
    /// when the sender's own account is turned off and no other can be asked.
    public List<Attempt> Plan(string own, string? session, bool pinned, bool bound = false, DateTimeOffset? at = null, bool begins = false, IReadOnlyList<string>? parents = null, string? family = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            var asSent = new List<Attempt> { new(own, null, AccountKey(own)) };
            if (_configuration is not { Enabled: true } configuration || pinned
                || configuration.Members.FirstOrDefault(m => m.Id == own) is not { } sender) return asSent;
            bool CanLend(PoolMember m) =>
                m.Token is not null && _runtime.GetValueOrDefault(m.Id)?.RefusedToken != _lendingDigest.GetValueOrDefault(m.Id);
            var candidates = Candidates(sender, configuration.Members, CanLend);
            var ownOff = sender.OwnOff && sender.BorrowsFrom is { Count: > 0 };
            if (candidates.Count <= 1 && !ownOff) return asSent;

            // One account is one candidate whichever name it came under, so a
            // name the relay did not count stands for the one it did.
            string? Counted(string id)
            {
                var account = configuration.Members.FirstOrDefault(m => m.Id == id);
                return candidates.FirstOrDefault(c => c.Id == id || (account is not null && c.SameAllowance(account)))?.Id;
            }
            var prefer = new List<string>();
            string? holder = null;
            bool returnToOrder = false;
            if (session is not null)
            {
                _conversations.TryGetValue(session, out var held);
                if (configuration.Assignments?.GetValueOrDefault(session) is string chosen && Counted(chosen) is string id)
                    prefer.Add(id);
                string? Previous(string id)
                {
                    var saved = _conversations.GetValueOrDefault(id)?.Holder ?? configuration.Holders?.GetValueOrDefault(id);
                    return saved?.Sender == own ? candidates.FirstOrDefault(c => c.AccountKey == saved.Account)?.Id : null;
                }
                var existing = Previous(session);
                var previous = existing ?? parents?.Select(Previous).FirstOrDefault(id => id != null);
                if (_next.Count > 0 || _claimed.Count > 0) ExpireChoices(now);
                if (_claimed.TryGetValue(session, out var claim) && claim.Sender == own) prefer.Add(claim.Account);
                else if (held == null && existing == null && begins && !bound && parents is not { Count: > 0 } && configuration.Assignments?.ContainsKey(session) != true
                    && _next.TryGetValue(own, out var next) && next.Until > now && Counted(next.Account) is string chosenNext)
                {
                    _next.Remove(own);
                    _claimed[session] = (own, chosenNext, next.Until);
                    prefer.Add(chosenNext);
                }
                // Stay put for the cache and reasoning by default. Even on
                // opt-in, a new side chat starts with its parent's account.
                if (previous is string last) holder = Counted(last);
                returnToOrder = existing != null && configuration.ReturnToPreferred;
                if (holder is not null && !returnToOrder) prefer.Add(holder);
            }
            // Nothing says where an unseen conversation wrote its reasoning,
            // and the sender's own account is where it began.
            if (bound && holder is null) prefer.Add(own);
            if (configuration.Order is { } order)
                prefer.AddRange(order.Select(Counted).OfType<string>());
            if (holder is not null && returnToOrder && !prefer.Contains(holder)) prefer.Add(holder);
            var accounts = candidates.Select(m => new PoolPolicy.Account(m.Id, _limits.GetValueOrDefault(m.AccountKey),
                m.Id == own ? !ownOff : CanLend(m),
                bound && holder is null && m.Id == own ? null : m.WeeklyTarget,
                Shut: family != null && _modelRefusals.GetValueOrDefault((m.AccountKey, family)) > now)).ToList();
            var ids = PoolPolicy.Order(own, accounts, prefer, now, family);
            if (ownOff)
            {
                ids.Remove(own);
                if (ids.Count == 0 && PoolPolicy.Soonest(accounts, now, family) is { } soonest) ids.Add(soonest);
            }
            // The last word is always the sender's own: whatever the lenders
            // said is about a login Claude Code never sent.
            else if (ids[^1] != own) ids.Add(own);
            var full = !accounts.Any(a => a.Id == own && a.Usable && !a.Shut && PoolPolicy.HasRoom(a.Limits, now, family));
            return ids.Select(id => new Attempt(id, id == own ? null : candidates.First(c => c.Id == id).Token,
                AccountKey(id), LastResort: id == own && full)).ToList();
        }
    }

    /// Whether that member answering the session takes it to an account that
    /// holds none of it and has room, with nobody asked yet to compact it for that.
    public bool Moves(string session, string own, string member, string? family, IReadOnlyList<string>? parents = null, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            if (_configuration is not { Enabled: true, CompactModel: not null } configuration) return false;
            var asked = _compacting.TryGetValue(session, out var stage);
            // Asked, and here is its next turn with no summary wanted in between.
            if (asked && stage == Compacting.Asked && _unwilling.TryAdd(own, now + ConversationMemory))
                Diagnostics.Note("relay.compaction-ignored", new Dictionary<string, object?> { ["session"] = session[..Math.Min(8, session.Length)], ["from"] = own });
            if (asked || _unwilling.GetValueOrDefault(own) > now) return false;
            _unwilling.Remove(own);
            var holder = _conversations.GetValueOrDefault(session)?.TurnsBy ?? configuration.Holders?.GetValueOrDefault(session)?.Account
                ?? (parents is { Count: > 0 } ? null : AccountKey(own));
            var key = AccountKey(member);
            if (holder is null || holder == key) return false;
            // One allowance under two names is one account, whatever each is known by.
            if (configuration.Members.FirstOrDefault(m => m.AccountKey == holder) is { } from
                && configuration.Members.FirstOrDefault(m => m.Id == member) is { } to && from.SameAllowance(to)) return false;
            return PoolPolicy.HasRoom(_limits.GetValueOrDefault(key), now, family)
                && !(family != null && _modelRefusals.GetValueOrDefault((key, family)) > now);
        }
    }

    public void AskedToCompact(string session) { lock (_gate) _compacting[session] = Compacting.Asked; }

    /// The model to write the summary a conversation was asked for. Only the
    /// first time: one asked for again goes out as Claude Code wrote it.
    public string? SummaryModel(string session)
    {
        lock (_gate)
        {
            if (!_compacting.TryGetValue(session, out var stage) || stage != Compacting.Asked) return null;
            _compacting[session] = Compacting.Writing;
            return _configuration?.CompactModel;
        }
    }

    public void Observe(string member, IReadOnlyList<(string Name, string Value)> headers, DateTimeOffset? at = null, string? allowance = null)
    {
        lock (_gate)
        {
            var key = AccountKey(member);
            if (allowance != null && allowance != key) return;
            var previous = _limits.GetValueOrDefault(key);
            if (PoolLimits.Parse(headers, at ?? DateTimeOffset.UtcNow, previous) is { } parsed)
                _limits[key] = parsed with { Models = previous?.Models };
        }
    }

    public void Apply(PoolPolicy.Outcome outcome, string member, DateTimeOffset? at = null, string? family = null, string? token = null, string? allowance = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            var key = AccountKey(member);
            if (allowance != null && allowance != key) return;
            switch (outcome)
            {
                case PoolPolicy.Outcome.Exhausted e:
                    var known = _limits.GetValueOrDefault(key) ?? new PoolLimits { HasWeek = false, Observed = now };
                    _limits[key] = known with { RefusedUntil = e.Until };
                    break;
                case PoolPolicy.Outcome.LoginRefused:
                    var refused = token == null ? _lendingDigest.GetValueOrDefault(member) : PoolRequest.Digest(token);
                    if (refused == _lendingDigest.GetValueOrDefault(member) && _runtime.TryGetValue(member, out var r)) r.RefusedToken = refused;
                    break;
                case PoolPolicy.Outcome.ModelExhausted scoped when family != null:
                    _modelRefusals[(key, family)] = scoped.Until;
                    break;
                case PoolPolicy.Outcome.RefusedForAccount when family != null:
                    _modelRefusals[(key, family)] = now.AddHours(1);
                    break;
            }
        }
    }

    public void Served(string member, string own, string? session, int status, IReadOnlyList<PoolPass> passedOver,
        string? model, TimeSpan cacheLifetime, bool threaded = false, bool starts = false, bool prompted = false, DateTimeOffset? at = null,
        bool moves = true, string? allowance = null, bool turn = false)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            if (allowance != null && allowance != AccountKey(member)) return;
            var runtime = _runtime.TryGetValue(member, out var r) ? r : _runtime[member] = new Runtime();
            runtime.Served++;
            runtime.LastServed = now;
            if (status is >= 200 and < 300 && PoolRequest.Family(model) is { } family)
                _modelRefusals.Remove((AccountKey(member), family));
            if (session is not null)
            {
                if (!_conversations.TryGetValue(session, out var held))
                    _conversations[session] = held = new Conversation { From = own, LastAt = now, StartedAt = starts ? now : null };
                held.From = own;
                held.Requests++;
                if (prompted) held.PromptedAt = now;
                if (turn && moves && status is >= 200 and < 300)
                {
                    held.TurnsBy = AccountKey(member);
                    _compacting.Remove(session);
                }
                if (threaded || !held.Threaded)
                {
                    held.LastAt = now;
                    held.Model = model ?? held.Model;
                    held.PassedOver = passedOver;
                    // A failed answer wrote no cache anywhere, so it moves nothing.
                    if (status is >= 200 and < 300)
                    {
                        var previous = held.Holder ?? _configuration?.Holders?.GetValueOrDefault(session);
                        held.Holder = !moves && previous?.Sender == own ? previous : new(own, member, AccountKey(member), now);
                        held.ServedBy = held.Holder.Member;
                        held.CacheLifetime = cacheLifetime;
                        held.Threaded |= threaded;
                    }
                }
                if (_conversations.Count > 256)
                {
                    _conversations = _conversations.Where(c => now - c.Value.LastAt < ConversationMemory).ToDictionary();
                    foreach (var gone in _compacting.Keys.Where(id => !_conversations.ContainsKey(id)).ToList()) _compacting.Remove(gone);
                }
            }
            if (session != null) _claimed.Remove(session);
            _recent.Add(new PoolRouting(now, own, member, status, passedOver, model, session));
            if (_recent.Count > 40) _recent.RemoveRange(0, _recent.Count - 40);
        }
    }

    public void Began() => Interlocked.Increment(ref _active);
    public void Ended() => Interlocked.Decrement(ref _active);
    public int InFlight => Volatile.Read(ref _active);

    public RelayStatus Status(string binary, int pid, DateTimeOffset started, DateTimeOffset? at = null)
    {
        var now = at ?? DateTimeOffset.UtcNow;
        lock (_gate)
        {
            var members = (_configuration?.Members ?? []).Select(m =>
            {
                var state = _runtime.GetValueOrDefault(m.Id);
                return new PoolMemberStatus
                {
                    Id = m.Id,
                    Limits = _limits.GetValueOrDefault(m.AccountKey),
                    Served = state?.Served ?? 0,
                    LastServed = state?.LastServed,
                    LastSeen = state?.LastSeen,
                    TokenRefused = state?.RefusedToken is not null,
                };
            }).ToList();
            var sessions = _conversations
                .Where(c => now - c.Value.LastAt < ConversationMemory)
                .OrderByDescending(c => c.Value.LastAt)
                .Take(64)
                .Select(c => new PoolSession
                {
                    Id = c.Key,
                    From = c.Value.From,
                    ServedBy = c.Value.ServedBy,
                    Holder = c.Value.Holder,
                    LastAt = c.Value.LastAt,
                    Requests = c.Value.Requests,
                    Model = c.Value.Model,
                    CachedUntil = c.Value.ServedBy is null ? null : c.Value.LastAt + c.Value.CacheLifetime,
                    PassedOver = c.Value.PassedOver,
                    StartedAt = c.Value.StartedAt,
                    PromptedAt = c.Value.PromptedAt,
                }).ToList();
            if (_next.Count > 0) ExpireChoices(now);
            return new RelayStatus
            {
                Binary = binary,
                Pid = pid,
                Started = started,
                Enabled = _configuration?.Enabled ?? false,
                Configured = _configuration is not null,
                Members = members,
                Recent = _recent.ToList(),
                Sessions = sessions,
                OpenExchanges = InFlight,
                Next = _next.Values.Where(n => n.Until > now).ToList(),
            };
        }
    }
}
