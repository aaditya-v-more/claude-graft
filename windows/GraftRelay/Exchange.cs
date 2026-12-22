using System.Text.Json;
using ClaudeGraft.Core;

namespace ClaudeGraft.Relay;

/// <summary>
/// One TLS connection from Claude Code and every request down it. A model
/// request is read whole first, since it may go out more than once; an answer
/// is never held, which is what keeps a streamed reply streaming.
/// </summary>
public sealed class Exchange(Wire client, PoolState state, Upstream upstream, string? external = null, int? piPort = null)
{
    private const int HeadLimit = 64 * 1024;
    /// Far beyond any conversation with a few images in it.
    private const long BodyLimit = 256L * 1024 * 1024;
    private const string NobodyLeft = "None of the accounts under Shared usage in Claude Graft can answer right now, and Use own account is off there.";

    private Wire? _connection;
    /// The error type of the last refusal read and found not to be a missing
    /// thread, for the diagnostics line that follows it.
    private string? _refusal;

    public async Task Run((HttpHead Head, byte[] Raw)? first = null)
    {
        try
        {
            if (first is null || await ServeOne(first))
                while (await ServeOne()) { }
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or System.Net.Sockets.SocketException or FormatException or OperationCanceledException) { }
        _connection?.Close();
        client.Close();
    }

    private void Drop()
    {
        _connection?.Close();
        _connection = null;
    }

    private Task Fail(int status, string reason, string message, string type = "api_error") =>
        client.Send(HttpMessage.Failure(status, reason, message, type)).ContinueWith(_ => { });

    /// False when the connection should close after this request.
    private async Task<bool> ServeOne((HttpHead Head, byte[] Raw)? first = null)
    {
        if ((first ?? await client.ReadHead(HeadLimit)) is not var (head, raw)) return false;
        string? piSession = null;
        if (piPort is int port)
        {
            if (PiDoor.Open(head, port) is not { } door)
            {
                await Fail(404, "Not Found", "The relay could not read that Pi address.");
                return false;
            }
            piSession = door.Session;
            (head, raw) = head.AtService(door.Target);
        }
        if (head.Line.Count != 3 || head.Method == "CONNECT" || head.RequestBody is not { } framing)
        {
            await Fail(400, "Bad Request", "The relay could not read that request.");
            return false;
        }
        state.Began();
        try
        {
            if (head.Tokens("expect").Contains("100-continue"))
                await client.Send("HTTP/1.1 100 Continue\r\n\r\n"u8.ToArray());

            var own = PoolRequest.Bearer(head.Fields) is string bearer ? state.MemberFor(bearer, external: external) : null;
            // Only a model request from a Claude the pool knows can change
            // accounts; rebuilding anything else would drop Upgrade, which is
            // all it takes to stop a socket opening.
            if (!PoolRequest.IsInference(head.Method, head.Target) || own is null || head.AsksToUpgrade)
                return await PassThrough(head, raw, framing);

            byte[] body;
            try { body = await client.ReadBody(framing, BodyLimit); }
            catch (Wire.TooLarge)
            {
                await Fail(413, "Payload Too Large", "That request is too large for the relay.");
                return false;
            }
            return await Route(head, body, own, piSession);
        }
        finally { state.Ended(); }
    }

