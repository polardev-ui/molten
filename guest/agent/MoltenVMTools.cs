// MoltenVM Tools: runs inside Windows.
//
//   MoltenVMTools.exe service   Windows service. Owns the channel to the Mac, which only Windows
//                               itself may open, and passes messages to the signed-in person.
//   MoltenVMTools.exe           One per signed-in person. Shares the clipboard with the Mac, lends
//                               the Mac's pointer the shape of the one in Windows, and sets a
//                               comfortable text size the first time. It runs as two processes:
//                               the second does the work ("agent"), the first starts it again if
//                               it ever ends by accident, and gives Windows its pointer back.
//
// Messages, on the channel and on the pipe: magic, type, length (little-endian uint32), payload.
using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Diagnostics;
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
[assembly: System.Reflection.AssemblyVersion("0.4.1.0")]

static class Program
{
    public const string PipeName = "moltenvm-tools";
    // Tells the Mac app whether newer tools are on its disc. Raise it when the tools change.
    public const uint Version = 5;

    [STAThread]
    static void Main(string[] args)
    {
        if (args.Length > 0 && args[0] == "service")
        {
            ServiceBase.Run(new ToolsService());
            return;
        }
        if (args.Length > 0 && args[0] == "giveback")
        {
            PointerWatcher.GiveBackOwn();
            return;
        }
        if (args.Length > 0 && args[0] == "agent")
        {
            Native.SetProcessDPIAware();
            Application.Run(new Agent());
            return;
        }
        bool first;
        using (new Mutex(true, "Local\\MoltenVMTools", out first))
        {
            if (!first) return;
            for (int tries = 0; tries < 5; tries++)
            {
                int since = Environment.TickCount, code;
                ProcessStartInfo start = new ProcessStartInfo(Application.ExecutablePath, "agent");
                start.UseShellExecute = false;
                using (Process p = Process.Start(start))
                {
                    p.WaitForExit();
                    code = p.ExitCode;
                }
                PointerWatcher.GiveBackOwn();
                if (code == 0) return;          // the person is signing out
                if (unchecked(Environment.TickCount - since) > 60000) tries = 0;
                Thread.Sleep(1000);
            }
        }
    }
}

sealed class Message
{
    public const uint Magic = 0x434d564d;
    // Hello carries Program.Version. PointerWanted is the Mac saying "I draw the pointer"; it
    // repeats that, so that Windows gets its own pointer back when the Mac falls silent. Its payload
    // is 1 if the Mac still has the picture, 0 if it needs it again. Note is a line for the Mac's log.
    public const uint Hello = 0, Text = 1, Png = 2, Pointer = 3, PointerWanted = 4, Note = 5;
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
            // Only the newest clipboard matters, and only the newest pointer.
            int kind = Kind(m);
            for (int i = m.Type == Message.Note ? 0 : queue.Count; i > 0; i--)
            {
                Message old = queue.Dequeue();
                if (Kind(old) != kind) queue.Enqueue(old);
            }
            queue.Enqueue(m);
            Monitor.Pulse(queue);
        }
    }

    // A repeated pointer without its picture must not replace one that has it.
    static int Kind(Message m)
    {
        if (m.Type == Message.Text || m.Type == Message.Png) return 100;
        if (m.Type == Message.Pointer && m.Payload.Length <= PointerWatcher.HeaderSize) return 101;
        return (int)m.Type;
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
                        bool alone;
                        lock (gate) { mac = box; alone = people.Count == 0; }
                        // Windows just started: the Mac may still show the pointer from before.
                        if (alone) box.Send(new Message(Message.Pointer, new byte[PointerWatcher.HeaderSize]));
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
            ToMac(new Message(Message.Hello, BitConverter.GetBytes(Program.Version)));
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
                bool gone = false;
                lock (gate)
                {
                    Outbox now;
                    if (people.TryGetValue(session, out now) && now == box) gone = people.Remove(session);
                }
                // Signed out: Windows draws its own pointer again.
                if (gone && session == Native.WTSGetActiveConsoleSessionId())
                    ToMac(new Message(Message.Pointer, new byte[PointerWatcher.HeaderSize]));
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
    readonly PointerWatcher pointer;
    volatile Outbox outbox;

    public Agent()
    {
        ShowInTaskbar = false;
        FormBorderStyle = FormBorderStyle.None;
        // A window with a handle but nothing on screen.
        CreateHandle();
        Native.AddClipboardFormatListener(Handle);

        pointer = new PointerWatcher(delegate(Message m)
        {
            Outbox box = outbox;
            if (box != null) box.Send(m);
            return box != null;
        });

        SystemEvents.SessionEnding += delegate { pointer.MacIsGone(); };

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
                        if (got.Type == Message.PointerWanted) { pointer.MacWantsIt(got.Payload); continue; }
                        BeginInvoke(new MethodInvoker(delegate { FromMac(got); }));
                    }
                    box.Close();
                }
            }
            catch (Exception) { }
            outbox = null;
            pointer.MacIsGone();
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

