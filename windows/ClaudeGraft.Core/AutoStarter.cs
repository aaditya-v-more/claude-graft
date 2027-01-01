using System.Collections.Concurrent;
using System.Text.Json;

namespace ClaudeGraft.Core;

public static class AutoStarter
{
    public static readonly TimeSpan Cooldown = TimeSpan.FromMinutes(30);
    private static readonly TimeSpan UnknownGrace = TimeSpan.FromMinutes(2);
    private static readonly Dictionary<string, DateTimeOffset> UnknownSince = new();
    private static readonly ConcurrentDictionary<string, string> Problems = new();
    private static int _sweeping;

    /// Whether a background start should go out for one profile now. Pure, so the
    /// rule can be checked without a network or a clock.
    public static bool ShouldStart(bool optedIn, UsageEntry? reading, DateTimeOffset now, DateTimeOffset cooldownUntil)
    {
        if (!optedIn) return false;
        if (now < cooldownUntil) return false;
        // Only a live reading is trusted to say a window is open — the same rule
        // the row's button gates on, and the reason disk and refusals are treated
        // as "unknown" rather than "closed".
        if (reading is not { IsLive: true, Refusal: null, Usage: { } usage }) return false;
        // No five-hour limit, no window for a session to open.
        if (usage.FiveHour is null) return false;
        if (usage.Week >= 100 && (usage.WeekReset ?? DateTimeOffset.MaxValue) > now) return false;
        if (usage.FiveHourReset is DateTimeOffset reset) return reset <= now;
        return usage.FiveHour == 0 || now - usage.Sampled >= TimeSpan.FromHours(5);
    }

    public static string? Problem(string id) => Problems.GetValueOrDefault(id);

    public static Task SweepAsync(IEnumerable<string> profiles) =>
        SweepAsync(() => profiles.Distinct(StringComparer.OrdinalIgnoreCase).ToDictionary(p => p, _ => true), null);

    public static Task SweepAsync(Func<IReadOnlyDictionary<string, bool>> profiles, SharedUsage.Result? sharing) =>
        SweepAsync(profiles, sharing, TimeProvider.System, SessionStarter.StartAsync);

    internal static async Task SweepAsync(Func<IReadOnlyDictionary<string, bool>> currentProfiles, SharedUsage.Result? sharing,
        TimeProvider clock, Func<PoolAccount, Task<string?>> startAccount)
    {
        if (Interlocked.Exchange(ref _sweeping, 1) == 1) return;
        try
        {
            var profiles = currentProfiles();
            var accounts = PoolAccounts.Load().ToDictionary(a => a.Id);
            var enabled = profiles.Where(p => p.Value).Select(p => p.Key)
                .Concat(accounts.Values.Where(a => a.KeepWarm).Select(a => a.Id)).ToHashSet(StringComparer.OrdinalIgnoreCase);
            foreach (var id in UnknownSince.Keys.Where(id => !enabled.Contains(id)).ToList()) UnknownSince.Remove(id);
            foreach (var id in Problems.Keys.Where(id => !enabled.Contains(id))) Problems.TryRemove(id, out _);
            if (enabled.Count == 0) return;

            var identities = profiles.Keys.ToDictionary(p => p, Allowance.ForProfile);
            foreach (var a in accounts.Values) identities[a.Id] = Allowance.For(a.AccountUuid, a.OrganizationUuid);
            var allowances = Allowance.Keys(identities);
            foreach (var group in allowances.GroupBy(p => p.Value))
            {
                var aliases = group.Select(p => p.Key).ToList();
                if (!aliases.Any(enabled.Contains)) continue;
                var cooldownKeys = aliases.Select(StateKey).ToList();
                if (identities[aliases[0]] != null) cooldownKeys.Add("allowance:" + group.Key);
                try
                {
                    var now = clock.GetUtcNow();
                    var limits = sharing?.Status?.Members.Where(m => aliases.Contains(m.Id)).Select(m => m.Limits)
                        .OfType<PoolLimits>().MaxBy(l => l.Observed);
                    UsageEntry? ReadingOf(PoolAccount account) => AccountReading(limits, aliases.Where(profiles.ContainsKey)
                        .Select(p => UsageMonitor.Peek(p)).Where(e => e?.IsLive == true && e.Usage?.Organization != null
                            && string.Equals(e.Usage.Organization, account.OrganizationUuid, StringComparison.OrdinalIgnoreCase)));
                    // Ahead of the waits below: an open session settles a failed start, but not a refused login.
                    foreach (var id in aliases)
                        if (Problem(id) is { } old && old != AccountSession.RenewLogin && accounts.GetValueOrDefault(id) is { } warned
                            && ReadingOf(warned)?.Usage?.FiveHourReset > now) Problems.TryRemove(id, out _);
                    if (Cooling(cooldownKeys, now)) continue;
                    if (limits?.RefusedUntil > now) continue;
                    foreach (var target in aliases.Where(enabled.Contains))
                    {
                        var account = accounts.GetValueOrDefault(target);
                        if (account != null)
                        {
                            if (!AccountDue(account, sharing, ReadingOf(account), now)) continue;
                        }
                        else
                        {
                            if (SessionSchedule.For(target)?.Due(now, TimeZoneInfo.Local) == false) continue;
                            var reading = await UsageMonitor.ReadAsync(target).ConfigureAwait(false);
                            now = clock.GetUtcNow();
                            if (!ShouldStart(currentProfiles().GetValueOrDefault(target) && reading.IsLive && reading.Refusal == null,
                                    AccountReading(limits, [reading]), now, default)
                                || SessionSchedule.For(target)?.Due(now, TimeZoneInfo.Local) == false) continue;
                        }

                        // Reserve the whole allowance before sending. A crash or another alias must not start it twice.
                        Hold(cooldownKeys, now, Cooldown);
                        var problem = account == null ? await SessionStarter.StartAsync(target).ConfigureAwait(false)
                            : await startAccount(account).ConfigureAwait(false);
                        if (account == null) UsageMonitor.Invalidate(target);
                        if (problem == null) Problems.TryRemove(target, out _);
                        else Problems[target] = problem;
                        Hold(cooldownKeys, clock.GetUtcNow(), RetryAfter(problem, account));
                        Diagnostics.Note("autostart.attempt", new Dictionary<string, object?> { ["target"] = target, ["result"] = problem ?? "window opened" });
                        break;
                    }
                }
                catch (Exception e)
                {
                    Diagnostics.Note("autostart.failed", new Dictionary<string, object?> { ["error"] = e.GetType().Name });
                }
            }
        }
        finally { Volatile.Write(ref _sweeping, 0); }
    }

