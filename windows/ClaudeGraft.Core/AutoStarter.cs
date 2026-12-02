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
        if (reading is not { IsLive: true, Usage: { } usage }) return false;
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
                    if (Cooling(cooldownKeys, now)) continue;
                    foreach (var target in aliases.Where(enabled.Contains))
                    {
                        var account = accounts.GetValueOrDefault(target);
                        var schedule = account == null ? SessionSchedule.For(target) : account.Schedule;
                        if (schedule?.Due(now, TimeZoneInfo.Local) == false) continue;
                        if (account != null)
                        {
                            var status = sharing?.Status?.Members.FirstOrDefault(m => m.Id == target);
                            if (status?.TokenRefused == true || account.Expires <= now.AddMinutes(2)
                                || !account.Scopes.Contains(ClaudeCredentials.InferenceScope))
                            {
                                Problems[target] = AccountSession.RenewLogin;
                                continue;
                            }
                            if (status?.Limits?.RefusedUntil > now) continue;
                            var reading = AccountReading(status?.Limits, aliases.Where(profiles.ContainsKey));
                            if (!AccountDue(target, reading, now)) continue;
                            var current = PoolAccounts.Load().Find(a => a.Id == target);
                            if (current is not { KeepWarm: true } || current.Sealed != account.Sealed
                                || current.Schedule?.Due(clock.GetUtcNow(), TimeZoneInfo.Local) == false) continue;
                        }
                        else
                        {
                            var reading = await UsageMonitor.ReadAsync(target).ConfigureAwait(false);
                            now = clock.GetUtcNow();
                            if (!ShouldStart(currentProfiles().GetValueOrDefault(target), reading, now, default)
                                || SessionSchedule.For(target)?.Due(now, TimeZoneInfo.Local) == false) continue;
                        }

                        // Reserve the whole allowance before sending. A crash or another alias must not start it twice.
                        Hold(cooldownKeys, now, Cooldown);
                        var problem = account == null ? await SessionStarter.StartAsync(target).ConfigureAwait(false)
                            : await startAccount(account).ConfigureAwait(false);
                        if (account == null) UsageMonitor.Invalidate(target);
                        if (problem == null) Problems.TryRemove(target, out _);
                        else Problems[target] = problem;
                        var delay = problem == null ? TimeSpan.FromHours(5) :
                            problem == AccountSession.RenewLogin || problem == SessionStarter.Describe(401, null) ? TimeSpan.FromHours(1) :
                            account == null ? Cooldown : TimeSpan.FromMinutes(15);
                        Hold(cooldownKeys, clock.GetUtcNow(), delay);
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

    private static UsageEntry? AccountReading(PoolLimits? limits, IEnumerable<string> profiles)
    {
        var newest = profiles.Select(UsageMonitor.Peek).Where(e => e?.IsLive == true).MaxBy(e => e!.UpdatedAt);
        if (limits == null || newest?.UpdatedAt > limits.Observed) return newest;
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

    private static bool AccountDue(string id, UsageEntry? reading, DateTimeOffset now)
    {
        if (reading != null)
        {
            UnknownSince.Remove(id);
            return ShouldStart(true, reading, now, default);
        }
        // An inference-only login can only learn its first window by starting one. Allow time for relay figures to arrive.
        UnknownSince.TryAdd(id, now);
        return now - UnknownSince[id] >= UnknownGrace;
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