// The 3D display driver has no pointer of its own, so Windows draws the pointer into the picture,
// where it trails the hand by several frames. Instead, the Mac's pointer, which has no delay, takes
// its shape, and Windows shows none.
//
// Hiding the pointer is not enough: while Windows is busy it may draw it once more and leave it
// standing there. So Windows' own pointers are also emptied, after their pictures were read. Then
// there is nothing left to see wherever Windows draws one. This lasts until sign-out at most, and
// GiveBackOwn() undoes it.
//
// Payload: flags, hot spot x and y, width, height (little-endian uint32), then width * height BGRA
// pixels, see-through parts not premultiplied. Without pixels the last picture still holds.
sealed class PointerWatcher
{
    public const int HeaderSize = 20;
    const uint MacDraws = 1, Visible = 2;
    const int MaxSize = 256;
    // The Mac repeats its wish every 4 seconds, and gives up on us after 30 of silence.
    const int WantedFor = 25000, RepeatEvery = 3000, CheckEvery = 1000;
    const int Arrow = 32512;
    // Arrow, text, wait, cross, up, the five for sizes and moving, no, hand, starting, help, pin, person.
    static readonly int[] Own = { Arrow, 32513, 32514, 32515, 32516, 32642, 32643, 32644, 32645, 32646,
                                  32648, 32649, 32650, 32651, 32671, 32672 };
    // Emptied pointers look alike, so the hot spot, which plays no part otherwise, tells which one
    // it was: at twice its place in the list above, near the bottom, where no real one has it.
    const int EmptySize = 32, EmptyHotY = 29;

    public delegate bool Sender(Message m);

    sealed class Shape
    {
        public byte[][] Frames;                // a payload for each picture of the animation
        public int FrameTime;
        public int EmptiedOne;                 // the place in the list above, or -1 if it isn't empty
    }

    readonly Sender send;
    readonly Native.WinEvent changed;      // kept here, or it would be collected while Windows uses it
    int wantedAt;
    volatile bool wanted, again;

    // The rest belongs to the watcher's thread.
    bool canHide, hidden, sentVisible;
    bool canEmpty = true;
    bool hidingShows;                      // our own hiding makes Windows call the pointer hidden
    readonly Shape[] own = new Shape[Own.Length];        // read before they were emptied
    readonly Dictionary<IntPtr, Shape> byHandle = new Dictionary<IntPtr, Shape>();
    IntPtr handle;                         // the one being shown
    Shape shape;
    int shapeSince, sentFrame, sentAt, checkedAt, lookedAt, errors, unread, shownAgain, emptyTries, notes;

    public PointerWatcher(Sender send)
    {
        this.send = send;
        changed = delegate(IntPtr hook, uint what, IntPtr window, int part, int child, uint thread, uint time)
        {
            if (part == -9) Look();        // OBJID_CURSOR
        };
        Thread t = new Thread(Run);
        t.IsBackground = true;
        t.Priority = ThreadPriority.AboveNormal;
        t.SetApartmentState(ApartmentState.STA);
        t.Start();
    }

