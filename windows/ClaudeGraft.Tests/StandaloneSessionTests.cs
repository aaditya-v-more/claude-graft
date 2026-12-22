using System.Diagnostics;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

[Collection("GlobalState")]
public sealed class StandaloneSessionTests : IDisposable
{
    private sealed class Clock : TimeProvider
    {
        public DateTimeOffset Now = DateTimeOffset.UtcNow;
        public override DateTimeOffset GetUtcNow() => Now;
    }

    private readonly TempDir _temp = new();
    private readonly Clock _clock = new();
    private readonly List<string> _sent = [];
    private string? _problem;
    public StandaloneSessionTests() => GraftPaths.ProfilesRootOverride = _temp.Dir("profiles");
    public void Dispose() { GraftPaths.ProfilesRootOverride = null; _temp.Dispose(); }

    private PoolAccount Account(string id, string org = "one") => new()
    {
        Id = "account:" + id, AccountUuid = "person", OrganizationUuid = org,
        Scopes = [ClaudeCredentials.InferenceScope], Expires = _clock.Now.AddDays(1), Sealed = "fixture",
    };

    private Task Tick(params PoolMemberStatus[] status) => AutoStarter.SweepAsync(() => new Dictionary<string, bool>(),
        new SharedUsage.Result(new RelayStatus { Members = status }, new Dictionary<string, ClaudeCodeEnvironment.State>(),
            new Dictionary<string, SharedUsage.Lending>(), null), _clock, a =>
        {
            Assert.True(AutoStarter.CooldownUntil(a.Id) > _clock.Now);
            _sent.Add(a.Id);
            return Task.FromResult(_problem);
        });

    [Fact(DisplayName = "an added time opts in only its standalone account and a renewed login keeps the schedule")]
    public async Task ScheduleSurvivesRenewalAndRestart()
    {
        var account = PoolAccounts.Add(Account("scheduled"));
        var at = _clock.Now.ToLocalTime().AddMinutes(3);
        var minute = at.Hour * 60 + at.Minute;
        var limits = new PoolMemberStatus { Id = account.Id, Limits = PoolLimits.FromPercent(0, null, 2, null, _clock.Now) };
        await Tick(limits);
        Assert.Empty(_sent);
        SessionSchedule.Set(account.Id, minute, true);
        Assert.True(Assert.Single(PoolAccounts.Load()).KeepWarm);
        Assert.Equal([minute], PoolAccounts.Add(account with { Sealed = "renewed" }).Schedule!.Minutes);
        await Tick(limits);
        Assert.Empty(_sent);
        _clock.Now = at;
        await Tick(limits with { Limits = limits.Limits! with { FiveHourReset = at.AddHours(1) } });
        Assert.Empty(_sent);
        await Tick(limits);
        Assert.Equal([account.Id], _sent);
        Assert.Equal(at.AddHours(5), AutoStarter.CooldownUntil(account.Id));
        await Tick(limits);
        Assert.Single(_sent);
        PoolAccounts.SetKeepWarm(account.Id, false);
        Assert.Equal([minute], SessionSchedule.For(account.Id)!.Minutes);
        PoolAccounts.Remove(account.Id);
        Assert.Null(SessionSchedule.For(account.Id));
        Assert.False(PoolAccounts.Add(account).KeepWarm);
    }

    [Fact(DisplayName = "inference-only accounts wait for figures and two names for the same organization start once")]
    public async Task UnknownFiguresAndAliases()
    {
        var one = Account("first") with { KeepWarm = true };
        var alias = Account("alias") with { KeepWarm = true };
        var other = Account("other", "two") with { KeepWarm = true };
        PoolAccounts.Save([one, alias, other]);
        await Tick();
        _clock.Now = _clock.Now.AddMinutes(1);
        await Tick();
        Assert.Empty(_sent);
        _clock.Now = _clock.Now.AddMinutes(1);
        await Tick();
        Assert.Equal([one.Id, other.Id], _sent);
        Assert.Equal(AutoStarter.CooldownUntil(one.Id), AutoStarter.CooldownUntil(alias.Id));
    }

    [Fact(DisplayName = "a reading under another name keeps a standalone account's open window from being started again")]
    public async Task OpenWindowOnAlias()
    {
        var a = Account("enabled") with { KeepWarm = true };
        var alias = Account("also-known-as");
        PoolAccounts.Save([a, alias]);
        var state = new PoolMemberStatus { Id = alias.Id, Limits = PoolLimits.FromPercent(8, _clock.Now.AddHours(2), 6, null, _clock.Now) };
        await Tick(state);
        _clock.Now = _clock.Now.AddMinutes(5);
        await Tick(state);
        Assert.Empty(_sent);
        _clock.Now = _clock.Now.AddHours(2);
        await Tick(state);
        Assert.Equal([a.Id], _sent);
    }

