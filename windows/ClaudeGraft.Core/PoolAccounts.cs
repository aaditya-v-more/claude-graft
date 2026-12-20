using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ClaudeGraft.Core;

/// <summary>
/// An account signed in through Graft rather than through a Claude, kept only
/// so it can lend. Its token is sealed with DPAPI for this Windows user, which
/// unwraps silently for them and for nobody else.
/// </summary>
public sealed record PoolAccount
{
    public const string Prefix = "account:";

    public required string Id { get; init; }
    public string? AccountUuid { get; init; }
    public string? OrganizationUuid { get; init; }
    public string? Email { get; init; }
    public string? DisplayName { get; init; }
    public string? OrganizationName { get; init; }
    public IReadOnlyList<string> Scopes { get; init; } = [];
    public DateTimeOffset Expires { get; init; }
    public DateTimeOffset Added { get; init; }
    public required string Sealed { get; init; }
    public bool KeepWarm { get; init; }
    public SessionSchedule? Schedule { get; init; }
    /// The colour it wears beside its name, handed out once; null until given one.
    public string? IconPreset { get; init; }

    public string Name => DisplayName ?? Email ?? OrganizationName ?? L10n.Text("Signed-in account");
    public string Title(IEnumerable<PoolAccount> others) =>
        DisplayName is null && Email is not null && others.Any(a => a.Id != Id && a.DisplayName is null && string.Equals(a.Email, Email, StringComparison.OrdinalIgnoreCase))
            ? Name + " · " + (OrganizationName ?? OrganizationUuid ?? Id) : Name;
    public bool AcceptsRenewal(string? account, string? organization)
        => !string.IsNullOrWhiteSpace(AccountUuid) &&
            string.Equals(AccountUuid, account, StringComparison.OrdinalIgnoreCase) &&
            (OrganizationUuid is null || string.Equals(OrganizationUuid, organization, StringComparison.OrdinalIgnoreCase));

    internal static readonly TimeSpan ExpiryMargin = TimeSpan.FromMinutes(2);

    public bool CanLendAt(DateTimeOffset now) =>
        Expires - now > ExpiryMargin && Scopes.Contains(ClaudeCredentials.InferenceScope);

    public static bool IsAccount(string key) => key.StartsWith(Prefix, StringComparison.Ordinal);
}

public static class PoolAccounts
{
    public static string File => Path.Combine(UsagePool.Directory, "accounts.json");

    private static readonly JsonSerializerOptions Json = new() { PropertyNamingPolicy = JsonNamingPolicy.CamelCase, WriteIndented = true };

    public static List<PoolAccount> Load()
    {
        try { return Read(); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return []; }
    }

    private static List<PoolAccount> Read()
    {
        try
        {
            var accounts = JsonSerializer.Deserialize<List<PoolAccount>>(System.IO.File.ReadAllBytes(File), Json);
            var ids = new HashSet<string>();
            if (accounts is null || accounts.Any(a => string.IsNullOrWhiteSpace(a?.Id) || !ids.Add(a.Id)
                || a.Sealed is null || a.Scopes is null)) throw new JsonException();
            return accounts;
        }
        catch (FileNotFoundException) { return []; }
        catch (DirectoryNotFoundException) { return []; }
    }

    public static void Save(IReadOnlyList<PoolAccount> accounts)
    {
        Directory.CreateDirectory(UsagePool.Directory);
        AtomicWrite.Bytes(File, JsonSerializer.SerializeToUtf8Bytes(accounts, Json));
    }

    private static void SaveTogether(List<PoolAccount> accounts, UsageSharing sharing)
    {
        // A failure in the second file must not strand a new login or discard the last copy of an old one.
        byte[]? before;
        try { before = System.IO.File.ReadAllBytes(File); }
        catch (IOException e) when (e is FileNotFoundException or DirectoryNotFoundException) { before = null; }
        Save(accounts);
        try { sharing.Save(); }
        catch
        {
            if (before is null) System.IO.File.Delete(File);
            else AtomicWrite.Bytes(File, before);
            throw;
        }
    }

    /// Gives each account without a colour one, once and in the order they were added:
    /// the colour of the Claude signed in to the same account, or the first nobody wears.
    /// Answers whether anything changed, so the caller saves only then.
    public static bool Colour(List<PoolAccount> accounts, IReadOnlyCollection<string> claudeColours, Func<PoolAccount, string?> sameAccountClaude)
    {
        if (accounts.All(a => a.IconPreset is not null)) return false;
        foreach (var index in Enumerable.Range(0, accounts.Count).OrderBy(i => accounts[i].Added))
        {
            if (accounts[index].IconPreset is not null) continue;
            var inUse = claudeColours.Prepend(Core.IconPreset.Original)
                .Concat(accounts.Where(a => sameAccountClaude(a) is null && a.IconPreset is not null).Select(a => a.IconPreset!));
            accounts[index] = accounts[index] with { IconPreset = sameAccountClaude(accounts[index]) ?? Core.IconPreset.Next(inUse) };
        }
        return true;
    }