    public void MacWantsIt(byte[] hasPicture)
    {
        if (hasPicture.Length < 4 || hasPicture[0] == 0) again = true;
        wantedAt = Environment.TickCount;
        wanted = true;
    }
    public void MacIsGone() { wanted = false; }

    // Windows reads its pointers again, in the size and style the person chose. Any process may ask.
    public static void GiveBackOwn()
    {
        try { Native.SystemParametersInfo(0x57, 0, IntPtr.Zero, 0); } catch (Exception) { }
    }

    void Run()
    {
        try
        {
            // Otherwise Windows may report sizes and pictures for a 100% screen.
            try { Native.SetThreadDpiAwarenessContext(new IntPtr(-4)); } catch (EntryPointNotFoundException) { }
            // Undo what a copy of this program that was ended by force may have left behind.
            canHide = Native.MagInitialize() && Native.MagShowSystemCursor(true);
            GiveBackOwn();
            // Windows announces a new shape (name change) and showing or hiding the pointer.
            Native.SetWinEventHook(0x800C, 0x800C, IntPtr.Zero, changed, 0, 0, 0);
            Native.SetWinEventHook(0x8002, 0x8003, IntPtr.Zero, changed, 0, 0, 0);
            System.Windows.Forms.Timer timer = new System.Windows.Forms.Timer();
            timer.Interval = 50;
            lookedAt = Environment.TickCount;
            timer.Tick += delegate
            {
                int late = Passed(lookedAt);
                lookedAt = Environment.TickCount;
                if (late > 400 && late < 60000) Note("Windows paused for " + late + " ms");
                Look();
            };
            timer.Start();
            Application.Run();
        }
        catch (Exception) { }
    }

    static int Passed(int since) { return unchecked(Environment.TickCount - since); }

    // For finding out, from the Mac's log, what happened in Windows. Nothing personal goes in here.
    void Note(string what)
    {
        if (notes++ < 300) send(new Message(Message.Note, Encoding.UTF8.GetBytes(what)));
    }

    void Look()
    {
        try
        {
            if (!wanted || Passed(wantedAt) > WantedFor) { Release(); return; }

            Native.CursorInfo info = new Native.CursorInfo();
            info.Size = Marshal.SizeOf(typeof(Native.CursorInfo));
            IntPtr now = IntPtr.Zero;
            // Fails while the lock screen or an administrator prompt is up. Nobody may look at the
            // pointer there, so the Mac shows a plain arrow rather than risk showing none.
            if (!Native.GetCursorInfo(ref info)) now = Native.LoadCursor(IntPtr.Zero, new IntPtr(Arrow));
            else if ((info.Flags & 1) != 0 || (hidden && hidingShows)) now = info.Cursor;
            bool visible = now != IntPtr.Zero;

            bool fresh = false;
            if (hidden && Passed(checkedAt) > CheckEvery)
            {
                checkedAt = Environment.TickCount;
                fresh = Check((info.Flags & 1) != 0);
            }
            if (visible && (now != handle || !hidden || fresh))
            {
                fresh = true;
                if (!Take(now) && !hidden) return;      // nothing to show on the Mac yet
            }
            else if (!visible && !hidden) return;

            int frame = visible ? Frame() : sentFrame;
            fresh |= frame != sentFrame;
            if (again && shape != null) fresh = true;
            again = false;
            if (!fresh && visible == sentVisible && Passed(sentAt) < RepeatEvery) return;

            byte[] payload = (byte[])(fresh ? shape.Frames[Math.Min(frame, shape.Frames.Length - 1)]
                                            : new byte[HeaderSize]).Clone();
            BitConverter.GetBytes(MacDraws | (visible ? Visible : 0)).CopyTo(payload, 0);
            if (!send(new Message(Message.Pointer, payload))) { Release(); return; }
            if (!hidden && !Hide(info)) return;
            sentVisible = visible;
            sentFrame = frame;
            sentAt = Environment.TickCount;
            errors = 0;
        }
        // Windows may refuse things for a moment, when it is busy or switches screens.
        catch (Exception e) { if (++errors == 20) { Note("pointer: " + e.GetType().Name); Release(); } }
    }

