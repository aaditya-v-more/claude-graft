using System.Net;
using System.Net.Sockets;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace ClaudeGraft.Core;

/// <summary>
/// Signs an account in through the browser so it can lend without a Claude of
/// its own: the sign-in Claude Code's long-lived login uses, a year-long token
/// for model requests and nothing else. The browser comes back to a listener on
/// loopback with a one-time code, exchanged at Anthropic's sign-in service; that
/// exchange sends the code, never a token, and the refresh token it returns is
/// dropped unread, since holding one is holding a login that renews itself.
/// </summary>
[SupportedOSPlatform("windows")]
public static class AccountSignIn
{
    public const string ClientId = "9d1c250a-e61b-44d9-88ed-5944d1962f5e";
    public const string Authorize = "https://claude.com/cai/oauth/authorize";
    public const string Exchange = "https://platform.claude.com/v1/oauth/token";
    public const string Scope = "user:inference";
    /// The usage scope rides along so an added account's figures can be read; the narrow login is the fallback.
    public static readonly string[] Scopes = [Scope, ClaudeCredentials.UsageScope];
    public const int Lifetime = 365 * 24 * 60 * 60;
    /// Long enough to sign in from scratch, two-step verification included.
    public static readonly TimeSpan Patience = TimeSpan.FromMinutes(10);
    /// A wider login cut shorter than this is worth less than the narrow, year-long one.
    public static readonly TimeSpan Shortest = TimeSpan.FromDays(30);

    /// OfTheGrant: what was asked for was refused, so asking for less may succeed.
    public sealed class Failure(string message, bool ofTheGrant = false) : Exception(message)
    {
        public bool OfTheGrant { get; } = ofTheGrant;
    }

    /// The account on success; throws Failure with a sentence for the person,
    /// or OperationCanceledException when they cancelled.
    public static async Task<PoolAccount> Run(string? ownAccount, Action<string> openBrowser, CancellationToken cancel,
        string? ownOrganization = null, PoolAccount? renewing = null)
    {
        // localhost is whichever of the two a browser tries first.
        cancel.ThrowIfCancellationRequested();
        try { return await Listen(ownAccount, openBrowser, cancel, ownOrganization, renewing); }
        catch (Exception e) when (e is SocketException or IOException or System.ComponentModel.Win32Exception or CryptographicException)
        {
            throw new Failure(L10n.Format("The sign-in was not completed: {0}", e.Message));
        }
    }

