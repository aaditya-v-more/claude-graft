using System.Runtime.InteropServices;
using ClaudeGraft.Core;

namespace ClaudeGraft;

internal static class DictationMicrophone
{
    internal enum Result { Stopped, Unavailable, Lost }
    private const uint Mapper = uint.MaxValue, CallbackEvent = 0x50000, Done = 1;
    private const int BufferBytes = DictationWire.SampleRate * 2 / 20;
    private static readonly uint HeaderSize = (uint)Marshal.SizeOf<Header>();

    public static bool Available()
    {
        var format = Format.ForSpeech();
        if (waveInOpen(out var handle, Mapper, ref format, 0, 0, 0) != 0) return false;
        waveInClose(handle);
        return true;
    }

    public static Result Capture(Action<byte[]> heard, CancellationToken stop)
    {
        if (stop.IsCancellationRequested) return Result.Stopped;
        using var ready = new AutoResetEvent(false);
        var format = Format.ForSpeech();
        if (waveInOpen(out var handle, Mapper, ref format, ready.SafeWaitHandle.DangerousGetHandle(), 0, CallbackEvent) != 0)
            return Result.Unavailable;
        var buffers = new List<AudioBuffer>();
        var next = 0;
        try
        {
            for (var i = 0; i < 5; i++)
            {
                var buffer = new AudioBuffer();
                buffers.Add(buffer);
                if (waveInPrepareHeader(handle, buffer.Header, HeaderSize) != 0) return Result.Unavailable;
                buffer.Prepared = true;
                if (waveInAddBuffer(handle, buffer.Header, HeaderSize) != 0) return Result.Unavailable;
            }
            if (waveInStart(handle) != 0) return Result.Unavailable;
            WaitHandle[] wait = [ready, stop.WaitHandle];
            var last = Environment.TickCount64;
            while (!stop.IsCancellationRequested)
            {
                if (WaitHandle.WaitAny(wait, 500) == 1) break;
                for (var i = 0; i < buffers.Count && !stop.IsCancellationRequested; i++)
                {
                    var buffer = buffers[next];
                    var header = Marshal.PtrToStructure<Header>(buffer.Header);
                    if ((header.Flags & Done) == 0) break;
                    if (buffer.Deliver(header, heard)) last = Environment.TickCount64;
                    header.Recorded = 0;
                    Marshal.StructureToPtr(header, buffer.Header, false);
                    if (waveInAddBuffer(handle, buffer.Header, HeaderSize) != 0) return Result.Lost;
                    next = (next + 1) % buffers.Count;
                }
                if (Environment.TickCount64 - last > 3000) return Result.Lost;
            }
            // Reset returns the partially filled buffer at release as well.
            if (waveInReset(handle) == 0)
                for (var i = 0; i < buffers.Count; i++)
                {
                    var buffer = buffers[(next + i) % buffers.Count];
                    buffer.Deliver(Marshal.PtrToStructure<Header>(buffer.Header), heard);
                }
            return Result.Stopped;
        }
        finally
        {
            waveInReset(handle);
            foreach (var buffer in buffers)
                if (buffer.Prepared) waveInUnprepareHeader(handle, buffer.Header, HeaderSize);
            waveInClose(handle);
            foreach (var buffer in buffers) buffer.Dispose();
        }
    }

    private sealed class AudioBuffer : IDisposable
    {
        public readonly nint Header;
        private readonly nint _data;
        public bool Prepared;

        public AudioBuffer()
        {
            _data = Marshal.AllocHGlobal(BufferBytes);
            Header = Marshal.AllocHGlobal((int)HeaderSize);
            Marshal.StructureToPtr(new Header { Data = _data, Length = BufferBytes }, Header, false);
        }

        public bool Deliver(Header header, Action<byte[]> heard)
        {
            var count = (int)Math.Min(header.Recorded, BufferBytes) & ~1;
            if (count == 0) return false;
            var samples = new byte[count];
            Marshal.Copy(_data, samples, 0, count);
            heard(samples);
            return true;
        }

        public void Dispose()
        {
            Marshal.FreeHGlobal(Header);
            Marshal.FreeHGlobal(_data);
        }
    }

    [StructLayout(LayoutKind.Sequential, Pack = 2)]
    private struct Format
    {
        public ushort Tag, Channels;
        public uint Rate, Average;
        public ushort Alignment, Bits, Extra;

        public static Format ForSpeech() => new()
        {
            Tag = 1, Channels = 1, Rate = DictationWire.SampleRate, Average = DictationWire.SampleRate * 2, Alignment = 2, Bits = 16,
        };
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Header
    {
        public nint Data;
        public uint Length, Recorded;
        public nuint User;
        public uint Flags, Loops;
        public nint Next;
        public nuint Reserved;
    }

    [DllImport("winmm.dll")] private static extern uint waveInOpen(out nint handle, uint id, ref Format format, nint callback, nuint instance, uint flags);
    [DllImport("winmm.dll")] private static extern uint waveInPrepareHeader(nint handle, nint buffer, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInUnprepareHeader(nint handle, nint buffer, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInAddBuffer(nint handle, nint buffer, uint size);
    [DllImport("winmm.dll")] private static extern uint waveInStart(nint handle);
    [DllImport("winmm.dll")] private static extern uint waveInReset(nint handle);
    [DllImport("winmm.dll")] private static extern uint waveInClose(nint handle);
}
