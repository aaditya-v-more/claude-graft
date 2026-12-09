using System.Net;
using System.Net.WebSockets;
using System.Text;
using System.Threading.Channels;
using ClaudeGraft.Core;

namespace ClaudeGraft;

internal sealed class DictationStream(string token, Uri address, Action<DictationWire.Frame> heard)
{
    internal enum Failure { Unreachable, Refused, Lost, Service }
    private static readonly HttpMessageInvoker Http = new(new SocketsHttpHandler
    {
        UseCookies = false, UseProxy = false, AllowAutoRedirect = false,
    });
    private readonly Channel<byte[]?> _audio = Channel.CreateBounded<byte[]?>(new BoundedChannelOptions(300)
    {
        SingleReader = true, FullMode = BoundedChannelFullMode.DropOldest,
    });
    private readonly CancellationTokenSource _cancel = new();
    private volatile bool _open, _finishing, _discardAudio;
    public bool Open => _open;

    public void Send(byte[] bytes) => _audio.Writer.TryWrite(bytes);

    public void Finish(bool drain)
    {
        if (_finishing) return;
        _finishing = true;
        _discardAudio = !drain;
        _audio.Writer.TryComplete();
    }

    public void Cancel() => _cancel.Cancel();

    public async Task<Failure?> Run()
    {
        using var socket = new ClientWebSocket();
        using var all = CancellationTokenSource.CreateLinkedTokenSource(_cancel.Token);
        var ct = all.Token;
        try
        {
            socket.Options.SetRequestHeader("Authorization", "Bearer " + token.Trim());
            socket.Options.CollectHttpResponseDetails = true;
            using var connect = CancellationTokenSource.CreateLinkedTokenSource(ct);
            connect.CancelAfter(TimeSpan.FromSeconds(8));
            await socket.ConnectAsync(address, Http, connect.Token).ConfigureAwait(false);
        }
        catch (Exception e) when (e is WebSocketException or HttpRequestException or OperationCanceledException or ArgumentException)
        {
            if (_cancel.IsCancellationRequested) return null;
            return socket.HttpStatusCode is HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden ? Failure.Refused : Failure.Unreachable;
        }
        _open = true;
        var keep = KeepAlive(ct);
        var send = Upload(socket, ct);
        var receive = Download(socket, ct);
        try
        {
            if (await Task.WhenAny(receive, send).ConfigureAwait(false) == send)
            {
                await send.ConfigureAwait(false);
                return await receive.WaitAsync(TimeSpan.FromSeconds(15), ct).ConfigureAwait(false);
            }
            return await receive.ConfigureAwait(false);
        }
        catch (TimeoutException) { return null; }
        catch (Exception e) when (e is OperationCanceledException or IOException or WebSocketException or InvalidOperationException)
        {
            return _cancel.IsCancellationRequested ? null : Failure.Lost;
        }
        finally
        {
            _open = false;
            all.Cancel();
            socket.Abort();
            try { await Task.WhenAll(keep, send, receive).ConfigureAwait(false); }
            catch (Exception e) when (e is OperationCanceledException or IOException or WebSocketException or InvalidOperationException) { }
        }
    }

    private async Task KeepAlive(CancellationToken ct)
    {
        using var tick = new PeriodicTimer(TimeSpan.FromSeconds(4));
        while (await tick.WaitForNextTickAsync(ct).ConfigureAwait(false))
            if (!_audio.Writer.TryWrite(null)) return;
    }

    private async Task Upload(ClientWebSocket socket, CancellationToken ct)
    {
        await foreach (var sound in _audio.Reader.ReadAllAsync(ct).ConfigureAwait(false))
        {
            if (_discardAudio) break;
            if (sound is null) await Say(socket, DictationWire.KeepAlive, ct).ConfigureAwait(false);
            else await socket.SendAsync(sound.AsMemory(), WebSocketMessageType.Binary, true, ct).ConfigureAwait(false);
        }
        await Say(socket, DictationWire.Close, ct).ConfigureAwait(false);
    }

    private static ValueTask Say(ClientWebSocket socket, string message, CancellationToken ct) =>
        socket.SendAsync(Encoding.UTF8.GetBytes(message).AsMemory(), WebSocketMessageType.Text, true, ct);

    private async Task<Failure?> Download(ClientWebSocket socket, CancellationToken ct)
    {
        var buffer = new byte[4096];
        using var message = new MemoryStream();
        while (!ct.IsCancellationRequested)
        {
            var frame = await socket.ReceiveAsync(buffer.AsMemory(), ct).ConfigureAwait(false);
            if (frame.MessageType == WebSocketMessageType.Close)
                return socket.CloseStatus == WebSocketCloseStatus.PolicyViolation ? Failure.Refused
                    : _finishing || socket.CloseStatus == WebSocketCloseStatus.NormalClosure ? null : Failure.Lost;
            if (frame.MessageType != WebSocketMessageType.Text) continue;
            if (message.Length + frame.Count > 256 * 1024) return Failure.Service;
            message.Write(buffer, 0, frame.Count);
            if (!frame.EndOfMessage) continue;
            var parsed = DictationWire.Read(message.GetBuffer().AsMemory(0, (int)message.Length));
            message.SetLength(0);
            if (parsed.Kind == DictationWire.Kind.Refused) return Failure.Refused;
            if (parsed.Kind == DictationWire.Kind.ServiceError) return Failure.Service;
            if (parsed.Kind != DictationWire.Kind.Other) heard(parsed);
        }
        return null;
    }
}
