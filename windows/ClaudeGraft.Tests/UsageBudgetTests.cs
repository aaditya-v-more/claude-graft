using ClaudeGraft.Core;
using Xunit;

namespace ClaudeGraft.Tests;

public class UsageBudgetTests
{
    [Fact(DisplayName = "a service Retry-After is the one wait even a press cannot skip")]
    public void RetryAfterHoldsEvenAPress()
    {
        // interactive, invalidated, and stale all say fetch — the retry gate wins,
        // so a throttled endpoint is not asked again on every refresh.
        Assert.False(UsageMonitor.ShouldFetch(
            interactive: true, invalidated: true, justFetched: false,
            haveFresh: false, inBackoff: false, inRetry: true));
    }

    [Fact(DisplayName = "a press goes to the endpoint, skipping the freshness cache and the backoff")]
    public void APressFetches()
    {
        Assert.True(UsageMonitor.ShouldFetch(
            interactive: true, invalidated: false, justFetched: false,
            haveFresh: true, inBackoff: true, inRetry: false));
    }

    [Fact(DisplayName = "a mashed refresh answers from the call moments ago rather than a new one")]
    public void APressJustMadeIsNotRepeated()
    {
        Assert.False(UsageMonitor.ShouldFetch(
            interactive: true, invalidated: false, justFetched: true,
            haveFresh: true, inBackoff: false, inRetry: false));
    }

    [Fact(DisplayName = "a started session refetches at once, through the pressed rung")]
    public void InvalidatedBeatsThePressedRung()
    {
        Assert.True(UsageMonitor.ShouldFetch(
            interactive: false, invalidated: true, justFetched: true,
            haveFresh: true, inBackoff: false, inRetry: false));
    }

    [Fact(DisplayName = "a figure a press marked stale is refetched even on a background tick")]
    public void InvalidatedFetches()
    {
        Assert.True(UsageMonitor.ShouldFetch(
            interactive: false, invalidated: true, justFetched: false,
            haveFresh: true, inBackoff: false, inRetry: false));
    }

    [Fact(DisplayName = "a fresh reading answers a background tick without a call")]
    public void FreshAnswersQuietly()
    {
        Assert.False(UsageMonitor.ShouldFetch(
            interactive: false, invalidated: false, justFetched: false,
            haveFresh: true, inBackoff: false, inRetry: false));
    }

    [Fact(DisplayName = "an ordinary backoff holds a background tick but not a press")]
    public void BackoffHoldsOnlyTheQuietTick()
    {
        Assert.False(UsageMonitor.ShouldFetch(
            interactive: false, invalidated: true, justFetched: false,
            haveFresh: true, inBackoff: true, inRetry: false));
        Assert.False(UsageMonitor.ShouldFetch(
            interactive: false, invalidated: false, justFetched: false,
            haveFresh: false, inBackoff: true, inRetry: false));
        Assert.True(UsageMonitor.ShouldFetch(
            interactive: true, invalidated: false, justFetched: false,
            haveFresh: false, inBackoff: true, inRetry: false));
    }

    private static Usage Sample(int fiveHour, int week, DateTimeOffset sampled) =>
        new() { FiveHour = fiveHour, Week = week, Sampled = sampled };

    [Fact(DisplayName = "a fresh disk sample is read as the figure it recorded")]
    public void FreshDiskSampleStands()
    {
        var now = DateTimeOffset.UtcNow;
        var current = UsageMonitor.AsCurrentFigure(Sample(80, 20, now - TimeSpan.FromMinutes(30)), now);
        Assert.Equal(80, current!.FiveHour);
        Assert.Equal(20, current.Week);
    }

    [Fact(DisplayName = "a disk sample past its five-hour window reads as zero, not the old high-water mark")]
    public void StaleFiveHourReadsZero()
    {
        var now = DateTimeOffset.UtcNow;
        // The overnight-100% report: a window that closed hours ago must not go on
        // reading full.
        var current = UsageMonitor.AsCurrentFigure(Sample(100, 20, now - TimeSpan.FromHours(14)), now);
        Assert.Equal(0, current!.FiveHour);
        Assert.Equal(20, current.Week);   // still inside the week
    }