    // Finds the pictures for a pointer. If it can't be read, the last one stays, and it is tried again.
    bool Take(IntPtr now)
    {
        Shape s;
        if (!byHandle.TryGetValue(now, out s))
        {
            s = Read(now);
            if (s != null && s.EmptiedOne >= 0)
            {
                s = own[s.EmptiedOne];
                if (s != null) byHandle[now] = s;
                else
                {
                    // Emptied, but not by us: better a late pointer than none.
                    Note("pointer: found one that was emptied before, given back");
                    canEmpty = false;
                    ForgetOwn();
                    s = Read(now);
                    if (s != null && s.EmptiedOne >= 0) s = null;
                }
            }
        }
        if (s == null)
        {
            if (unread++ < 20) Note("pointer: could not read one, kept the last");
            handle = IntPtr.Zero;
            if (shape == null) shape = own[0];
            return shape != null;
        }
        if (now != handle || s != shape) shapeSince = Environment.TickCount;
        handle = now;
        shape = s;
        return true;
    }

    // Takes Windows' pointer away, once its picture is on the way to the Mac.
    bool Hide(Native.CursorInfo info)
    {
        int emptied = Empty();
        bool hiding = canHide && Native.MagShowSystemCursor(false);
        if (emptied == 0 && !hiding)
        {
            wanted = false;
            send(new Message(Message.Pointer, new byte[HeaderSize]));
            Note("pointer: Windows would not let go of its own");
            return false;
        }
        hidden = true;
        hidingShows = (info.Flags & 1) != 0 && Native.GetCursorInfo(ref info) && (info.Flags & 1) == 0;
        checkedAt = Environment.TickCount;
        Note("pointer: shown by the Mac, " + emptied + " emptied, hiding " + (hiding ? "works" : "failed")
             + (hidingShows ? " and can be seen" : ""));
        return true;
    }

    // Windows can bring its pointer back behind our back. True if the pictures changed.
    bool Check(bool shown)
    {
        if (hidingShows && shown && shownAgain++ < 20) Note("pointer: Windows showed its own again");
        if (canHide) Native.MagShowSystemCursor(false);
        if (!canEmpty) return false;
        if (own[0] == null)
        {
            // It did not work at first; an administrator prompt may have been up.
            if (emptyTries++ < 10 && Empty() > 0) Note("pointer: own pointers emptied later");
            return false;
        }
        Shape arrow = Read(Native.LoadCursor(IntPtr.Zero, new IntPtr(Arrow)));
        if (arrow == null || arrow.EmptiedOne >= 0) return false;
        // The person chose another size or style, or the screen got another scale.
        byHandle.Clear();
        Note("pointer: Windows loaded its pointers again, " + Empty() + " emptied");
        return true;
    }

    // Reads Windows' own pointers and puts empty ones in their place. Their handles stay the same.
    int Empty()
    {
        if (!canEmpty) return 0;
        int done = 0;
        for (int one = 0; one < Own.Length; one++)
        {
            IntPtr h = Native.LoadCursor(IntPtr.Zero, new IntPtr(Own[one]));
            if (h == IntPtr.Zero) continue;
            Shape s = Read(h);
            if (s == null) continue;
            if (s.EmptiedOne >= 0) { done++; continue; }
            byte[] and = new byte[EmptySize * EmptySize / 8], xor = new byte[and.Length];
            for (int i = 0; i < and.Length; i++) and[i] = 255;
            IntPtr empty = Native.CreateCursor(IntPtr.Zero, 2 * one, EmptyHotY, EmptySize, EmptySize, and, xor);
            if (empty == IntPtr.Zero) continue;
            if (!Native.SetSystemCursor(empty, (uint)Own[one])) { Native.DestroyCursor(empty); continue; }
            own[one] = byHandle[h] = s;        // and Windows owns the empty one now
            done++;
        }
        return done;
    }

