using System.Text.Json;

namespace ClaudeGraft.Core;

/// <summary>
/// Which Claudes draw on which accounts. Every Claude has its own list, kept by
/// its key: "main" for Claude's own profile, a shortcut's id for the rest.
/// </summary>
public sealed record UsageSharing
{
    public List<string> Order { get; init; } = [];
    public Dictionary<string, List<string>> Lenders { get; init; } = new();
    /// Conversations moved to an account by hand, by session.
    public Dictionary<string, Assignment> Assignments { get; init; } = new();

    public sealed record Assignment(string To, DateTimeOffset At);

    public const string MainKey = "main";
    public const string CliKey = "cli";
    public const string PiKey = "pi";
    public static bool IsExternal(string key) => key is CliKey or PiKey;
    public static string File => Path.Combine(GraftPaths.OwnData, "usage-sharing.json");

    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true };

    /// An unreadable file is no sharing rather than a guess at it.
    public static UsageSharing Load()
    {
        try { return Read(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return new(); }
    }

    public static UsageSharing Read()
    {
        try
        {
            var data = JsonSerializer.Deserialize<UsageSharing>(System.IO.File.ReadAllText(File), Json);
            if (data?.Order is null || data.Order.Any(key => key is null) || data.Lenders is null ||
                data.Lenders.Values.Any(l => l is null || l.Any(key => key is null)) ||
                data.Assignments is null || data.Assignments.Values.Any(a => a?.To is null))
                throw new JsonException();
            return data;
        }
        catch (FileNotFoundException) { return new(); }
        catch (DirectoryNotFoundException) { return new(); }
    }

    public void Save()
    {
        Directory.CreateDirectory(GraftPaths.OwnData);
        AtomicWrite.Bytes(File, JsonSerializer.SerializeToUtf8Bytes(this, Json));
    }
}

/// <summary>
/// Keeps the relay running while any Claude draws on another account, tells it
/// who is who, and puts the two lines into each borrowing Claude's environment.
/// Every pass reads each login afresh, since Claude renews them, and hands the
/// relay everything again, so a relay restarted or replaced is back in step
/// within one pass.
/// </summary>
public sealed class SharedUsage
{
    public enum Lending { Ready, SignedOut, Expired, Unreadable }

    public sealed record Result(RelayStatus? Status, IReadOnlyDictionary<string, ClaudeCodeEnvironment.State> Environment,
        IReadOnlyDictionary<string, Lending> Lending, string? Problem)
    {
        public CommandLineEnvironment.State? CommandLine { get; init; }
        public PiHarness.Route Pi { get; init; }
        public IReadOnlyDictionary<string, Borrower> Borrowers { get; init; } = new Dictionary<string, Borrower>();
    }

    public sealed record Borrower(Lending State, BorrowerAccount? Account);

    /// The scope Claude hands Claude Code carries, which makes it the token to
    /// lend: the service has already accepted it for exactly this.
    public const string LendingScope = "user:sessions:claude_code";

    public static string RelaySource => Path.Combine(AppContext.BaseDirectory, "relay", RelayKeeper.ExeName);

    private readonly Dictionary<string, (Login Login, DateTimeOffset At)> _lastLogins = new();
    private (string Digest, BorrowerAccount? Account, DateTimeOffset At)? _piOwner;
    private volatile bool _askedCli, _askedPi;
    private volatile bool _stopping;
    private DateTimeOffset _lastSpawn = DateTimeOffset.MinValue;
    private readonly object _gate = new();

    public bool HasExternalPage => _askedCli || _askedPi;
    public void AskAbout(string key)
    {
        if (key == UsageSharing.CliKey) _askedCli = true;
        else if (key == UsageSharing.PiKey) _askedPi = true;
    }

    public void Stop()
    {
        _stopping = true;
        lock (_gate) CommandLineEnvironment.Settle(wanted: false, relayReady: false);
    }

    public sealed record Login(Lending State, IReadOnlyList<string> Identify, string? Token);

    /// A login that will not read is a config.json caught as Claude renames a
    /// new one over it; the last one read stands in, for ten minutes at most.
    public static Login Steady(Login login, (Login Login, DateTimeOffset At)? kept, DateTimeOffset now) =>
        login.State == Lending.Unreadable && kept is { } k && now - k.At < TimeSpan.FromMinutes(10) ? k.Login : login;

