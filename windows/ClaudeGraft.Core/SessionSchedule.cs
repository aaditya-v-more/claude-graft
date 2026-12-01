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

    public static SessionSchedule? For(string profile)
    {
        lock (Gate) return Load().GetValueOrDefault(Path.GetFullPath(profile).ToUpperInvariant());
    }

    public static void Set(string profile, int minute, bool add)
    {
        if (minute is < 0 or >= 1440) return;
        lock (Gate)
        {
            var schedules = Load();
            var key = Path.GetFullPath(profile).ToUpperInvariant();
            var prior = schedules.GetValueOrDefault(key);
            var times = prior?.Minutes.ToHashSet() ?? [];
            if (!(add ? times.Add(minute) : times.Remove(minute))) return;
            if (times.Count == 0) schedules.Remove(key);
            else schedules[key] = new(times.Order().ToList(), add ? DateTimeOffset.Now : prior!.Changed);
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