    [Fact(DisplayName = "a switched-off, expired, refused, weekly-full or week-only account cannot start")]
    public async Task IneligibleAccountsStayQuiet()
    {
        var account = Account("gated");
        PoolAccounts.Save([account]);
        var closed = PoolLimits.FromPercent(0, null, 1, null, _clock.Now);
        var state = new PoolMemberStatus { Id = account.Id, Limits = closed };
        await Tick(state);
        PoolAccounts.Save([account with { KeepWarm = true, Expires = _clock.Now }]);
        await Tick(state);
        PoolAccounts.Save([account with { KeepWarm = true }]);
        await Tick(state with { TokenRefused = true });
        await Tick(state with { Limits = closed with { Week = 1, WeekReset = _clock.Now.AddDays(1) } });
        await Tick(state with { Limits = closed with { HasFiveHour = false } });
        File.WriteAllText(AutoStarter.StatePath, "unreadable");
        await Tick(state);
        Assert.Empty(_sent);
    }

    [Fact(DisplayName = "a failed start's warning goes once a session is open, even on a full account, and a refused login's stays")]
    public async Task WarningGoesOnceOpen()
    {
        var account = Account("warned") with { KeepWarm = true };
        PoolAccounts.Save([account]);
        var closed = new PoolMemberStatus { Id = account.Id, Limits = PoolLimits.FromPercent(0, null, 1, null, _clock.Now) };
        PoolMemberStatus Open() => closed with
        {
            Limits = PoolLimits.FromPercent(0, _clock.Now.AddHours(4), 99, null, _clock.Now) with { RefusedUntil = _clock.Now.AddHours(1) },
        };
        _problem = "it did not start";
        await Tick(closed);
        await Tick(closed);
        Assert.Equal(_problem, AutoStarter.Problem(account.Id));
        await Tick(Open());
        Assert.Null(AutoStarter.Problem(account.Id));

        _clock.Now = _clock.Now.AddHours(6);
        _problem = AccountSession.RenewLogin;
        await Tick(closed);
        await Tick(Open());
        Assert.Equal(_problem, AutoStarter.Problem(account.Id));
        Assert.Equal([account.Id, account.Id], _sent);
    }

    [Fact(DisplayName = "a start the client gave up on leaves the client's own reason in the diagnostics log")]
    public async Task ClientFailureIsLogged()
    {
        if (!OperatingSystem.IsWindows()) return;
        var account = Account("logged") with { KeepWarm = true, Sealed = PoolAccounts.Seal("fixture-login") };
        PoolAccounts.Save([account]);
        var path = Path.Combine(_temp.Path, "claude.exe");
        File.WriteAllText(path, "fixture");
        Task<(int, string)> Run(ProcessStartInfo command) => Task.FromResult(command.FileName == path
            ? (1, """{"type":"result","subtype":"success","is_error":true,"result":"API Error: over the limit"}""") : (0, ""));
        Assert.NotNull(await AccountSession.StartAsync(account, path, Run));
        var log = File.ReadAllText(Diagnostics.LogFile);
        Assert.Contains("API Error: over the limit", log);
        Assert.DoesNotContain("fixture-login", log);
    }

    [Fact(DisplayName = "only the verified client gets the selected login, in a private run with no tools or saved conversation")]
    public async Task ClientGetsOnlyTheSelectedLogin()
    {
        if (!OperatingSystem.IsWindows()) return;
        var account = Account("client") with { KeepWarm = true, Sealed = PoolAccounts.Seal("fixture-login") };
        PoolAccounts.Save([account]);
        var path = Path.Combine(_temp.Path, "claude.exe");
        File.WriteAllText(path, "fixture");
        var commands = new List<ProcessStartInfo>();
        Task<(int, string)> Run(ProcessStartInfo command)
        {
            commands.Add(command);
            return Task.FromResult((0, """{"type":"result","subtype":"success","is_error":false}"""));
        }
        Assert.Null(await AccountSession.StartAsync(account, path, Run));
        var verify = commands[0];
        Assert.Equal(path, verify.Environment["GRAFT_CLIENT"]);
        Assert.False(verify.Environment.ContainsKey("CLAUDE_CODE_OAUTH_TOKEN"));
        var client = commands[1];
        Assert.Equal(path, client.FileName);
        Assert.Equal("fixture-login", client.Environment["CLAUDE_CODE_OAUTH_TOKEN"]);
        Assert.DoesNotContain("fixture-login", client.ArgumentList);
        Assert.Equal("0", client.Environment["MAX_THINKING_TOKENS"]);
        Assert.False(client.Environment.ContainsKey("ANTHROPIC_API_KEY"));
        Assert.False(client.Environment.ContainsKey("HTTPS_PROXY"));
        Assert.Equal(client.WorkingDirectory, client.Environment["CLAUDE_CONFIG_DIR"]);
        Assert.False(Directory.Exists(client.WorkingDirectory));
        Assert.Contains("--no-session-persistence", client.ArgumentList);
        Assert.Equal("", client.ArgumentList[client.ArgumentList.IndexOf("--tools") + 1]);

        commands.Clear();
        Assert.NotNull(await AccountSession.StartAsync(account, path, cmd => { commands.Add(cmd); return Task.FromResult((1, "")); }));
        Assert.Single(commands);
        PoolAccounts.SetKeepWarm(account.Id, false);
        commands.Clear();
        Assert.NotNull(await AccountSession.StartAsync(account, path, Run));
        Assert.Single(commands);
    }
}