    public static Login LoginOf(string profile)
    {
        try
        {
            if (ClaudeCredentials.Tokens(profile) is not { } all) return new(Lending.SignedOut, [], null);
            var current = ClaudeCredentials.InUse(all.Where(t => t.IsCurrent).ToList(), Graft.UsageOf(profile)?.Organization);
            var lent = current.Where(t => t.Scopes.Contains(LendingScope)).MaxBy(t => t.Expires)
                ?? current.Where(t => t.Covers([ClaudeCredentials.InferenceScope])).MaxBy(t => t.Expires);
            return new(lent is null ? Lending.Expired : Lending.Ready, ClaudeCredentials.InUse(all, Graft.UsageOf(profile)?.Organization).Select(t => PoolRequest.Digest(t.Value)).ToList(), lent?.Value);
        }
        catch (ClaudeCredentials.CredentialException e) when (e.Reason == ClaudeCredentials.Failure.NotSignedIn)
        {
            return new(Lending.SignedOut, [], null);
        }
        catch (Exception) { return new(Lending.Unreadable, [], null); }
    }

    /// Blocking: reads logins and files and talks to the relay.
    public Result Pass(IReadOnlyList<(string Key, string Name, string Profile)> claudes, Func<string, PoolLimits?> limitsFor,
        Func<string, bool> running, string? relaySource = null)
    {
        lock (_gate) return _stopping ? new(null, new Dictionary<string, ClaudeCodeEnvironment.State>(), new Dictionary<string, Lending>(), null)
            : PassLocked(claudes, limitsFor, running, relaySource ?? RelaySource);
    }

    // An account with no profile here is polled by nobody else, and the relay alone
    // only hears its figures when that account answers a request.
    public sealed record AccountPoll(PoolLimits? Limits, DateTimeOffset Next, bool Fetching, UsageRefusal? Refusal, int Failures = 0)
    {
        public static readonly AccountPoll None = new(null, DateTimeOffset.MinValue, false, null);
    }
    private readonly System.Collections.Concurrent.ConcurrentDictionary<string, AccountPoll> _polled = new();
    private readonly System.Collections.Concurrent.ConcurrentDictionary<string, DateTimeOffset> _heard = new();

    /// Raised off the UI thread whenever an account's read starts or ends.
    public event Action? AccountPollChanged;

    public AccountPoll PollOf(string key) => _polled.GetValueOrDefault(key) ?? AccountPoll.None;

    private PoolLimits? PolledLimits(string key, string token, DateTimeOffset now)
    {
        var known = PollOf(key);
        // An account in use is heard on every answer; asking the endpoint as well only earns a 429.
        var heardLately = _heard.TryGetValue(key, out var heard) && now - heard < UsageMonitor.LiveTtl;
        if (now < known.Next || known.Fetching || heardLately) return known.Limits;
        _ = Task.Run(() => PollAsync(key, token, interactive: false));
        return known.Limits;
    }

    private async Task PollAsync(string key, string token, bool interactive)
    {
        var known = PollOf(key);
        // A press is held as well while the endpoint is refusing for rate.
        if (known.Fetching || interactive && known.Refusal?.Kind == RefusalKind.RateLimited && DateTimeOffset.UtcNow < known.Next) return;
        _polled[key] = known with { Fetching = true, Next = DateTimeOffset.UtcNow + UsageMonitor.LiveTtl };
        AccountPollChanged?.Invoke();
        try
        {
            var r = await UsageApi.FetchAsync(token).ConfigureAwait(false);
            var at = DateTimeOffset.UtcNow;
            _polled[key] = new(PoolLimits.FromPercent(r.FiveHour, r.FiveHourReset, r.Week, r.WeekReset, at), at + UsageMonitor.LiveTtl, false, null);
        }
        catch (Exception e) when (e is UsageApi.Failure or HttpRequestException or OperationCanceledException or System.Text.Json.JsonException)
        {
            var failures = known.Failures + 1;
            var wait = (e as UsageApi.Failure)?.RetryAfter ?? UsageMonitor.BackoffSteps[Math.Min(failures - 1, UsageMonitor.BackoffSteps.Length - 1)];
            var next = DateTimeOffset.UtcNow + wait;
            _polled[key] = PollOf(key) with
            {
                Fetching = false, Next = next, Failures = failures,
                Refusal = new UsageRefusal { Kind = UsageRefusal.KindOf(e), Status = (e as UsageApi.Failure)?.StatusCode, RetryAt = next },
            };
        }
        AccountPollChanged?.Invoke();
    }