    private static async Task<PoolAccount> Listen(string? ownAccount, Action<string> openBrowser, CancellationToken cancel,
        string? ownOrganization, PoolAccount? renewing)
    {
        var v4 = new TcpListener(IPAddress.Loopback, 0);
        v4.Start();
        var port = ((IPEndPoint)v4.LocalEndpoint).Port;
        TcpListener? v6 = null;
        try { v6 = new TcpListener(IPAddress.IPv6Loopback, port); v6.Start(); }
        catch (SocketException) { v6?.Stop(); v6 = null; }
        try
        {
            var asking = Scopes;
            var verifier = RandomToken();
            var state = RandomToken();
            var redirect = $"http://localhost:{port}/callback";
            openBrowser(AuthorizeUrl(redirect, verifier, state, asking));

            using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            deadline.CancelAfter(Patience);
            var accepts = new List<Task<TcpClient>> { v4.AcceptTcpClientAsync(deadline.Token).AsTask() };
            if (v6 is not null) accepts.Add(v6.AcceptTcpClientAsync(deadline.Token).AsTask());
            while (true)
            {
                Task<TcpClient> done;
                try
                {
                    done = await Task.WhenAny(accepts);
                    await done;
                }
                catch (OperationCanceledException)
                {
                    cancel.ThrowIfCancellationRequested();
                    throw new Failure(L10n.Text("Nothing came back from the browser, so the sign-in was abandoned."));
                }
                var index = accepts.IndexOf(done);
                accepts[index] = (index == 0 ? v4 : v6!).AcceptTcpClientAsync(deadline.Token).AsTask();
                using var connection = done.Result;
                var stream = connection.GetStream();
                var query = await CallbackQuery(stream, cancel);
                cancel.ThrowIfCancellationRequested();
                if (query is null)
                {
                    await Respond(stream, 404, null);
                    continue;
                }
                // Anything without this sign-in's state came from somewhere
                // else: a stale tab, or a page poking at the port.
                if (query.GetValueOrDefault("state") != state)
                {
                    await Respond(stream, 400, Page(L10n.Text("This sign-in link is out of date. Start again from Claude Graft.")));
                    continue;
                }
                // The wider login refused is asked for again as the narrow one, in the same tab:
                // an account that lends without its figures is worth more than no account.
                async Task AskNarrowly()
                {
                    asking = [Scope];
                    verifier = RandomToken();
                    state = RandomToken();
                    await Redirect(stream, AuthorizeUrl(redirect, verifier, state, asking));
                }
                if (query.GetValueOrDefault("code") is not string code)
                {
                    if (asking.Length > 1 && query.GetValueOrDefault("error") == "invalid_scope") { await AskNarrowly(); continue; }
                    var reason = query.GetValueOrDefault("error_description") ?? query.GetValueOrDefault("error");
                    var message = reason is null ? L10n.Text("The sign-in was not completed.") : L10n.Format("The sign-in was not completed: {0}", reason);
                    await Respond(stream, 200, Page(message));
                    throw new Failure(message);
                }
                try
                {
                    PoolAccount account;
                    try { account = await Finish(code, redirect, verifier, state, asking, ownAccount, ownOrganization, cancel, renewing); }
                    catch (Failure f) when (f.OfTheGrant && asking.Length > 1 && !cancel.IsCancellationRequested)
                    {
                        await AskNarrowly();
                        continue;
                    }
                    cancel.ThrowIfCancellationRequested();
                    var message = renewing is not null
                        ? L10n.Text("Return to Claude Graft to check whether the login was renewed.")
                        : L10n.Format("{0} is signed in. You can close this tab and go back to Claude Graft.", account.Name);
                    await Respond(stream, 200, Page(message));
                    return account;
                }
                catch (Failure f)
                {
                    await Respond(stream, 200, Page(f.Message));
                    throw;
                }
            }
        }
        finally
        {
            v4.Stop();
            v6?.Stop();
        }
    }