    private static TimeSpan RetryAfter(string? problem, PoolAccount? account)
    {
        if (problem == null) return TimeSpan.FromHours(5);
        if (problem == AccountSession.RenewLogin || problem == SessionStarter.Describe(401, null)) return TimeSpan.FromHours(1);
        return account == null ? Cooldown : TimeSpan.FromMinutes(15);
    }

    private static UsageEntry? AccountReading(PoolLimits? limits, IEnumerable<UsageEntry?> readings)
    {
        var newest = readings.MaxBy(e => e?.UpdatedAt);
        if (limits == null || newest?.UpdatedAt > limits.Observed
            || limits.HasFiveHour == null && limits.FiveHour == 0 && limits.FiveHourReset == null && limits.Week < 1) return newest;
        return new UsageEntry
        {
            IsLive = true, UpdatedAt = limits.Observed,
            Usage = new Usage
            {
                FiveHour = limits.HasFiveHour == false ? null : (int)Math.Round(limits.FiveHour * 100),
                Week = (int)Math.Round(limits.Week * 100), Sampled = limits.Observed,
                FiveHourReset = limits.FiveHourReset, WeekReset = limits.WeekReset,
            },
        };
    }

    private static bool AccountDue(PoolAccount account, SharedUsage.Result? sharing, UsageEntry? reading, DateTimeOffset now)
    {
        var id = account.Id;
        if (!account.CanLendAt(now)
            || sharing?.Lending.GetValueOrDefault(id) is SharedUsage.Lending.Expired or SharedUsage.Lending.Unreadable
            || sharing?.Status?.Members.FirstOrDefault(m => m.Id == id)?.TokenRefused == true)
        {
            UnknownSince.Remove(id);
            Problems[id] = AccountSession.RenewLogin;
            return false;
        }
        if (reading == null)
        {
            // Allow time for the relay's figures to arrive before the first start on an inference-only login.
            UnknownSince.TryAdd(id, now);
            if (now - UnknownSince[id] < UnknownGrace) return false;
        }
        else
        {
            UnknownSince.Remove(id);
            if (!ShouldStart(true, reading, now, default)) return false;
        }
        return account.Schedule?.Due(now, TimeZoneInfo.Local) != false;
    }

    public static string StatePath => Path.Combine(GraftPaths.OwnData, "autostart-cooldowns.json");
    private static readonly object Gate = new();

    private static string StateKey(string target) => PoolAccount.IsAccount(target) ? target : Path.GetFullPath(target);

    public static DateTimeOffset CooldownUntil(string target)
    {
        lock (Gate) return Load().GetValueOrDefault(StateKey(target));
    }

    public static void ArmCooldown(string target, TimeSpan? duration = null) =>
        Hold([StateKey(target)], DateTimeOffset.UtcNow, duration ?? Cooldown);

    private static bool Cooling(List<string> keys, DateTimeOffset now)
    {
        lock (Gate)
        {
            var saved = Load();
            return keys.Any(k => saved.GetValueOrDefault(k) > now);
        }
    }

    private static void Hold(List<string> keys, DateTimeOffset now, TimeSpan duration)
    {
        lock (Gate)
        {
            var saved = Load();
            foreach (var expired in saved.Where(p => p.Value <= now).ToList()) saved.Remove(expired.Key);
            foreach (var key in keys) saved[key] = now + duration;
            Directory.CreateDirectory(GraftPaths.OwnData);
            AtomicWrite.Bytes(StatePath, JsonSerializer.SerializeToUtf8Bytes(saved));
        }
    }

    private static Dictionary<string, DateTimeOffset> Load()
    {
        try
        {
            var saved = JsonSerializer.Deserialize<Dictionary<string, DateTimeOffset>>(File.ReadAllBytes(StatePath)) ?? throw new JsonException();
            return new(saved, StringComparer.OrdinalIgnoreCase);
        }
        catch (FileNotFoundException) { return new(StringComparer.OrdinalIgnoreCase); }
        catch (DirectoryNotFoundException) { return new(StringComparer.OrdinalIgnoreCase); }
    }
}