    [Fact(DisplayName = "a sample older than a week gives no figure rather than a 0% that looks like a new week")]
    public void StaleWeekSaysNothing()
    {
        var now = DateTimeOffset.UtcNow;
        Assert.Null(UsageMonitor.AsCurrentFigure(Sample(100, 90, now - TimeSpan.FromDays(8)), now));
    }

    [Fact(DisplayName = "a 429 saying Retry-After: 0 backs off like any other refusal instead of asking again at once")]
    public void AZeroRetryAfterFallsBackToBackoff()
    {
        Assert.Null(UsageMonitor.ServiceWait(TimeSpan.Zero));
        Assert.Null(UsageMonitor.ServiceWait(TimeSpan.FromSeconds(-1)));
        Assert.Null(UsageMonitor.ServiceWait(TimeSpan.MaxValue));
        Assert.Null(UsageMonitor.ServiceWait(null));
        Assert.Equal(TimeSpan.FromSeconds(30), UsageMonitor.ServiceWait(TimeSpan.FromSeconds(30)));
    }

    [Fact(DisplayName = "a live figure saved for the next launch reads back the same")]
    public void SavedFigureRoundTrips()
    {
        var reading = new UsageApi.Reading
        {
            FiveHour = 11, Week = 33, Plan = "Pro",
            FiveHourReset = DateTimeOffset.Parse("2026-09-23T16:28:00Z"),
            WeekReset = DateTimeOffset.Parse("2026-09-27T16:00:00Z"),
        };
        var saved = new UsageMonitor.Saved(reading, DateTimeOffset.Parse("2026-09-23T12:04:12Z"));
        var back = System.Text.Json.JsonSerializer.Deserialize<UsageMonitor.Saved>(
            System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(saved));
        Assert.Equal(saved, back);
    }

    [Fact(DisplayName = "a sample the profile wrote after the last live answer is the figure shown")]
    public void NewerLocalSampleWins()
    {
        var fetched = DateTimeOffset.UtcNow.AddMinutes(-4);
        Assert.True(UsageMonitor.PrefersLocal(fetched, fetched.AddMinutes(1)));
        Assert.False(UsageMonitor.PrefersLocal(fetched, fetched.AddMinutes(-1)));
        Assert.False(UsageMonitor.PrefersLocal(fetched, null));
    }
}

[Collection("GlobalState")]
public sealed class UsagePollTests : IDisposable
{
    private readonly TempDir _temp = new();

    public UsagePollTests() => GraftPaths.ProfilesRootOverride = _temp.Dir("profiles");

    public void Dispose()
    {
        GraftPaths.ProfilesRootOverride = null;
        _temp.Dispose();
    }

    [Theory(DisplayName = "overlapping reads share one answer unless a session started while it was on the way")]
    [InlineData(false)]
    [InlineData(true)]
    public async Task ConcurrentReads(bool started)
    {
        var profile = _temp.Dir("profiles", "Claude");
        var first = new TaskCompletionSource<UsageApi.Reading>(TaskCreationOptions.RunContinuationsAsynchronously);
        var idle = new UsageApi.Reading { FiveHour = 0, Week = 20 };
        var calls = 0;
        Task<UsageApi.Reading> Fetch() => Interlocked.Increment(ref calls) == 1
            ? first.Task : Task.FromResult(idle with { FiveHour = 1 });
        var tick = UsageMonitor.ReadAsync(profile, false, null, Fetch);
        if (started) UsageMonitor.Invalidate(profile);
        var next = UsageMonitor.ReadAsync(profile, false, null, Fetch);
        var beforeReply = calls;
        first.SetResult(idle);
        var replies = await Task.WhenAll(tick, next);
        Assert.Equal(1, beforeReply);
        Assert.Equal(started ? 2 : 1, calls);
        Assert.Equal(started ? 1 : 0, replies[1].Usage!.FiveHour);
    }

