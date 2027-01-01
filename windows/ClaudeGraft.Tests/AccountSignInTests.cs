using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class AccountSignInTests
{
    [Fact(DisplayName = "an omitted permission keeps the request and an explicit answer keeps only what was granted")]
    public void GrantedScopes()
    {
        if (!OperatingSystem.IsWindows()) return;
        var now = DateTimeOffset.UnixEpoch;
        var defaults = AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new { }), now);
        Assert.NotNull(defaults);
        Assert.Equal(AccountSignIn.Scope, Assert.Single(defaults.Value.Scopes));
        Assert.Equal(now.AddDays(365), defaults.Value.Expires);
        var granted = AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new {
            scope = "user:profile user:inference", expires_in = 3600,
        }), now);
        Assert.NotNull(granted);
        Assert.Equal(new[] { "user:profile", "user:inference" }, granted.Value.Scopes);
        Assert.Equal(now.AddHours(1), granted.Value.Expires);
    }

    [Fact(DisplayName = "an unusable permission or lifetime cannot replace the saved login")]
    public void InvalidGrant()
    {
        if (!OperatingSystem.IsWindows()) return;
        var now = DateTimeOffset.UnixEpoch;
        foreach (var scope in new object?[] { "", "user:profile", "user:inference-extra", null, new[] { "user:inference" } })
            Assert.Null(AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new { scope }), now));
        foreach (var expires_in in new object?[] { -30, 0, 60, 120, 1e100, null, true, "3600" })
            Assert.Null(AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new { expires_in }), now));
        Assert.NotNull(AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new { expires_in = 121 }), now));
        var profile = new PoolAccount { Id = "account:test", Sealed = "fixture", Scopes = ["user:profile"], Expires = now.AddDays(1) };
        Assert.False(profile.CanLendAt(now));
        var usable = profile with { Scopes = [AccountSignIn.Scope] };
        Assert.True(usable.CanLendAt(now));
        Assert.False(usable.CanLendAt(usable.Expires.AddMinutes(-2)));
    }

    [Fact(DisplayName = "the browser is sent to sign in with a proof of this sign-in, asking for model requests and usage")]
    public void AuthorizeUrl()
    {
        if (!OperatingSystem.IsWindows()) return;
        var url = AccountSignIn.AuthorizeUrl("http://localhost:1234/callback", "verifier", "state-1");
        Assert.StartsWith(AccountSignIn.Authorize + "?", url);
        Assert.Contains("redirect_uri=http%3A%2F%2Flocalhost%3A1234%2Fcallback", url);
        Assert.Contains("scope=user%3Ainference%20user%3Aprofile", url);
        Assert.Contains("code_challenge_method=S256", url);
        Assert.DoesNotContain("verifier", url);
        Assert.Contains("state=state-1", url);
    }

    [Fact(DisplayName = "a sign-in asked again more narrowly asks for model requests alone")]
    public void NarrowAuthorizeUrl()
    {
        if (!OperatingSystem.IsWindows()) return;
        var url = AccountSignIn.AuthorizeUrl("http://localhost:1234/callback", "verifier", "state-1", [AccountSignIn.Scope]);
        Assert.Contains("scope=user%3Ainference&", url);
    }

    [Fact(DisplayName = "an answer that names no scope was granted everything asked for")]
    public void GrantDefaultsToAsked()
    {
        var grant = AccountSignIn.ReadGrant(JsonSerializer.SerializeToElement(new { }), DateTimeOffset.UtcNow, AccountSignIn.Scopes);
        Assert.Equal(AccountSignIn.Scopes, grant?.Scopes);
    }

    [Fact(DisplayName = "only GET /callback is read as the browser's answer; a favicon is not")]
    public void Callback()
    {
        if (!OperatingSystem.IsWindows()) return;
        var q = AccountSignIn.ParseCallback("GET /callback?code=abc&state=s%2B1 HTTP/1.1\r\nHost: localhost\r\n\r\n")!;
        Assert.Equal(("abc", "s+1"), (q["code"], q["state"]));
        Assert.Null(AccountSignIn.ParseCallback("GET /favicon.ico HTTP/1.1\r\n\r\n"));
        Assert.Null(AccountSignIn.ParseCallback("POST /callback?code=abc HTTP/1.1\r\n\r\n"));
    }

    [Fact(DisplayName = "a page poking at the port without this sign-in's state is turned away, and a refusal in the browser ends it")]
    public async Task Refusal()
    {
        if (!OperatingSystem.IsWindows()) return;
        var task = AccountSignIn.Run(null, url => _ = Task.Run(async () =>
        {
            var redirect = Uri.UnescapeDataString(url.Split("redirect_uri=")[1].Split('&')[0]);
            var state = url.Split("state=")[1].Split('&')[0];
            var port = new Uri(redirect).Port;
            Assert.Contains("out of date", await Get(port, "/callback?code=x&state=wrong"));
            Assert.Contains("not completed", await Get(port, $"/callback?error=access_denied&state={state}"));
        }), CancellationToken.None);
        var failure = await Assert.ThrowsAsync<AccountSignIn.Failure>(() => task.WaitAsync(TimeSpan.FromSeconds(15)));
        Assert.Contains("access_denied", failure.Message);
    }

    [Fact(DisplayName = "cancelling stops listening at once")]
    public async Task Cancel()
    {
        if (!OperatingSystem.IsWindows()) return;
        using var cancel = new CancellationTokenSource();
        var task = AccountSignIn.Run(null, _ => cancel.Cancel(), cancel.Token);
        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => task.WaitAsync(TimeSpan.FromSeconds(5)));
    }

    private static async Task<string> Get(int port, string path)
    {
        using var c = new TcpClient();
        await c.ConnectAsync("127.0.0.1", port);
        var s = c.GetStream();
        await s.WriteAsync(Encoding.ASCII.GetBytes($"GET {path} HTTP/1.1\r\nHost: localhost\r\n\r\n"));
        using var reader = new StreamReader(s);
        return await reader.ReadToEndAsync();
    }
}

