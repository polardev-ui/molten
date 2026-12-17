// MoltenVM Tools: runs inside Windows.
//
//   MoltenVMTools.exe service   Windows service. Owns the channel to the Mac, which only Windows
//                               itself may open, and passes messages to the signed-in person.
//   MoltenVMTools.exe           One per signed-in person. Shares the clipboard with the Mac and
//                               sets a comfortable text size the first time.
//
// Messages, on the channel and on the pipe: magic, type, length (little-endian uint32), payload.
using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;
using Microsoft.Win32.SafeHandles;

[assembly: System.Reflection.AssemblyTitle("MoltenVM Tools")]
[assembly: System.Reflection.AssemblyProduct("MoltenVM Tools")]
[assembly: System.Reflection.AssemblyVersion("0.3.0.0")]

static class Program
{
    public const string PipeName = "moltenvm-tools";

    [STAThread]
    static void Main(string[] args)
    {
        if (args.Length > 0 && args[0] == "service")
        {
            ServiceBase.Run(new ToolsService());
            return;
        }
        bool first;
        using (new Mutex(true, "Local\\MoltenVMTools", out first))
        {
            if (!first) return;
            Native.SetProcessDPIAware();
            Application.Run(new Agent());
        }
    }
}

sealed class Message
{
    public const uint Magic = 0x434d564d;
    public const uint Hello = 0, Text = 1, Png = 2;
    public const uint MaxLength = 64u << 20;

    public uint Type;
    public byte[] Payload;

    public Message(uint type, byte[] payload) { Type = type; Payload = payload; }

    public byte[] ToBytes()
    {
        byte[] b = new byte[12 + Payload.Length];
        BitConverter.GetBytes(Magic).CopyTo(b, 0);
        BitConverter.GetBytes(Type).CopyTo(b, 4);
        BitConverter.GetBytes((uint)Payload.Length).CopyTo(b, 8);
        Payload.CopyTo(b, 12);
        return b;
    }

    // Fills the buffer, or returns false when the other side is gone.
    static bool Fill(Stream s, byte[] b, int offset)
    {
        while (offset < b.Length)
        {
            int n = s.Read(b, offset, b.Length - offset);
            if (n <= 0) return false;
            offset += n;
        }
        return true;
    }

    // Returns null when the other side is gone. Skips bytes left over from a cut-off message.
    public static Message Read(Stream s)
    {
        byte[] h = new byte[12];
        if (!Fill(s, h, 0)) return null;
        while (BitConverter.ToUInt32(h, 0) != Magic || BitConverter.ToUInt32(h, 8) > MaxLength)
        {
            Buffer.BlockCopy(h, 1, h, 0, 11);
            if (!Fill(s, h, 11)) return null;
        }
        byte[] p = new byte[BitConverter.ToUInt32(h, 8)];
        return Fill(s, p, 0) ? new Message(BitConverter.ToUInt32(h, 4), p) : null;
    }
}

// The channel to the Mac. FileStream can't read and write one device handle at the same time.
sealed class ChannelStream : Stream
{
    readonly SafeFileHandle handle;

    public ChannelStream(SafeFileHandle h) { handle = h; }

    int Transfer(bool write, byte[] b, int offset, int count)
    {
        GCHandle pin = GCHandle.Alloc(b, GCHandleType.Pinned);
        using (ManualResetEvent done = new ManualResetEvent(false))
        {
            IntPtr overlapped = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(NativeOverlapped)));
            try
            {
                NativeOverlapped o = new NativeOverlapped();
                o.EventHandle = done.SafeWaitHandle.DangerousGetHandle();
                Marshal.StructureToPtr(o, overlapped, false);
                IntPtr at = IntPtr.Add(pin.AddrOfPinnedObject(), offset);
                bool ok = write ? Native.WriteFile(handle, at, count, IntPtr.Zero, overlapped)
                                : Native.ReadFile(handle, at, count, IntPtr.Zero, overlapped);
                if (!ok && Marshal.GetLastWin32Error() != 997) throw new IOException("channel");
                int n;
                if (!Native.GetOverlappedResult(handle, overlapped, out n, true)) throw new IOException("channel");
                return n;
            }
            finally
            {
                Marshal.FreeHGlobal(overlapped);
                pin.Free();
            }
        }
    }

    public override int Read(byte[] b, int offset, int count) { return Transfer(false, b, offset, count); }
    public override void Write(byte[] b, int offset, int count)
    {
        while (count > 0)
        {
            int n = Transfer(true, b, offset, count);
            if (n <= 0) throw new IOException("channel");
            offset += n;
            count -= n;
        }
    }
    protected override void Dispose(bool disposing) { if (disposing) handle.Dispose(); base.Dispose(disposing); }
    public override bool CanRead { get { return true; } }
    public override bool CanWrite { get { return true; } }
    public override bool CanSeek { get { return false; } }
    public override void Flush() { }
    public override long Length { get { throw new NotSupportedException(); } }
    public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
    public override long Seek(long o, SeekOrigin w) { throw new NotSupportedException(); }
    public override void SetLength(long v) { throw new NotSupportedException(); }
}

