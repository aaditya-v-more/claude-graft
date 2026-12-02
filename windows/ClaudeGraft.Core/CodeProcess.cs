using System.Diagnostics;
using System.Management;
using System.Runtime.Versioning;

namespace ClaudeGraft.Core;

public static class CodeProcess
{
    public enum Kind { Other, Desktop, Cli }

    public static Kind FromPath(string path)
    {
        var name = Path.GetFileName(path);
        if (!name.Equals("claude.exe", StringComparison.OrdinalIgnoreCase)) return Kind.Other;
        return ClaudeProcesses.IsClaudeDesktop(path) || InDesktopCodeStore(path) ? Kind.Desktop : Kind.Cli;
    }

    // Desktop keeps its Code binary at claude-code/<version>/claude.exe, and newer builds add a
    // hash folder below the version; reading only the first layout filed those sessions as the CLI's.
    private static bool InDesktopCodeStore(string path)
    {
        var folder = Path.GetDirectoryName(path);
        for (var depth = 0; depth < 2 && folder is not null; depth++)
        {
            var parent = Path.GetDirectoryName(folder);
            if (Path.GetFileName(parent)?.Equals("claude-code", StringComparison.OrdinalIgnoreCase) == true
                && Path.GetFileName(folder) is { Length: > 0 } name && char.IsAsciiDigit(name[0])) return true;
            folder = parent;
        }
        return false;
    }

    private static bool NodeCode(string? command)
    {
        if (command is null) return false;
        var script = WindowsCommandLine.Parse(command).Skip(1).FirstOrDefault(arg => !arg.StartsWith('-'))?.Replace('/', '\\');
        return script is not null &&
            (script.EndsWith(@"\@anthropic-ai\claude-code\cli.js", StringComparison.OrdinalIgnoreCase)
             || script.EndsWith(@"\@anthropic-ai\claude-agent-sdk\cli.js", StringComparison.OrdinalIgnoreCase));
    }

    [SupportedOSPlatform("windows")]
    public static Kind Of(int pid)
    {
        try
        {
            using var process = Process.GetProcessById(pid);
            if (process.ProcessName.Equals("claude", StringComparison.OrdinalIgnoreCase))
                return FromPath(process.MainModule?.FileName ?? "claude.exe");
            if (!process.ProcessName.Equals("node", StringComparison.OrdinalIgnoreCase)) return Kind.Other;
            using var query = new ManagementObjectSearcher($"SELECT CommandLine FROM Win32_Process WHERE ProcessId = {pid}");
            using var result = query.Get();
            foreach (ManagementObject item in result)
                using (item)
                    if (NodeCode(item["CommandLine"] as string)) return Kind.Cli;
        }
        catch (Exception e) when (e is ArgumentException or InvalidOperationException or System.ComponentModel.Win32Exception
            or ManagementException or UnauthorizedAccessException or IOException) { }
        return Kind.Other;
    }

    public static bool StartedBefore(DateTimeOffset removedAt)
    {
        if (!OperatingSystem.IsWindows()) return false;
        foreach (var name in new[] { "claude", "node" })
        {
            var processes = Process.GetProcessesByName(name);
            try
            {
                if (processes.Any(process => StartedBefore(process, removedAt))) return true;
            }
            finally { foreach (var process in processes) process.Dispose(); }
        }
        return false;
    }

    [SupportedOSPlatform("windows")]
    private static bool StartedBefore(Process process, DateTimeOffset removedAt)
    {
        try { return process.StartTime.ToUniversalTime() <= removedAt.UtcDateTime && Of(process.Id) != Kind.Other; }
        catch (Exception e) when (e is InvalidOperationException or System.ComponentModel.Win32Exception) { return false; }
    }
}
