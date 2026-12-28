using System.Globalization;
using System.Text.Json;

namespace ClaudeGraft.Core;

/// A poll can update the bars without a request, and an answer can carry no
/// figures. Neither should roll the other back.
public sealed record AccountActivity(Usage? Figures = null, DateTimeOffset? LastUsed = null)
{
    public AccountActivity Latest(Usage? reading, DateTimeOffset? answer = null) => new(
        reading != null && (Figures == null || reading.Sampled > Figures.Sampled) ? reading : Figures,
        answer != null && (LastUsed == null || answer > LastUsed) ? answer : LastUsed);

    public Usage? Current(DateTimeOffset now) => UsageMonitor.AsCurrentFigure(Figures, now) is { } current
        ? UsageStatus.Rolled(current, now) : null;

    public PoolLimits? CurrentLimits(DateTimeOffset now) => Current(now) is { } usage
        ? PoolLimits.FromUsage(usage, usage.Sampled) : null;

    public string LastUsedText(DateTimeOffset now)
    {
        if (LastUsed is not { } at) return L10n.Text("Last used: not seen by Graft yet");
        var local = at.ToLocalTime();
        var today = now.ToLocalTime().Date;
        var time = local.ToString("HH:mm", CultureInfo.CurrentCulture);
        var when = (today - local.Date).Days switch
        {
            0 => L10n.Format("today, {0}", time),
            1 => L10n.Format("yesterday, {0}", time),
            _ => local.ToString(local.Year == today.Year ? "d MMM, HH:mm" : "d MMM yyyy, HH:mm", CultureInfo.CurrentCulture),
        };
        return L10n.Format("Last used {0}", when);
    }
}

/// Display only. Nothing restored here can make an account eligible to lend.
/// Save the figures by allowance, never the member (which contains its token).
public sealed class SharingHistory
{
    internal static string FilePath => Path.Combine(GraftPaths.OwnData, "sharing-history.json");
    private readonly object _gate = new();
    private Dictionary<string, AccountActivity>? _known;
    private bool _dirty;

    private static Dictionary<string, AccountActivity> Read()
    {
        try
        {
            var data = JsonSerializer.Deserialize<Dictionary<string, AccountActivity>>(File.ReadAllBytes(FilePath));
            return data != null && data.Values.All(v => v != null) ? data : [];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException) { return []; }
    }

    public AccountActivity Get(string accountKey)
    {
        lock (_gate) return (_known ??= Read()).GetValueOrDefault(accountKey) ?? new();
    }

    internal void Remember(IReadOnlyList<PoolMember> members, IReadOnlyList<PoolMemberStatus> status)
    {
        if (members.Count == 0) return;
        lock (_gate)
        {
            var known = _known ??= Read();
            foreach (var member in members)
            {
                var heard = status.FirstOrDefault(s => s.Id == member.Id);
                var old = known.GetValueOrDefault(member.AccountKey) ?? new AccountActivity();
                // A status-only rejection isn't a reading of two empty windows.
                var next = old.Latest(Reading(member.Limits)).Latest(Reading(heard?.Limits), heard?.LastServed);
                if (next == old) continue;
                known[member.AccountKey] = next;
                _dirty = true;
            }
            if (!_dirty) return;
            try
            {
                Directory.CreateDirectory(GraftPaths.OwnData);
                AtomicWrite.Bytes(FilePath, JsonSerializer.SerializeToUtf8Bytes(known));
                _dirty = false;
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }

        static Usage? Reading(PoolLimits? limits) => limits is { HasWeek: true, HasFiveHour: not null }
            ? AnsweringAccount.FromLimits(limits) : null;
    }
}