    private static async Task<PoolAccount> Finish(string code, string redirect, string verifier, string state,
        string[] asked, string? ownAccount, string? ownOrganization, CancellationToken cancel, PoolAccount? renewing)
    {
        var body = JsonSerializer.Serialize(new Dictionary<string, object>
        {
            ["grant_type"] = "authorization_code", ["code"] = code, ["redirect_uri"] = redirect,
            ["client_id"] = ClientId, ["code_verifier"] = verifier, ["state"] = state, ["expires_in"] = Lifetime,
        });
        // No cookies, no cache, no proxy of the machine's: the code goes to the
        // sign-in service and nowhere else.
        using var http = new HttpClient(new SocketsHttpHandler { UseCookies = false, UseProxy = false, AllowAutoRedirect = false }) { Timeout = TimeSpan.FromSeconds(30) };
        using var request = new HttpRequestMessage(HttpMethod.Post, Exchange) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        request.Headers.Accept.ParseAdd("application/json");
        HttpResponseMessage response;
        try { response = await http.SendAsync(request, cancel); }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested)
        {
            throw new Failure(L10n.Text("The sign-in request timed out. Try again."));
        }
        catch (HttpRequestException e) { throw new Failure(L10n.Format("Anthropic's sign-in service could not be reached: {0}", e.Message)); }
        using var _ = response;
        var text = await response.Content.ReadAsStringAsync(cancel);
        JsonElement? root = null;
        try { root = JsonDocument.Parse(text).RootElement; } catch (JsonException) { }
        if (root is not { ValueKind: JsonValueKind.Object }) root = null;
        if (response.StatusCode != HttpStatusCode.OK)
        {
            var reason = Str(root, "error_description") ?? (root?.TryGetProperty("error", out var e) == true ? Str(e, "message") : null);
            // No answer, or the service failing, says nothing about what was asked for.
            var status = (int)response.StatusCode;
            var ofTheGrant = status is >= 400 and < 500 and not 408 and not 429;
            throw new Failure(reason is null ? L10n.Format("Anthropic did not accept the sign-in ({0}).", status) : L10n.Format("Anthropic did not accept the sign-in: {0}", reason), ofTheGrant);
        }
        if (Str(root, "access_token") is not { Length: > 0 } token) throw new Failure(L10n.Text("Anthropic's answer to the sign-in could not be read."));
        JsonElement? account = root?.TryGetProperty("account", out var a) == true ? a : null;
        JsonElement? organization = root?.TryGetProperty("organization", out var o) == true ? o : null;
        var uuid = Str(account, "uuid");
        var org = Str(organization, "uuid");
        if (uuid is not null && uuid.Equals(ownAccount, StringComparison.OrdinalIgnoreCase)
            && (org is null || ownOrganization is null || org.Equals(ownOrganization, StringComparison.OrdinalIgnoreCase)))
            throw new Failure(L10n.Text("That is the account this Claude already uses, so it has nothing to add. Switch accounts in the browser, then try again."));
        if (renewing is not null && !renewing.AcceptsRenewal(uuid, org))
            throw new Failure(L10n.Text("Choose the same account and organization to sign in again."));
        var now = DateTimeOffset.UtcNow;
        if (root is not { } answer || ReadGrant(answer, now, asked) is not { } grant)
            throw new Failure(L10n.Text("Anthropic's answer to the sign-in could not be read."));
        if (asked.Length > 1 && grant.Expires - now < Shortest)
            throw new Failure(L10n.Text("Anthropic's answer to the sign-in could not be read."), ofTheGrant: true);
        cancel.ThrowIfCancellationRequested();
        var id = uuid is null ? Guid.NewGuid().ToString() : org is null ? uuid : uuid + "/" + org;
        return new PoolAccount
        {
            Id = PoolAccount.Prefix + id,
            AccountUuid = uuid,
            OrganizationUuid = org,
            Email = Str(account, "email_address"),
            OrganizationName = Str(organization, "name"),
            Scopes = grant.Scopes,
            Expires = grant.Expires,
            Added = now,
            Sealed = PoolAccounts.Seal(token),
        };
    }

    internal static (string[] Scopes, DateTimeOffset Expires)? ReadGrant(JsonElement answer, DateTimeOffset now, string[]? asked = null)
    {
        if (answer.ValueKind != JsonValueKind.Object) return null;
        // Only an omitted scope means the request was granted unchanged.
        var scopes = asked ?? [Scope];
        if (answer.TryGetProperty("scope", out var value))
        {
            if (value.ValueKind != JsonValueKind.String) return null;
            scopes = value.GetString()!.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            if (!scopes.Contains(Scope)) return null;
        }
        double lifetime = Lifetime;
        if (answer.TryGetProperty("expires_in", out var seconds) &&
            (seconds.ValueKind != JsonValueKind.Number || !seconds.TryGetDouble(out lifetime))) return null;
        if (!double.IsFinite(lifetime) || lifetime <= 0 || lifetime >= (DateTimeOffset.MaxValue - now).TotalSeconds) return null;
        var expires = now.AddSeconds(lifetime);
        // A renewal must not replace a working login with one the relay already considers expired.
        return expires - now > PoolAccount.ExpiryMargin ? (scopes, expires) : null;
    }

    private static string? Str(JsonElement? e, string name) =>
        e is { ValueKind: JsonValueKind.Object } o && o.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    public static string AuthorizeUrl(string redirect, string verifier, string state, string[]? scopes = null)
    {
        var challenge = Base64Url(SHA256.HashData(Encoding.ASCII.GetBytes(verifier)));
        var query = new (string, string)[]
        {
            ("code", "true"), ("client_id", ClientId), ("response_type", "code"), ("redirect_uri", redirect),
            ("scope", string.Join(' ', scopes ?? Scopes)), ("code_challenge", challenge), ("code_challenge_method", "S256"), ("state", state),
        };
        return Authorize + "?" + string.Join("&", query.Select(q => q.Item1 + "=" + Uri.EscapeDataString(q.Item2)));
    }

    public static string RandomToken() => Base64Url(RandomNumberGenerator.GetBytes(32));

    private static string Base64Url(byte[] bytes) => Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    /// The query of a GET /callback, or null for anything else: a browser asks
    /// for a favicon on the same port.
    public static async Task<Dictionary<string, string>?> CallbackQuery(Stream stream, CancellationToken cancel = default)
    {
        var collected = new List<byte>();
        var buffer = new byte[4096];
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromSeconds(5));
        try
        {
            while (collected.Count < 16384)
            {
                var n = await stream.ReadAsync(buffer, timeout.Token);
                if (n == 0) break;
                collected.AddRange(buffer.AsSpan(0, n).ToArray());
                if (Encoding.ASCII.GetString(collected.ToArray()).Contains("\r\n\r\n")) break;
            }
        }
        catch (OperationCanceledException) when (!cancel.IsCancellationRequested) { return null; }
        catch (IOException) { return null; }
        return ParseCallback(Encoding.UTF8.GetString(collected.ToArray()));
    }

    public static Dictionary<string, string>? ParseCallback(string head)
    {
        var parts = head.Split("\r\n", 2)[0].Split(' ');
        if (parts.Length < 2 || parts[0] != "GET" || !Uri.TryCreate("http://localhost" + parts[1], UriKind.Absolute, out var uri)
            || uri.AbsolutePath != "/callback") return null;
        var query = new Dictionary<string, string>();
        foreach (var pair in uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var kv = pair.Split('=', 2);
            var key = Uri.UnescapeDataString(kv[0].Replace('+', ' '));
            if (!query.ContainsKey(key)) query[key] = kv.Length > 1 ? Uri.UnescapeDataString(kv[1].Replace('+', ' ')) : "";
        }
        return query;
    }

    private static async Task Redirect(Stream stream, string url)
    {
        var head = $"HTTP/1.1 302 Found\r\nLocation: {url}\r\nContent-Length: 0\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
        try { await stream.WriteAsync(Encoding.ASCII.GetBytes(head)); }
        catch (IOException) { }
    }

    private static async Task Respond(Stream stream, int status, string? page)
    {
        var body = Encoding.UTF8.GetBytes(page ?? "");
        var reason = status switch { 200 => "OK", 400 => "Bad Request", _ => "Not Found" };
        var head = $"HTTP/1.1 {status} {reason}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {body.Length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
        try { await stream.WriteAsync((byte[])[.. Encoding.ASCII.GetBytes(head), .. body]); }
        catch (IOException) { }
    }

    public static string Page(string message)
    {
        var escaped = WebUtility.HtmlEncode(message);
        return "<!doctype html><html><head><meta charset=\"utf-8\"><title>Claude Graft</title>" +
               "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>" +
               ":root{color-scheme:light dark}body{font:15px 'Segoe UI',system-ui,sans-serif;margin:0;min-height:100vh;" +
               "display:grid;place-items:center;background:Canvas;color:CanvasText}p{max-width:28em;padding:0 24px;line-height:1.45;text-align:center}" +
               $"</style></head><body><p>{escaped}</p></body></html>";
    }
}