[Collection("GlobalState")]
public sealed class PoolAccountsTests : IDisposable
{
    private readonly TempDir _tmp = new();
    public PoolAccountsTests() => GraftPaths.ProfilesRootOverride = _tmp.Path;
    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        _tmp.Dispose();
    }

    private static PoolAccount A(string id, string? uuid, string token) => new()
    {
        Id = id, AccountUuid = uuid, Email = $"{id}@example.com", Expires = DateTimeOffset.UtcNow.AddDays(365), Sealed = PoolAccounts.Seal(token),
    };

    [Fact(DisplayName = "a signed-in account's token is sealed for this Windows user and reads back")]
    public void Seals()
    {
        if (!OperatingSystem.IsWindows()) return;
        var sealedToken = PoolAccounts.Seal("tok");
        Assert.DoesNotContain("tok", Encoding.UTF8.GetString(Convert.FromBase64String(sealedToken)));
        Assert.Equal("tok", PoolAccounts.Unseal(sealedToken));
        Assert.Null(PoolAccounts.Unseal("not sealed"));
    }

    [Fact(DisplayName = "signing in to an account already here replaces its login and keeps its name in every list")]
    public void Replaces()
    {
        if (!OperatingSystem.IsWindows()) return;
        var first = PoolAccounts.Add(A("account:1", "u1", "old"));
        var second = PoolAccounts.Add(A("account:other", "u1", "new"));
        Assert.Equal(first.Id, second.Id);
        Assert.Equal("new", PoolAccounts.Unseal(Assert.Single(PoolAccounts.Load()).Sealed));
    }

    [Fact(DisplayName = "adding a login with no organization cannot overwrite a known organization's login")]
    public void MissingOrganization()
    {
        var work = new PoolAccount { Id = "account:u", AccountUuid = "u", OrganizationUuid = "org", Sealed = "work" };
        PoolAccounts.Save([work]);
        var other = PoolAccounts.Add(work with { OrganizationUuid = null, Sealed = "unknown" });
        Assert.NotEqual(work.Id, other.Id);
        Assert.Equal("work", PoolAccounts.Load().Single(a => a.Id == work.Id).Sealed);
        Assert.Equal(work.Id, PoolAccounts.Add(work with { Sealed = "updated" }).Id);
        Assert.Equal("unknown", PoolAccounts.Load().Single(a => a.Id == other.Id).Sealed);
    }

    [Fact(DisplayName = "renewing changes only the selected login and requires the same account and organization")]
    public void Renew()
    {
        var saved = new PoolAccount
        {
            Id = "account:a", AccountUuid = "user", OrganizationUuid = "work", DisplayName = "Mine",
            Added = DateTimeOffset.UnixEpoch, Sealed = "before", KeepWarm = true, IconPreset = "blue",
        };
        PoolAccounts.Save([saved]);
        var answer = saved with
        {
            Id = "account:other", OrganizationUuid = "WORK", DisplayName = null,
            Added = DateTimeOffset.UtcNow, Sealed = "after", KeepWarm = false, IconPreset = null,
        };
        Assert.False(PoolAccounts.Renew("gone", answer));
        Assert.False(PoolAccounts.Renew(saved.Id, answer with { AccountUuid = "another" }));
        Assert.False(PoolAccounts.Renew(saved.Id, answer with { AccountUuid = null }));
        Assert.False(PoolAccounts.Renew(saved.Id, answer with { OrganizationUuid = "other" }));
        Assert.False(PoolAccounts.Renew(saved.Id, answer with { OrganizationUuid = null }));
        Assert.Equal("before", Assert.Single(PoolAccounts.Load()).Sealed);
        Assert.True(PoolAccounts.Renew(saved.Id, answer));
        var updated = Assert.Single(PoolAccounts.Load());
        Assert.Equal((saved.Id, saved.DisplayName, saved.IconPreset, saved.Added, true, "after"),
            (updated.Id, updated.DisplayName, updated.IconPreset, updated.Added, updated.KeepWarm, updated.Sealed));
    }

    [Fact(DisplayName = "a renewal can learn a new organization without duplicating an existing lender")]
    public void RenewalCollision()
    {
        var work = new PoolAccount { Id = "account:work", AccountUuid = "user", OrganizationUuid = "work", Sealed = "work" };
        var older = work with
        {
            Id = "account:older", OrganizationUuid = null, Sealed = "older", KeepWarm = true,
            Schedule = new SessionSchedule([600], DateTimeOffset.UnixEpoch),
        };
        PoolAccounts.Add(work, UsageSharing.MainKey);
        PoolAccounts.Add(older, UsageSharing.CliKey);
        var accounts = File.ReadAllBytes(PoolAccounts.File);
        var sharing = File.ReadAllBytes(UsageSharing.File);
        var answer = work with { AccountUuid = "USER", OrganizationUuid = "WORK", Sealed = "after" };
        Assert.False(PoolAccounts.Renew(older.Id, answer, out var problem));
        Assert.False(string.IsNullOrWhiteSpace(problem));
        Assert.Equal(accounts, File.ReadAllBytes(PoolAccounts.File));
        Assert.Equal(sharing, File.ReadAllBytes(UsageSharing.File));
        Assert.True(PoolAccounts.Renew(older.Id, answer with { OrganizationUuid = "personal" }));
        var renewed = PoolAccounts.Load().Single(a => a.Id == older.Id);
        Assert.Equal("personal", renewed.OrganizationUuid);
        Assert.Equal(600, Assert.Single(renewed.Schedule!.Minutes));
        Assert.Equal(sharing, File.ReadAllBytes(UsageSharing.File));
    }

    [Fact(DisplayName = "adding an account never saves over an unreadable account list")]
    public void UnreadableAccounts()
    {
        PoolAccounts.Save([]);
        foreach (var broken in new[] { "[", "[null]", "[{\"id\":\"a\",\"sealed\":null}]" })
        {
            File.WriteAllText(PoolAccounts.File, broken);
            Assert.Empty(PoolAccounts.Load());
            Assert.ThrowsAny<System.Text.Json.JsonException>(() =>
                PoolAccounts.Add(new PoolAccount { Id = "account:a", Sealed = "test" }));
            Assert.Equal(broken, File.ReadAllText(PoolAccounts.File));
        }
    }

    [Theory(DisplayName = "a blocked account or borrower file leaves both lists intact on add, renewal and removal")]
    [InlineData(true)]
    [InlineData(false)]
    public void PairedSave(bool blockSharing)
    {
        if (!OperatingSystem.IsWindows()) return;
        var original = new PoolAccount { Id = "account:a", AccountUuid = "one", Sealed = "saved" };
        var additional = original with { Id = "account:b", AccountUuid = "two", Sealed = "new" };
        PoolAccounts.Add(original, UsageSharing.MainKey);
        var sharing = File.ReadAllBytes(UsageSharing.File);
        var accounts = File.ReadAllBytes(PoolAccounts.File);
        using (File.Open(blockSharing ? UsageSharing.File : PoolAccounts.File, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            void Refused(Action change)
            {
                Assert.True(Record.Exception(change) is IOException or UnauthorizedAccessException);
                Assert.Equal(sharing, File.ReadAllBytes(UsageSharing.File));
                Assert.Equal(accounts, File.ReadAllBytes(PoolAccounts.File));
            }
            Refused(() => PoolAccounts.Add(additional, UsageSharing.CliKey));
            Refused(() => PoolAccounts.Add(original with { Sealed = "replaced" }, UsageSharing.PiKey));
            Refused(() => PoolAccounts.Remove(original.Id));
            Refused(() => PoolAccounts.SaveSharing(new UsageSharing()));
        }
        PoolAccounts.Add(additional, UsageSharing.CliKey);
        PoolAccounts.Remove(original.Id);
        Assert.Equal(additional.Id, Assert.Single(PoolAccounts.Load()).Id);
        Assert.Equal(additional.Id, Assert.Single(UsageSharing.Read().Lenders[UsageSharing.CliKey]));
    }

    [Fact(DisplayName = "a failed first borrower save leaves no account file behind")]
    public void FirstBorrowerRefused()
    {
        if (!OperatingSystem.IsWindows()) return;
        new UsageSharing().Save();
        using var held = File.Open(UsageSharing.File, FileMode.Open, FileAccess.Read, FileShare.Read);
        var account = new PoolAccount { Id = "account:a", AccountUuid = "one", Sealed = "fixture" };
        Assert.True(Record.Exception(() => PoolAccounts.Add(account, UsageSharing.PiKey))
                    is IOException or UnauthorizedAccessException);
        Assert.False(File.Exists(PoolAccounts.File));
        Assert.Empty(UsageSharing.Read().Lenders);
    }

    [Fact(DisplayName = "each account is given a colour once, in the order added, never one a Claude already wears")]
    public void Colours()
    {
        var older = new PoolAccount { Id = "account:1", Sealed = "", Added = DateTimeOffset.UnixEpoch.AddDays(1) };
        var newer = new PoolAccount { Id = "account:2", Sealed = "", Added = DateTimeOffset.UnixEpoch.AddDays(2) };
        var mirrored = new PoolAccount { Id = "account:3", Sealed = "", Added = DateTimeOffset.UnixEpoch };
        var accounts = new List<PoolAccount> { newer, older, mirrored };
        Assert.True(PoolAccounts.Colour(accounts, ["blue"], a => a.Id == "account:3" ? "blue" : null));
        Assert.Equal("blue", accounts[2].IconPreset);
        Assert.Equal("violet", accounts[1].IconPreset);
        Assert.Equal("green", accounts[0].IconPreset);
        Assert.False(PoolAccounts.Colour(accounts, ["violet"], _ => null));
        Assert.Equal("violet", accounts[1].IconPreset);
    }

    [Fact(DisplayName = "signing in again keeps the colour an account was given")]
    public void KeepsColour()
    {
        if (!OperatingSystem.IsWindows()) return;
        PoolAccounts.Save([A("account:1", "u1", "old") with { IconPreset = "teal" }]);
        Assert.Equal("teal", PoolAccounts.Add(A("account:new", "u1", "new")).IconPreset);
    }

    [Fact(DisplayName = "an account nobody draws on any more is forgotten with its login")]
    public void Forgets()
    {
        if (!OperatingSystem.IsWindows()) return;
        PoolAccounts.Add(A("account:1", "u1", "a"));
        PoolAccounts.Add(A("account:2", "u2", "b"));
        PoolAccounts.SaveSharing(new UsageSharing { Lenders = new() { ["main"] = ["account:2"] } });
        Assert.Equal("account:2", Assert.Single(PoolAccounts.Load()).Id);
    }
}
