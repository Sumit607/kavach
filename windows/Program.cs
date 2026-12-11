using System;
using System.Threading;
using System.Windows.Forms;

namespace Kavach
{
    static class Program
    {
        [STAThread]
        static void Main()
        {
            // Only one Kavach window at a time.
            bool created;
            using (new Mutex(true, "Global\\KavachVPN-UI", out created))
            {
                if (!created) return;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new MainForm());
            }
        }
    }
}