    /// Refresh Usage reads every added account now, past its timer, as it does a profile.
    public Task RefreshAccountsAsync()
    {
        var now = DateTimeOffset.UtcNow;
        return Task.WhenAll(PoolAccounts.Load()
            .Where(a => a.Expires > now.AddSeconds(120) && PoolAccounts.Unseal(a.Sealed) is not null)
            .Select(a => PollAsync(a.Id, PoolAccounts.Unseal(a.Sealed)!, interactive: true)));
    }

    private Result PassLocked(IReadOnlyList<(string Key, string Name, string Profile)> claudes, Func<string, PoolLimits?> limitsFor,
        Func<string, bool> running, string relaySource)
    {
        var sharing = UsageSharing.Load();
        var byKey = claudes.ToDictionary(c => c.Key, c => c);
        var accounts = PoolAccounts.Load().ToDictionary(a => a.Id);
        var involved = new List<string>();
        foreach (var (claude, list) in sharing.Lenders.Where(l => l.Value.Count > 0))
            foreach (var key in list.Prepend(claude))
                if (!involved.Contains(key) && (byKey.ContainsKey(key) || accounts.ContainsKey(key))) involved.Add(key);

        var now = DateTimeOffset.UtcNow;
        var lending = new Dictionary<string, Lending>();
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var members = new List<PoolMember>();
        foreach (var key in involved)
        {
            if (accounts.TryGetValue(key, out var account))
            {
                var token = PoolAccounts.Unseal(account.Sealed);
                var current = token is not null && account.CanLendAt(now);
                lending[key] = token is null ? Lending.Unreadable : current ? Lending.Ready : Lending.Expired;
                members.Add(new PoolMember
                {
                    Id = key, Name = account.Name, Account = account.AccountUuid, Organization = account.OrganizationUuid,
                    Identify = token is null ? [] : [PoolRequest.Digest(token)], Token = current ? token : null,
                    Limits = current ? PolledLimits(key, token!, now) : null,
                });
                continue;
            }
            var claude = byKey[key];
            // Two shortcuts can stand for one profile; lending it twice would
            // count one account's room twice.
            if (!seen.Add(PoolEnvironment.Key(claude.Profile))) continue;
            var login = LoginOf(claude.Profile);
            if (login.State != Lending.Unreadable) _lastLogins[key] = (login, now);
            login = Steady(login, _lastLogins.TryGetValue(key, out var kept) ? kept : null, now);
            lending[key] = login.State;
            members.Add(new PoolMember
            {
                Id = key, Name = claude.Name, Account = Graft.Account(claude.Profile),
                Organization = Graft.UsageOf(claude.Profile)?.Organization,
                Identify = login.Identify, Token = login.Token, Limits = limitsFor(claude.Profile),
                BorrowsFrom = sharing.Lenders.GetValueOrDefault(key),
            });
        }
        var borrowers = new Dictionary<string, Borrower>();
        var cli = AddBorrower(UsageSharing.CliKey, _askedCli, BorrowerLogin.ReadCli, _ => BorrowerAccount.CommandLine(),
            L10n.Text("Claude Code CLI"));
        var pi = AddBorrower(UsageSharing.PiKey, _askedPi, () => BorrowerLogin.ReadPi(Path.Combine(PiHarness.AgentDirectory, "auth.json")),
            read =>
            {
                if (read.Digest is not { } digest || read.Token is not { } token) return null;
                if (_piOwner is not { } owner || owner.Digest != digest || (owner.Account is null && now - owner.At > TimeSpan.FromMinutes(10)))
                    _piOwner = (digest, UsageApi.OwnerAsync(token).GetAwaiter().GetResult(), now);
                return _piOwner?.Account;
            }, L10n.Text("Pi"));

        bool AddBorrower(string key, bool asked, Func<BorrowerLogin.Reading> read, Func<BorrowerLogin.Reading, BorrowerAccount?> identity, string name)
        {
            var lenders = sharing.Lenders.GetValueOrDefault(key)?.Where(id => byKey.ContainsKey(id) || accounts.ContainsKey(id)).ToList() ?? [];
            var wanted = lenders.Count > 0;
            if (!wanted && !asked) return false;
            var reading = read();
            var account = reading.State == Lending.SignedOut ? null : identity(reading);
            if (reading.State == Lending.Unreadable && key == UsageSharing.PiKey) account = _piOwner?.Account;
            var login = new Login(reading.State, reading.Digest is { } digest ? [digest] : [], null);
            if (login.State != Lending.Unreadable) _lastLogins[key] = (login, now);
            login = Steady(login, _lastLogins.TryGetValue(key, out var kept) ? kept : null, now);
            borrowers[key] = new(reading.State, account);
            if (!wanted) return false;
            members.Add(new PoolMember
            {
                Id = key, Name = name, Identify = login.Identify, Account = account?.Id,
                Organization = account?.Organization, BorrowsFrom = lenders,
            });
            return true;
        }

        var configuration = new PoolConfiguration
        {
            Enabled = true, Members = members, Order = sharing.Order,
            Holders = ConversationHolders.Load(),
            Assignments = sharing.Assignments.ToDictionary(a => a.Key, a => a.Value.To),
        };
        var journal = PoolEnvironment.ReadJournal();
        if (!cli && CommandLineEnvironment.HasLease) CommandLineEnvironment.Settle(wanted: false, relayReady: false);
        var wanted = members.Count > 0 || journal.Profiles.Count > 0 || CommandLineEnvironment.MayBeInUse();
        var (status, problem) = Deliver(configuration, wanted, relaySource);

        var environment = new Dictionary<string, ClaudeCodeEnvironment.State>();
        if (wanted)
        {
            var wants = new Dictionary<string, bool>(StringComparer.OrdinalIgnoreCase);
            foreach (var c in claudes)
            {
                var borrows = sharing.Lenders.GetValueOrDefault(c.Key) is { Count: > 0 };
                if (borrows || journal.Profiles.ContainsKey(PoolEnvironment.Key(c.Profile))) wants[c.Profile] = borrows;
            }
            var states = ClaudeCodeEnvironment.Settle(wants, ClaudeCredentials.SafeStorageKey, relaySource, status is not null, running);
            foreach (var c in claudes)
                if (states.TryGetValue(PoolEnvironment.Key(c.Profile), out var state)) environment[c.Key] = state;
            // A relay that was not needed until the lines went in.
            if (status is null && states.Values.Any(s => s.HoldsLines)) (status, problem) = Deliver(configuration, true, relaySource);
        }
        var commandLine = cli ? CommandLineEnvironment.Settle(wanted: true, relayReady: status?.Pi == true)
            : new CommandLineEnvironment.State(CommandLineEnvironment.Route.Off);
        var piRoute = pi || PiHarness.WasConfigured ? PiHarness.Settle(pi, status?.Pi == true) : PiHarness.Route.Off;
        ConversationHolders.Remember(configuration.Holders, status?.Sessions ?? [], members);
        foreach (var m in status?.Members ?? [])
            if (m.Limits is { } heard) _heard[m.Id] = heard.Observed;
        return new Result(status, environment, lending, problem) { CommandLine = commandLine, Pi = piRoute, Borrowers = borrowers };
    }

