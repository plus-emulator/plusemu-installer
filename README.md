# PlusEMU installer

Set up a complete Habbo hotel on your own server with one command. The installer downloads, installs and connects:

- **PlusEMU**, the emulator (game server)
- **Volt**, the game client
- **Atom CMS**, the website and housekeeping
- **MariaDB**, **PHP** and a web server (**nginx** on Linux, **IIS** on Windows)
- The hotel files: furniture, clothes, badges and texts (about 720 MB)

Everything runs on your server. Cloudflare sits in front of it to provide HTTPS and to hide your server's IP address.

To try PlusEMU or to work on it on your own PC, use a [local install](#local-install) instead. It needs no domain and no Cloudflare.

## Requirements

| | Linux | Windows |
|---|---|---|
| System | Debian 12/13 or Ubuntu 22.04/24.04/26.04 | Windows Server 2019/2022/2025 (Windows 10/11 for a [local install](#local-install)) |
| Processor | 64-bit: arm64, or x86_64 at the x86-64-v2 level (SSE4.2 and POPCNT) | 64-bit at the x86-64-v2 level (SSE4.2 and POPCNT) |
| Free disk space | 10 GB | 15 GB on `C:` |
| Access | root (`sudo`) | PowerShell as Administrator |

You also need (not for a [local install](#local-install)):

- A domain name, for example `myhotel.com`
- A free [Cloudflare](https://dash.cloudflare.com) account

Start from a fresh server. The installer configures the web server, the database and the firewall for the hotel.

## Install

**Linux**, as root or with `sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash
```

**Windows**: open PowerShell as Administrator and run:

```powershell
irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1 | iex
```

The installer asks these questions. Press Enter to accept a suggested answer:

1. Your hotel's domain, for example `myhotel.com`
2. The WebSocket address the game connects to. The default, `wss://myhotel.com/ws`, needs no extra Cloudflare setup.
3. The hotel name
4. The username for your admin account
5. The email for your admin account
6. A Discord webhook URL for health alerts (optional, press Enter to skip). See [Health check and Discord alerts](#health-check-and-discord-alerts).
7. Only with the advanced guide on Linux: whether to install CrowdSec (default no). See [CrowdSec](#crowdsec-advanced-guide-linux).

Before these questions, a new install asks which website to use: `1` PHP (Atom CMS) or `2` Rust (the default on x64) (Atom Nuxt and atom-rust, see [Rust website](#rust-website)). Then it asks for the website theme.

Press Enter to include Plus Manager. A public install publishes its sign-in page at `https://manager.<your-domain>/login`. Choose **no** to skip it. Unattended installs use the Rust website and skip Manager. Set `PLUSEMU_BACKEND=php` for the PHP website and `PLUSEMU_MANAGER=1` for Manager. Linux arm64 uses PHP.

After you confirm, follow the HTML guide to connect Cloudflare. Windows opens the guide. Linux prints its address and tries to open it on a local desktop. Over SSH, open the printed address on your own computer. Choose whether to use R2 before you create the temporary token. A [local install](#local-install) skips domain setup.

To let players also use Habbo's AIR desktop client, add `--with-air` (Linux) or `-WithAir` (Windows). See [Habbo AIR client](#habbo-air-client).

## Local install

A local install puts the whole hotel on your own PC, to try PlusEMU or to develop on it. The hotel runs at `http://localhost`, and only this PC can open it. **It is not for a public hotel:** it has no HTTPS, no Cloudflare and no server protection.

**Linux** (Debian 12/13 or Ubuntu 22.04/24.04/26.04, desktop editions too), as root or with `sudo`:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo env PLUSEMU_LOCAL=1 bash
```

With a downloaded script: `sudo bash install.sh --local`.

**Windows 10 or 11** (Windows Server works too): open PowerShell as Administrator and run:

```powershell
$env:PLUSEMU_LOCAL = '1'
irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1 | iex
Remove-Item Env:\PLUSEMU_LOCAL
```

With a downloaded script: `.\install.ps1 -Local`.

The installer asks which website to use (PHP or Rust) and the website theme, then three questions. Press Enter to accept the suggested answer: the hotel name (`PlusEMU`), the admin username (`admin`) and the admin email (`admin@localhost.test`).

Before it installs anything, it checks the ports the hotel needs: 80 (website), 3306 (MariaDB), 2096 (game), 8080 (emulator API) and 30001 (RCON). When another program uses one of them, the installer names the port and the program, stops and keeps no settings. Stop that program, for example another web server or database, and run the installer again. The hotel's own programs may use these ports, so a rerun works.

What a local install sets up:

- The website at `http://localhost`, housekeeping at `http://localhost/housekeeping`, and the game connection at `ws://localhost/ws` on the same web server. Every web address the installer writes into the website and client settings is `http://localhost`. The emulator talks to MariaDB and the website on `127.0.0.1`, as on a server.
- nginx (Linux) listens on `127.0.0.1` and `[::1]` port 80 only. The IIS site (Windows) is bound to `127.0.0.1` and `[::1]` with the name `localhost` only, and your other IIS sites stay.
- On Windows 10 and 11, IIS comes from the optional Windows features.
- The emulator, the website and MariaDB, which start with the PC.
- Log rotation for the hotel's own logs, the [scheduled backup](#scheduled-backups) every six hours (it runs when the PC is on) and the [health check](#health-check-and-discord-alerts) every 5 minutes, without Discord, the certificate check and the Cloudflare check.
- `plusemu-update`, which works the same as on a server.
- A short guide for this PC instead of the Cloudflare guide. Linux prints its address, `http://localhost/<token>/`. Windows opens it in your browser and saves *Hotel setup guide* on your desktop. The guide explains how to log in, open housekeeping, start, stop and update the hotel, see the logs and find the backups, and how to move to a server.

What a local install does not do, so your PC stays as it is:

- No HTTPS, HSTS or Cloudflare proxy. You can still choose [R2 backups](#cloudflare-r2). HSTS on `localhost` would make the browser use HTTPS for every other project on your PC.
- No firewall changes. Linux does not install or turn on `ufw`. Windows adds no firewall rules.
- On Linux: no SSH changes, no fail2ban, no automatic security updates or restarts, no network (`sysctl`) settings, no system journal limits and no CrowdSec.
- On Windows: no account lockout policy, no Windows Update policy and no change to the header timeout of Windows' web stack.
- No per-visitor request limits, in the web server or in the emulator (`Nitro.MaxConnectionsPerIp` and `LoginThrottle.MaxFailuresPerIp` are set to 0). Every local visitor is `127.0.0.1`, so the limits would only block your own logins and test clients.
- Your own Node.js stays as it is. The installer unpacks Node.js 22 into `/opt/plusemu-node` (Linux) or `C:\ProgramData\PlusEMU\node` (Windows) and uses it only while it runs.

What it does install: nginx, MariaDB and PHP 8.5 on Linux (PHP 8.5 becomes the default `php` command), and IIS, MariaDB, PHP in `C:\PHP`, Git and Composer on Windows. It turns off nginx's own welcome page on Linux and IIS's own *Default Web Site* on Windows, because they answer on every address. A default site that you changed stays. Other nginx sites that listen on port 80 for every address no longer answer on `localhost`, because the hotel takes `127.0.0.1` and `::1`; the installer names them.

The choice is saved with your settings, so reruns and `plusemu-update` keep it. The installer does not turn a local install into a server install, or a server install into a local one. It says so and changes nothing.

**Move to a server later:** run the normal [install](#install) on your server, without `--local` or `-Local`. This makes a new hotel. To keep your users, rooms and furniture, copy `database.sql.gz` from a [scheduled backup](#scheduled-backups) on your PC to the server. On a Linux server, run this in the folder with the file:

```bash
sudo systemctl stop plusemu
gunzip -c database.sql.gz | sudo mariadb plus
sudo systemctl start plusemu
```

Then run the installer on the server once more. It writes the server's own addresses into the website settings. Your accounts keep the passwords they had on your PC.

### Choose the setup guide

The **simple** guide is the default. The **advanced** guide includes a manual checklist for administrator access, firewall rules and maintenance. Both contain the full Cloudflare certificate generation and server import steps.

A [local install](#local-install) has its own short guide and no guide choice.

**This selects instructions only. Selecting this guide does not change SSH, RDP, firewall, updates or backups.** Both guides get the same server protection, described in [How it works](#how-it-works). The one extra is a question in the advanced guide on Linux: whether to install [CrowdSec](#crowdsec-advanced-guide-linux). It is off unless you answer yes.

For downloaded scripts, use `sudo bash install.sh --guide-mode advanced` on Linux or `.\install.ps1 -GuideMode advanced` in Administrator PowerShell. Use `simple` instead to choose the simple guide.

For the one-command installation, set the choice on the process running the installer:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo env PLUSEMU_GUIDE_MODE=advanced bash
```

```powershell
$env:PLUSEMU_GUIDE_MODE = 'advanced'
irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1 | iex
Remove-Item Env:\PLUSEMU_GUIDE_MODE
```

The choice is saved with your existing installation settings and reused on reruns. An explicit script argument takes precedence over the environment variable; either overrides the saved choice. Older installations without a saved guide choice use simple. Rerunning the installer regenerates the guide with the selected instructions while keeping your saved credentials.

## When it finishes

The installer generates passwords automatically and prints your initial admin login and database connection details, including the database password. On Windows it also prints the MariaDB root password. These passwords are saved before installation starts; the installer tells you where to retrieve them even if a later step fails. The final password summary is shown in the terminal, not written to the installer log or browser setup guide.

It also shows you a **setup guide** with instructions for connecting your domain through Cloudflare and installing an origin certificate. A [local install](#local-install) gets a short guide for your PC instead. The guide includes commands for your server's operating system and contains no passwords or private keys.

- **Linux:** open `http://<your server IP>/<token>/`. The installer prints the exact address. The token is random so that strangers can't find the page.
- **Windows:** the guide opens in your browser. A copy named *Hotel setup guide* is saved on your desktop.

The guide walks you through:

1. Adding your domain to Cloudflare
2. Pointing your domain's nameservers to Cloudflare
3. Connecting Cloudflare automatically with an API token (see below). This does steps 4 to 6 for you, plus extra protection.
4. Adding the DNS records (proxied, orange cloud)
5. Generating a private key and certificate-signing request (CSR) on your server, requesting a Cloudflare Origin CA certificate, and importing the signed certificate into nginx or IIS
6. Setting SSL/TLS to **Full (strict)** after installing the certificate, turning on Always Use HTTPS, and checking that WebSockets are on
7. Opening your hotel and logging in

### Connect Cloudflare automatically

The last step of the installer, *Connecting your hotel to Cloudflare*, shows the guide first and points you to its section *Connect Cloudflare automatically*. Then it asks: *Paste your Cloudflare API token, or press Enter to skip and follow the manual steps in the guide.* Your domain must already be in Cloudflare with Cloudflare's nameservers (guide steps 1 and 2).

Create a temporary user token named `PlusEMU installer` under [My Profile → API Tokens](https://dash.cloudflare.com/profile/api-tokens). Select **Create Token → Start from scratch** or **Create Custom Token**. Add a Zone policy for your hotel's domain only. If you chose [R2 backups](#cloudflare-r2), add the two Account permissions below to this same token.

The Zone policy needs these permissions.

| | | |
|---|---|---|
| Zone | Zone | Read |
| Zone | DNS | Edit |
| Zone | SSL and Certificates | Edit |
| Zone | Zone Settings | Edit |
| Zone | Zone WAF | Edit |
| Zone | Bot Management | Edit |

**Only for R2 backups**, enable R2 and add **Workers R2 Storage → Edit** and **Account API Tokens → Edit** for the account that owns the domain. These permissions allow account-wide storage and token changes. Choose a short expiry and delete the temporary token after setup.

The installer hides the token while you paste it. It uses the token only while it runs and never writes it to a file, the log or the guide. You can delete the token in Cloudflare afterwards. With the token, the installer:

1. Checks the token and finds your domain in Cloudflare. When the domain is missing, it says so and lets you try again or skip.
2. Adds or updates proxied **A** records for `@`, `www` and the game address, pointing to this server's IPv4 address. When one of these names has a **CNAME** record that points to a registrar's parking page (Namecheap, Porkbun) or to your domain itself, the installer deletes it first. Any other **CNAME** stops this step, and the installer tells you which one to delete. It changes no other records and adds no **AAAA** records.
3. Creates a private key and a certificate request on the server (`openssl` on Linux, `certreq` on Windows) and gets a Cloudflare **Origin CA** certificate for `myhotel.com` and `*.myhotel.com`, valid for 15 years. The private key never leaves the server. The installer checks the certificate before it replaces the temporary one. Linux installs it in `/etc/ssl/plusemu` and reloads nginx; when `nginx -t` fails, the previous certificate comes back. Windows adds Cloudflare's Origin CA root certificate to the machine's trusted root certificates, because `certreq` accepts a certificate only from a trusted root, and puts the certificate on the hotel's HTTPS bindings in IIS. When a valid origin certificate is already installed, a rerun keeps it.
4. Turns on **Full (strict)** (only after the certificate is installed), **Always Use HTTPS**, TLS 1.2 or newer, **WebSockets**, **Browser Integrity Check**, security level **medium** and **Bot Fight Mode**. When *I'm Under Attack* mode is on, it stays on.
5. Adds one rate limiting rule, the one the Free plan allows: 10 requests per 10 seconds per visitor to `/login`, `/register`, `/forgot-password`, `/reset-password/*`, `/two-factor-challenge` and `/housekeeping/login`, then a 10 second block. The Free plan can match only the path, so opening these pages counts too, not only sending the forms.
6. Adds two custom rules: requests to the game connection whose `Origin` is not `https://myhotel.com` are blocked, and visitors to `/housekeeping` get a managed challenge.
7. Saves `CLOUDFLARE_SETUP=done` (Linux) or `CloudflareSetup` (Windows) and the certificate's expiry date in the saved settings, and rewrites the guide: a green box at the top lists what was set up and what to check, and the manual steps fold away under *If you need to do this by hand*.

It stops at the first step that fails, names that step, the permission the token lacks and Cloudflare's own error message, and the guide shows the reason at the top. A failed or skipped step never removes a working certificate. The installer finds its own records and rules by name, so running it again updates them instead of adding copies. When the setup is done, a rerun asks only *Press Enter to keep it, or paste a token to run it again*. For an unattended install, set `PLUSEMU_CLOUDFLARE_TOKEN`; without it, `PLUSEMU_YES=1` skips this step. A game address on another domain than the hotel's is left to the manual steps.

The installer starts with a temporary self-signed certificate. Complete the certificate steps before selecting **Full (strict)**. Keep the DNS records proxied with the orange cloud. Cloudflare Origin CA certificates protect the connection from Cloudflare to your server and are not trusted directly by browsers. The private key stays on your server. Paste only the CSR into Cloudflare.

Once Cloudflare is active and the certificate is installed, your hotel is live at `https://myhotel.com`, and housekeeping is at `https://myhotel.com/housekeeping`.

## How it works

Every step is logged. If a step fails, the installer shows the last lines of the log and stops. Fix the problem and run the same command again: the installer reuses your earlier answers and skips the steps that already finished.

**Linux** (`install.sh`):

1. Installs the system packages: nginx, MariaDB and PHP 8.5. Adds 4 GB of swap on servers with less than 2.5 GB of memory.
2. Installs Node.js 22 and Composer, which the website needs.
3. Downloads the latest PlusEMU, Volt and Atom CMS releases. An emulator without the `user_currencies` table gets the last Atom CMS version that works with it. When you run the installer again, your installed Atom CMS stays at its version. To update it, use [`--update-cms`](#one-command-updates).
4. Creates the `plus` database and imports the PlusEMU schema.
5. Downloads the hotel files.
6. Starts the emulator as the `plusemu` systemd service.
7. Starts the camera as the `plusemu-camera` systemd service. It draws the players' photos and room thumbnails with Chromium and the installed client. It listens on `127.0.0.1:3921` only. nginx serves the photos from `/var/www/hotel/camera` at `/camera/`. On Ubuntu 23.10 and newer, an AppArmor profile in `/etc/apparmor.d/plusemu-camera` lets Chromium use its sandbox. Where the sandbox cannot run at all, for example in some containers, the camera runs without it. An emulator release without the camera skips this step; `plusemu-update` adds the camera later.
   The same service draws the avatar images of the website, so custom clothing looks as it does in the hotel and the website does not need the official imager. nginx serves the stored images from `/var/www/hotel/avatars` at `/avatars/` and asks the service only for a missing one, so stored images stay up while the service is down. Other websites cannot show these images or ask for new ones. A daily job removes images nobody opened for 60 days. This needs a PlusEMU release and an Atom CMS version that support it; without them the website keeps using the imager from its settings. Linux only for now.
8. Installs the Atom CMS website and creates your admin account.
9. Configures nginx and the firewall:
   - nginx starts with a temporary self-signed HTTPS certificate. The Cloudflare step or the setup guide replaces it with a Cloudflare Origin CA certificate for **Full (strict)**.
   - It restores visitors' real IPs from Cloudflare and passes the game's WebSocket through to the emulator. The game connection carries the visitor's address in the `X-Real-IP` and `X-Forwarded-For` headers, because the emulator sees nginx as the peer.
   - It limits each visitor: 5 login, registration or password reset attempts per minute (plus a burst of 5), 30 housekeeping pages per minute (plus a burst of 20), 50 open requests and 20 game connections (many players can share one address, for example at a school). Over the limit, nginx answers 429. The game client and the hotel files have no limits.
   - It drops slow connections after 10 seconds and sends the `Strict-Transport-Security` and `Permissions-Policy` headers. `Strict-Transport-Security` covers the hotel domain only, not its subdomains.
   - The `ufw` firewall allows only SSH, HTTP and HTTPS. The database and the emulator stay private, unless you open the database with [`--remote-database`](#connect-from-your-pc-with-heidisql-linux-server).
   - HTTPS is accepted only from Cloudflare's addresses, so nobody can go around Cloudflare to reach the hotel. HTTP stays open for the setup guide and the redirects, but nginx answers the hotel's own names only for Cloudflare and this server. `plusemu-cloudflare-ips` downloads Cloudflare's address lists every Sunday at 03:00 and updates the firewall and nginx. When a download fails, it changes nothing. If the download fails during a new install, HTTPS stays open to every address until the next successful run, and the installer says so.
10. Secures the server:
    - `fail2ban` bans an address for 1 hour after 5 failed SSH logins in 10 minutes. When CrowdSec runs, CrowdSec bans SSH attackers instead and fail2ban is off (see [CrowdSec](#crowdsec-advanced-guide-linux)).
    - Security updates from Debian or Ubuntu install every day at 05:00 server time with `unattended-upgrades`. The server restarts right after, but only when an update needs it. Unused packages are removed. The emulator, the client, the website and PHP are not touched: update them with `plusemu-update` and the PHP script below.
    - Network settings in `/etc/sysctl.d/90-plusemu.conf` turn on SYN cookies and raise the queues for new connections, so a flood of connections does not stop the server.
    - Installer, update, backup and Cloudflare address logs and the website log rotate daily and are kept for 14 days. The emulator logs to the system journal, which keeps 14 days and at most 1 GB.
    - A [scheduled backup](#scheduled-backups) runs every six hours.
    - A health check runs every 5 minutes (see [Health check and Discord alerts](#health-check-and-discord-alerts)).
    - SSH lets root log in with a key only. SSH password login goes off only when your login uses an SSH key (this session, or the account that ran `sudo` has a key in `~/.ssh/authorized_keys`). Otherwise password login stays on, and the installer says so. To add your key and turn password login off, use [`--setup-ssh`](#ssh-key-login-only-linux-server). The settings are in `/etc/ssh/sshd_config.d/10-plusemu.conf`.
11. Writes your setup guide.
12. Connects your hotel to Cloudflare when you paste an API token (see [Connect Cloudflare automatically](#connect-cloudflare-automatically)).

**Windows** (`install.ps1`) follows the same steps with Windows equivalents:

- IIS with URL Rewrite, the reverse proxy and WebSockets. The game connection carries the visitor's address in the `X-Real-IP` header (from Cloudflare's `CF-Connecting-IP`), and the reverse proxy adds `X-Forwarded-For` without the port. On Windows 10 and 11, IIS comes from the optional Windows features.
- MariaDB 11.4
- The emulator as the `PlusEMU` Windows service
- The camera as the `PlusEMUCamera` Windows service, in `C:\Hotel\camera-service`. IIS serves the photos from `C:\Hotel\camera` at `/camera/`.
- Windows Firewall rules for the website: HTTP and HTTPS are accepted only from Cloudflare's addresses, so nobody can go around Cloudflare to reach the hotel. Windows needs no open HTTP port, because the setup guide is a file on the desktop. The *PlusEMU Cloudflare addresses* task updates the addresses every Sunday at 03:00. When a download fails, it changes nothing. If the download fails during a new install, the website stays open to every address until the next successful run, and the installer says so. The installer turns off the *World Wide Web Services* rules that IIS adds, because they let every address in. A rule that you add yourself for ports 80 or 443 also lets every address in.
- An account lockout policy: an account locks for 10 minutes after 10 wrong passwords in 10 minutes, the default of new Windows versions. A lower limit would let an attacker keep the built-in Administrator locked out. RDP and SSH are not opened or changed.
- Only administrators, the hotel's services and Plus Manager can change files in `C:\Hotel` and `C:\PHP`. The website can write only in its own upload and cache folders. Other accounts of the PC can read the files, except the ones with passwords. `plusemu-update` sets this on an existing hotel too. To let another account edit a folder, run `icacls C:\Hotel\hotel-files /grant "NAME:(OI)(CI)M"` in Administrator PowerShell. An update replaces folders such as `client`, so give the rights again after it.
- The *PlusEMU log cleanup* task removes emulator, website and IIS logs older than 14 days, every day at 03:30. Windows has SYN flood protection built in and has no settings for it, so the installer changes nothing there.
- The *PlusEMU nightly backup* task makes a [backup](#scheduled-backups) every six hours.
- The *PlusEMU health check* task checks the hotel every 5 minutes (see [Health check and Discord alerts](#health-check-and-discord-alerts)).
- No CrowdSec: the Windows installer does not install it (see [CrowdSec](#crowdsec-advanced-guide-linux)).
- Windows Update installs updates every day at 05:00 and restarts the server only when an update needs it. Windows has no security-only updates, so all quality updates install. Driver updates are left out. The installer sets these Windows Update policies under `HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU`: `NoAutoUpdate=0`, `AUOptions=4`, `ScheduledInstallDay=0`, `ScheduledInstallTime=5`, `AlwaysAutoRebootAtScheduledTime=1` and `AlwaysAutoRebootAtScheduledTimeMinutes=15`, plus `ExcludeWUDriversInQualityUpdate=1` one level up. A domain Group Policy can replace them.
- IIS Dynamic IP Restrictions: each visitor gets at most 50 open requests and 1500 requests in 10 seconds, read from the address Cloudflare forwards. Over the limit, IIS answers 403. IIS cannot limit single pages, so the login limits come from Atom CMS itself (5 attempts per minute). Uploads are limited to 20 MB, and request headers must arrive within 10 seconds.
- The `Strict-Transport-Security` header (for the hotel domain only, not its subdomains) and the `Permissions-Policy` header
- The setup guide, then the Cloudflare step (see [Connect Cloudflare automatically](#connect-cloudflare-automatically))

The pages the installer generates, such as the setup guide and the client configuration, come from the templates in [`templates/`](templates). When you run the installer through `curl | bash` or `irm | iex`, it downloads these templates from this repository's `main` branch, so a fix merged here reaches every new install.

## Files and everyday commands

| | Linux | Windows |
|---|---|---|
| Hotel files | `/var/www/hotel` | `C:\Hotel` |
| Saved answers and passwords | `/etc/plusemu/hotel.env` | `C:\ProgramData\PlusEMU\hotel.json` |
| Installer log | `/var/log/plusemu-install.log` | `C:\ProgramData\PlusEMU\install.log` |
| Installed versions | `/etc/plusemu/versions.env` | `C:\ProgramData\PlusEMU\versions.json` |
| Update log | `/var/log/plusemu-update.log` | `C:\ProgramData\PlusEMU\update.log` |
| Update backups | `/var/backups/plusemu` | `C:\ProgramData\PlusEMU\backups` |
| Scheduled backups | `/var/backups/plusemu/nightly` | `C:\ProgramData\PlusEMU\backups\nightly` |
| Backup log | `/var/log/plusemu-backup.log` | `C:\ProgramData\PlusEMU\backup.log` |
| Make a backup now | `sudo plusemu-backup` | `Start-ScheduledTask 'PlusEMU nightly backup'` |
| Health check log | `/var/log/plusemu-health.log` | `C:\ProgramData\PlusEMU\health.log` |
| Check the hotel now | `sudo plusemu-health` | `& C:\ProgramData\PlusEMU\plusemu-health.ps1` |
| Cloudflare address log | `/var/log/plusemu-cloudflare-ips.log` | `C:\ProgramData\PlusEMU\cloudflare-ips.log` |
| Refresh Cloudflare's addresses now | `sudo plusemu-cloudflare-ips` | `Start-ScheduledTask 'PlusEMU Cloudflare addresses'` |
| Restart the emulator | `sudo systemctl restart plusemu` | `Restart-Service PlusEMU` |
| Watch the emulator log | `sudo journalctl -u plusemu -f` | `Get-Content C:\Hotel\emulator\service\shawl_for_PlusEMU_rCURRENT.log -Tail 50 -Wait` |
| Restart the camera | `sudo systemctl restart plusemu-camera` | `Restart-Service PlusEMUCamera` |
| Watch the camera log | `sudo journalctl -u plusemu-camera -f` | `Get-Content C:\Hotel\camera-service\shawl_for_PlusEMUCamera_rCURRENT.log -Tail 50 -Wait` |
| Camera photos | `/var/www/hotel/camera` | `C:\Hotel\camera` |
| Setup guide | `/var/www/hotel/setup-guide/index.html`, at `http://<server IP>/<token>/` (local install: `http://localhost/<token>/`) | `C:\Hotel\setup-guide\index.html` and *Hotel setup guide* on the desktop |
| Node.js of a local install | `/opt/plusemu-node` | `C:\ProgramData\PlusEMU\node` |

A [local install](#local-install) has no Cloudflare address log and no Cloudflare refresh command.

Only root (Linux) or Administrators (Windows) can read the file with passwords.

### Retrieve passwords and connect to MariaDB

On Linux, run `sudo cat /etc/plusemu/hotel.env`. `ADMIN_PASSWORD` is the initial website password and `DB_PASSWORD` is the database password. On Windows, run `Get-Content C:\ProgramData\PlusEMU\hotel.json` in an Administrator PowerShell; the fields are `AdminPassword`, `DbPassword` and `DbRootPassword`.

Use host `127.0.0.1`, port `3306`, database `plus`, username `hotel` and the database password. From the server:

```bash
mariadb --host=127.0.0.1 --port=3306 --user=hotel --password plus
```

Enter the database password at the prompt. On Windows, use `mariadb.exe` from your MariaDB installation's `bin` folder. For a desktop database client, connect through an SSH tunnel to the server with destination `127.0.0.1:3306`; use your server's SSH address, not the Cloudflare-proxied hotel domain. Without `--remote-database`, port 3306 stays private.

### Connect from your PC with HeidiSQL (Linux server)

You can let your own PC reach the database directly. Find your PC's public IPv4 address, for example on <https://api.ipify.org>. Then run the installer on the server with that address:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --remote-database 203.0.113.7
```

Replace `203.0.113.7` with your address. On a hotel that is already installed, this changes only who can reach the database. The website, emulator and client stay as they are, so your own changes to them are kept. To allow more than one address, separate them with commas. A network such as `203.0.113.0/24` is allowed too, up to a `/8`. Only these addresses get through the firewall and have a database account. IPv6 addresses are not supported.

In HeidiSQL, create a new session and fill in:

| Field | Value |
| --- | --- |
| Network type | `MariaDB or MySQL (TCP/IP)` |
| Hostname / IP | Your server's IP address. Not the hotel's domain: Cloudflare does not pass database connections. |
| User | `hotel` |
| Password | `DB_PASSWORD` from `sudo cat /etc/plusemu/hotel.env` |
| Port | `3306` |
| Databases | `plus` |

The installer also prints these values when it finishes. Later runs keep the saved addresses. When your PC's address changes, run the installer again with `--remote-database <new address>`; the old address loses access. To close the database again, run it with `--remote-database off`.

Opening or closing the database restarts MariaDB and the emulator, so players are disconnected for a moment. The connection is not encrypted unless your MariaDB has TLS (MariaDB 11.4 and newer turn it on by itself). The SSH tunnel above is the safer choice on a network you do not trust. A local install has no `--remote-database`: connect to `127.0.0.1` on that PC.

Linux database root uses local socket authentication (`sudo mariadb`); no root password is generated. Windows database root uses the saved `DbRootPassword`.

Change your initial admin password after logging in. The saved file still contains the initial value. Keep the file and terminal password summary private, and remove credentials before sharing logs or screenshots.

### SSH key login only (Linux server)

`--setup-ssh` adds your SSH key to the server and turns SSH password login off. After that, only your key can log in. Run it on a new server or on a hotel that is already installed:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --setup-ssh
```

The installer asks for your public key first. It goes to the account that ran `sudo`, or to `root` when you are logged in as root. Make the key on your own PC, not on the server:

1. Make a key, if you have none yet. Press Enter to accept the file name. A passphrase is optional; it protects the key if someone copies it.
   - Windows (PowerShell): `ssh-keygen -t ed25519`
   - Linux or macOS: `ssh-keygen -t ed25519`
2. Show the public key and copy the whole line. It starts with `ssh-ed25519`.
   - Windows (PowerShell): `Get-Content $env:USERPROFILE\.ssh\id_ed25519.pub`
   - Linux or macOS: `cat ~/.ssh/id_ed25519.pub`
3. Paste the line into the installer. Never paste the file without `.pub`: that is your private key, and it must stay on your PC.

Then the installer turns password login off and asks you to log in with your key in a new window, for example `ssh johndoe@203.0.113.10`. Keep the installer's window open while you try. When you answer yes, password login stays off. When you answer no, password login comes back on and the key is removed again, so you are never locked out. Later runs keep password login off.

An unattended run takes the key from `PLUSEMU_SSH_KEY`. With `PLUSEMU_YES=1` it cannot ask you to test the key, so check the key before you use it. A local install has no `--setup-ssh`: it leaves the SSH settings of your PC alone.

## Scheduled backups

The installer asks whether to upload backups to Cloudflare R2. Choose **no** for local backups only. Unattended installs default to local storage. Both options run at 04:00, 10:00, 16:00 and 22:00 server time.

Full backups of installer-managed hotels include `manager/.env` and a snapshot of `manager/manager.sqlite` in `settings.tar.gz`. Restore the database to `storage/app/manager.sqlite` inside the Manager folder with its matching `.env` while Manager is stopped. Keep separate copies of custom asset bundles and other Manager storage. Windows schedules a catch-up run after a missed backup.

On an existing hotel, run `sudo plusemu-update --setup-backups` on Linux or `plusemu-update -SetupBackups` in Administrator PowerShell. With the installer files on disk, use `sudo bash install.sh --setup-backups` or `.\install.ps1 -SetupBackups`. These commands change the backup settings and schedule without updating the hotel.

### Cloudflare R2

1. [Enable R2](https://developers.cloudflare.com/r2/get-started/) in Cloudflare. The account must allow you to [create account tokens](https://developers.cloudflare.com/fundamentals/api/get-started/account-owned-tokens/).
2. Choose **yes** when the installer offers R2. On a new server, use the [same temporary token](#connect-cloudflare-automatically) as the website. For a local install or the backup setup command, create a [temporary user token](https://dash.cloudflare.com/profile/api-tokens) with only **Account → Workers R2 Storage → Edit** and **Account → Account API Tokens → Edit**. Select one account.
3. Paste the token once. The installer creates a private bucket named `plusemu-backups-...`, [locks](https://developers.cloudflare.com/r2/buckets/bucket-locks/) the `plusemu/` prefix for seven days and checks a new key limited to that bucket. **Delete the temporary setup token. Keep the account token named after the bucket.**
4. To check the first upload now, run `sudo plusemu-backup` on Linux or `Start-ScheduledTask 'PlusEMU nightly backup'` on Windows. Look for `plusemu/<time>.tar` in the bucket. Unpack it in a private folder before restoring.

When the installer offers to connect Plus Manager, choose **yes** only if you trust the Manager service with every backup. The bucket key can read passwords and player data, write backups and delete unlocked copies. The default is **no**. To connect later, run backup setup again, select **keep** and approve the connection. In Plus Manager 0.9.0 or later, open **Server > R2 backups**. Choose **Recovery steps** to retrieve a copy on the server. You can delete archives after seven days. Switching to local storage removes this connection.

Backups include passwords and player data. Keep the generated credentials in `/etc/plusemu/r2.conf` or `C:\ProgramData\PlusEMU\r2.conf` private. The next successful run retries missed uploads while the local copies still exist and the destination bucket is unchanged. If setup fails, check the installer message and retry with the backup setup command. Local backups continue. A failed setup may leave an empty bucket.

Run backup setup again to **keep** the current configuration, switch to **local** only or create a **new** bucket. Switching leaves the previous bucket and its contents intact. Revoke its account token when you no longer need it. Objects stay in R2 until you delete them or a lifecycle rule expires them.

### Local files and recovery

Both options keep local backups for at least seven days and always keep the newest seven. Allow space for at least 28 scheduled copies, manual backups and one temporary archive for R2. Each folder uses its UTC creation time as its name and contains these files.

- `database.sql.gz`: the whole `plus` database.
- `hotel.tar.gz`: the emulator's `Config` folder, the client's `configuration` folder, your [plugins and themes](#plugins-and-themes) (`emulator/plugins` without the emulator's staged copies in `.staging`, `client/plugins` and `client/themes`), the website's `.env` file and uploads (`cms/storage/app`), the hotel's texts (`hotel-files/gamedata`) and the camera photos (`camera`).
- `settings.tar.gz`: the saved answers, passwords and versions. On Linux also the HTTPS certificate in `/etc/ssl/plusemu`. On Windows the certificate stays in the Windows certificate store; export it yourself if you need a copy.

On Windows, the backup reads a shadow copy of the drive, so it also has files that a program keeps open. When Windows cannot make a shadow copy, the backup leaves out the files that it cannot read. It lists them in `missing.txt` in the folder of the backup, and the health check reports it.

The backup leaves out what the installer or `plusemu-update` downloads again: the emulator and client programs and the stock hotel files. Furniture, clothes or badges that you added to `hotel-files` yourself are not in the backup, so keep your own copy of them. When an update is running, the backup waits for it. When the disk has less than 2 GB free plus the size of the database, it makes no backup and writes the reason in the backup log. The update backups (newest 3) stay separate.

If you use local storage only, copy important backups to another machine so you can recover from a server failure.

To restore the database of a backup on Linux (the hotel loses every change made since then):

```bash
sudo systemctl stop plusemu
gunzip -c /var/backups/plusemu/nightly/<time>/database.sql.gz | sudo mariadb plus
sudo systemctl start plusemu
```

To get files back, unpack the file you need from `hotel.tar.gz`, for example `sudo tar -xzf /var/backups/plusemu/nightly/<time>/hotel.tar.gz -C /var/www/hotel emulator/Config`.

To get your plugins and themes back, stop the emulator, unpack the three folders and start it again. On Linux:

```bash
sudo systemctl stop plusemu
sudo tar -xzf /var/backups/plusemu/nightly/<time>/hotel.tar.gz -C /var/www/hotel emulator/plugins client/plugins client/themes
sudo systemctl start plusemu
```

On Windows, in Administrator PowerShell:

```powershell
Stop-Service PlusEMU
tar -xzf C:\ProgramData\PlusEMU\backups\nightly\<time>\hotel.tar.gz -C C:\Hotel emulator/plugins client/plugins client/themes
Start-Service PlusEMU
```

Players get the restored client plugins and themes when they load the hotel page again.

## Plugins and themes

Three folders belong to you. The installer creates them, an update never changes your own files in them, and the [scheduled backup](#scheduled-backups) holds them:

| Folder | What goes in it |
|---|---|
| `emulator/plugins` | Server plugins: a DLL file, or a folder with the DLL and the DLLs it needs. The emulator keeps plugin data in `.data` and copies of the running plugins in `.staging`. |
| `client/plugins` | Client plugins of Volt: one folder per plugin, with its `plugin.json`. |
| `client/themes` | Themes of Volt: one folder per theme, with its `theme.json`. The installer also puts the client themes you picked here (see below). |

In `client/configuration/ui-config.json`, four settings are yours:

- `plugins.enabled` lists the client plugins that Volt loads, for example `["battlepass"]`.
- `theme.choices` lists the themes that a player can pick in the settings of the client, for example `["liquid-glass", "neon"]`. An empty list means players cannot pick.
- `theme.active` names the theme of a player who did not pick one, for example `"neon"`. Empty means the standard look of Volt.
- `theme.standard` is `false` when players cannot pick the standard look. The installer sets it from your choice of client looks (see below).

A rerun of the installer and every update keep these four settings.

### Client themes

The Volt client comes with themes, for example Liquid glass and Cyberpunk. A theme changes how the game windows look. Players pick one look in the client settings: Standard, the built-in look of the client, or one of the themes.

The installer asks which looks players can pick. Every look is on, so you only turn off the ones you do not want. At least one look must stay on:

```
  Client themes change how the game windows look. Players pick one in the client settings.
  Standard is the built-in look. At least one look must stay on.

  > [x] Standard
    [x] Cyberpunk
    [x] Liquid glass
  Up and Down: move    Space: turn on or off    Enter: continue
```

Move with the Up and Down keys, press Space to turn a look on or off, and press Enter to continue. When you try to turn off the last look that is on, the list says "At least one look must stay on." and keeps it on. A terminal that cannot show this list gets a short question instead: type the numbers of the looks you want, or `all`.

- Only the themes you picked go into `client/themes`. A theme you turned off is removed, so its files are not on your server.
- Players can pick the looks you picked. Your own themes in `theme.choices` stay in the list. With only one look, the client settings have no theme option.
- When you turn Standard off, players no longer get it in the settings. A player who did not pick a look gets the default theme of the hotel (`theme.active`). If that is empty or not installed, the installer sets it to the first theme that is on and tells you. Standard stays inside the client: players still see it when a theme does not load, and in safe mode.
- If Standard is on and the default theme of the hotel is no longer installed, the installer removes it and tells you. Players then see the standard look.
- Every update deletes and copies again the folders of the themes that the client release ships, such as `client/themes/liquid-glass`. Changes you make in these folders are lost; the update backup still has them. To change a shipped theme, copy its folder to a new name, set a new `id` in its `theme.json`, and add it to `theme.choices`.
- Your own theme folders, with a name that no client release uses, are never changed or removed.
- Every `plusemu-update` asks again, with your last choice already set. A new theme in a new client starts on.

Change the themes at any time, without an update or a download:

```bash
sudo plusemu-update --themes
```

```powershell
plusemu-update -Themes
```

The choice is saved as the looks you turned off (`CLIENT_THEMES_OFF='cyberpunk,standard'` in `/etc/plusemu/hotel.env`, `"ClientThemesOff": "cyberpunk,standard"` in `C:\ProgramData\PlusEMU\hotel.json`), so a new theme starts on. `standard` is the built-in look.

The installer keeps the themes of the installed client in `client-themes`, next to the `client` folder, so it can install them again without a download. Do not change files there: the next update replaces them.

For an unattended run, set `PLUSEMU_CLIENT_THEMES` (see [Unattended installs](#unattended-installs)). Without it, an update with no terminal keeps your last choice. A client from before themes asks nothing and changes nothing: players keep the standard look.

The web server makes browsers check the files in `client/plugins` and `client/themes` on each load, so a changed file reaches players when they load the hotel page again. An installed hotel gets this rule with its next `plusemu-update` or installer run. On Linux, when you changed the `/client/` rules in `/etc/nginx/sites-available/hotel.conf` yourself, the update leaves them alone and shows the line to add.

## Health check and Discord alerts

Every 5 minutes, the health check looks at your hotel (Linux: cron runs `/usr/local/sbin/plusemu-health`; Windows: the *PlusEMU health check* task runs `C:\ProgramData\PlusEMU\plusemu-health.ps1`). It checks that:

- The emulator service runs, and the game port 2096 and the emulator API port 8080 answer on `127.0.0.1`.
- The web server (nginx or IIS) runs, and the website answers on this server.
- MariaDB answers.
- The disk with the hotel has more than 2 GB free.
- The newest local backup is less than 12 hours old. If you enabled R2, the health check also reports when no upload has succeeded for 12 hours.
- The HTTPS certificate is valid for more than 30 more days (Linux: `/etc/ssl/plusemu/cert.pem`; Windows: the hotel's HTTPS binding). Not on a [local install](#local-install).
- The last Cloudflare address refresh worked and is younger than 8 days. Not on a local install.

Each run writes its result to the health log (see [Files and everyday commands](#files-and-everyday-commands)). Run it by hand at any time with `sudo plusemu-health` on Linux, or `& C:\ProgramData\PlusEMU\plusemu-health.ps1` in Administrator PowerShell on Windows. The installer also runs it once at the end. While an update, a scheduled backup or the installer runs, the check skips its run, because they stop or restart services on purpose.

A local install has no Discord alerts; the result is in the health log only. With a Discord webhook, you get one message when a check starts failing and one when it works again. The message says what failed in plain words and gives the command to look at it. You get no message while nothing changes. When Discord does not take a message, the next run tries again. Messages contain no passwords or tokens. To make a webhook in Discord, open your server's **Server Settings → Integrations → Webhooks → New Webhook**, choose the channel and click **Copy Webhook URL**. When you add a webhook, the installer sends one message so you see that alerts work. If that message fails, the installer says why and goes on.

The webhook is saved with your other settings (`DISCORD_WEBHOOK` in `/etc/plusemu/hotel.env` or `DiscordWebhook` in `C:\ProgramData\PlusEMU\hotel.json`), which only root or Administrators can read. It is never written to the installer log. Reruns keep it. To change it, run the installer again with the new URL; use `off` to turn alerts off:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo env PLUSEMU_DISCORD_WEBHOOK=https://discord.com/api/webhooks/... bash
```

```powershell
$env:PLUSEMU_DISCORD_WEBHOOK = 'https://discord.com/api/webhooks/...'
irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1 | iex
Remove-Item Env:\PLUSEMU_DISCORD_WEBHOOK
```

## CrowdSec (advanced guide, Linux)

With the advanced guide, the Linux installer asks: *Install CrowdSec to detect and block attackers (shared blocklist)?* The answer is saved, and reruns keep it. For an unattended install, set `PLUSEMU_CROWDSEC=1`. The simple guide never installs CrowdSec.

[CrowdSec](https://www.crowdsec.net/) reads your server's logs and finds attack patterns, such as password guessing on SSH or scans for known website weaknesses. It bans the addresses that attack you. It also shares the attacks it sees and uses a blocklist of known bad addresses that other CrowdSec users report. The installer:

- Installs CrowdSec from CrowdSec's own package repository, with the `crowdsecurity/sshd`, `crowdsecurity/nginx`, `crowdsecurity/base-http-scenarios` and `crowdsecurity/http-cve` collections. It reads the nginx access and error logs and the SSH journal.
- Installs two bouncers, the programs that apply a ban: `crowdsec-firewall-bouncer-iptables` blocks banned addresses at the firewall (for example SSH), and `crowdsec-nginx-bouncer` blocks banned visitors on the website. The website bouncer uses the visitor's real address, which nginx restores from Cloudflare. Ubuntu 22.04's nginx has no Lua module, so there CrowdSec bans at the firewall only, and the installer says so.
- Never bans Cloudflare's addresses or this server. A ban on a Cloudflare address would cut off real players, so a whitelist (`/etc/crowdsec/parsers/s02-enrich/plusemu-whitelist.yaml`) lists `127.0.0.1` and Cloudflare's ranges. `plusemu-cloudflare-ips` updates it every week.
- Moves CrowdSec's local API to `127.0.0.1:8085`, because the emulator uses port 8080.
- Turns fail2ban off while CrowdSec and its firewall bouncer run, so one tool owns SSH bans and one command unbans an address. When CrowdSec does not install or start, fail2ban stays on.

Everyday commands:

```bash
sudo cscli decisions list                   # see who is banned and why
sudo cscli decisions delete --ip 192.0.2.7  # unban an address
sudo cscli alerts list                      # see the attacks CrowdSec found
```

Optional: see your server in the free [CrowdSec console](https://app.crowdsec.net/). Sign up, copy the enrollment command from the engines page and run it on your server (`sudo cscli console enroll <key>`). Accept the server in the console, then run `sudo systemctl restart crowdsec`.

To stop managing CrowdSec, run the installer again with `PLUSEMU_CROWDSEC=0`. fail2ban comes back on. CrowdSec stays installed until you remove it: `sudo apt purge crowdsec crowdsec-firewall-bouncer-iptables crowdsec-nginx-bouncer`.

**Windows:** the Windows installer does not install CrowdSec. CrowdSec reads the visitor's address from the web server log, and IIS logs the address that connects to it, which is always Cloudflare's. CrowdSec on Windows would ban Cloudflare instead of attackers, or with Cloudflare on its whitelist, it could never ban a website visitor.

## Habbo AIR client

With this option, players can play the hotel with Habbo's AIR desktop client through [HabboCustomLauncher](https://github.com/DennisObject/HabboCustomLauncher/releases). Volt keeps working as before. Without the option, the installer changes nothing about the AIR client.

**New hotel or rerun:**

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --with-air
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -WithAir
```

**Installed hotel:**

```bash
sudo plusemu-update --with-air
```

```powershell
plusemu-update -WithAir
```

`PLUSEMU_AIR=1` does the same as the option. The choice is saved (`AIR='yes'` in `/etc/plusemu/hotel.env`, `"Air": true` in `C:\ProgramData\PlusEMU\hotel.json`), so every later rerun and `plusemu-update` keeps the AIR client on and installs the AIR client that matches the new emulator.

**What it sets up**
- Downloads the AIR client list for the emulator's AIR build from `https://assets.plusemu.dev/air/builds/<build>.json`, then Habbo's AIR texts. The emulator names its build in `air-build.txt`; an emulator without that file gets `https://assets.plusemu.dev/air/latest.json`. It checks their SHA-256 and saves them in the emulator's `Config/air/` folder. When a download fails, a new setup stops; a hotel that already has the texts keeps them.
- Creates the emulator's handshake key `Config/rsa-private.pem` once, with `"Plus Emulator" --generate-rsa-key`. It never replaces an existing key: players' clients carry its public part.
- Sets `Flash` to `0.0.0.0:30000`, `Encryption.RsaPrivateKeyFile`, and the `AirClient` settings in `Config/config.json`: the website address, the texts, the hotel's `ExternalTexts.json` and `ProductData.json`, badge and catalogue images from `/hotel-files/c_images/`, the game address and port, and the client download. Your other settings stay.
- Game address: with a Cloudflare token, the installer adds a DNS-only (not proxied) record `game.<domain>`, because Cloudflare's proxy does not carry the client's game connection. Without a token, the client connects to the server's IPv4 address. Add the name later with `sudo PLUSEMU_CLOUDFLARE_TOKEN=<token> plusemu-update --with-air` (Windows: `$env:PLUSEMU_CLOUDFLARE_TOKEN = '<token>'; plusemu-update -WithAir`).
- Opens TCP port 30000 to every address (ufw on Linux, the `plusemu-air-30000` rule on Windows). The website itself still accepts HTTPS from Cloudflare only.
- Passes `/api/client/air.json`, `/api/client/air-ticket`, `/api/client/air-launcher-token`, `/gamedata/hashes` and the four `/gamedata/<file>/<hash>` paths to the emulator (nginx `location` blocks, or the IIS rule `PlusEMU AIR client`).
- Sets `AIR_CLIENT_ENABLED=true` for Atom CMS and refreshes its caches, so the website shows the **Open AIR client** button.
- Checks that `air.json`, `/gamedata/hashes` and port 30000 answer, and adds these checks to the [health check](#health-check-and-discord-alerts).

A [local install](#local-install) uses `127.0.0.1` for the game port and changes no firewall or DNS.

**What players do**
1. Install HabboCustomLauncher from https://github.com/DennisObject/HabboCustomLauncher/releases.
2. Open the hotel's website, sign in and press **Open AIR client**. Or type the hotel's domain as the hotel domain in the launcher.

### A new Habbo AIR client (maintainers)

The emulator accepts one AIR build only. When PlusEMU moves to a new AIR build, publish the patched client of that exact build with [`tools/patch-air-client.py`](tools/patch-air-client.py) before the PlusEMU release. The PlusEMU release stops when no client is published for its build. Hotels get the client with their next `plusemu-update`, and players' launchers download it by themselves.

Use the `HabboWin.zip` of the build that PlusEMU supports, and the two text files:

```bash
python3 tools/patch-air-client.py build --zip HabboWin.zip --habbo-version 44 --texts <folder with external_variables.txt and external_flash_texts.txt> --out dist
CLOUDFLARE_API_TOKEN=... python3 tools/patch-air-client.py publish dist
```

`publish` uploads the client, its list `air/builds/<build>.json` and `air/latest.json`, and clears the cached lists.

Without `--zip`, `build` downloads Habbo's newest client. Use that only when PlusEMU supports Habbo's newest build. Habbo blocks many data center addresses, so that download can fail with HTTP 403 or 463.

`python3 tools/patch-air-client.py check` tells whether the published client is Habbo's newest.

## Hotel language

The hotel is English by default. With `--language <code>`, the client texts, the furniture and product names and the website's default language come from that Habbo hotel instead.

| Code | Language | Texts from |
|---|---|---|
| `en` | English (default) | the stock hotel files |
| `de` | German | habbo.de |
| `nl` | Dutch | habbo.nl |
| `fr` | French | habbo.fr |
| `es` | Spanish | habbo.es |
| `it` | Italian | habbo.it |
| `fi` | Finnish | habbo.fi |
| `tr` | Turkish | habbo.com.tr |
| `br` | Brazilian Portuguese | habbo.com.br |

**New hotel or rerun:**

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --language de
```

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -Language de
```

**Installed hotel:**

```bash
sudo plusemu-update --language de
```

```powershell
plusemu-update -Language de
```

`PLUSEMU_LANGUAGE=de` does the same as the option on an install. The choice is saved (`HOTEL_LANGUAGE='de'` in `/etc/plusemu/hotel.env`, `"Language": "de"` in `C:\ProgramData\PlusEMU\hotel.json`), so reruns and `plusemu-update` keep it and download the newest pack. Go back to English with `--language en`.

**What it sets up**
- Downloads the language pack list from `https://assets.plusemu.dev/language/<code>.json`, then the pack. It checks the pack's SHA-256 and unpacks it into `hotel-files/language/`. When a download fails, a hotel that already has the pack keeps it; otherwise the client stays English until the next try.
- Sets `base.locale` in `configuration/renderer-config.json` to the language code, for example `de`. Brazilian Portuguese (`br`) gets the language tag `pt-BR`, because `br` is the tag of Breton. Client plugins load their texts in this language. A regional form of the same language that you set by hand, for example `de-AT`, stays. Another value is replaced, because older installers wrote `en` on every hotel. A rerun and `plusemu-update` keep the value.
- Volt loads the pack's `ExternalTexts.json` right after the stock one, and its `UITexts.jsonc` right after the stock one, in `configuration/renderer-config.json`. The hotel's own text files (for example `hotel-texts.json`) still load later, so they still win. Volt has its own interface texts for `de`, `nl`, `fr`, `es` and `it`; the other languages keep Volt's English interface texts.
- Builds `hotel-files/language/ProductData.json`: every stock product, with the name and description from the pack. Volt and the AIR client load this file.
- The AIR client (with `--with-air`) gets the pack's texts after its other texts in `Config/config.json`.
- Writes the furniture names and descriptions from the pack into the `furniture` table (`name` and `description`, matched by `item_name`). This only happens when the language changes, and it replaces names you edited. Going back to English writes the names from the stock `FurnitureData.json`.
- Sets `APP_LOCALE` for the website, on a new install and when you choose a language. Updates and a rerun leave it as you set it. A visitor still gets their browser's language when the website has it.
- Restarts the emulator when its settings or the furniture names changed (players are disconnected).

**What stays as it is**
- Catalogue page titles and texts: they live in the database, and Habbo does not publish them.
- Emulator messages, such as command replies and alerts.
- Badge names on the website.

### Language packs (maintainers)

Build and publish the packs with [`tools/language-pack.py`](tools/language-pack.py). It downloads each hotel's `external_flash_texts`, `furnidata_json` and `productdata_json`, and Volt's `UITexts_<code>.jsonc.example` when Volt has one. Hotels get a new pack with their next `plusemu-update`.

```bash
python3 tools/language-pack.py build --all --out dist
CLOUDFLARE_API_TOKEN=... python3 tools/language-pack.py publish dist
```

Habbo blocks many data center addresses. When `build` fails with HTTP 403 or 463, run it from a home connection, or save the three files from a browser and pass them in:

```bash
python3 tools/language-pack.py build --language de --source <folder with external_flash_texts.txt, furnidata.json and productdata.json> --out dist
```

## Rust website

A new install asks which website to use: `1` PHP (Atom CMS) or `2` Rust (the default on x64). The Rust website is Atom Nuxt (the pages) with atom-rust (the API). `--rust` picks Rust without the question. Atom CMS stays for housekeeping only, at `/housekeeping`. All three use the same database and the same `APP_KEY`, so accounts and two-factor logins work on both.

**New install:**
```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --rust
```
```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -Rust
```

`PLUSEMU_BACKEND=rust` does the same, and `PLUSEMU_BACKEND=php` picks PHP without the question. The [website theme](#unattended-installs) question picks the Atom Nuxt theme. Change it later with [`--website-theme`](#website-theme). It works for servers and for a [local install](#local-install). The releases are built for x86_64 only.

**Switch an installed PHP hotel:**
```bash
sudo plusemu-update --rust
```
```powershell
plusemu-update -Rust
```

It makes a backup first. If a step fails before the emulator is started again, the hotel goes back to the PHP website. Accounts, rooms and all other data stay. There is no switch back to PHP, and `--rollback` does not go back to before the switch.

**What the installer sets up (Linux)**
- atom-rust in `/var/www/hotel/atom-rust` as the `atom-rust` systemd service, on `127.0.0.1:8100`. Its settings are in `/var/www/hotel/atom-rust/.env`, readable by root and `www-data` only. Sessions and the cache are in Redis (the `redis-server` service, on `127.0.0.1:6379` only). On Windows, sessions are files in its `storage` folder and the cache is in memory.
- Atom Nuxt in `/var/www/hotel/atom-nuxt` as the `atom-nuxt` systemd service, on `127.0.0.1:3100`.
- Both services start by themselves when the server starts. Your setup guide shows the command that starts everything by hand, for example `sudo systemctl start mariadb nginx php8.5-fpm plusemu redis-server atom-rust atom-nuxt`.
- Atom CMS in headless mode: it builds only the housekeeping, not the website themes. Its scheduler keeps running, so atom-rust runs no scheduler of its own.
- nginx keeps every hotel route (client, hotel files, camera, avatars, AIR, the game connection, the emulator's `/api/` paths). After them: Atom CMS static files and `/housekeeping` and Livewire go to PHP, `/api/` and `/install` go to atom-rust, `/_nuxt/` comes from disk with a cache of one year, and every other page comes from Atom Nuxt.
- `plusemu-update` also installs new atom-rust and Atom Nuxt releases, keeps atom-rust's `.env` and sessions, and runs its database migrations. The emulator and the website stop while atom-rust changes the database. An update of Atom Nuxt alone does not stop the emulator. New Atom CMS releases for the housekeeping come only with `--update-cms`.
- The health check also checks both services and Redis, and the scheduled backup also saves atom-rust's `.env`.
- Your own copy of the source code of both, at the installed releases, in `/var/www/hotel/source/atom-rust` and `/var/www/hotel/source/atom-nuxt`. It belongs to the account that ran `sudo`. See [Change the Rust website](#change-the-rust-website).

Windows uses `C:\Hotel\atom-rust`, `C:\Hotel\atom-nuxt` and `C:\Hotel\source` with the `AtomRust` and `AtomNuxt` services.

### Change the Rust website

The installer runs ready-built releases. To change the website, edit your copy of the source code, build it, and put the result in place of the release. Each copy is a Git checkout of the installed release. Make a branch for your changes first, for example `git switch -c my-hotel`.

**atom-rust** needs Rust ([rustup.rs](https://rustup.rs)) to build:

```bash
cd /var/www/hotel/source/atom-rust
cargo build --release
sudo systemctl stop atom-rust
sudo cp target/release/atom-rust /var/www/hotel/atom-rust/atom-rust
sudo -u www-data env -C /var/www/hotel/atom-rust ./atom-rust migrate --force   # only when you added a migration
sudo systemctl start atom-rust
```

When you changed the setup page, also copy it: `sudo cp -r public/. /var/www/hotel/atom-rust/public/`.

**Atom Nuxt** uses the Node.js that the installer already installed. Build your theme with `build:atom`, `build:dusk` or `build:official`:

```bash
cd /var/www/hotel/source/atom-nuxt
npm ci
npm run build:dusk
sudo systemctl stop atom-nuxt
sudo rm -rf /var/www/hotel/atom-nuxt/.output
sudo cp -r .output /var/www/hotel/atom-nuxt/.output
sudo systemctl start atom-nuxt
```

On Windows, build in `C:\Hotel\source\atom-rust` and `C:\Hotel\source\atom-nuxt` the same way. Stop the `AtomRust` or `AtomNuxt` service, copy `target\release\atom-rust.exe` to `C:\Hotel\atom-rust\` or `.output` to `C:\Hotel\atom-nuxt\`, then start the service again.

**Updates:** `plusemu-update` puts new releases in place of your builds. The installer never changes your copy of the source code. To keep your changes after an update, commit them, get the new release in your copy, and build again:

```bash
git fetch --tags
git rebase v1.2.0   # the new release; plusemu-update --check shows it
```

Then build and copy again as above. The installer downloads the source code only once. A Rust hotel from installer 2.8.0 gets it with its next `plusemu-update`.

## Website theme

The website has three themes: `atom`, `dusk` and `official` (looks like Habbo). Change the theme of an installed hotel with one command:

```bash
sudo plusemu-update --website-theme official
```
```powershell
plusemu-update -WebsiteTheme official
```

It works for the PHP and the Rust website, and updates keep the theme. Players stay in the hotel. Nothing else is updated.

- **PHP website:** you can also change `theme` in Housekeeping, under CMS settings. The command builds the theme first when the website does not have it yet. Atom CMS before v1.9.1 cannot change its theme safely, so the command stops and asks you to [update Atom CMS](#one-command-updates) first.
- **Rust website:** use the command. The `theme` setting in Housekeeping does not change this website. The command makes a backup of the pages and replaces them with the ones for the new theme, in the version you have. The website is offline for a few seconds. Pages that you [built yourself](#change-the-rust-website) are replaced too. If the new pages do not start, the old ones come back.

This is the theme of the website. For the look of the game windows, see [Client themes](#client-themes).

## One-command updates

Hotels set up with this installer update the emulator, the client and the hotel files in place, on Linux and on Windows. Atom CMS updates only when you ask for it with `--update-cms` (Windows: `-UpdateCms`), because many owners change its files.

**Linux, first time only:**
```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- update
```

**Linux, after that:**
```bash
sudo plusemu-update
```

**Windows (PowerShell as Administrator), first time only:**
```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -Update
```

**Windows, after that:**
```powershell
plusemu-update
```

**Update Atom CMS too:**
```bash
sudo plusemu-update --update-cms
```
```powershell
plusemu-update -UpdateCms
```

**What it does**
- Downloads and checks the new releases before touching anything.
- Stops everything that writes to the hotel database before the backup, when the update changes the database: the emulator, the website, its scheduled tasks and Plus Manager. Players are disconnected, and visitors see a short notice or an error for a few minutes. Downloads and builds are ready before that, so the stop is short. An update of only the client or Atom Nuxt keeps the emulator running. A new hotel files pack reinstalls the emulator for its clothing data, so it stops the hotel too. Only the `assets` option below installs hotel files while the emulator runs.
- Waits for a running task of the website, such as a scheduled one, before it stops anything. The hotel and the website stay open meanwhile. After 15 minutes the update ends with nothing changed.
- Then closes the website and waits up to a minute for its queue jobs. Players stay in the hotel until those are done. When they are not done in time, or when the update cannot read whether a service runs, it stops before the backup, opens the website again and says why.
- Ends the queue workers of the website (`queue:work`, Horizon) after their current job. Horizon, `queue:listen` or your own service starts them again. If you started a worker by hand, start it again after the update. On Windows, the update sees a worker only when its command has the full path, such as `php C:\Hotel\cms\artisan queue:work`. Stop other workers yourself first.
- Does not stop programs on other computers that you gave [access to the database](#connect-from-your-pc-with-heidisql-linux-server), so stop them yourself first.
- Starts what it stopped again after the update, after an error and when you press Ctrl+C. What you had stopped yourself stays stopped. When the emulator does not start, the update ends with an error. When the website or Plus Manager does not start, the update is done, and it says which part to look at. The next `plusemu-update` tries to start that part again.
- Remembers how far it got. When the server or the update was killed, the hotel can stay stopped: run `plusemu-update` again.
  - Killed before the database was changed: it puts the old files back, leaves the database alone and starts the hotel.
  - Killed while the database was being changed: it changes nothing and leaves the hotel as it is, because someone can have played since then. Go back to the backup with the `rollback` option. The update says since when progress is lost then.
  - Killed after the new emulator was started: it keeps the new version, because players can have been in the hotel. It starts the hotel and says how to go back with `rollback`, and since when progress is lost then.
- Backs up the database, emulator, client and hotel files to `/var/backups/plusemu/` or `C:\ProgramData\PlusEMU\backups\` (newest 3 kept). When Atom CMS changes, the backup holds the website folder too, without `node_modules`. The backup of an update that changes only the client or Atom Nuxt holds only those folders, without the database. So does the backup of a new [website theme](#website-theme) on a Rust hotel. The newest 3 of these small backups are kept too, and they never replace a backup of the whole hotel. Before the update changes anything, it checks that it can read the whole backup, and that a backup of the whole hotel has the most important files and tables. The backup has a list of checksums (`SHA256SUMS`), which a restore checks first.
- Installs the new versions and runs the database migrations.
- Installs the newest hotel files pack (furniture, clothing, effects, badges, texts, icons, sounds, about 720 MB) whenever it changed, so the hotel never misses stock content. Files you added to `hotel-files` stay. The emulator's clothing data (`Config/figuredata.xml`) is replaced by the release's one that matches the pack.
- Keeps your `Config/` and `configuration/` files and anything you added. New settings are added, your own values stay.
- With `--update-cms` (Windows: `-UpdateCms`), updates Atom CMS to its newest release. Without it, the update only says when a new Atom CMS release is out. A hotel installed without a saved Atom CMS version gets it too. The installer builds the new version next to the running website, so the website stays online until the new version is ready. Then the emulator and the website stop for the backup. After the backup, it runs the Atom CMS database migrations and puts the new version in place. It keeps your `.env`, `storage` (uploads and logs) and generated logos. It never runs the Atom CMS setup again, so your settings, news and accounts stay. On a [Rust hotel](#rust-website) it builds the housekeeping only. A hotel whose emulator has no `user_currencies` table keeps its Atom CMS version.
- Replaces your changes to Atom CMS's own files (for example an edited theme file) with the files of the new release. The check and the update say how many files you changed and how many commits of your own the hotel has. On a hotel from an older installer, the number of commits can be unknown. The update backup keeps them.
- Keeps your [plugins and themes](#plugins-and-themes) as they are: `emulator/plugins`, `client/plugins` and your own folders in `client/themes`. A release never brings files into the plugin folders.
- Asks which [client looks](#client-themes) players can pick, with your last choice already set, and installs the new version of each picked theme. New themes start on.
- Sets the web server rules and the scheduled backup command to the newest version, also when nothing needs an update.
- Sets up the camera when the new emulator release has it (see [Camera on an installed hotel](#camera-on-an-installed-hotel)). A camera service that you stopped is updated but stays stopped, and the address of the avatar images stays as it is.
- With the [AIR client](#habbo-air-client) on: installs the newest AIR texts and client version, and keeps the handshake key.
- With a [hotel language](#hotel-language) other than English: installs the newest language pack and keeps the hotel in that language.
- Goes on when it cannot reach GitHub to check for a new Atom CMS release, and says so. With `--update-cms` it stops before it changes anything.
- Puts back what it changed if a step fails before the new emulator answers: only the folders it replaced, and the database only when the update could have changed it. After that, the new version stays, also when a later step fails. If putting it back fails too, the hotel stays stopped, and the update says where the backup is and what to run.

**Options** (Linux `--check`, Windows `-Check`, and so on)
- `check`: show available updates, change nothing.
- `yes`: update without the "Update now?" question.
- `update-cms`: update Atom CMS too.
- Use `--install-manager` on [Linux](#plus-manager-on-linux) or `-InstallManager` on [Windows](#plus-manager-on-windows) to add Plus Manager to an existing hotel.
- `update-manager`: update Plus Manager to its newest version, without updating the hotel (see [Update Plus Manager](#update-plus-manager)).
- `install-camera`: set up the camera only, without updating anything (see [Camera on an installed hotel](#camera-on-an-installed-hotel)).
- `with-air`: turn on the AIR client, without updating anything. Later updates keep it on (see [Habbo AIR client](#habbo-air-client)).
- `language <code>`: switch the hotel's language, without updating anything. Later updates keep it (see [Hotel language](#hotel-language)).
- `themes`: choose the [client looks](#client-themes) again, without updating or downloading anything. Later updates keep the choice.
- `website-theme <theme>`: change the theme of the website to `atom`, `dusk` or `official`, without updating anything. Later updates keep it (see [Website theme](#website-theme)).
- `rust`: switch the website of a PHP hotel to Atom Nuxt and atom-rust, without updating anything else (see [Rust website](#rust-website)).
- `rollback`: restore the last backup. It checks the backup first and stops before any change when a part is missing or damaged. Backups from older installer versions have no checksums, so it checks only that they are readable and hold the most important files and tables. The emulator and the website stop while it works. The database goes back too, so progress since then is lost. The backup of an update that changed only the client or Atom Nuxt brings back only those folders: the database stays, and players stay in the hotel. A rollback is not undone when the emulator does not answer after it: the hotel keeps the restored version, and the rollback says which log to read. The client themes and their settings go back too, and so does the choice of client looks. When the backup holds the website, Atom CMS and its uploads go back too. A website backup from an older installer version can miss uploads, so the uploads from before the rollback stay in a `cms-uploads-<time>` folder in the hotel folder.
- `assets`: hotel files only, without stopping the emulator. Adds every stock file the hotel lacks and leaves the files it already has as they are. Only the `gamedata` index (clothing, effects, products, texts) is replaced; the previous one is kept in the backups folder as `gamedata-<version>`. Run the full update afterwards when new clothing does not show: the emulator's clothing data comes with it.

`--with-assets` is still accepted and does nothing: the hotel files are part of every update now.

### Plus Manager on Linux

On a new Linux hotel, choose **yes** when asked to install [Plus Manager](https://github.com/plus-emulator/plus-manager), or set `PLUSEMU_MANAGER=1`. The interactive default is yes. The installer uses your Cloudflare token to publish the sign-in page at `https://manager.<your-domain>/login`. You can open it from any device. You need a Manager account to access the panel.

To add Manager to an existing hotel or repair an install that only gave you a local address, run this command on its own.

```bash
sudo plusemu-update --install-manager
```

If you do not have the update command, run `sudo bash install.sh --install-manager` from the current installer folder.

1. Paste a Cloudflare token for your hotel domain at the hidden prompt. It needs **Zone Read** and **DNS Edit**. For unattended setup, supply `PLUSEMU_CLOUDFLARE_TOKEN` through the process environment. The installer does not save the token.
2. The installer creates a proxied A record for `manager` or enables the proxy on a matching record. If you already created the proxied record, press Enter to use it. Keep port `8000` private. nginx serves the login over HTTPS using the hotel's certificate.
3. On the first install, run `sudo cat /etc/plusemu/manager-login` on the hotel server. Save the password privately. Sign in, change it and remove the initial login file with `sudo rm /etc/plusemu/manager-login`.
4. The installer waits up to one minute for Cloudflare to serve the new record. If the public check still fails, it shows the HTTP status that Cloudflare answered. Check the proxied DNS record, the certificate for `manager.<your-domain>` and Cloudflare's **Full (strict)** setting, then rerun the command. It keeps existing accounts, data and the installed Manager version. To get a newer version, see [Update Plus Manager](#update-plus-manager). It leaves manual installations in `/opt/plus-manager` alone.
5. A new address can take up to 30 minutes to work on every network. The installer tells you when this applies.

The installer downloads a ready-made Manager package. For an older release without a Linux package, it builds Manager on the server instead. The package needs 1 GB free under `/opt` and a free port `8000`. A source build needs 6 GB free and 2 GB of available memory including swap. A new hotel still installs if these resources are missing. Add Manager later with the command above. A `--local` hotel keeps [the local sign-in page](http://127.0.0.1:8000/login) and skips Cloudflare.

Back up `/opt/plus-manager/.env` and `/opt/plus-manager/storage` separately. The service runs as `plus-manager`. It can edit hotel settings and catalogue data. The installer also sets up the database browser, the service controls, the nginx sites, the firewall controls on a server and the maintenance helper. Plus Manager runs these root tasks through `sudo` with two helpers: `/usr/local/sbin/plus-manager-system` and `/usr/local/sbin/plus-manager-maintenance`. Plus Manager cannot stop nginx or MariaDB, but it can restart them. The installer gives Manager write access to its asset, game data, client configuration, theme and plugin folders. It checks the download of `hab-converter` before installing it. Limit plugin management to trusted administrators. Plugins can run code as the emulator user. See the [Manager setup guide](https://github.com/plus-emulator/plus-manager#connect-your-hotel) for asset imports.

### Plus Manager on Windows

Choose **yes** when setup asks whether to install Plus Manager. The interactive default is **yes**. For an unattended install, set `$env:PLUSEMU_MANAGER = '1'` first.

To add Manager to an existing Windows hotel, open **PowerShell as Administrator** on the hotel server and run this command on its own.

```powershell
plusemu-update -InstallManager
```

If Windows cannot find the update command, use the online installer directly.

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.ps1))) -InstallManager
```

1. For a public hotel, finish the hotel's Cloudflare setup first. Its IIS certificate must cover `manager.<your-domain>`. A new install reuses the Cloudflare token. For an existing hotel, enter a token with Zone Read and DNS Edit or press Enter if the proxied A record already points to this server.
2. Open `https://manager.<your-domain>/login`. A local hotel uses [the local login](http://127.0.0.1:8000/login) and skips IIS and Cloudflare for Manager. Keep port `8000` private.
3. Read the first login in Administrator PowerShell with `Get-Content 'C:\ProgramData\PlusEMU\manager-login.txt'`. Store it privately and change the password after signing in.
4. If DNS is still updating, wait and run the same command again. It keeps existing Manager accounts, settings and files. It does not update or restart the hotel.

The `PlusManager` service runs under its own Windows account. Back up `C:\ProgramData\PlusEMU\manager\.env` and `C:\ProgramData\PlusEMU\manager\storage` separately. The installer connects the catalogue, furniture, hotel settings and the database browser. It installs the verified asset converter and grants access to edit assets, game data, client configuration, themes and client plugins. The emulator runs as SYSTEM, so Manager cannot write server plugins. Manager can control the emulator, camera and Rust website services when installed, and restart IIS and MariaDB. See [Manager setup](https://github.com/plus-emulator/plus-manager#connect-your-hotel) for optional imports. With Plus Manager 0.13.0 or newer, the installer also adds the `PlusManagerSystem` service. It runs as LocalSystem and accepts only a small set of requests from Manager over a locked pipe. Manager can then add IIS sites for its own domains, add and remove Windows Firewall rules in the `Plus Manager` group, and run the update, check and backup commands. The panel never blocks the remote desktop or SSH port. Restoring backups and editing the raw IIS configuration stay on the server.

### Update Plus Manager

Run one command on the hotel server. It updates only Plus Manager. The hotel keeps running.

```bash
sudo plusemu-update --update-manager
```

```powershell
plusemu-update -UpdateManager
```

On Windows, use **PowerShell as Administrator**.

The command shows each step and a progress bar for the download:

1. It checks the newest Plus Manager release. If you already have it, it only adds missing settings, database access and system access, then stops. It restarts Plus Manager only when a setting changed.
2. It downloads the new version and checks it against the published checksum.
3. It saves a copy of the current Manager, puts in the new files and updates the Manager database. It keeps your `.env` settings, accounts, two-factor setup and uploads. It adds the settings, database access and system access that Plus Manager needs.
4. It starts Plus Manager and checks that the sign-in page answers.

Plus Manager is offline for a few seconds during step 3. If any step fails, the command puts the previous version back and starts it again. Your accounts and settings stay as they were. The full log is in `/var/log/plusemu-update.log` on Linux.

The normal hotel update (`plusemu-update`) shows when a newer Plus Manager is available, but it does not install it.

### Camera on an installed hotel

Hotels installed before the camera came to the installer get it with one command. It needs a PlusEMU release that has the camera service; when yours has none yet, run `plusemu-update` instead, which sets up the camera too.

```bash
sudo plusemu-update --install-camera
```

```powershell
plusemu-update -InstallCamera
```

Without `plusemu-update`, run the installer with the same option: `curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh | sudo bash -s -- --install-camera`.

It gives the emulator its camera settings, starts the camera service and adds the `/camera/` route to your nginx site or IIS website. Your own changes to the nginx site stay. When the emulator settings change, the emulator restarts once, which disconnects the players for a moment. Running it again changes nothing.

### Examples
```bash
# Only check what is new, change nothing
sudo plusemu-update --check

# Update without the "Update now?" question
sudo plusemu-update --yes

# Update Atom CMS too
sudo plusemu-update --update-cms

# Add the stock hotel files the hotel lacks, without downtime
sudo plusemu-update --assets

# Undo the last update (the database goes back too)
sudo plusemu-update --rollback

# Choose the client themes again
sudo plusemu-update --themes

# Change the website theme
sudo plusemu-update --website-theme official

# Switch the website to Atom Nuxt and atom-rust
sudo plusemu-update --rust
```

```powershell
plusemu-update -Check
plusemu-update -Yes
plusemu-update -UpdateCms
plusemu-update -Assets
plusemu-update -Rollback
plusemu-update -Themes
plusemu-update -WebsiteTheme official
plusemu-update -Rust
```

Log: `/var/log/plusemu-update.log` or `C:\ProgramData\PlusEMU\update.log`. Post it here if something breaks (no passwords).

Running the installer again also refreshes the hotel files when a newer pack exists, and keeps everything else as it is.

### The hotel files pack

Both installers download `hotel-files.tar.gz` from the rolling [`hotel-files` release](https://github.com/plus-emulator/plusemu-installer/releases/tag/hotel-files). The pack is built from the `plusemu-assets` bucket by [`tools/hotel-files.py`](tools/hotel-files.py) and published by the [Hotel files workflow](.github/workflows/hotel-files.yml) (every Monday, or by hand through "Run workflow"). The workflow needs two repository secrets, `R2_ACCESS_KEY_ID` and `R2_SECRET_ACCESS_KEY`. Make them in the Cloudflare dashboard under R2, "Manage API tokens", "Create API token": permission "Object Read only", applied to the `plusemu-assets` bucket only. Such keys can only list and read files that are already public, so they cannot change or delete anything in R2.

The pack holds everything the installed client loads from `/hotel-files/`: `assets/` (furniture, figure, effect and pet libraries as `.hab`, images, sounds), `c_images/`, `gamedata/`, `images/`, `sounds/` and `habbicons/`. It leaves out the client build (that comes with the Volt release), CMS screenshots, the `.nitro` copies of the libraries (the client loads `.hab`) and stray editor files. The first 12 characters of the pack's SHA-256 are the version the installers record and compare.

A Cloudflare API token with R2 read access works too, in `CLOUDFLARE_API_TOKEN` instead of the two keys. To see what the bucket has that the published pack lacks:

```bash
R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=... python3 -I tools/hotel-files.py check
```

To build and publish by hand:

```bash
R2_ACCESS_KEY_ID=... R2_SECRET_ACCESS_KEY=... python3 -I tools/hotel-files.py build --out dist
gh release upload hotel-files dist/hotel-files.tar.gz dist/SHA256SUMS --clobber
```

Hotels with their own files can point `ASSET_PACK_URL` at another `hotel-files.tar.gz`; a `SHA256SUMS` file next to it is checked when it exists.

## Keep PHP patched

PHP ships security fixes as patch releases (for example 8.5.11 to 8.5.12). These scripts
update PHP to the newest patch release of the version you already run. They work on any
hotel, also ones not made by this installer. They never move you to a newer PHP version
(8.2 stays 8.2), because that needs a check of the website code first.

Debian or Ubuntu with php-fpm:

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/php-update.sh | sudo bash
```

Windows Server with IIS (PowerShell as Administrator):

```powershell
irm https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/php-update.ps1 | iex
```

What they do:

- Read the newest release of your PHP version from php.net.
- Linux: upgrade the `php8.x-*` packages and restart `php8.x-fpm`. When your Linux packages are
  behind php.net, the script adds the Sury (Debian) or Ondřej (Ubuntu) PHP packages, the same
  ones `install.sh` uses. If php.net released today and the packages are not built yet, the
  script says so; run it again later.
- Windows: download the matching build from windows.php.net (same thread safety, compiler and
  bitness), check its SHA256, keep a backup copy of the PHP folder, stop IIS, unpack the new
  files over the old ones (`php.ini` is kept), start IIS and check the version. On an error the
  backup is put back.
- PHP 8.1 or older gets no security fixes any more. The scripts stop and tell you to update to
  PHP 8.2 or newer by hand.

Only report, change nothing: `sudo bash php-update.sh --check` or `powershell -File php-update.ps1 -Check`.

## Unattended installs

To install without questions, set the answers in environment variables:

| Variable | Meaning |
|---|---|
| `PLUSEMU_SETUP_SSH=1` | Adds your SSH key and turns SSH password login off (the same as `--setup-ssh`). See [SSH key login only](#ssh-key-login-only-linux-server). |
| `PLUSEMU_SSH_KEY=<public key>` | The public key for `PLUSEMU_SETUP_SSH=1`, so the installer does not ask for it. |
| `PLUSEMU_REMOTE_DATABASE=<addresses>` | Lets these IPv4 addresses reach the database on port 3306 during a full install or rerun. `off` closes it again. To change only the database access of an installed hotel, use `--remote-database`. See [Connect from your PC with HeidiSQL](#connect-from-your-pc-with-heidisql-linux-server). |
| `PLUSEMU_LOCAL=1` | [Local install](#local-install) on this PC at `http://localhost` (the same as `--local` or `-Local`). `PLUSEMU_LOCAL=0` asks for a server install. A saved install keeps its choice. |
| `PLUSEMU_DOMAIN` | Hotel domain (required, except for a local install) |
| `PLUSEMU_WS_URL` | WebSocket address (default `wss://<domain>/ws`) |
| `PLUSEMU_HOTEL_NAME` | Hotel name |
| `PLUSEMU_ADMIN_USER` | Admin username (default `admin`) |
| `PLUSEMU_ADMIN_EMAIL` | Admin email (default `admin@<domain>`, or `admin@localhost.test` for a local install) |
| `PLUSEMU_THEME` | Website theme: `1` or `atom`, `2` or `dusk` (default), `3` or `official`. Change it later with [`plusemu-update --website-theme`](#website-theme). |
| `PLUSEMU_YES=1` | Skip the confirmation question |
| `PLUSEMU_CLIENT_THEMES` | The [client looks](#client-themes) that players can pick: `all`, or ids separated by commas. `standard` is the built-in look, for example `standard,liquid-glass,cyberpunk`. A list without `standard` turns the standard look off, for example `cyberpunk`. At least one look must stay on: `none` or a list with no ids stops the run with a message and changes nothing. Works for installs, updates and `--themes`. Without it, a run with no terminal keeps the last choice (all looks the first time). |
| `PLUSEMU_MANAGER=1` | Add Plus Manager to a new [Linux](#plus-manager-on-linux) or [Windows](#plus-manager-on-windows) hotel. Use `0` to skip it. |
| `PLUSEMU_AIR=1` | Set up the [Habbo AIR client](#habbo-air-client) (the same as `--with-air` or `-WithAir`). Once on, it stays on. |
| `PLUSEMU_BACKEND=rust` | The [Rust website](#rust-website) (the same as `--rust` or `-Rust`). `php` picks the PHP website. Without it, a new install asks, and an unattended run takes `rust` (`php` on Linux arm64). A saved install keeps its choice; switch a PHP hotel with `plusemu-update --rust`. |
| `PLUSEMU_LANGUAGE=<code>` | The [hotel language](#hotel-language) (the same as `--language` or `-Language`): `en`, `de`, `nl`, `fr`, `es`, `it`, `fi`, `tr` or `br`. |
| `PLUSEMU_CLOUDFLARE_TOKEN` | Cloudflare API token for [Connect Cloudflare automatically](#connect-cloudflare-automatically). It is used once and never saved. Without it, `PLUSEMU_YES=1` skips that step. |

```bash
curl -fsSL https://raw.githubusercontent.com/plus-emulator/plusemu-installer/main/install.sh \
  | sudo PLUSEMU_DOMAIN=myhotel.com PLUSEMU_YES=1 bash
```

Advanced overrides:

- `INSTALLER_REF` installs from another branch or tag of this repository.
- `EMULATOR_URL`, `CLIENT_URL`, `ASSET_PACK_URL`, `LANGUAGE_MANIFEST_URL`, `ATOM_REPO` and `ATOM_REF` change where the components come from. A custom emulator or client URL is saved as version `custom`. `ATOM_REF` is an Atom CMS branch, tag or commit that is used instead of the newest release. On an installed hotel, use it together with `--update-cms`: `sudo ATOM_REF=dev plusemu-update --update-cms`, or on Windows `$env:ATOM_REF = 'dev'; plusemu-update -UpdateCms`. When the branch has new commits, the same command updates again. If you run the installer again with `ATOM_REF`, it stops when you have changed files or commits of your own.

## Troubleshooting

- **The installer stopped with an error:** read the log lines it printed, fix the cause, then run the command again. It continues where it stopped.
- **Atom reports that the password needs a symbol:** rerun the current installer. It replaces an invalid saved admin password while CMS setup is incomplete and saves the replacement before retrying. Completed installations keep their existing admin password; database passwords are reused.
- **Cloudflare errors 521, 522, 526, "too many redirects", or the client won't connect:** see *Something isn't working?* at the bottom of your setup guide.
- **Local install: "The hotel needs ports that another program uses":** the message names the port and the program. Stop that program, for example with `sudo systemctl stop apache2` on Linux, or in *Services* on Windows, then run the installer again.
- **Local install: "cannot turn it into a server install" (or "into a local install"):** an install keeps its choice. Use the server installer on a server, and the local installer on another PC.
- **Still stuck:** ask on DevBest and include the installer log.

## Licence

Licensed under the GNU General Public License, version 3 only (`GPL-3.0-only`). See [LICENSE](LICENSE).