// Sends messages one at a time from its own thread, so a slow reader never blocks the sender.
sealed class Outbox
{
    readonly Queue<Message> queue = new Queue<Message>();
    readonly Stream stream;
    readonly bool keepTrying;
    bool closed;

    // keepTrying: a failed message is dropped instead of ending the conversation.
    public Outbox(Stream s, bool keepTrying)
    {
        stream = s;
        this.keepTrying = keepTrying;
        Thread t = new Thread(Run);
        t.IsBackground = true;
        t.Start();
    }

    public void Send(Message m)
    {
        lock (queue)
        {
            if (closed) return;
            // Only the newest clipboard matters.
            if (m.Type != Message.Hello) queue.Clear();
            queue.Enqueue(m);
            Monitor.Pulse(queue);
        }
    }

    public void Close()
    {
        lock (queue) { closed = true; Monitor.Pulse(queue); }
    }

    void Run()
    {
        while (true)
        {
            Message m;
            lock (queue)
            {
                while (queue.Count == 0 && !closed) Monitor.Wait(queue);
                if (closed) return;
                m = queue.Dequeue();
            }
            try
            {
                byte[] b = m.ToBytes();
                for (int at = 0; at < b.Length; at += 32768)
                    stream.Write(b, at, Math.Min(32768, b.Length - at));
            }
            catch (Exception)
            {
                if (!keepTrying) { Close(); return; }
                Thread.Sleep(500);
            }
        }
    }
}

sealed class ToolsService : ServiceBase
{
    const string ChannelPath = @"\\.\Global\com.moltenvm.tools";

    readonly object gate = new object();
    readonly Dictionary<uint, Outbox> people = new Dictionary<uint, Outbox>();
    Outbox mac;

    public ToolsService() { ServiceName = "MoltenVMTools"; }

    protected override void OnStart(string[] args)
    {
        Start(ChannelLoop);
        Start(HelloLoop);
        Start(PipeLoop);
    }

    static void Start(ThreadStart body)
    {
        Thread t = new Thread(body);
        t.IsBackground = true;
        t.Start();
    }

    void ChannelLoop()
    {
        while (true)
        {
            try
            {
                // Overlapped, so that reading and writing can happen at the same time.
                SafeFileHandle h = Native.CreateFile(ChannelPath, 0xC0000000, 0, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
                if (!h.IsInvalid)
                {
                    using (ChannelStream s = new ChannelStream(h))
                    {
                        Outbox box = new Outbox(s, true);
                        lock (gate) mac = box;
                        Message m;
                        // A read ends early while nobody is listening on the Mac; keep the channel open.
                        while (true)
                        {
                            try { m = Message.Read(s); } catch (IOException) { m = null; }
                            if (m == null) { Thread.Sleep(500); continue; }
                            Outbox to;
                            lock (gate) people.TryGetValue(Native.WTSGetActiveConsoleSessionId(), out to);
                            if (to != null) to.Send(m);
                        }
                    }
                }
            }
            catch (Exception) { }
            lock (gate) { if (mac != null) mac.Close(); mac = null; }
            Thread.Sleep(2000);
        }
    }

    void HelloLoop()
    {
        while (true)
        {
            ToMac(new Message(Message.Hello, new byte[0]));
            Thread.Sleep(4000);
        }
    }

    void ToMac(Message m)
    {
        Outbox box;
        lock (gate) box = mac;
        if (box != null) box.Send(m);
    }

    void PipeLoop()
    {
        PipeSecurity sec = new PipeSecurity();
        sec.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null),
                                             PipeAccessRights.FullControl, AccessControlType.Allow));
        sec.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null),
                                             PipeAccessRights.FullControl, AccessControlType.Deny));
        sec.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.InteractiveSid, null),
                                             PipeAccessRights.ReadWrite, AccessControlType.Allow));
        while (true)
        {
            NamedPipeServerStream pipe = null;
            try
            {
                pipe = new NamedPipeServerStream(Program.PipeName, PipeDirection.InOut, 16,
                    PipeTransmissionMode.Byte, PipeOptions.Asynchronous, 65536, 65536, sec);
                pipe.WaitForConnection();
                NamedPipeServerStream p = pipe;
                Start(delegate { Serve(p); });
            }
            catch (Exception)
            {
                if (pipe != null) pipe.Dispose();
                Thread.Sleep(1000);
            }
        }
    }

    void Serve(NamedPipeServerStream pipe)
    {
        uint session = 0;
        Outbox box = null;
        try
        {
            if (!Native.GetNamedPipeClientSessionId(pipe.SafePipeHandle, out session)) return;
            box = new Outbox(pipe, false);
            lock (gate) people[session] = box;
            Message m;
            while ((m = Message.Read(pipe)) != null)
                if (session == Native.WTSGetActiveConsoleSessionId()) ToMac(m);
        }
        catch (Exception) { }
        finally
        {
            if (box != null)
            {
                box.Close();
                lock (gate)
                {
                    Outbox now;
                    if (people.TryGetValue(session, out now) && now == box) people.Remove(session);
                }
            }
            pipe.Dispose();
        }
    }
}