    void ForgetOwn()
    {
        Array.Clear(own, 0, own.Length);
        byHandle.Clear();
        GiveBackOwn();
    }

    void Release()
    {
        if (!hidden) return;
        hidden = false;
        handle = IntPtr.Zero;
        shape = null;
        if (canHide) Native.MagShowSystemCursor(true);
        ForgetOwn();
        send(new Message(Message.Pointer, new byte[HeaderSize]));
        Note("pointer: given back to Windows");
    }

    // Reads every picture of the pointer; the waiting ring has a dozen or more.
    static Shape Read(IntPtr cursor)
    {
        if (cursor == IntPtr.Zero) return null;
        int rate = 0, count = 1;
        try { if (Native.GetCursorFrameInfo(cursor, IntPtr.Zero, 0, out rate, out count) == IntPtr.Zero) count = 1; }
        catch (EntryPointNotFoundException) { count = 1; }
        if (count < 1 || count > 64) count = 1;
        int size = NormalSize();
        Shape s = new Shape();
        s.Frames = new byte[count][];
        for (int i = 0; i < count; i++)
        {
            IntPtr one = cursor;
            int r, n;
            if (count > 1) one = Native.GetCursorFrameInfo(cursor, IntPtr.Zero, i, out r, out n);
            s.Frames[i] = one == IntPtr.Zero ? null : Picture(one, size);
            if (s.Frames[i] == null)
            {
                if (i == 0) return null;
                Array.Resize(ref s.Frames, i);
                break;
            }
        }
        s.FrameTime = Math.Max(50, rate * 1000 / 60);
        s.EmptiedOne = EmptiedOne(s.Frames[0]);
        return s;
    }

    // Public so that it can be tested without Windows.
    public static int EmptiedOne(byte[] payload)
    {
        double w = BitConverter.ToInt32(payload, 12), h = BitConverter.ToInt32(payload, 16);
        // Enlarging may have rounded the hot spot down, or to the nearest pixel.
        double x = BitConverter.ToInt32(payload, 4) * EmptySize / w + 0.2, y = BitConverter.ToInt32(payload, 8) * EmptySize / h + 0.2;
        int one = (int)Math.Round(x / 2);
        if (Math.Abs(y - EmptyHotY) > 1 || one >= Own.Length) return -1;
        for (int i = HeaderSize + 3; i < payload.Length; i += 4) if (payload[i] != 0) return -1;
        return one;
    }

    int Frame()
    {
        if (shape.Frames.Length < 2) return 0;
        return (int)((uint)Passed(shapeSince) / (uint)shape.FrameTime % (uint)shape.Frames.Length);
    }

    // How wide Windows shows an ordinary pointer, from the screen's scale and the person's choice.
    static int NormalSize()
    {
        try
        {
            uint x, y;
            IntPtr screen = Native.MonitorFromPoint(0, 1);       // the primary one
            if (Native.GetDpiForMonitor(screen, 0, out x, out y) != 0) return 0;
            object chosen = Registry.GetValue(@"HKEY_CURRENT_USER\Control Panel\Cursors", "CursorBaseSize", null);
            int size = chosen is int ? (int)chosen : 32;
            return Math.Min(MaxSize, Math.Max(32, size) * (int)x / 96);
        }
        catch (Exception) { return 0; }
    }

