using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Net;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Kavach
{
    public class MainForm : Form
    {
        static readonly Color Bg = Color.FromArgb(11, 16, 32);
        static readonly Color Blue = Color.FromArgb(61, 90, 254);
        static readonly Color Green = Color.FromArgb(46, 204, 113);
        static readonly Color Red = Color.FromArgb(231, 76, 60);
        static readonly Color Muted = Color.FromArgb(176, 184, 208);

        readonly Label status = new Label();
        readonly RoundButton connect = new RoundButton();
        readonly Label server = new Label();
        readonly Label ip = new Label();
        readonly Label note = new Label();
        readonly Button importBtn = new Button();
        readonly Button pasteBtn = new Button();
        readonly LinkLabel version = new LinkLabel();
        readonly Timer timer = new Timer { Interval = 2000 };

        bool busy;
        bool? lastConnected;

        public MainForm()
        {
            Text = "Kavach VPN";
            ClientSize = new Size(400, 600);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            BackColor = Bg;
            Font = new Font("Segoe UI", 10f);
            try
            {
                using (var s = typeof(MainForm).Assembly.GetManifestResourceStream("kavach.ico"))
                    if (s != null) Icon = new Icon(s);
            }
            catch { }

            var shield = new PictureBox
            {
                Size = new Size(64, 64), Location = new Point(168, 24),
                SizeMode = PictureBoxSizeMode.Zoom, BackColor = Bg,
                Image = Icon?.ToBitmap()
            };
            var title = MakeLabel("Kavach VPN", 20f, FontStyle.Bold, Color.White, 96, 40);

            status.Font = new Font("Segoe UI", 12f, FontStyle.Bold);
            Place(status, 150, 28);

            connect.Size = new Size(190, 190);
            connect.Location = new Point((400 - 190) / 2, 190);
            connect.Font = new Font("Segoe UI", 15f, FontStyle.Bold);
            connect.Click += async (s, e) => await OnConnectClick();

            server.ForeColor = Muted; Place(server, 395, 24);
            ip.ForeColor = Green; Place(ip, 420, 24);

            StyleButton(importBtn, "Add server (file)", new Point(30, 465));
            StyleButton(pasteBtn, "Paste config", new Point(210, 465));
            importBtn.Click += (s, e) => ImportFile();
            pasteBtn.Click += (s, e) => PasteConfig();

            note.Text = "Kill switch is always on: if the VPN drops, nothing leaks.\r\nKavach stays connected after you close this window or restart.";
            note.ForeColor = Color.FromArgb(107, 115, 144);
            note.Font = new Font("Segoe UI", 8.5f);
            Place(note, 515, 36);

            version.Text = "Kavach v" + Updater.Current + " · check for updates";
            version.LinkColor = Color.FromArgb(140, 158, 255);
            version.ActiveLinkColor = Color.White;
            version.Font = new Font("Segoe UI", 8.5f);
            version.LinkClicked += async (s, e) => await CheckUpdates(false);
            Place(version, 560, 22);

            Controls.AddRange(new Control[] { shield, title, status, connect, server, ip, importBtn, pasteBtn, note, version });

            timer.Tick += (s, e) => RefreshUi();
            Shown += async (s, e) =>
            {
                RefreshUi();
                timer.Start();
                await EnsureEngine();
                await CheckUpdates(true);
            };
        }

        Label MakeLabel(string text, float size, FontStyle style, Color color, int top, int height)
        {
            var l = new Label { Text = text, Font = new Font("Segoe UI", size, style), ForeColor = color };
            Place(l, top, height);
            return l;
        }

        static void Place(Label l, int top, int height)
        {
            l.AutoSize = false;
            l.TextAlign = ContentAlignment.MiddleCenter;
            l.SetBounds(10, top, 380, height);
            l.BackColor = Color.Transparent;
        }

        void StyleButton(Button b, string text, Point loc)
        {
            b.Text = text;
            b.Location = loc;
            b.Size = new Size(160, 38);
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderColor = Color.FromArgb(70, 80, 120);
            b.ForeColor = Color.White;
            b.BackColor = Color.FromArgb(22, 29, 52);
            b.Cursor = Cursors.Hand;
        }

        void RefreshUi()
        {
            if (busy) return;
            var connected = Engine.IsConnected;
            var host = Engine.ServerAddress();
            server.Text = host != null ? "Server: " + host : "No server yet — add your config below";

            if (connected)
            {
                status.Text = "PROTECTED"; status.ForeColor = Green;
                connect.Text = "DISCONNECT"; connect.BaseColor = Green;
            }
            else
            {
                status.Text = "NOT PROTECTED"; status.ForeColor = Red;
                connect.Text = "CONNECT"; connect.BaseColor = Blue;
                ip.Text = "";
            }
            connect.Enabled = Engine.HasConfig && Engine.EngineInstalled;
            connect.Invalidate();

            if (connected && lastConnected != true) ShowPublicIp();
            lastConnected = connected;
        }

        void SetBusy(string message)
        {
            busy = message != null;
            if (busy)
            {
                status.Text = message; status.ForeColor = Muted;
                connect.Enabled = false; connect.Invalidate();
            }
            importBtn.Enabled = pasteBtn.Enabled = !busy;
            if (!busy) RefreshUi();
        }

        async Task OnConnectClick()
        {
            var wasConnected = Engine.IsConnected;
            SetBusy(wasConnected ? "Disconnecting…" : "Connecting…");
            try
            {
                await Task.Run(() => { if (wasConnected) Engine.Disconnect(); else Engine.Connect(); });
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, ex.Message, "Kavach VPN", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            SetBusy(null);
        }

        void ShowPublicIp()
        {
            ip.Text = "Checking your visible IP…";
            Task.Run(() =>
            {
                try
                {
                    ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                    using (var wc = new WebClient()) return wc.DownloadString("https://api.ipify.org").Trim();
                }
                catch { return null; }
            }).ContinueWith(t =>
            {
                if (IsDisposed) return;
                BeginInvoke(new Action(() =>
                    ip.Text = t.Result != null && Engine.IsConnected ? "Websites now see: " + t.Result : ""));
            });
        }

        async Task EnsureEngine()
        {
            if (Engine.EngineInstalled) return;
            var answer = MessageBox.Show(this,
                "Kavach uses the free, open-source WireGuard engine to encrypt your connection.\r\n\r\n" +
                "Download and install it now from wireguard.com? (one time, about a minute)",
                "Kavach VPN — one-time setup", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
            if (answer != DialogResult.Yes) return;

            SetBusy("Installing engine…");
            try
            {
                await Task.Run(() => Engine.InstallEngine(msg => BeginInvoke(new Action(() => status.Text = msg))));
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Couldn't install the engine: " + ex.Message, "Kavach VPN",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            SetBusy(null);
        }

        async Task CheckUpdates(bool silent)
        {
            Version newer;
            try { newer = await Task.Run(() => Updater.CheckForNewer()); }
            catch
            {
                if (!silent) MessageBox.Show(this, "Couldn't check for updates. Try again later.", "Kavach VPN");
                return;
            }
            if (newer == null)
            {
                if (!silent) MessageBox.Show(this, "You have the latest version (v" + Updater.Current + ").", "Kavach VPN");
                return;
            }
            var answer = MessageBox.Show(this,
                "Kavach v" + newer + " is available (you have v" + Updater.Current + ").\r\n\r\nUpdate now? Your VPN stays connected.",
                "Update available", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
            if (answer != DialogResult.Yes) return;

            SetBusy("Downloading update…");
            try
            {
                await Task.Run(() => Updater.DownloadAndRestart());
                timer.Stop();
                Application.Exit();
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "Update failed: " + ex.Message, "Kavach VPN");
                SetBusy(null);
            }
        }

        void ImportFile()
        {
            using (var dlg = new OpenFileDialog
            {
                Title = "Choose your Kavach config (laptop.conf)",
                Filter = "VPN config (*.conf)|*.conf|All files (*.*)|*.*"
            })
            {
                if (dlg.ShowDialog(this) == DialogResult.OK)
                    SaveConfig(File.ReadAllText(dlg.FileName));
            }
        }

        void PasteConfig()
        {
            using (var f = new Form
            {
                Text = "Paste your Kavach config",
                ClientSize = new Size(460, 380),
                FormBorderStyle = FormBorderStyle.FixedDialog,
                StartPosition = FormStartPosition.CenterParent,
                MinimizeBox = false, MaximizeBox = false
            })
            {
                var box = new TextBox
                {
                    Multiline = true, ScrollBars = ScrollBars.Vertical, AcceptsReturn = true,
                    Font = new Font("Consolas", 9.5f), Location = new Point(10, 10), Size = new Size(440, 315)
                };
                if (Clipboard.ContainsText() && Clipboard.GetText().Contains("[Interface]")) box.Text = Clipboard.GetText();
                var ok = new Button { Text = "Save", DialogResult = DialogResult.OK, Location = new Point(270, 335), Size = new Size(85, 32) };
                var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel, Location = new Point(365, 335), Size = new Size(85, 32) };
                f.Controls.AddRange(new Control[] { box, ok, cancel });
                f.AcceptButton = null;
                f.CancelButton = cancel;
                if (f.ShowDialog(this) == DialogResult.OK) SaveConfig(box.Text);
            }
        }

        async void SaveConfig(string text)
        {
            var error = Engine.Validate(text);
            if (error != null)
            {
                MessageBox.Show(this, "That isn't a valid Kavach config.\r\n\r\n" + error, "Kavach VPN",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            var wasConnected = Engine.IsConnected;
            Engine.SaveConfig(text);
            if (wasConnected)
            {
                SetBusy("Switching server…");
                try { await Task.Run(() => Engine.Connect()); }
                catch (Exception ex) { MessageBox.Show(this, ex.Message, "Kavach VPN"); }
                SetBusy(null);
            }
            RefreshUi();
            MessageBox.Show(this, "Server saved. Click CONNECT to go private.", "Kavach VPN",
                MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
    }

    /// <summary>Big circular connect button.</summary>
    public class RoundButton : Button
    {
        public Color BaseColor { get; set; } = Color.FromArgb(61, 90, 254);

        public RoundButton()
        {
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            Cursor = Cursors.Hand;
            SetStyle(ControlStyles.SupportsTransparentBackColor | ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint, true);
            BackColor = Color.Transparent;
            ForeColor = Color.White;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.Clear(Parent?.BackColor ?? Color.Black);
            var rect = new Rectangle(4, 4, Width - 9, Height - 9);
            var fill = Enabled ? BaseColor : Color.FromArgb(60, 66, 90);
            using (var glow = new Pen(Color.FromArgb(70, fill), 4f))
                g.DrawEllipse(glow, rect);
            using (var b = new SolidBrush(fill))
                g.FillEllipse(b, Rectangle.Inflate(rect, -6, -6));
            TextRenderer.DrawText(g, Text, Font, ClientRectangle, Color.White,
                TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
    }
}