sealed class Agent : Form
{
    const string OwnFormat = "MoltenVM";
    const int ClipboardUpdate = 0x031D;

    readonly System.Windows.Forms.Timer scaleTimer = new System.Windows.Forms.Timer();
    Outbox outbox;

    public Agent()
    {
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        // A window with a handle but nothing on screen.
        CreateHandle();
        Native.AddClipboardFormatListener(Handle);

        Thread t = new Thread(PipeLoop);
        t.IsBackground = true;
        t.Start();

        scaleTimer.Interval = 2000;
        scaleTimer.Tick += delegate { if (TextScale.SetOnce()) scaleTimer.Stop(); };
        scaleTimer.Start();
    }

    protected override void SetVisibleCore(bool value) { base.SetVisibleCore(false); }

    void PipeLoop()
    {
        while (true)
        {
            try
            {
                using (NamedPipeClientStream pipe = new NamedPipeClientStream(".", Program.PipeName,
                    PipeDirection.InOut, PipeOptions.Asynchronous, TokenImpersonationLevel.Identification))
                {
                    pipe.Connect(5000);
                    Outbox box = new Outbox(pipe, false);
                    outbox = box;
                    Message m;
                    while ((m = Message.Read(pipe)) != null)
                    {
                        Message got = m;
                        BeginInvoke(new MethodInvoker(delegate { FromMac(got); }));
                    }
                    box.Close();
                }
            }
            catch (Exception) { }
            outbox = null;
            Thread.Sleep(2000);
        }
    }

    protected override void WndProc(ref System.Windows.Forms.Message m)
    {
        if (m.Msg == ClipboardUpdate)
        {
            try { ToMac(); } catch (Exception) { }
        }
        base.WndProc(ref m);
    }

    void ToMac()
    {
        Outbox box = outbox;
        if (box == null) return;
        IDataObject data = null;
        // Another program may have the clipboard open for a moment.
        for (int i = 0; data == null && i < 10; i++)
        {
            try { data = Clipboard.GetDataObject(); } catch (ExternalException) { Thread.Sleep(30); }
        }
        if (data == null || data.GetDataPresent(OwnFormat)) return;
        // What password managers set so that their copies are left alone.
        if (data.GetDataPresent("ExcludeClipboardContentFromMonitorProcessing") ||
            data.GetDataPresent("Clipboard Viewer Ignore")) return;

        if (data.GetDataPresent(DataFormats.UnicodeText))
        {
            string s = data.GetData(DataFormats.UnicodeText) as string;
            if (string.IsNullOrEmpty(s)) return;
            byte[] b = Encoding.UTF8.GetBytes(s.Replace("\r\n", "\n"));
            if (b.Length <= Message.MaxLength) box.Send(new Message(Message.Text, b));
        }
        else if (data.GetDataPresent("PNG") || data.GetDataPresent(DataFormats.Bitmap))
        {
            byte[] b = null;
            MemoryStream png = data.GetData("PNG") as MemoryStream;
            if (png != null) b = png.ToArray();
            else
            {
                using (Image img = data.GetData(DataFormats.Bitmap) as Image)
                using (MemoryStream ms = new MemoryStream())
                {
                    if (img == null) return;
                    img.Save(ms, ImageFormat.Png);
                    b = ms.ToArray();
                }
            }
            if (b.Length > 0 && b.Length <= Message.MaxLength) box.Send(new Message(Message.Png, b));
        }
    }

