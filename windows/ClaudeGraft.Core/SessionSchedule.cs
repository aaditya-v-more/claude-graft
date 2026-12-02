using System.Text.Json;

namespace ClaudeGraft.Core;

public sealed record SessionSchedule(List<int> Minutes, DateTimeOffset Changed)
{
    private static string FileName => Path.Combine(GraftPaths.OwnData, "session-times.json");
    private static readonly object Gate = new();

    private static Dictionary<string, SessionSchedule> Load()
    {
        try { return JsonSerializer.Deserialize<Dictionary<string, SessionSchedule>>(File.ReadAllBytes(FileName)) ?? new(); }
        catch (FileNotFoundException) { return new(); }
        catch (DirectoryNotFoundException) { return new(); }
    }

    public static SessionSchedule? For(string target)
    {
        if (PoolAccount.IsAccount(target)) return PoolAccounts.Load().FirstOrDefault(a => a.Id == target)?.Schedule;
        lock (Gate) return Load().GetValueOrDefault(Path.GetFullPath(target).ToUpperInvariant());
    }

    public static void Set(string target, int minute, bool add)
    {
        if (minute is < 0 or >= 1440) return;
        SessionSchedule? Edit(SessionSchedule? prior)
        {
            var times = prior?.Minutes.ToHashSet() ?? [];
            if (!(add ? times.Add(minute) : times.Remove(minute))) return prior;
            return times.Count == 0 ? null : new(times.Order().ToList(), add ? DateTimeOffset.Now : prior!.Changed);
        }
        if (PoolAccount.IsAccount(target))
        {
            PoolAccounts.Update(target, a => a with { KeepWarm = add || a.KeepWarm, Schedule = Edit(a.Schedule) });
            return;
        }
        lock (Gate)
        {
            var schedules = Load();
            var key = Path.GetFullPath(target).ToUpperInvariant();
            var prior = schedules.GetValueOrDefault(key);
            var edited = Edit(prior);
            if (edited == prior) return;
            if (edited == null) schedules.Remove(key);
            else schedules[key] = edited;
            Directory.CreateDirectory(GraftPaths.OwnData);
            AtomicWrite.Bytes(FileName, JsonSerializer.SerializeToUtf8Bytes(schedules));
        }
    }

    public bool Due(DateTimeOffset now, TimeZoneInfo zone)
    {
        var today = TimeZoneInfo.ConvertTime(now, zone).Date;
        foreach (var day in new[] { today, today.AddDays(-1) })
            foreach (var minute in Minutes.Where(m => m is >= 0 and < 1440))
            {
                var local = DateTime.SpecifyKind(day.AddMinutes(minute), DateTimeKind.Unspecified);
                if (zone.IsInvalidTime(local)) continue;
                var moment = new DateTimeOffset(local, zone.GetUtcOffset(local));
                if (moment > Changed && moment <= now && now - moment <= TimeSpan.FromMinutes(30)) return true;
            }
        return false;
    }
}
