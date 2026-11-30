using System;
using System.Drawing;

namespace Xiaoyouyu.Windows
{
    internal sealed class ObservedAction
    {
        internal DateTimeOffset Timestamp { get; }
        internal string Action { get; }
        internal string Detail { get; }
        internal Point? Start { get; }
        internal Point? End { get; }

        internal ObservedAction(string action, Point? start = null, Point? end = null, string detail = null)
        {
            Timestamp = DateTimeOffset.Now;
            Action = action;
            Detail = detail ?? "观察到窗口操作，剪辑结果待核对。";
            Start = start;
            End = end;
        }
    }

    internal sealed class MouseGesture
    {
        private Point? start;

        internal void Begin(Point point) => start = point;
        internal void Reset() => start = null;

        internal ObservedAction Finish(Point point)
        {
            var beginning = start;
            Reset();
            if (!beginning.HasValue) return null;
            var x = Math.Abs((long)point.X - beginning.Value.X);
            var y = Math.Abs((long)point.Y - beginning.Value.Y);
            var action = Math.Max(x, y) >= 8 ? "拖动" : "点击";
            return new ObservedAction(action, beginning, point);
        }
    }

    internal static class EditShortcut
    {
        internal const int Z = 0x5A;
        internal const int Y = 0x59;

        internal static string Describe(int key, bool control, bool shift, bool alt)
        {
            if (!control || alt) return null;
            if (key == Z) return shift ? "重做快捷键" : "撤销快捷键";
            return key == Y && !shift ? "重做快捷键" : null;
        }
    }
}
