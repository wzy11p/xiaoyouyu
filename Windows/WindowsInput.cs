using System;
using System.ComponentModel;
using System.Drawing;
using System.Runtime.InteropServices;

namespace Xiaoyouyu.Windows
{
    internal sealed class WindowsInput : IDisposable
    {
        private const int MouseHook = 14;
        private const int KeyboardHook = 13;
        private const int LeftDown = 0x0201;
        private const int LeftUp = 0x0202;
        private const int KeyDown = 0x0100;
        private const int KeyUp = 0x0101;

        private readonly WindowTarget target;
        private readonly Action<ObservedAction> observe;
        private readonly HookProcedure mouseCallback;
        private readonly HookProcedure keyboardCallback;
        private readonly MouseGesture gesture = new MouseGesture();
        private IntPtr mouseHandle;
        private IntPtr keyboardHandle;
        private bool zDown;
        private bool yDown;

        internal bool Paused { get; private set; } = true;

        internal WindowsInput(WindowTarget target, Action<ObservedAction> observe)
        {
            this.target = target;
            this.observe = observe;
            mouseCallback = OnMouse;
            keyboardCallback = OnKeyboard;
            var module = GetModuleHandle(null);
            mouseHandle = SetWindowsHookEx(MouseHook, mouseCallback, module, 0);
            if (mouseHandle == IntPtr.Zero) throw new Win32Exception();

            keyboardHandle = SetWindowsHookEx(KeyboardHook, keyboardCallback, module, 0);
            if (keyboardHandle == IntPtr.Zero)
            {
                var error = new Win32Exception();
                Dispose();
                throw error;
            }
        }

        internal void SetPaused(bool paused)
        {
            if (Paused == paused) return;
            Paused = paused;
            ResetGesture();
        }

        internal void ResetGesture()
        {
            gesture.Reset();
            zDown = false;
            yDown = false;
        }

        private IntPtr OnMouse(int code, IntPtr message, IntPtr data)
        {
            var kind = message.ToInt64();
            if (code < 0 || Paused || (kind != LeftDown && kind != LeftUp))
                return CallNextHookEx(mouseHandle, code, message, data);
            var point = new Point(Marshal.ReadInt32(data), Marshal.ReadInt32(data, sizeof(int)));
            if (!WindowsCapture.IsPointInTarget(target, point))
            {
                gesture.Reset();
            }
            else if (kind == LeftDown)
            {
                gesture.Begin(point);
            }
            else
            {
                var action = gesture.Finish(point);
                if (action != null) observe(action);
            }
            return CallNextHookEx(mouseHandle, code, message, data);
        }

        private IntPtr OnKeyboard(int code, IntPtr message, IntPtr data)
        {
            var kind = message.ToInt64();
            if (code < 0 || Paused || (kind != KeyDown && kind != KeyUp) || !WindowsCapture.IsForeground(target))
                return CallNextHookEx(keyboardHandle, code, message, data);

            // Discard every key outside the supported editing shortcuts.
            var key = Marshal.ReadInt32(data);
            if (key != EditShortcut.Z && key != EditShortcut.Y)
                return CallNextHookEx(keyboardHandle, code, message, data);
            var wasDown = key == EditShortcut.Z ? zDown : yDown;
            if (key == EditShortcut.Z) zDown = kind == KeyDown;
            else yDown = kind == KeyDown;

            if (kind == KeyDown && !wasDown)
            {
                // The low-level callback precedes updates for the current key. Modifier
                // state reflects keys pressed earlier in the chord.
                var description = EditShortcut.Describe(key, IsPressed(0x11), IsPressed(0x10), IsPressed(0x12));
                if (description != null) observe(new ObservedAction(description));
            }
            return CallNextHookEx(keyboardHandle, code, message, data);
        }

        private static bool IsPressed(int key) => (GetAsyncKeyState(key) & 0x8000) != 0;

        public void Dispose()
        {
            SetPaused(true);
            if (mouseHandle != IntPtr.Zero) UnhookWindowsHookEx(mouseHandle);
            if (keyboardHandle != IntPtr.Zero) UnhookWindowsHookEx(keyboardHandle);
            mouseHandle = IntPtr.Zero;
            keyboardHandle = IntPtr.Zero;
        }

        private delegate IntPtr HookProcedure(int code, IntPtr message, IntPtr data);

        [DllImport("user32.dll", EntryPoint = "SetWindowsHookExW", SetLastError = true)]
        private static extern IntPtr SetWindowsHookEx(int id, HookProcedure callback, IntPtr module, uint threadId);

        [DllImport("user32.dll")]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool UnhookWindowsHookEx(IntPtr hook);

        [DllImport("user32.dll")]
        private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);

        [DllImport("user32.dll")]
        private static extern short GetAsyncKeyState(int key);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        private static extern IntPtr GetModuleHandle(string moduleName);
    }
}
