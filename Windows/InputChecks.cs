using System;
using System.Drawing;

namespace Xiaoyouyu.Windows
{
    internal static class InputChecks
    {
        internal static void Verify()
        {
            var gesture = new MouseGesture();
            gesture.Begin(new Point(12, 18));
            Require(gesture.Finish(new Point(14, 20))?.Action == "点击", "短位移应归为点击");
            gesture.Begin(new Point(12, 18));
            var drag = gesture.Finish(new Point(28, 22));
            Require(drag?.Action == "拖动" && drag.Start == new Point(12, 18) &&
                    drag.End == new Point(28, 22), "拖动应保留两个点");
            gesture.Begin(Point.Empty);
            gesture.Reset();
            Require(gesture.Finish(new Point(50, 50)) == null, "切换窗口应清除未结束的手势");
            Require(EditShortcut.Describe(0x5A, true, false, false) == "撤销快捷键", "Ctrl+Z");
            Require(EditShortcut.Describe(0x5A, true, true, false) == "重做快捷键", "Ctrl+Shift+Z");
            Require(EditShortcut.Describe(0x59, true, false, false) == "重做快捷键", "Ctrl+Y");
            Require(EditShortcut.Describe(0x5A, false, false, false) == null, "普通输入不能进入记录");
            Require(EditShortcut.Describe(0x41, true, false, false) == null, "无关快捷键不能进入记录");
            Require(EditShortcut.Describe(0x5A, true, false, true) == null, "Alt 组合键不能误报");
        }

        private static void Require(bool condition, string message)
        {
            if (!condition) throw new InvalidOperationException(message);
        }
    }
}
