# Kavach VPN

A personal, Proton-style VPN: your own private server plus simple apps for Windows and Android.

- **WireGuard encryption** with an extra pre-shared key per device
- **Ad & tracker blocking** (about 87,000 domains, refreshed weekly)
- **No logs** on the server (DNS queries are never logged; system logs live in RAM only)
- **Kill switch**: if the VPN drops, nothing leaks (DNS and IPv6 leaks blocked too)
- **Auto-updating apps**: both apps check this page and update themselves

## Download (always the latest version)

| | |
|---|---|
| **Windows** | [Kavach.exe](https://github.com/Sumit607/kavach/releases/latest/download/Kavach.exe) |
| **Android** | [Kavach.apk](https://github.com/Sumit607/kavach/releases/latest/download/Kavach.apk) |

These links never change. Each new build replaces what they point to, and the apps offer the update automatically.

## 1. Create your free server (Azure for Students)

1. Activate **Azure for Students** with your college email (no credit card): <https://azure.microsoft.com/free/students>
2. Open **Azure Cloud Shell**: <https://shell.azure.com> → choose **Bash**
3. Paste this and press Enter:

   ```bash
   curl -fsSL https://raw.githubusercontent.com/Sumit607/kavach/main/server/azure-setup.sh | bash
   ```

About 5 minutes later it prints a **QR code** (for your phone) and your **laptop config**.
Run the same command again any time to see them again.

> Any Ubuntu server works too (for example Oracle Cloud Always Free): copy `server/kavach.sh` to it and run `sudo bash kavach.sh install`.

## 2. Windows

1. Download **Kavach.exe** and run it. Windows SmartScreen may warn because the app is new and unsigned: click **More info → Run anyway**.
2. Click **Yes** to install the free WireGuard engine (one time).
3. Copy the laptop config from Cloud Shell → in Kavach click **Paste config** → **Save** → **CONNECT**.

Kavach stays connected after you close the window or restart the PC.

## 3. Android

1. Download **Kavach.apk** on your phone and open it (allow "Install unknown apps" for your browser when asked).
2. Open Kavach → **Scan QR** → scan the QR code from Cloud Shell → **CONNECT**.
3. Tap **Turn on kill switch** and enable *Always-on VPN* + *Block connections without VPN*.

## Managing the server

From Cloud Shell you can run commands on the server, for example to add another device:

```bash
az vm run-command invoke -g <resource-group> -n kavach-vpn --command-id RunShellScript \
  --scripts "kavach add tablet >/dev/null; cat /root/kavach-clients/tablet.conf"
```

Other commands: `kavach list`, `kavach remove <name>`, `kavach status`.

## Check that it works

With the VPN on, open <https://ipleak.net>: it should show only your server's IP and location.

## How updates work

Every push to `main` builds both apps on GitHub Actions and publishes release `v1.0.N`.
The apps compare their version with the latest release and update in one tap.

## Privacy note

A VPN hides your IP address from websites and your traffic from your Wi-Fi/ISP. Websites can
still recognise you if you log in, through cookies, or through browser fingerprinting. For
the strongest anonymity, use Tor Browser.
