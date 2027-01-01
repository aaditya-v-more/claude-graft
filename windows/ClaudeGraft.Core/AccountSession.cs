using System.ComponentModel;
using System.Diagnostics;
using System.Text.Json;

namespace ClaudeGraft.Core;

internal static class AccountSession
{
    internal static string RenewLogin => L10n.Text("Sign in to this account again to start its sessions.");
    private static string NeedClient => L10n.Text("Install the native Claude Code client to start sessions for this account.");
    private static string Failed => L10n.Text("Claude Code could not start the session. Check this account’s sign-in and usage limits.");

    private static IEnumerable<string> Clients()
    {
        yield return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "bin", "claude.exe");
        var bundled = Path.Combine(GraftPaths.DefaultProfile, "claude-code");
        if (Directory.Exists(bundled))
            foreach (var dir in Directory.EnumerateDirectories(bundled)
                .OrderByDescending(d => Version.TryParse(Path.GetFileName(d), out var v) ? v : null))
                yield return Path.Combine(dir, "claude.exe");
        foreach (var entry in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator))
            if (Path.IsPathFullyQualified(entry)) yield return Path.Combine(entry, "claude.exe");
    }

    private static ProcessStartInfo Command(string exe, string directory, params string[] arguments)
    {
        var start = new ProcessStartInfo(exe)
        {
            WorkingDirectory = directory, UseShellExecute = false, CreateNoWindow = true,
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true,
        };
        // An ambient API key, provider, proxy or startup hook could send the start to a different account.
        start.Environment.Clear();
        foreach (var name in new[] { "SystemRoot", "SystemDrive", "ComSpec", "USERPROFILE", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP", "ProgramFiles", "ProgramFiles(x86)", "ProgramData" })
            if (Environment.GetEnvironmentVariable(name) is { } value) start.Environment[name] = value;
        start.Environment["PATH"] = string.Join(Path.PathSeparator, Environment.SystemDirectory,
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "Git", "cmd"));
        foreach (var arg in arguments) start.ArgumentList.Add(arg);
        return start;
    }

    private static async Task<(int Code, string Output)> Run(ProcessStartInfo start)
    {
        using var process = Process.Start(start) ?? throw new IOException();
        process.StandardInput.Close();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(45));
        var output = process.StandardOutput.ReadToEndAsync(timeout.Token);
        var errors = process.StandardError.BaseStream.CopyToAsync(Stream.Null, timeout.Token);
        try
        {
            await process.WaitForExitAsync(timeout.Token).ConfigureAwait(false);
            await Task.WhenAll(output, errors).ConfigureAwait(false);
        }
        catch (OperationCanceledException)
        {
            if (!process.HasExited) process.Kill(entireProcessTree: true);
            await process.WaitForExitAsync().ConfigureAwait(false);
            throw;
        }
        return (process.ExitCode, await output.ConfigureAwait(false));
    }

    internal static Task<string?> StartAsync(PoolAccount account)
    {
        var exe = Clients().FirstOrDefault(path => File.Exists(path) && FileVersionInfo.GetVersionInfo(path).ProductName == "Claude Code");
        return StartAsync(account, exe, Run);
    }

    internal static async Task<string?> StartAsync(PoolAccount selected, string? exe, Func<ProcessStartInfo, Task<(int Code, string Output)>> run)
    {
        if (exe == null) return NeedClient;
        var directory = Directory.CreateTempSubdirectory("graft-session-");
        try
        {
            // Hold the verified file against replacement until the client has finished with its login.
            using var held = File.Open(exe, FileMode.Open, FileAccess.Read, FileShare.Read);
            var verify = Command(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"), directory.FullName,
                "-NoProfile", "-NonInteractive", "-Command",
                """Import-Module "$PSHOME\Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1" -ErrorAction Stop; $s = Microsoft.PowerShell.Security\Get-AuthenticodeSignature -LiteralPath $env:GRAFT_CLIENT; if ($s.Status -eq 'Valid' -and $s.SignerCertificate.GetNameInfo('SimpleName', $false) -eq 'Anthropic, PBC') { exit 0 }; exit 1""");
            verify.Environment["GRAFT_CLIENT"] = exe;
            if ((await run(verify).ConfigureAwait(false)).Code != 0) return NeedClient;

            var account = PoolAccounts.Load().FirstOrDefault(a => a.Id == selected.Id);
            var now = DateTimeOffset.UtcNow;
            if (account is not { KeepWarm: true } || account.Schedule?.Due(now, TimeZoneInfo.Local) == false)
                return L10n.Text("Auto-start is off or its time has passed.");
            if (account.Sealed != selected.Sealed || !account.CanLendAt(now)
                || PoolAccounts.Unseal(account.Sealed) is not { Length: > 0 } token) return RenewLogin;

            var start = Command(exe, directory.FullName, "--safe-mode", "--setting-sources", "", "--strict-mcp-config",
                "--tools", "", "--no-session-persistence", "--max-turns", "1", "--model", SessionStarter.Model,
                "--output-format", "json", "-p", "Reply with OK.");
            start.Environment["CLAUDE_CONFIG_DIR"] = directory.FullName;
            start.Environment["ANTHROPIC_CONFIG_DIR"] = directory.FullName;
            start.Environment["CLAUDE_CODE_OAUTH_TOKEN"] = token;
            start.Environment["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = "32";
            // Thinking counts against that limit: with it on, the client gives up on a session it has already opened.
            start.Environment["MAX_THINKING_TOKENS"] = "0";
            start.Environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1";
            start.Environment["DISABLE_AUTOUPDATER"] = "1";
            var (code, output) = await run(start).ConfigureAwait(false);
            using var response = JsonDocument.Parse(output);
            var result = response.RootElement;
            if (result.ValueKind != JsonValueKind.Object) return Failed;
            if (result.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.String)
            {
                if (error.GetString() == "authentication_failed") return RenewLogin;
                if (error.GetString() == "rate_limit") return SessionStarter.Describe(429, null);
            }
            var subtype = result.TryGetProperty("subtype", out var kind) && kind.ValueKind == JsonValueKind.String ? kind.GetString() : null;
            var failed = !result.TryGetProperty("is_error", out var flag) || flag.ValueKind != JsonValueKind.False;
            if (code == 0 && subtype == "success" && !failed) return null;
            var reason = failed && result.TryGetProperty("result", out var said) && said.ValueKind == JsonValueKind.String ? said.GetString()! : "";
            Diagnostics.Note("autostart.client", new Dictionary<string, object?>
            {
                ["exit"] = code, ["subtype"] = subtype, ["reason"] = reason[..Math.Min(200, reason.Length)],
            });
            return Failed;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or Win32Exception or JsonException or OperationCanceledException)
        {
            Diagnostics.Note("autostart.client", new Dictionary<string, object?> { ["error"] = e.GetType().Name });
            return Failed;
        }
        finally
        {
            try { directory.Delete(recursive: true); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }
}
