using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Reflection;
using System.Text.RegularExpressions;

namespace Kavach
{
    /// <summary>
    /// Self-update from GitHub Releases. Every CI build publishes tag v1.0.N containing
    /// Kavach.exe; the permanent link .../releases/latest/download/Kavach.exe always
    /// serves the newest one.
    /// </summary>
    public static class Updater
    {
        public const string Repo = "Sumit607/kavach";
        public const string DownloadUrl = "https://github.com/" + Repo + "/releases/latest/download/Kavach.exe";

        public static Version Current
        {
            get
            {
                var v = Assembly.GetExecutingAssembly().GetName().Version;
                return new Version(v.Major, v.Minor, Math.Max(v.Build, 0));
            }
        }

        /// <summary>Returns the newer version available, or null.</summary>
        public static Version CheckForNewer()
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            string json;
            using (var wc = new WebClient())
            {
                wc.Headers[HttpRequestHeader.UserAgent] = "Kavach-Windows";
                wc.Headers[HttpRequestHeader.Accept] = "application/vnd.github+json";
                json = wc.DownloadString("https://api.github.com/repos/" + Repo + "/releases/latest");
            }
            var m = Regex.Match(json, "\"tag_name\"\\s*:\\s*\"v?(\\d+)\\.(\\d+)\\.(\\d+)\"");
            if (!m.Success) return null;
            var latest = new Version(int.Parse(m.Groups[1].Value), int.Parse(m.Groups[2].Value), int.Parse(m.Groups[3].Value));
            return latest > Current ? latest : null;
        }

        /// <summary>Downloads the new Kavach.exe, swaps it in after this process exits, and restarts.</summary>
        public static void DownloadAndRestart()
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var self = Process.GetCurrentProcess().MainModule.FileName;
            var newExe = Path.Combine(Path.GetTempPath(), "Kavach-update.exe");
            using (var wc = new WebClient())
            {
                wc.Headers[HttpRequestHeader.UserAgent] = "Kavach-Windows";
                wc.DownloadFile(DownloadUrl, newExe);
            }
            if (new FileInfo(newExe).Length < 20000) throw new Exception("The downloaded update looks incomplete.");

            var script = Path.Combine(Path.GetTempPath(), "kavach-update.cmd");
            File.WriteAllText(script,
                "@echo off\r\n" +
                "set /a n=0\r\n" +
                ":retry\r\n" +
                "timeout /t 1 /nobreak >nul\r\n" +
                "move /y \"" + newExe + "\" \"" + self + "\" >nul 2>&1\r\n" +
                "if errorlevel 1 (set /a n+=1 & if %n% lss 15 goto retry)\r\n" +
                "start \"\" \"" + self + "\"\r\n" +
                "del \"%~f0\"\r\n");
            Process.Start(new ProcessStartInfo("cmd.exe", "/c \"" + script + "\"")
            {
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden,
                UseShellExecute = false
            });
        }
    }
}