    private async Task<bool> Route(HttpHead head, byte[] body, string own, string? piSession)
    {
        var session = piSession ?? head.Value("x-claude-code-session-id");
        var routing = PoolRequest.Inspect(body, head.Value("content-encoding"), atPiDoor: piSession is not null);
        var continuing = routing.ContinuesThread;
        var parents = piSession is null && session != null && state.NeedsParents(session) ? SessionLineage.Parents(session) : null;
        var model = routing.Model;
        var family = PoolRequest.Family(model);
        var attempts = state.Plan(own, session, routing.MustStayWithSender, continuing || routing.CarriesBoundReasoning,
            begins: routing.StartsConversation, parents: parents, family: family);
        var cache = PoolPolicy.CacheLifetime(body);
        var purpose = piSession is null ? PoolCompaction.PurposeOf(head.Value("x-claude-code-request-class")) : PoolCompaction.Purpose.Other;
        var writer = purpose == PoolCompaction.Purpose.Summary && session != null ? state.SummaryModel(session) : null;
        var summary = writer is null ? null : PoolCompaction.SummaryRequest(body, writer);

        var passed = new List<PoolPass>();
        var detour = false;
        var index = 0;
        while (index < attempts.Count)
        {
            var attempt = attempts[index];
            var last = index == attempts.Count - 1;
            var borrowed = attempt.Token is not null;
            // A continued thread carries its newest turn alone. The account it
            // moves to asks for the rest, and that request is the one to judge.
            if (purpose == PoolCompaction.Purpose.Turn && !routing.StartsConversation && !continuing && !routing.MustStayWithSender && !detour
                && session != null && attempt.Member is string next && passed.All(p => p.Reason is PoolPassReason.Full or PoolPassReason.Login)
                && state.Moves(session, own, next, family, parents)
                && PoolCompaction.Length(body) is >= PoolCompaction.Worthwhile and var length && PoolCompaction.IsOn())
            {
                state.AskedToCompact(session);
                Diagnostics.Note("relay.asked-to-compact", new Dictionary<string, object?>
                    { ["session"] = session[..Math.Min(8, session.Length)], ["to"] = next, ["tokens"] = length });
                await Fail(400, "Bad Request", PoolCompaction.Refusal, "invalid_request_error");
                return false;
            }
            var request = HttpMessage.Request(head, summary ?? body, attempt.Token is string t ? "Bearer " + t : null, plainAnswer: !last);
            (HttpHead Head, byte[] Raw) answer;
            try { answer = await Send(request); }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or System.Security.Authentication.AuthenticationException)
            {
                Drop();
                if (last)
                {
                    await Fail(502, "Bad Gateway", $"The relay could not reach {UsagePool.Host}: {e.Message}");
                    return false;
                }
                if (attempt.Member is string m) passed.Add(new PoolPass(m, PoolPassReason.Unreachable));
                detour = true;
                index++;
                continue;
            }

            var status = answer.Head.Status ?? 502;
            if (attempt.Member is string member)
            {
                var outcome = PoolPolicy.OutcomeOf(status, answer.Head.Fields, borrowed, DateTimeOffset.UtcNow);
                if (summary is not null)
                {
                    Diagnostics.Note("relay.summary", new Dictionary<string, object?> { ["member"] = member, ["model"] = writer, ["status"] = status });
                    var isOut = borrowed && status == 401
                        || outcome is PoolPolicy.Outcome.Exhausted && answer.Head.Value("anthropic-ratelimit-unified-status") == "rejected";
                    // Whatever the cheaper model was refused for, the
                    // conversation's own may still write it here.
                    if (status >= 400 && !isOut)
                    {
                        summary = null;
                        Drop();
                        continue;
                    }
                }
                var credits = false;
                if (status == 429 && !last)
                {
                    var reason = await RefusalBody(answer.Head, head.Method);
                    credits = reason != null && PoolRequest.WantsCredits(reason);
                    if (credits && borrowed)
                    {
                        outcome = new PoolPolicy.Outcome.RefusedForAccount();
                        _refusal = "credits_required";
                    }
                    else if (!borrowed && (credits || reason == null))
                        outcome = new PoolPolicy.Outcome.Deliver();
                }
                if (!credits) state.Observe(member, answer.Head.Fields, allowance: attempt.Allowance);
                if (outcome is PoolPolicy.Outcome.RefusedForAccount && status == 404 && continuing && !last
                    && await ThreadMissing(answer.Head, head.Method))
                {
                    // Sending it home would undo the move; Claude Code answers
                    // this by starting the thread again here.
                    Diagnostics.Note("relay.thread-restarted", new Dictionary<string, object?> { ["member"] = member });
                    state.Served(member, own, session, status, passed, model, cache, threaded: true,
                        starts: routing.StartsConversation, prompted: routing.StartsTurn, allowance: attempt.Allowance);
                    return await Deliver(answer, head.Method, head.KeepsAlive);
                }
                if (last && outcome is PoolPolicy.Outcome.ModelExhausted) state.Apply(outcome, member, family: family, allowance: attempt.Allowance);
                // Claude Code meets either with "Please run /login", which would
                // sign in again an account that was never asked.
                var misleads = borrowed && status is 401 or 403;
                if (outcome is not PoolPolicy.Outcome.Deliver && (!last || misleads))
                {
                    var scoped = credits || !continuing && status is 403 or 404 || outcome is PoolPolicy.Outcome.ModelExhausted;
                    state.Apply(outcome, member, family: scoped ? family : null, token: attempt.Token, allowance: attempt.Allowance);
                    if (!credits && status == 429 && answer.Head.Value("anthropic-ratelimit-unified-status") != "rejected") detour = true;
                    // A few hundred bytes nobody will read; dropping the
                    // connection is cheaper than draining it.
                    Drop();
                    switch (outcome)
                    {
                        case PoolPolicy.Outcome.Exhausted:
                        case PoolPolicy.Outcome.ModelExhausted:
                            passed.Add(new PoolPass(member, PoolPassReason.Full));
                            index++;
                            break;
                        case PoolPolicy.Outcome.LoginRefused:
                            passed.Add(new PoolPass(member, PoolPassReason.Login));
                            index++;
                            break;
                        default:
                            // The sender gets the next attempt unless it has no room or is turned off.
                            passed.Add(new PoolPass(member, PoolPassReason.Refused));
                            var home = attempts.FindIndex(index + 1, a => a.Token is null);
                            var full = home < 0 || attempts[home].LastResort || passed.Any(p => p.Id == own && p.Reason == PoolPassReason.Full);
                            index = full ? index + 1 : home;
                            break;
                    }
                    var noted = new Dictionary<string, object?> { ["member"] = member, ["status"] = status, ["reason"] = passed[^1].Reason.ToString() };
                    if (continuing) noted["thread"] = "continue";
                    if (_refusal is not null) noted["error"] = _refusal;
                    _refusal = null;
                    Diagnostics.Note("relay.passed-over", noted);
                    continue;
                }
                state.Served(member, own, session, status, passed, summary is null ? model : writer, cache,
                    threaded: routing.CarriesThread, starts: routing.StartsConversation,
                    prompted: routing.StartsTurn, moves: !detour, allowance: attempt.Allowance, turn: purpose == PoolCompaction.Purpose.Turn);
            }
            return await Deliver(answer, head.Method, head.KeepsAlive);
        }
        // Only with the sender's own account turned off. A 400 is the refusal
        // Claude Code shows as it is written and does not send again.
        Diagnostics.Note("relay.nobody-left", new Dictionary<string, object?> { ["from"] = own, ["passedOver"] = passed.Count });
        await Fail(400, "Bad Request", NobodyLeft, "invalid_request_error");
        return false;
    }

    /// Goes as it arrived, under its sender's login. A stated length is read
    /// first so a kept connection can be retried; a chunked body may still be
    /// coming when its answer starts, and an upgrade carries no more HTTP, so
    /// those get a connection of their own and their bodies follow alongside.
    private async Task<bool> PassThrough(HttpHead head, byte[] raw, HttpBody framing)
    {
        var upgrade = head.AsksToUpgrade;
        (HttpHead Head, byte[] Raw) answer;
        Task? upload = null;
        if (!upgrade && framing is not HttpBody.Chunked)
        {
            byte[] body;
            try { body = await client.ReadBody(framing, BodyLimit); }
            catch (Wire.TooLarge)
            {
                await Fail(413, "Payload Too Large", "That request is too large for the relay.");
                return false;
            }
            try { answer = await Send([.. raw, .. body]); }
            catch (Exception e) when (e is IOException or System.Net.Sockets.SocketException or OperationCanceledException or System.Security.Authentication.AuthenticationException)
            {
                Drop();
                await Fail(502, "Bad Gateway", $"The relay could not reach {UsagePool.Host}: {e.Message}");
                return false;
            }
        }
        else
        {
            Drop();
            Wire fresh;
            try { fresh = await upstream.Connect(); }
            catch (Exception e)
            {
                await Fail(502, "Bad Gateway", $"The relay could not reach {UsagePool.Host}: {e.Message}");
                return false;
            }
            _connection = fresh;
            await fresh.Send(raw);
            upload = Forward(framing, fresh);
            answer = await FinalHead(fresh) ?? throw new RelayException("closed before answering");
        }

        if (upgrade && answer.Head.Status == 101 && _connection is { } up)
        {
            if (upload is not null) await upload;
            await client.Send(answer.Raw);
            _connection = null;
            await Wire.Splice(client, up);
            return false;
        }
        var more = await Deliver(answer, head.Method, head.KeepsAlive);
        if (upload is not null) await upload;
        return more;
    }

    /// The rest of a request's body, as it comes, down the connection its head went.
    private async Task Forward(HttpBody framing, Wire up)
    {
        switch (framing)
        {
            case HttpBody.Length l:
                var remaining = l.Count;
                while (remaining > 0)
                {
                    if (client.Buffered == 0 && !await client.Fill()) throw new RelayException("truncated body");
                    var piece = client.Take((int)Math.Min(remaining, client.Buffered));
                    remaining -= piece.Length;
                    await up.Send(piece);
                }
                break;
            case HttpBody.Chunked:
                var chunked = new ChunkedFraming();
                while (true)
                {
                    if (client.Buffered > 0) await up.Send(client.Take(chunked.Consume(client.Buffer, null)));
                    if (chunked.IsDone) return;
                    if (!await client.Fill()) throw new RelayException("truncated body");
                }
        }
    }

    /// A kept connection the far end closed while idle dies before a byte of
    /// answer; that one is tried again fresh, and nothing that failed later is.
    private async Task<(HttpHead Head, byte[] Raw)> Send(byte[] request)
    {
        if (_connection is { } reused)
        {
            var before = reused.Received;
            try
            {
                await reused.Send(request);
                if (await FinalHead(reused) is { } answer) return answer;
            }
            catch (Exception e) when (reused.Received == before && e is IOException or ObjectDisposedException or System.Net.Sockets.SocketException) { }
            if (reused.Received != before) throw new RelayException("connection died mid-answer");
            Drop();
        }
        var fresh = await upstream.Connect();
        _connection = fresh;
        await fresh.Send(request);
        return await FinalHead(fresh) ?? throw new RelayException("closed before answering");
    }

    /// Skips interim answers; the relay said 100 Continue itself.
    private static async Task<(HttpHead Head, byte[] Raw)?> FinalHead(Wire wire)
    {
        while (true)
        {
            if (await wire.ReadHead(HeadLimit) is not { } answer) return null;
            if (answer.Head.Status is int s && s >= 100 && s < 200 && s != 101) continue;
            return answer;
        }
    }

    /// The body of a refusal when it is the service saying it holds no such
    /// thread: which error it is decides whether it goes back or on.
    private async Task<bool> ThreadMissing(HttpHead head, string method)
    {
        if (await RefusalBody(head, method) is not { } body) return false;
        if (body.AsSpan().IndexOf(PoolRequest.ThreadMissing) >= 0) return true;
        try
        {
            using var doc = JsonDocument.Parse(body);
            _refusal = doc.RootElement.GetProperty("error").GetProperty("type").GetString();
        }
        catch { _refusal = "unreadable"; }
        return false;
    }

    private async Task<byte[]?> RefusalBody(HttpHead head, string method)
    {
        if (_connection is not { } up || head.Value("content-encoding") is { Length: > 0 } encoding
            && !encoding.Equals("identity", StringComparison.OrdinalIgnoreCase)) return null;
        try { return await up.PeekBody(head.ResponseBody(method), 64 * 1024); }
        catch (Exception e) when (e is IOException or FormatException) { return null; }
    }

    private async Task<bool> Deliver((HttpHead Head, byte[] Raw) answer, string method, bool keepAlive)
    {
        if (_connection is not { } up) return false;
        await client.Send(answer.Raw);
        switch (answer.Head.ResponseBody(method))
        {
            case HttpBody.Length l:
                var remaining = l.Count;
                while (remaining > 0)
                {
                    if (up.Buffered == 0 && !await up.Fill()) throw new RelayException("truncated answer");
                    var piece = up.Take((int)Math.Min(remaining, up.Buffered));
                    remaining -= piece.Length;
                    await client.Send(piece);
                }
                break;
            case HttpBody.Chunked:
                var chunked = new ChunkedFraming();
                while (true)
                {
                    if (up.Buffered > 0) await client.Send(up.Take(chunked.Consume(up.Buffer, null)));
                    if (chunked.IsDone) break;
                    if (!await up.Fill()) throw new RelayException("truncated answer");
                }
                break;
            case HttpBody.UntilClose:
                await client.Send(up.TakeAll());
                while (await up.Fill()) await client.Send(up.TakeAll());
                Drop();
                return false;
        }
        if (!answer.Head.KeepsAlive || up.Buffered > 0) Drop();
        // The service's Connection: close went back with the head, so Claude
        // Code is closing its end too.
        return keepAlive && answer.Head.KeepsAlive;
    }
}