    static byte[] Picture(IntPtr cursor, int size)
    {
        IntPtr copy = Native.CopyIcon(cursor);
        if (copy == IntPtr.Zero) return null;
        Native.IconInfo info = new Native.IconInfo();
        try
        {
            if (!Native.GetIconInfo(copy, out info)) return null;
            int w, h;
            uint[] mask = Pixels(info.Mask, out w, out h), color = null;
            if (mask == null) return null;
            if (info.Color != IntPtr.Zero)
            {
                color = Pixels(info.Color, out w, out h);
                if (color == null || mask.Length < w * h) return null;
            }
            else h /= 2;                    // the AND mask on top, the XOR mask below it
            if (w < 1 || h < 1 || w > MaxSize || h > MaxSize) return null;

            uint[] pixels = Compose(w, h, mask, color);
            // Windows often hands out the small picture of a pointer it shows larger.
            if (w * 5 < size * 4)
            {
                int bigger = h * size / w;
                if (bigger <= MaxSize)
                {
                    pixels = Resize(pixels, w, h, size, bigger);
                    info.HotX = info.HotX * size / w;
                    info.HotY = info.HotY * size / w;
                    w = size;
                    h = bigger;
                }
            }
            byte[] b = new byte[HeaderSize + w * h * 4];
            BitConverter.GetBytes(info.HotX).CopyTo(b, 4);
            BitConverter.GetBytes(info.HotY).CopyTo(b, 8);
            BitConverter.GetBytes(w).CopyTo(b, 12);
            BitConverter.GetBytes(h).CopyTo(b, 16);
            Buffer.BlockCopy(pixels, 0, b, HeaderSize, w * h * 4);
            return b;
        }
        finally
        {
            if (info.Mask != IntPtr.Zero) Native.DeleteObject(info.Mask);
            if (info.Color != IntPtr.Zero) Native.DeleteObject(info.Color);
            Native.DestroyIcon(copy);
        }
    }

    // Public so that it can be tested without Windows.
    public static uint[] Compose(int w, int h, uint[] mask, uint[] color)
    {
        uint[] p = new uint[w * h];
        bool[] invert = new bool[w * h];
        bool inverts = false, alpha = false;
        if (color != null)
            for (int i = 0; i < p.Length; i++) alpha |= (color[i] >> 24) != 0;
        for (int i = 0; i < p.Length; i++)
        {
            if (alpha) { p[i] = color[i]; continue; }
            bool see = (mask[i] & 0xffffff) != 0;
            uint c = (color != null ? color[i] : mask[w * h + i]) & 0xffffff;
            if (!see) p[i] = 0xff000000 | c;
            else if (c != 0) { invert[i] = true; inverts = true; }
        }
        if (!inverts) return p;
        // Parts that invert what is below them, like the text pointer: the Mac can't do that, so
        // draw them black with a white edge, which shows on anything.
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
            {
                int i = y * w + x;
                if (invert[i]) { p[i] = 0xff000000; continue; }
                if (p[i] != 0) continue;
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                    {
                        int nx = x + dx, ny = y + dy;
                        if (nx >= 0 && ny >= 0 && nx < w && ny < h && invert[ny * w + nx]) p[i] = 0xffffffff;
                    }
            }
        return p;
    }

    // Smooth enlarging. Colours are weighted by how solid they are, so edges don't turn dark.
    public static uint[] Resize(uint[] from, int w, int h, int toW, int toH)
    {
        uint[] p = new uint[toW * toH];
        for (int y = 0; y < toH; y++)
            for (int x = 0; x < toW; x++)
            {
                double sx = (x + 0.5) * w / toW - 0.5, sy = (y + 0.5) * h / toH - 0.5;
                int x0 = (int)Math.Floor(sx), y0 = (int)Math.Floor(sy);
                double a = 0, r = 0, g = 0, b = 0;
                for (int i = 0; i < 4; i++)
                {
                    int px = x0 + (i & 1), py = y0 + (i >> 1);
                    if (px < 0 || py < 0 || px >= w || py >= h) continue;
                    double part = ((i & 1) == 0 ? 1 - (sx - x0) : sx - x0) * ((i >> 1) == 0 ? 1 - (sy - y0) : sy - y0);
                    uint c = from[py * w + px];
                    part *= c >> 24;
                    a += part;
                    r += part * (c >> 16 & 255);
                    g += part * (c >> 8 & 255);
                    b += part * (c & 255);
                }
                if (a < 0.5) continue;
                p[y * toW + x] = (uint)Math.Round(Math.Min(255, a)) << 24 | (uint)Math.Round(r / a) << 16
                                 | (uint)Math.Round(g / a) << 8 | (uint)Math.Round(b / a);
            }
        return p;
    }