    void FromMac(Message m)
    {
        try
        {
            DataObject d = new DataObject();
            d.SetData(OwnFormat, true);
            if (m.Type == Message.Text)
            {
                string s = Encoding.UTF8.GetString(m.Payload).Replace("\r\n", "\n").Replace("\n", "\r\n");
                if (s.Length == 0) return;
                d.SetText(s, TextDataFormat.UnicodeText);
                Clipboard.SetDataObject(d, true, 10, 50);
            }
            else if (m.Type == Message.Png)
            {
                using (MemoryStream ms = new MemoryStream(m.Payload))
                using (Image img = Image.FromStream(ms))
                using (Bitmap flat = new Bitmap(img.Width, img.Height, PixelFormat.Format24bppRgb))
                {
                    // Programs that only know plain bitmaps show see-through areas as black.
                    using (Graphics g = Graphics.FromImage(flat))
                    {
                        g.Clear(Color.White);
                        g.DrawImage(img, 0, 0, img.Width, img.Height);
                    }
                    d.SetData("PNG", false, new MemoryStream(m.Payload));
                    d.SetData(DataFormats.Bitmap, true, flat);
                    Clipboard.SetDataObject(d, true, 10, 50);
                }
            }
        }
        catch (Exception) { }
    }
}

// Windows picks 100% on this kind of display, which is tiny on a Retina Mac. Choose 175% once per
// person, the first time the screen is sharp enough for it; after that the choice is theirs.
static class TextScale
{
    const string Key = @"Software\MoltenVM";
    static readonly int[] Steps = { 100, 125, 150, 175, 200, 225, 250, 300, 350, 400, 450, 500 };

    public static bool SetOnce()
    {
        using (RegistryKey k = Registry.CurrentUser.CreateSubKey(Key))
        {
            if (k == null || k.GetValue("ScaleSet") != null) return true;
            if (Screen.PrimaryScreen.Bounds.Width < 2200) return false;
            if (!Set(175)) return false;
            k.SetValue("ScaleSet", 175);
            return true;
        }
    }

    static bool Set(int percent)
    {
        uint paths, modes;
        if (Native.GetDisplayConfigBufferSizes(2, out paths, out modes) != 0 || paths == 0) return false;
        byte[] path = new byte[paths * 72], mode = new byte[modes * 64];
        if (Native.QueryDisplayConfig(2, ref paths, path, ref modes, mode, IntPtr.Zero) != 0 || paths == 0) return false;

        // The same calls Settings uses. Scales are steps relative to the one Windows recommends.
        byte[] get = new byte[32];
        Header(get, -3, path);
        if (Native.DisplayConfigGetDeviceInfo(get) != 0) return false;
        int min = BitConverter.ToInt32(get, 20), current = BitConverter.ToInt32(get, 24), max = BitConverter.ToInt32(get, 28);
        int want = Array.IndexOf(Steps, percent) + min;
        want = Math.Max(min, Math.Min(max, want));
        if (want == current) return true;
        byte[] set = new byte[24];
        Header(set, -4, path);
        BitConverter.GetBytes(want).CopyTo(set, 20);
        return Native.DisplayConfigSetDeviceInfo(set) == 0;
    }

    // DISPLAYCONFIG_DEVICE_INFO_HEADER for the first display: type, size, adapter, source.
    static void Header(byte[] b, int type, byte[] path)
    {
        BitConverter.GetBytes(type).CopyTo(b, 0);
        BitConverter.GetBytes(b.Length).CopyTo(b, 4);
        Buffer.BlockCopy(path, 0, b, 8, 12);
    }
}

static class Native
{
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr security,
                                                   uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool ReadFile(SafeFileHandle file, IntPtr buffer, int count, IntPtr read, IntPtr overlapped);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool WriteFile(SafeFileHandle file, IntPtr buffer, int count, IntPtr written, IntPtr overlapped);
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetOverlappedResult(SafeFileHandle file, IntPtr overlapped, out int count, bool wait);
    [DllImport("kernel32.dll")]
    public static extern uint WTSGetActiveConsoleSessionId();
    [DllImport("kernel32.dll", SetLastError = true)]
    public static extern bool GetNamedPipeClientSessionId(SafePipeHandle pipe, out uint session);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool AddClipboardFormatListener(IntPtr window);
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")]
    public static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")]
    public static extern int QueryDisplayConfig(uint flags, ref uint paths, [Out] byte[] path, ref uint modes,
                                                [Out] byte[] mode, IntPtr topology);
    [DllImport("user32.dll")]
    public static extern int DisplayConfigGetDeviceInfo([In, Out] byte[] info);
    [DllImport("user32.dll")]
    public static extern int DisplayConfigSetDeviceInfo([In] byte[] info);
}
