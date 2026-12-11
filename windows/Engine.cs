using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.AccessControl;
using System.Security.Principal;
using System.ServiceProcess;
using System.Text.RegularExpressions;
using System.Threading;

namespace Kavach
{
    /// <summary>
    /// Drives the official WireGuard engine for Windows. Kavach installs its config as a
    /// Windows tunnel service, so the VPN keeps running after the window is closed and
    /// reconnects after a restart. WireGuard automatically blocks all traffic outside the
    /// tunnel (kill switch) because the config routes 0.0.0.0/0 and ::/0.
    /// </summary>
    public static class Engine
    {
        public const string TunnelName = "kavach";
        public static readonly string ServiceName = "WireGuardTunnel$" + TunnelName;

        public static readonly string DataDir =
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "Kavach");
        public static readonly string ConfigPath = Path.Combine(DataDir, TunnelName + ".conf");

        public static string WireGuardExe
        {
            get
            {
                var pf = Environment.GetEnvironmentVariable("ProgramW6432")
                         ?? Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
                return Path.Combine(pf, "WireGuard", "wireguard.exe");
            }
        }

        public static bool EngineInstalled => File.Exists(WireGuardExe);
        public static bool HasConfig => File.Exists(ConfigPath);

        public static bool IsConnected
        {
            get
            {
                try
                {
                    using (var sc = new ServiceController(ServiceName))
                        return sc.Status == ServiceControllerStatus.Running;
                }
                catch { return false; }   // service doesn't exist
            }
        }

        public static bool ServiceExists
        {
            get
            {
                return ServiceController.GetServices().Any(s => s.ServiceName == ServiceName);
            }
        }

        /// <summary>Basic check that the text is a WireGuard config.</summary>
        public static string Validate(string text)
        {
            if (string.IsNullOrWhiteSpace(text)) return "The config is empty.";
            if (!Regex.IsMatch(text, @"^\s*\[Interface\]", RegexOptions.Multiline)) return "Missing the [Interface] section.";
            if (!Regex.IsMatch(text, @"^\s*PrivateKey\s*=", RegexOptions.Multiline)) return "Missing PrivateKey.";
            if (!Regex.IsMatch(text, @"^\s*\[Peer\]", RegexOptions.Multiline)) return "Missing the [Peer] section.";
            if (!Regex.IsMatch(text, @"^\s*Endpoint\s*=", RegexOptions.Multiline)) return "Missing the server Endpoint.";
            return null;
        }

        public static string ServerAddress()
        {
            if (!HasConfig) return null;
            var m = Regex.Match(File.ReadAllText(ConfigPath), @"^\s*Endpoint\s*=\s*\[?([^\]\s]+?)\]?:\d+\s*$", RegexOptions.Multiline);
            return m.Success ? m.Groups[1].Value : null;
        }

        /// <summary>Saves the config where only Administrators and SYSTEM can read it.</summary>
        public static void SaveConfig(string text)
        {
            Directory.CreateDirectory(DataDir);
            var sec = new DirectorySecurity();
            sec.SetAccessRuleProtection(true, false);
            var admins = new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null);
            var system = new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null);
            foreach (var sid in new[] { admins, system })
                sec.AddAccessRule(new FileSystemAccessRule(sid, FileSystemRights.FullControl,
                    InheritanceFlags.ContainerInherit | InheritanceFlags.ObjectInherit,
                    PropagationFlags.None, AccessControlType.Allow));
            Directory.SetAccessControl(DataDir, sec);

            var normalized = text.Replace("\r\n", "\n").Trim().Replace("\n", "\r\n") + "\r\n";
            File.WriteAllText(ConfigPath, normalized);
        }

        static int Run(string exe, string args, int timeoutMs = 60000)
        {
            var psi = new ProcessStartInfo(exe, args)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden
            };
            using (var p = Process.Start(psi))
            {
                if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return -1; }
                return p.ExitCode;
            }
        }

        public static void Connect()
        {
            if (!EngineInstalled) throw new Exception("The WireGuard engine is not installed.");
            if (!HasConfig) throw new Exception("Add your server config first.");
            if (ServiceExists) Disconnect();
            Run(WireGuardExe, "/installtunnelservice \"" + ConfigPath + "\"");
            for (int i = 0; i < 30; i++)
            {
                if (IsConnected) return;
                Thread.Sleep(500);
            }
            throw new Exception("The tunnel didn't start. Check that your server is running and the config is correct.");
        }

        public static void Disconnect()
        {
            if (!EngineInstalled) return;
            Run(WireGuardExe, "/uninstalltunnelservice " + TunnelName);
            for (int i = 0; i < 20 && ServiceExists; i++) Thread.Sleep(500);
        }

        /// <summary>
        /// Downloads the newest official WireGuard MSI from download.wireguard.com and
        /// installs it silently (without opening the WireGuard window).
        /// </summary>
        public static void InstallEngine(Action<string> progress)
        {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            const string baseUrl = "https://download.wireguard.com/windows-client/";
            var arch = (Environment.GetEnvironmentVariable("PROCESSOR_ARCHITEW6432")
                        ?? Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") ?? "")
                       .ToUpperInvariant().Contains("ARM64") ? "arm64" : "amd64";

            progress("Finding the latest WireGuard engine…");
            string listing;
            using (var wc = new WebClient())
            {
                wc.Headers[HttpRequestHeader.UserAgent] = "Kavach-Windows";
                listing = wc.DownloadString(baseUrl);
            }
            var best = Regex.Matches(listing, @"wireguard-" + arch + @"-([0-9.]+)\.msi")
                .Cast<Match>()
                .Select(m => new { File = m.Value, Ver = SafeVersion(m.Groups[1].Value) })
                .OrderByDescending(x => x.Ver)
                .FirstOrDefault();
            if (best == null) throw new Exception("Couldn't find the WireGuard installer.");

            var msi = Path.Combine(Path.GetTempPath(), best.File);
            progress("Downloading " + best.File + "…");
            using (var wc = new WebClient())
            {
                wc.Headers[HttpRequestHeader.UserAgent] = "Kavach-Windows";
                wc.DownloadFile(baseUrl + best.File, msi);
            }

            progress("Installing the WireGuard engine…");
            var code = Run("msiexec.exe", "/i \"" + msi + "\" /qn DO_NOT_LAUNCH=1", 300000);
            try { File.Delete(msi); } catch { }
            if (code != 0 && code != 3010) throw new Exception("WireGuard setup failed (code " + code + ").");
            if (!EngineInstalled) throw new Exception("WireGuard setup finished but wireguard.exe was not found.");
        }

        static Version SafeVersion(string s)
        {
            Version v;
            return Version.TryParse(s.Count(c => c == '.') == 0 ? s + ".0" : s, out v) ? v : new Version(0, 0);
        }
    }
}
