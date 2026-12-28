using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public static class CablePlayback
{
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DeviceCaps
    {
        public ushort Manufacturer;
        public ushort Product;
        public uint Version;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
        public string Name;
        public uint Formats;
        public ushort Channels;
        public ushort Reserved;
        public uint Support;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    private struct WaveFormat
    {
        public ushort Format;
        public ushort Channels;
        public uint Rate;
        public uint BytesPerSecond;
        public ushort BlockSize;
        public ushort Bits;
        public ushort Extra;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WaveHeader
    {
        public IntPtr Buffer;
        public uint Length;
        public uint Recorded;
        public IntPtr User;
        public uint Flags;
        public uint Loops;
        public IntPtr Next;
        public IntPtr Reserved;
    }

    [DllImport("winmm.dll")]
    private static extern uint waveOutGetNumDevs();

    [DllImport("winmm.dll")]
    private static extern uint waveInGetNumDevs();

    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    private static extern uint waveOutGetDevCaps(UIntPtr id, out DeviceCaps caps, uint size);

    [DllImport("winmm.dll", CharSet = CharSet.Unicode)]
    private static extern uint waveInGetDevCaps(UIntPtr id, out DeviceCaps caps, uint size);

    [DllImport("winmm.dll")]
    private static extern uint waveOutOpen(out IntPtr handle, uint id, ref WaveFormat format,
                                           IntPtr callback, IntPtr instance, uint flags);

    [DllImport("winmm.dll")]
    private static extern uint waveOutPrepareHeader(IntPtr handle, IntPtr header, uint size);

    [DllImport("winmm.dll")]
    private static extern uint waveOutWrite(IntPtr handle, IntPtr header, uint size);

    [DllImport("winmm.dll")]
    private static extern uint waveOutReset(IntPtr handle);

    [DllImport("winmm.dll")]
    private static extern uint waveOutUnprepareHeader(IntPtr handle, IntPtr header, uint size);

    [DllImport("winmm.dll")]
    private static extern uint waveOutClose(IntPtr handle);

    [DllImport("winmm.dll")]
    private static extern uint waveInMessage(IntPtr device, uint message, IntPtr data, IntPtr size);

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDeviceEnumerator
    {
        void EnumAudioEndpoints();
        void GetDefaultAudioEndpoint();
        void GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IDevice
    {
        void Activate(ref Guid iid, int context, IntPtr parameters, out ISessionManager manager);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISessionManager
    {
        void GetAudioSessionControl();
        void GetSimpleAudioVolume();
        void GetSessionEnumerator(out ISessions sessions);
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISessions
    {
        void GetCount(out int count);
        void GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
    }

    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ISession
    {
        void GetState(out int state);
        void GetDisplayName();
        void SetDisplayName();
        void GetIconPath();
        void SetIconPath();
        void GetGroupingParam();
        void SetGroupingParam();
        void RegisterAudioSessionNotification();
        void UnregisterAudioSessionNotification();
        void GetSessionIdentifier();
        void GetSessionInstanceIdentifier();
        void GetProcessId(out int processId);
    }

    // 通过 WinMM 的设备编号查找对应的 Core Audio 录音端点。
    private static string CaptureId(int device)
    {
        IntPtr size = Marshal.AllocHGlobal(sizeof(int));
        IntPtr buffer = IntPtr.Zero;
        int length;

        try
        {
            Check(waveInMessage(new IntPtr(device), 0x812, size, IntPtr.Zero));
            length = Marshal.ReadInt32(size);
            buffer = Marshal.AllocHGlobal(length);
            Check(waveInMessage(new IntPtr(device), 0x811, buffer, new IntPtr(length)));

            return Marshal.PtrToStringUni(buffer);
        }
        finally
        {
            Marshal.FreeHGlobal(buffer);
            Marshal.FreeHGlobal(size);
        }
    }

    // 只有 Codex 正在从虚拟麦克风录音，才允许提交本次听写。
    public static bool IsCapturing(string executable)
    {
        int input = FindEndpoint(false);
        Guid iid = typeof(ISessionManager).GUID;
        Guid clsid = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        IDeviceEnumerator devices = null;
        IDevice endpoint = null;
        ISessionManager manager = null;
        ISessions sessions = null;
        int count;

        if (input < 0)
        {
            return false;
        }
        try
        {
            devices = (IDeviceEnumerator)Activator.CreateInstance(Type.GetTypeFromCLSID(clsid));
            devices.GetDevice(CaptureId(input), out endpoint);
            endpoint.Activate(ref iid, 1, IntPtr.Zero, out manager);
            manager.GetSessionEnumerator(out sessions);
            sessions.GetCount(out count);
            for (int index = 0; index < count; index++)
            {
                object session = null;
                int state;
                int processId;

                try
                {
                    sessions.GetSession(index, out session);
                    ((ISession)session).GetState(out state);
                    if (state != 1)
                    {
                        continue;
                    }
                    ((ISession)session).GetProcessId(out processId);
                    using (Process process = Process.GetProcessById(processId))
                    {
                        if (String.Equals(process.MainModule.FileName, executable, StringComparison.OrdinalIgnoreCase))
                        {
                            return true;
                        }
                    }
                }
                finally
                {
                    if (session != null)
                    {
                        Marshal.ReleaseComObject(session);
                    }
                }
            }

            return false;
        }
        finally
        {
            if (sessions != null)
            {
                Marshal.ReleaseComObject(sessions);
            }
            if (manager != null)
            {
                Marshal.ReleaseComObject(manager);
            }
            if (endpoint != null)
            {
                Marshal.ReleaseComObject(endpoint);
            }
            if (devices != null)
            {
                Marshal.ReleaseComObject(devices);
            }
        }
    }

    // 只匹配唯一的 VB-CABLE 设备，不使用 Windows 默认音频端点。
    private static int FindEndpoint(bool playback)
    {
        string prefix = playback ? "CABLE Input (VB-Audio" : "CABLE Output (VB-Audio";
        uint count = playback ? waveOutGetNumDevs() : waveInGetNumDevs();
        uint size = (uint)Marshal.SizeOf(typeof(DeviceCaps)) - (playback ? 0u : 4u);
        int match = -1;
        DeviceCaps caps;

        for (uint i = 0; i < count; i++)
        {
            uint result = playback ? waveOutGetDevCaps(new UIntPtr(i), out caps, size) :
                                     waveInGetDevCaps(new UIntPtr(i), out caps, size);

            if (result == 0 && caps.Name.StartsWith(prefix, StringComparison.OrdinalIgnoreCase))
            {
                if (match >= 0)
                {
                    return -1;
                }
                match = (int)i;
            }
        }

        return match;
    }

    public static bool Available()
    {
        return FindEndpoint(true) >= 0 && FindEndpoint(false) >= 0;
    }

    private static void Check(uint result)
    {
        if (result != 0)
        {
            throw new InvalidOperationException("VB-CABLE 播放失败，Windows 音频错误 " + result);
        }
    }

    private static readonly uint HeaderSize = (uint)Marshal.SizeOf(typeof(WaveHeader));

    private static readonly int FlagsOffset = Marshal.OffsetOf(typeof(WaveHeader), "Flags").ToInt32();

    // 一块非托管内存同时存放头和音频，驱动归还后才能释放。
    private static IntPtr QueueBuffer(IntPtr handle, byte[] pcm)
    {
        IntPtr header = Marshal.AllocHGlobal((int)HeaderSize + pcm.Length);
        IntPtr buffer = IntPtr.Add(header, (int)HeaderSize);
        bool prepared = false;

        try
        {
            Marshal.Copy(pcm, 0, buffer, pcm.Length);
            Marshal.StructureToPtr(new WaveHeader
            {
                Buffer = buffer, Length = (uint)pcm.Length
            }, header, false);
            Check(waveOutPrepareHeader(handle, header, HeaderSize));
            prepared = true;
            Check(waveOutWrite(handle, header, HeaderSize));

            return header;
        }
        catch
        {
            if (prepared)
            {
                waveOutUnprepareHeader(handle, header, HeaderSize);
            }
            Marshal.FreeHGlobal(header);
            throw;
        }
    }

    private static void ReleaseBuffer(IntPtr handle, IntPtr header)
    {
        Check(waveOutUnprepareHeader(handle, header, HeaderSize));
        Marshal.FreeHGlobal(header);
    }

    public static void Play(IEnumerable<byte[]> chunks, CancellationToken cancellation)
    {
        int device = FindEndpoint(true);
        WaveFormat format = new WaveFormat
        {
            Format = 1, Channels = 1, Rate = 24000, BytesPerSecond = 48000, BlockSize = 2, Bits = 16
        };
        IntPtr handle = IntPtr.Zero;
        Queue<IntPtr> pending = new Queue<IntPtr>();
        Stopwatch clock = new Stopwatch();

        if (device < 0 || FindEndpoint(false) < 0)
        {
            throw new InvalidOperationException("未找到唯一的 VB-CABLE 输入和输出设备。");
        }
        Check(waveOutOpen(out handle, (uint)device, ref format, IntPtr.Zero, IntPtr.Zero, 0));
        try
        {
            foreach (byte[] pcm in chunks)
            {
                cancellation.ThrowIfCancellationRequested();
                while (pending.Count > 0 && (Marshal.ReadInt32(pending.Peek(), FlagsOffset) & 1) != 0)
                {
                    ReleaseBuffer(handle, pending.Dequeue());
                }
                pending.Enqueue(QueueBuffer(handle, pcm));
            }
            clock.Start();
            while (pending.Count > 0)
            {
                cancellation.ThrowIfCancellationRequested();
                if ((Marshal.ReadInt32(pending.Peek(), FlagsOffset) & 1) != 0)
                {
                    ReleaseBuffer(handle, pending.Dequeue());
                }
                else if (clock.ElapsedMilliseconds > 10000)
                {
                    throw new TimeoutException("VB-CABLE 播放超时。");
                }
                else
                {
                    Thread.Sleep(10);
                }
            }
        }
        finally
        {
            try
            {
                waveOutReset(handle);
                while (pending.Count > 0)
                {
                    ReleaseBuffer(handle, pending.Dequeue());
                }
            }
            finally
            {
                waveOutClose(handle);
            }
        }
    }
}
