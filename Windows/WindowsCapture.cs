using Microsoft.Win32.SafeHandles;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace Xiaoyouyu.Windows
{
    internal sealed class WindowTarget
    {
        internal readonly IntPtr Handle;
        internal readonly int ProcessId;
        internal readonly string Title;
        internal readonly string ProcessName;
        internal readonly uint ThreadId;
        internal readonly long ProcessCreationTime;

        internal WindowTarget(IntPtr handle, int processId, string title, string processName,
            uint threadId, long processCreationTime)
        {
            Handle = handle;
            ProcessId = processId;
            Title = title;
            ProcessName = processName;
            ThreadId = threadId;
            ProcessCreationTime = processCreationTime;
        }

        public override string ToString() => $"{Title} · {ProcessName} · {Handle.ToInt64():X}";
    }

    internal static class WindowsCapture
    {
        private const uint ProcessQueryLimitedInformation = 0x1000;
        private const uint RootWindow = 2;
        private const uint CloakedAttribute = 14;
        private const uint PrintClientOnly = 1;
        private const uint PrintRenderFullContent = 2;
        private const int MaximumSourceEdge = 8192;
        private const int MaximumSourcePixels = 16 * 1024 * 1024;
        private const int MaximumTitleLength = 4096;

        internal static IReadOnlyList<WindowTarget> EnumerateTargets()
        {
            var targets = new List<WindowTarget>();
            EnumWindows((handle, _) =>
            {
                var target = ReadTarget(handle, fixture: false);
                if (target != null) targets.Add(target);
                return true;
            }, IntPtr.Zero);
            return targets.AsReadOnly();
        }

        // The self-test can bind its own window directly. The picker uses EnumerateTargets.
        internal static WindowTarget CreateFixture(IntPtr handle) => ReadTarget(handle, fixture: true);

        internal static bool IsAvailable(WindowTarget target)
        {
            if (target == null || !MatchesOwner(target) || !IsSelectableWindow(target.Handle)) return false;

            using var process = OpenProcess(ProcessQueryLimitedInformation, false, target.ProcessId);
            return TryGetCreationTime(process, out long creationTime) && creationTime == target.ProcessCreationTime &&
                string.Equals(ReadTitle(target.Handle), target.Title, StringComparison.Ordinal) && MatchesOwner(target);
        }

        internal static bool IsForeground(WindowTarget target)
        {
            return target != null && GetForegroundWindow() == target.Handle && IsAvailable(target) &&
                GetForegroundWindow() == target.Handle;
        }

        internal static bool IsPointInTarget(WindowTarget target, Point point)
        {
            return IsForeground(target) && GetAncestor(WindowFromPoint(point), RootWindow) == target.Handle &&
                GetForegroundWindow() == target.Handle;
        }

        // PrintWindow can wait on the target application. Call this from a capture worker.
        internal static Bitmap TryCapture(WindowTarget target, int maximumWidth = 1280)
        {
            if (maximumWidth <= 0 || !IsForeground(target) || !TryReadClientSize(target.Handle, out Size size))
                return null;

            try
            {
                using var source = new Bitmap(size.Width, size.Height, PixelFormat.Format24bppRgb);
                if (!PrintClient(target, source) || !IsForeground(target) ||
                    !TryReadClientSize(target.Handle, out Size currentSize) || size != currentSize || IsBlack(source))
                    return null;

                int width = Math.Min(size.Width, maximumWidth);
                int height = Math.Max(1, (int)Math.Round((double)size.Height * width / size.Width));
                var image = new Bitmap(source, width, height);
                if (IsForeground(target)) return image;

                image.Dispose();
                return null;
            }
            catch (ExternalException)
            {
                return null;
            }
            catch (ArgumentException)
            {
                return null;
            }
        }

        private static WindowTarget ReadTarget(IntPtr handle, bool fixture)
        {
            if (!IsSelectableWindow(handle)) return null;

            uint threadId = GetWindowThreadProcessId(handle, out int processId);
            if (threadId == 0 || processId <= 0 || (fixture && processId != GetCurrentProcessId())) return null;

            using var process = OpenProcess(ProcessQueryLimitedInformation, false, processId);
            if (!TryGetCreationTime(process, out long creationTime)) return null;

            var path = new StringBuilder(1024);
            int length = path.Capacity;
            if (!QueryFullProcessImageName(process, 0, path, ref length)) return null;

            var processName = Path.GetFileName(path.ToString());
            if (!fixture && !IsEditorExecutable(processName)) return null;

            string title = ReadTitle(handle);
            if (string.IsNullOrWhiteSpace(title) || GetWindowThreadProcessId(handle, out int currentProcessId) != threadId ||
                currentProcessId != processId) return null;

            return new WindowTarget(handle, processId, title, processName, threadId, creationTime);
        }

        private static bool IsEditorExecutable(string processName)
        {
            return string.Equals(processName, "JianyingPro.exe", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(processName, "CapCut.exe", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsSelectableWindow(IntPtr handle)
        {
            return handle != IntPtr.Zero && IsWindowVisible(handle) && !IsIconic(handle) &&
                GetAncestor(handle, RootWindow) == handle &&
                DwmGetWindowAttribute(handle, CloakedAttribute, out int cloaked, sizeof(int)) == 0 && cloaked == 0;
        }

        private static bool MatchesOwner(WindowTarget target)
        {
            return GetWindowThreadProcessId(target.Handle, out int processId) == target.ThreadId &&
                processId == target.ProcessId;
        }

        private static bool TryGetCreationTime(SafeProcessHandle process, out long creationTime)
        {
            creationTime = 0;
            return !process.IsInvalid && GetProcessTimes(process, out creationTime, out _, out _, out _) && creationTime > 0;
        }

        private static string ReadTitle(IntPtr handle)
        {
            int length = GetWindowTextLength(handle);
            if (length <= 0 || length > MaximumTitleLength) return null;

            var title = new StringBuilder(length + 2);
            int copied = GetWindowText(handle, title, title.Capacity);
            return copied > 0 && copied < title.Capacity - 1 ? title.ToString() : null;
        }

        private static bool TryReadClientSize(IntPtr handle, out Size size)
        {
            size = Size.Empty;
            if (!GetClientRect(handle, out NativeRect rect)) return false;

            int width = rect.Right - rect.Left;
            int height = rect.Bottom - rect.Top;
            if (width <= 0 || height <= 0 || width > MaximumSourceEdge || height > MaximumSourceEdge ||
                (long)width * height > MaximumSourcePixels) return false;

            size = new Size(width, height);
            return true;
        }

        private static bool PrintClient(WindowTarget target, Bitmap image)
        {
            using var graphics = Graphics.FromImage(image);
            graphics.Clear(Color.Black);
            IntPtr deviceContext = graphics.GetHdc();
            try
            {
                return IsForeground(target) && PrintWindow(target.Handle, deviceContext, PrintClientOnly | PrintRenderFullContent);
            }
            finally
            {
                graphics.ReleaseHdc(deviceContext);
            }
        }

        private static bool IsBlack(Bitmap bitmap)
        {
            var bounds = new Rectangle(0, 0, bitmap.Width, bitmap.Height);
            var pixels = bitmap.LockBits(bounds, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
            try
            {
                var row = new byte[bitmap.Width * 3];
                for (int y = 0; y < bitmap.Height; y++)
                {
                    Marshal.Copy(IntPtr.Add(pixels.Scan0, y * pixels.Stride), row, 0, row.Length);
                    foreach (byte channel in row)
                    {
                        if (channel != 0) return false;
                    }
                }

                return true;
            }
            finally
            {
                bitmap.UnlockBits(pixels);
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct NativeRect
        {
            internal int Left, Top, Right, Bottom;
        }

        private delegate bool EnumWindowsCallback(IntPtr handle, IntPtr parameter);

        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsCallback callback, IntPtr parameter);
        [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] private static extern IntPtr GetAncestor(IntPtr handle, uint flags);
        [DllImport("user32.dll")] private static extern IntPtr WindowFromPoint(Point point);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr handle);
        [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr handle);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr handle, out int processId);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextLength(IntPtr handle);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr handle, StringBuilder title, int capacity);
        [DllImport("user32.dll")] private static extern bool GetClientRect(IntPtr handle, out NativeRect rect);
        [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr handle, IntPtr deviceContext, uint flags);

        [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr handle, uint attribute, out int value, int size);

        [DllImport("kernel32.dll")] private static extern int GetCurrentProcessId();
        [DllImport("kernel32.dll")] private static extern SafeProcessHandle OpenProcess(uint desiredAccess, bool inheritHandle, int processId);
        [DllImport("kernel32.dll")] private static extern bool GetProcessTimes(SafeProcessHandle process, out long creation, out long exit, out long kernel, out long user);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern bool QueryFullProcessImageName(SafeProcessHandle process, int flags, StringBuilder path, ref int length);
    }
}