    static uint[] Pixels(IntPtr bitmap, out int w, out int h)
    {
        byte[] size = new byte[32];         // BITMAP: type, width, height, ...
        w = h = 0;
        if (Native.GetObject(bitmap, IntPtr.Size == 8 ? 32 : 24, size) == 0) return null;
        w = BitConverter.ToInt32(size, 4);
        h = BitConverter.ToInt32(size, 8);
        if (w < 1 || h < 1 || w > MaxSize || h > 2 * MaxSize) return null;
        byte[] head = new byte[40 + 1024];  // BITMAPINFOHEADER and room for a palette
        BitConverter.GetBytes(40).CopyTo(head, 0);
        BitConverter.GetBytes(w).CopyTo(head, 4);
        BitConverter.GetBytes(-h).CopyTo(head, 8);      // top row first
        BitConverter.GetBytes((short)1).CopyTo(head, 12);
        BitConverter.GetBytes((short)32).CopyTo(head, 14);
        uint[] p = new uint[w * h];
        IntPtr dc = Native.GetDC(IntPtr.Zero);
        try { return Native.GetDIBits(dc, bitmap, 0, (uint)h, p, head, 0) == h ? p : null; }
        finally { Native.ReleaseDC(IntPtr.Zero, dc); }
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
    [StructLayout(LayoutKind.Sequential)]
    public struct CursorInfo { public int Size, Flags; public IntPtr Cursor; public int X, Y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct IconInfo { public int IsIcon, HotX, HotY; public IntPtr Mask, Color; }
    public delegate void WinEvent(IntPtr hook, uint what, IntPtr window, int part, int child, uint thread, uint time);

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool GetCursorInfo(ref CursorInfo info);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr CopyIcon(IntPtr icon);
    [DllImport("user32.dll", EntryPoint = "LoadCursorW")]
    public static extern IntPtr LoadCursor(IntPtr module, IntPtr name);
    [DllImport("user32.dll")]
    public static extern IntPtr GetCursorFrameInfo(IntPtr cursor, IntPtr reserved, int step, out int rate, out int steps);
    [DllImport("user32.dll")]
    public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("user32.dll")]
    public static extern IntPtr CreateCursor(IntPtr module, int hotX, int hotY, int w, int h, byte[] and, byte[] xor);
    [DllImport("user32.dll")]
    public static extern bool DestroyCursor(IntPtr cursor);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SetSystemCursor(IntPtr cursor, uint id);
    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint what, uint number, IntPtr data, uint flags);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool GetIconInfo(IntPtr icon, out IconInfo info);
    [DllImport("user32.dll")]
    public static extern IntPtr SetWinEventHook(uint first, uint last, IntPtr module, WinEvent body,
                                                uint process, uint thread, uint flags);
    [DllImport("user32.dll")]
    public static extern IntPtr GetDC(IntPtr window);
    [DllImport("user32.dll")]
    public static extern int ReleaseDC(IntPtr window, IntPtr dc);
    [DllImport("gdi32.dll")]
    public static extern bool DeleteObject(IntPtr o);
    [DllImport("gdi32.dll", EntryPoint = "GetObjectW")]
    public static extern int GetObject(IntPtr o, int size, [Out] byte[] info);
    [DllImport("gdi32.dll")]
    public static extern int GetDIBits(IntPtr dc, IntPtr bitmap, uint first, uint lines, [Out] uint[] pixels,
                                       [In, Out] byte[] info, uint usage);
    [DllImport("user32.dll")]
    public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr context);
    // A POINT passed by value: two 32-bit numbers in one register.
    [DllImport("user32.dll")]
    public static extern IntPtr MonitorFromPoint(long point, uint flags);
    [DllImport("shcore.dll")]
    public static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);
    [DllImport("magnification.dll")]
    public static extern bool MagInitialize();
    [DllImport("magnification.dll")]
    public static extern bool MagShowSystemCursor(bool show);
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
