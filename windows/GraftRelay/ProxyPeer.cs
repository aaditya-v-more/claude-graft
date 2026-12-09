using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using ClaudeGraft.Core;

namespace ClaudeGraft.Relay;

internal static class ProxyPeer
{
    [DllImport("iphlpapi.dll")]
    private static extern uint GetExtendedTcpTable(IntPtr table, ref int size, int sort, int addressFamily, int tableClass, uint reserved);

    public static CodeProcess.Kind Of(Socket socket)
    {
        if (!OperatingSystem.IsWindows() || socket.RemoteEndPoint is not IPEndPoint remote
            || socket.LocalEndPoint is not IPEndPoint local) return CodeProcess.Kind.Other;
        const int ipv4 = 2, connectionsWithPid = 4, insufficientBuffer = 122;
        var size = 0;
        GetExtendedTcpTable(IntPtr.Zero, ref size, 0, ipv4, connectionsWithPid, 0);
        for (var attempt = 0; attempt < 3 && size is > 0 and <= 32 * 1024 * 1024; attempt++)
        {
            var capacity = size;
            var table = Marshal.AllocHGlobal(capacity);
            try
            {
                var result = GetExtendedTcpTable(table, ref size, 0, ipv4, connectionsWithPid, 0);
                if (result == insufficientBuffer) continue;
                if (result != 0) break;
                const int row = 6 * sizeof(int);
                var count = Math.Min(Marshal.ReadInt32(table), (capacity - sizeof(int)) / row);
                static int Port(int port) => (ushort)IPAddress.HostToNetworkOrder((short)port);
                for (var index = 0; index < count; index++)
                {
                    var at = sizeof(int) + index * row;
                    if ((Marshal.ReadInt32(table, at + 8) & 0xffff) == Port(remote.Port)
                        && (Marshal.ReadInt32(table, at + 16) & 0xffff) == Port(local.Port)
                        && Marshal.ReadInt32(table, at + 4) == BitConverter.ToInt32(remote.Address.GetAddressBytes())
                        && Marshal.ReadInt32(table, at + 12) == BitConverter.ToInt32(local.Address.GetAddressBytes()))
                        return CodeProcess.Of(Marshal.ReadInt32(table, at + 20));
                }
                break;
            }
            finally { Marshal.FreeHGlobal(table); }
        }
        return CodeProcess.Kind.Other;
    }
}