    /// Nobody to serve and no Claude pointed at it: a relay still running steps
    /// aside. Otherwise this build's relay is made to answer and told everything.
    private (RelayStatus?, string?) Deliver(PoolConfiguration configuration, bool wanted, string relaySource)
    {
        var command = new RelayRequest { Configure = configuration };
        if (!wanted)
        {
            if (RelayKeeper.Send(new RelayRequest(), timeoutMs: 1500) is not null) RelayKeeper.Send(new RelayRequest { Quit = true });
            return (null, null);
        }
        if (!File.Exists(relaySource)) return (null, L10n.Text("This copy of Claude Graft has no relay in it."));
        var running = RelayKeeper.Send(command, timeoutMs: 2000);
        if (running is not null && running.Binary == RelayKeeper.Digest(relaySource)) return (running, null);
        // A relay that will not stay up is not started again every pass.
        if (DateTimeOffset.UtcNow - _lastSpawn < TimeSpan.FromSeconds(20)) return (running, running is null ? L10n.Text("The relay is not running. Diagnostics has the reason.") : null);
        _lastSpawn = DateTimeOffset.UtcNow;
        if (RelayKeeper.EnsureRunning(relaySource) == RelayKeeper.Step.Failed) return (null, L10n.Text("The relay could not be started."));
        // The first start makes the certificate, which takes a moment.
        for (var i = 0; i < 60 && !_stopping; i++)
        {
            Thread.Sleep(250);
            if (RelayKeeper.Send(command, timeoutMs: 1000) is { } status) return (status, null);
        }
        return (null, L10n.Text("The relay is not running. Diagnostics has the reason."));
    }
}
