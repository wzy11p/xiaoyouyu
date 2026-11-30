using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Xiaoyouyu.Windows
{
    internal sealed class MainForm : Form
    {
        private static readonly Color Background = Color.FromArgb(24, 25, 28);
        private static readonly Color PanelColor = Color.FromArgb(40, 42, 47);
        private static readonly Color TextColor = Color.FromArgb(238, 239, 242);
        private static readonly Color Muted = Color.FromArgb(172, 174, 184);

        private readonly ComboBox targets = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Dock = DockStyle.Fill };
        private readonly Button refresh = ActionButton("读取窗口");
        private readonly Button start = ActionButton("开始记录");
        private readonly Button pause = ActionButton("暂停");
        private readonly Button end = ActionButton("结束记录");
        private readonly Button review = ActionButton("回看本次记录");
        private readonly Button folder = ActionButton("打开记录文件夹");
        private readonly CheckBox evidence = new CheckBox { Text = "同时保存少量窗口截图", AutoSize = true };
        private readonly Label status = Label("待机", Muted);
        private readonly Timer scopeTimer = new Timer { Interval = 125 };
        private readonly string outputRoot = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "小游鱼", "试剪记录");
        private RecordingSession session;
        private WindowTarget selected;
        private bool manualPause;
        private bool? previouslyForeground;
        private bool finishing;
        private bool canClose;
        private string lastReview;

        internal bool StartAvailable => start.Enabled;

        internal MainForm()
        {
            Text = "小游鱼 · 操作记录器";
            StartPosition = FormStartPosition.CenterScreen;
            MinimumSize = new Size(580, 335);
            ClientSize = new Size(630, 358);
            BackColor = Background;
            ForeColor = TextColor;
            Font = new Font("Microsoft YaHei UI", 10F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);

            var layout = new TableLayoutPanel
            {
                ColumnCount = 1, RowCount = 5, Dock = DockStyle.Fill, Padding = new Padding(22),
            };
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 71));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 80));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            layout.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(layout);

            var title = Label("小游鱼", TextColor);
            title.Font = new Font(Font.FontFamily, 22F, FontStyle.Bold);
            layout.Controls.Add(Stack(title, Label("操作记录器", Muted)));
            var targetRow = new TableLayoutPanel { Dock = DockStyle.Top, ColumnCount = 2, Height = 42 };
            targetRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            targetRow.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            targets.Margin = new Padding(0, 7, 12, 0);
            targetRow.Controls.Add(targets, 0, 0);
            targetRow.Controls.Add(refresh, 1, 0);
            layout.Controls.Add(Stack(Label("剪映工程窗口", TextColor), targetRow));
            layout.Controls.Add(Stack(evidence, Label("只记录所选窗口里的点击、拖动和撤销类快捷键。切出窗口会暂停。", Muted)));
            layout.Controls.Add(status);
            layout.Controls.Add(Buttons(start, pause, end, review, folder));

            targets.SelectedIndexChanged += (_, __) => UpdateControls();
            refresh.Click += (_, __) => LoadTargets();
            start.Click += (_, __) => Begin();
            pause.Click += (_, __) => TogglePause();
            end.Click += async (_, __) => await Finish();
            review.Click += (_, __) => OpenPath(lastReview);
            folder.Click += (_, __) => OpenFolder();
            scopeTimer.Tick += async (_, __) => await UpdateScope();
            Shown += (_, __) => LoadTargets();
            UpdateControls();
        }

        private void LoadTargets()
        {
            targets.BeginUpdate();
            try
            {
                targets.Items.Clear();
                foreach (var target in WindowsCapture.EnumerateTargets()) targets.Items.Add(target);
                if (targets.Items.Count > 0) targets.SelectedIndex = 0;
                status.Text = targets.Items.Count == 0
                    ? "打开剪映工程，再点「读取窗口」。"
                    : "选好窗口，点「开始记录」后切回剪映。";
            }
            finally
            {
                targets.EndUpdate();
            }
            UpdateControls();
        }

        private void Begin()
        {
            selected = targets.SelectedItem as WindowTarget;
            if (selected == null || !WindowsCapture.IsAvailable(selected))
            {
                LoadTargets();
                status.Text = "窗口已经变化，请重新选择。";
                return;
            }
            try
            {
                session = new RecordingSession(selected, outputRoot, evidence.Checked);
                manualPause = false;
                previouslyForeground = null;
                session.SetPaused(false);
                status.Text = "等待切回选定的剪映窗口。";
                scopeTimer.Start();
                UpdateControls();
            }
            catch (Exception error) when (error is IOException || error is UnauthorizedAccessException ||
                                          error is Win32Exception || error is ArgumentException)
            {
                status.Text = "无法开始记录。 " + error.Message;
            }
        }

        private void TogglePause()
        {
            if (session == null) return;
            manualPause = !manualPause;
            session.SetPaused(manualPause);
            previouslyForeground = null;
            session.RecordState(manualPause ? "手动暂停" : "手动继续", "通过操作记录器控制。");
            status.Text = manualPause ? "已手动暂停。" : "等待切回选定的剪映窗口。";
            UpdateControls();
        }

        private async Task UpdateScope()
        {
            if (session == null || finishing) return;
            if (session.Failed)
            {
                await Finish();
                return;
            }
            if (manualPause) return;
            bool foreground = WindowsCapture.IsForeground(selected);
            if (foreground != previouslyForeground)
            {
                previouslyForeground = foreground;
                session.RecordState(foreground ? "选定窗口到前台" : "自动暂停",
                    foreground ? "开始接受所选窗口的操作。" : "所选窗口未确认在前台。");
            }
            if (!foreground)
            {
                session.ResetGesture();
                status.Text = WindowsCapture.IsAvailable(selected)
                    ? "已自动暂停，切回剪映后继续。"
                    : "所选窗口已变化。请结束记录后重新选择。";
                return;
            }
            status.Text = "正在记录所选剪映窗口。";
        }

        private async Task Finish()
        {
            if (session == null || finishing) return;
            finishing = true;
            scopeTimer.Stop();
            status.Text = "正在保存本次记录。";
            UpdateControls();
            try
            {
                await session.StopAsync();
                lastReview = session.ReviewPath;
                status.Text = "记录已保存。";
            }
            catch (Exception error)
            {
                status.Text = "回看保存失败，可以在记录文件夹检查已写入的记录。 " + error.Message;
            }
            finally
            {
                session = null;
                finishing = false;
                previouslyForeground = null;
                UpdateControls();
            }
        }

        private void UpdateControls()
        {
            bool active = session != null;
            refresh.Enabled = targets.Enabled = evidence.Enabled = !active;
            start.Enabled = !active && targets.SelectedItem != null;
            pause.Enabled = end.Enabled = active && !finishing;
            pause.Text = manualPause ? "继续" : "暂停";
            review.Enabled = !active && lastReview != null && File.Exists(lastReview);
            folder.Enabled = !finishing;
        }

        protected override async void OnFormClosing(FormClosingEventArgs e)
        {
            base.OnFormClosing(e);
            if (e.Cancel || canClose || (session == null && !finishing)) return;
            e.Cancel = true;
            if (finishing) return;
            await Finish();
            canClose = true;
            Close();
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) scopeTimer.Dispose();
            base.Dispose(disposing);
        }

        private void OpenFolder()
        {
            try
            {
                Directory.CreateDirectory(outputRoot);
                OpenPath(outputRoot);
            }
            catch (IOException error)
            {
                status.Text = "无法打开记录文件夹。 " + error.Message;
            }
            catch (UnauthorizedAccessException error)
            {
                status.Text = "无法打开记录文件夹。 " + error.Message;
            }
        }

        private void OpenPath(string path)
        {
            if (path == null) return;
            try { Process.Start(new ProcessStartInfo(path) { UseShellExecute = true }); }
            catch (Win32Exception error) { status.Text = "无法打开记录。 " + error.Message; }
        }

        private static Label Label(string text, Color color) =>
            new Label { Text = text, ForeColor = color, AutoSize = true, Margin = new Padding(0, 0, 0, 8) };

        private static Button ActionButton(string text)
        {
            var button = new Button
            {
                Text = text, AutoSize = true, FlatStyle = FlatStyle.Flat, BackColor = PanelColor,
                ForeColor = TextColor, Height = 34, Margin = new Padding(0, 0, 8, 0),
                Padding = new Padding(7, 0, 7, 0),
            };
            button.FlatAppearance.BorderColor = Color.FromArgb(71, 75, 84);
            return button;
        }

        private static Control Stack(params Control[] children)
        {
            var flow = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false,
            };
            foreach (var child in children) flow.Controls.Add(child);
            flow.Resize += (_, __) =>
            {
                foreach (var child in children)
                    if (child is TableLayoutPanel) child.Width = Math.Max(0, flow.ClientSize.Width - 12);
            };
            return flow;
        }

        private static Control Buttons(params Button[] buttons)
        {
            var flow = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoSize = true, WrapContents = true };
            foreach (var button in buttons) flow.Controls.Add(button);
            return flow;
        }
    }
}