    /// A second sign-in to an account already here replaces its login and keeps its id.
    public static PoolAccount Add(PoolAccount account, string? borrower = null)
    {
        var accounts = Read();
        var index = Existing(accounts, account);
        return Store(accounts, index, account, borrower);
    }

    public static bool Renew(string id, PoolAccount account) => Renew(id, account, out _);

    public static bool Renew(string id, PoolAccount account, [System.Diagnostics.CodeAnalysis.NotNullWhen(false)] out string? problem)
    {
        var accounts = Read();
        var index = accounts.FindIndex(a => a.Id == id);
        if (index < 0 || !accounts[index].AcceptsRenewal(account.AccountUuid, account.OrganizationUuid))
        {
            problem = L10n.Text("Choose the same account and organization to sign in again.");
            return false;
        }
        if (accounts.Any(a => a.Id != id && string.Equals(a.AccountUuid, account.AccountUuid, StringComparison.OrdinalIgnoreCase)
            && string.Equals(a.OrganizationUuid, account.OrganizationUuid, StringComparison.OrdinalIgnoreCase)))
        {
            problem = L10n.Text("This account is already listed for that organization. Sign in again from its other row.");
            return false;
        }
        Store(accounts, index, account);
        problem = null;
        return true;
    }

    private static PoolAccount Store(List<PoolAccount> accounts, int index, PoolAccount account, string? borrower = null)
    {
        var stored = index >= 0 ? account with
        {
            Id = accounts[index].Id, IconPreset = accounts[index].IconPreset ?? account.IconPreset, DisplayName = accounts[index].DisplayName,
            Added = accounts[index].Added,
            KeepWarm = accounts[index].KeepWarm, Schedule = accounts[index].Schedule,
            OrganizationUuid = account.OrganizationUuid ?? accounts[index].OrganizationUuid,
            OrganizationName = account.OrganizationName ?? accounts[index].OrganizationName,
        } : accounts.Any(a => a.Id == account.Id) ? account with { Id = PoolAccount.Prefix + Guid.NewGuid() } : account;
        if (index >= 0) accounts[index] = stored;
        else accounts.Add(stored);
        if (borrower is null) Save(accounts);
        else
        {
            var sharing = UsageSharing.Read();
            if (sharing.Lenders.GetValueOrDefault(borrower)?.Contains(stored.Id) == true) Save(accounts);
            else SaveTogether(accounts, SharedChats.SetLender(sharing, borrower, stored.Id, true));
        }
        return stored;
    }

    public static void Rename(string id, string name)
        => Update(id, a => a with { DisplayName = string.IsNullOrWhiteSpace(name) ? null : name.Trim() });

    internal static void Update(string id, Func<PoolAccount, PoolAccount> change)
    {
        var accounts = Read();
        var index = accounts.FindIndex(a => a.Id == id);
        if (index < 0) return;
        var changed = change(accounts[index]);
        if (changed == accounts[index]) return;
        accounts[index] = changed;
        Save(accounts);
    }

    public static void SetKeepWarm(string id, bool enabled) => Update(id, a => a with
    {
        KeepWarm = enabled,
        Schedule = enabled && !a.KeepWarm && a.Schedule != null ? a.Schedule with { Changed = DateTimeOffset.Now } : a.Schedule,
    });

    public static void Remove(string id)
    {
        var accounts = Read();
        if (!PoolAccount.IsAccount(id) || accounts.RemoveAll(a => a.Id == id) == 0) return;
        var sharing = UsageSharing.Read();
        SaveTogether(accounts, sharing with
        {
            Order = sharing.Order.Where(key => key != id).ToList(),
            Lenders = sharing.Lenders.ToDictionary(p => p.Key, p => p.Value.Where(key => key != id).ToList()),
            Assignments = sharing.Assignments.Where(p => p.Value.To != id).ToDictionary(),
        });
    }

    internal static int Existing(List<PoolAccount> accounts, PoolAccount account)
    {
        if (string.IsNullOrWhiteSpace(account.AccountUuid)) return -1;
        var matching = accounts.FindAll(a => a.AcceptsRenewal(account.AccountUuid, account.OrganizationUuid));
        var exact = matching.FirstOrDefault(a => string.Equals(a.OrganizationUuid, account.OrganizationUuid, StringComparison.OrdinalIgnoreCase));
        var previous = exact ?? (matching.Count == 1 ? matching[0] : null);
        return previous is null ? -1 : accounts.IndexOf(previous);
    }

    /// An account nobody draws on any more is forgotten with its login.
    public static void SaveSharing(UsageSharing sharing)
    {
        var used = sharing.Lenders.Values.SelectMany(l => l).ToHashSet();
        var accounts = Read();
        var kept = accounts.Where(a => used.Contains(a.Id)).ToList();
        if (kept.Count == accounts.Count) sharing.Save();
        else SaveTogether(kept, sharing);
    }

    [SupportedOSPlatform("windows")]
    public static string Seal(string token) =>
        Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(token), null, DataProtectionScope.CurrentUser));

    public static string? Unseal(string sealedToken)
    {
        if (!OperatingSystem.IsWindows()) return null;
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(sealedToken), null, DataProtectionScope.CurrentUser)); }
        catch (Exception e) when (e is CryptographicException or FormatException) { return null; }
    }
}
