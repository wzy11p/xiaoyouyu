using System;
using System.Windows.Forms;

namespace Xiaoyouyu.Windows
{
    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (args.Length == 1 && args[0] == "--self-test")
            {
                try
                {
                    InputChecks.Verify();
                    SessionJournal.Verify();
                    using (var form = new MainForm())
                    {
                        if (form.Text != "小游鱼 · 操作记录器" || form.StartAvailable)
                            throw new InvalidOperationException("启动状态不符合预期。");
                    }
                    return 0;
                }
                catch (Exception error)
                {
                    Console.Error.WriteLine(error);
                    return 1;
                }
            }
            Application.Run(new MainForm());
            return 0;
        }
    }
}