    [Fact(DisplayName = "a press queued while the service is limiting checks honours the wait in the reply")]
    public async Task QueuedPressHonoursRetryAfter()
    {
        var profile = _temp.Dir("profiles", "Claude");
        var first = new TaskCompletionSource<UsageApi.Reading>(TaskCreationOptions.RunContinuationsAsynchronously);
        var calls = 0;
        Task<UsageApi.Reading> Fetch() { Interlocked.Increment(ref calls); return first.Task; }
        var tick = UsageMonitor.ReadAsync(profile, false, null, Fetch);
        var press = UsageMonitor.ReadAsync(profile, true, null, Fetch);
        first.SetException(new UsageApi.Failure(429, TimeSpan.FromMinutes(10)));
        var replies = await Task.WhenAll(tick, press);
        Assert.Equal(1, calls);
        Assert.All(replies, entry => Assert.Equal(RefusalKind.RateLimited, entry.Refusal!.Kind));
    }

    [Fact(DisplayName = "Refresh reads only usable saved accounts whose login may read usage, and keeps the model's own weekly limit")]
    public async Task SavedAccountRefresh()
    {
        if (!OperatingSystem.IsWindows()) return;
        var now = DateTimeOffset.UtcNow;
        var active = new PoolAccount
        {
            Id = "account:active", Scopes = [ClaudeCredentials.InferenceScope, ClaudeCredentials.UsageScope],
            Sealed = PoolAccounts.Seal("active"), Expires = now.AddDays(1),
        };
        PoolAccounts.Save([
            active,
            active with { Id = "account:profile", Scopes = [ClaudeCredentials.UsageScope] },
            active with { Id = "account:narrow", Scopes = [ClaudeCredentials.InferenceScope] },
            active with { Id = "account:expiring", Expires = now.AddMinutes(2) },
            active with { Id = "account:unreadable", Sealed = "not sealed" },
        ]);
        var sharing = new SharedUsage();
        var requests = new List<string>();
        Task<UsageApi.Reading> Fetch(string token)
        {
            requests.Add(token);
            return Task.FromResult(new UsageApi.Reading { FiveHour = 12, Week = 50, Fable = 100, FableReset = now.AddDays(1) });
        }
        await sharing.RefreshAccountsAsync(Fetch);
        await sharing.RefreshAccountsAsync(Fetch);
        Assert.Equal("active", Assert.Single(requests));
        var poll = sharing.PollOf(active.Id);
        Assert.False(poll.Fetching);
        Assert.NotNull(poll.Limits);
        Assert.True(PoolPolicy.HasRoom(poll.Limits, now));
        Assert.False(PoolPolicy.HasRoom(poll.Limits, now, "fable"));
    }

    [Theory(DisplayName = "a saved account honours service waits and backs off when a rate limit gives no usable delay")]
    [InlineData(429, 0, 1)]
    [InlineData(429, -10, 1)]
    [InlineData(503, 120, 1)]
    [InlineData(503, 0, 2)]
    public async Task SavedAccountRetry(int status, int seconds, int expectedCalls)
    {
        if (!OperatingSystem.IsWindows()) return;
        var account = new PoolAccount
        {
            Id = "account:active", Scopes = [ClaudeCredentials.InferenceScope, ClaudeCredentials.UsageScope],
            Sealed = PoolAccounts.Seal("active"), Expires = DateTimeOffset.UtcNow.AddDays(1),
        };
        PoolAccounts.Save([account]);
        var sharing = new SharedUsage();
        var calls = 0;
        Task<UsageApi.Reading> Refuse(string token)
        {
            calls++;
            return Task.FromException<UsageApi.Reading>(new UsageApi.Failure(status, TimeSpan.FromSeconds(seconds)));
        }
        var started = DateTimeOffset.UtcNow;
        await sharing.RefreshAccountsAsync(Refuse);
        var first = sharing.PollOf(account.Id);
        Assert.False(first.Fetching);
        Assert.True(first.Next >= started.AddSeconds(seconds > 0 ? seconds : 60));
        await sharing.RefreshAccountsAsync(Refuse);
        Assert.Equal(expectedCalls, calls);
    }
}
