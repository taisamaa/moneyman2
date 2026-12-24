# Run MoneyMan on a laptop or PC

You do not need a home server. Any Windows, macOS or Linux computer can run the MoneyMan backend, and your phone talks to it over your home Wi-Fi. This guide goes from "nothing installed" to "starts by itself when the computer starts".

- [Read this first](#read-this-first)
- [Part 1. Install Docker](#part-1-install-docker)
- [Part 2. Set up MoneyMan](#part-2-set-up-moneyman)
- [Part 3. Open it, and connect your phone](#part-3-open-it-and-connect-your-phone)
- [Part 4. Start it automatically when the computer starts](#part-4-start-it-automatically-when-the-computer-starts)
- [Part 5. Stop the computer from going to sleep](#part-5-stop-the-computer-from-going-to-sleep)
- [Everyday commands, updates and backups](#everyday-commands-updates-and-backups)
- [Problems](#problems)

---

## Read this first

- **The computer is the server.** The app on your phone only works while the computer is on, awake and on the same Wi-Fi network (or reachable by VPN). When the laptop sleeps, is shut down or leaves the house, the app cannot connect until it is back. Nothing is lost: your data is on the computer's disk.
- **Your data lives in one folder** (`moneyman/data`) on this computer. Back it up (see [Everyday commands](#everyday-commands-updates-and-backups)). If the disk dies and you have no copy, the data is gone.
- **What you need:** a 64-bit computer made in the last several years, about 4 GB of free memory, about 3 GB of free disk space, an internet connection for the first setup, and admin rights to install software. Plugging the laptop in is strongly recommended.
- **Which computers:** Windows PCs with an Intel, AMD or Snapdragon (ARM) processor, Macs with an Intel chip or Apple silicon (M1 and later), and Linux on Intel/AMD or ARM. MoneyMan's image is published for both processor families (Intel/AMD "amd64" and ARM "arm64"), and Docker picks the right one by itself.
- **Time:** about 30 minutes, most of it downloads.

You will type commands into a terminal. Where the three systems differ, each step says which one it is for. Copy the commands exactly.

| System | "Terminal" means |
|---|---|
| Windows | **PowerShell**: press the Windows key, type `PowerShell`, press Enter. Use a normal window unless a step says *as administrator*. |
| macOS | **Terminal**: press Cmd+Space, type `Terminal`, press Enter. |
| Linux | Your terminal program (often Ctrl+Alt+T). |

---

## Part 1. Install Docker

Docker is the program that runs MoneyMan in a sealed box (a "container"), so nothing else has to be installed.

### Windows 10 (version 22H2) or Windows 11

1. Go to <https://www.docker.com/products/docker-desktop/> and download **Docker Desktop for Windows**. Not sure which build? Settings → System → About → **System type** says either *x64-based processor* (Intel or AMD: download the x86_64/AMD64 build) or *ARM-based processor* (Snapdragon: download the **ARM64** build; this needs Windows 11). It is free for personal use; read Docker's terms if you use it for a business.
2. Run the installer. Leave **Use WSL 2 instead of Hyper-V** ticked. This also works on Windows Home.
3. When it finishes, **restart the computer** if it asks.
4. Open **Docker Desktop** from the Start menu. Accept the agreement. You can skip signing in ("Continue without signing in" or "Skip").
5. Wait until Docker Desktop says the engine is running (the whale icon in the taskbar stops animating, and the bottom-left corner of the window turns green).

If Docker Desktop reports that **virtualization is disabled**, restart into the BIOS/UEFI settings and turn on *Intel Virtualization Technology* (VT-x) or *AMD-V / SVM Mode*. How to get there depends on the maker; search "enable virtualization" with your computer's model. If it says **WSL 2 is incomplete**, open PowerShell *as administrator* and run `wsl --update`, then restart Docker Desktop.

### macOS

1. Check your chip: Apple menu → **About This Mac**. It says either *Apple M…* or *Intel*.
2. Go to <https://www.docker.com/products/docker-desktop/> and download **Docker Desktop for Mac** for that chip.
3. Open the downloaded `.dmg` file and drag **Docker** into **Applications**. Open it from Applications. Accept the agreement and give your password if it asks to install its helper. You can skip signing in.
4. Wait until Docker Desktop says the engine is running.

### Linux (Ubuntu, Debian, Fedora, and most others)

The quickest way is Docker's own install script, which sets up Docker Engine and the Compose plugin:

```bash
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh
```

Then make Docker start at boot, and let your user run it without `sudo`:

```bash
sudo systemctl enable --now docker
sudo usermod -aG docker $USER
```

**Log out and log back in** (or reboot) so the group change takes effect. Prefer to read what the script does, or to use your distribution's packages? Follow <https://docs.docker.com/engine/install/> for your distribution instead.

### Check that Docker works (all systems)

```bash
docker --version
docker compose version
docker run --rm hello-world
```

The first two print a version. The third downloads a tiny test image and prints "Hello from Docker!". If `docker` is "not found" or "cannot connect to the Docker daemon", see [Problems](#problems).

---

## Part 2. Set up MoneyMan

You need two files in a folder of their own: `docker-compose.yml` (what to run) and `.env` (your settings). Nothing else: the MoneyMan app itself is inside the Docker image.

### Step 1. Make a folder and download the files

Choose a folder on the computer's own disk. **Do not use a folder that OneDrive, iCloud Drive, Dropbox or Google Drive syncs** (on Windows, `Documents` and `Desktop` often are): syncing a live database file can corrupt it.

**Windows (PowerShell):**

```powershell
mkdir C:\moneyman
cd C:\moneyman
curl.exe -L -o docker-compose.yml https://raw.githubusercontent.com/taisamaa/moneyman2/main/docker-compose.yml
curl.exe -L -o .env https://raw.githubusercontent.com/taisamaa/moneyman2/main/.env.example
```

**macOS and Linux:**

```bash
mkdir -p ~/moneyman
cd ~/moneyman
curl -fsSL -o docker-compose.yml https://raw.githubusercontent.com/taisamaa/moneyman2/main/docker-compose.yml
curl -fsSL -o .env https://raw.githubusercontent.com/taisamaa/moneyman2/main/.env.example
```

Everything below is run from inside this folder. If you open a new terminal later, `cd` back into it first (`cd C:\moneyman` or `cd ~/moneyman`).

> Prefer git? `git clone https://github.com/taisamaa/moneyman2.git moneyman`, then `cd moneyman` and `cp .env.example .env` (`copy .env.example .env` on Windows) works too.

The `.env` file begins with a dot, so Finder and Explorer may hide it. That is fine; you edit it from the terminal.

### Step 2. Make the two secrets

MoneyMan needs two random secrets. Run each command; each prints one line of text.

```bash
docker run --rm ghcr.io/taisamaa/moneyman2:latest python -c "import secrets; print(secrets.token_urlsafe(48))"
docker run --rm ghcr.io/taisamaa/moneyman2:latest python -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
```

(The first run downloads the MoneyMan image, which takes a minute. The same commands work in PowerShell and in a Mac or Linux terminal.)

### Step 3. Fill in `.env`

Open the file in a text editor:

- **Windows:** `notepad .env`
- **macOS and Linux:** `nano .env` (save with Ctrl+O then Enter, leave with Ctrl+X)

Set these lines. No spaces around `=`, and no quotes:

```
JWT_SECRET_KEY=<paste the first line you generated>
APP_ENCRYPTION_KEY=<paste the second line you generated>
BOOTSTRAP_ADMIN_PASSWORD=<a password you will use for the first sign-in>
TZ=America/Chicago
```

- **`TZ`** is your time zone as an IANA name, for example `America/New_York`, `America/Los_Angeles`, `Europe/London`, `Asia/Kolkata` ([full list](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones)). **Set it:** the server decides what "today" and "this month" are, and without it the month rolls over hours early in the Americas. On macOS, `readlink /etc/localtime` prints yours at the end of the path; on Linux, `timedatectl show -p Timezone --value` does.
- **Keep a copy of `APP_ENCRYPTION_KEY` somewhere safe** (a password manager is ideal). If it is lost, saved Plaid keys and two-factor secrets cannot be read again.
- Every other setting is optional. The README's [table of settings](../README.md#every-setting-you-may-need-to-change) explains each one. Leave `PLAID_*` blank to start; you can add bank keys later.

On Windows, make sure the file really is called `.env` and not `.env.txt`: `Get-ChildItem -Force` lists it.

### Step 4. Start MoneyMan

```bash
docker compose up -d
```

The first start downloads the image, then starts two containers: the backend (the app) and a backup container (a nightly backup of the database). Watch it come up:

```bash
docker compose logs -f backend
```

When you see `Application startup complete`, press Ctrl+C (this only stops the log view, not MoneyMan).

Your data now appears next to the compose file: `data/` (the database), `backups/` (nightly copies) and `logs/`.

---

## Part 3. Open it, and connect your phone

### On the computer

Open <http://localhost:2222/> in a browser. Sign in as `admin` with the password you set in `BOOTSTRAP_ADMIN_PASSWORD` (if you left it blank, a random one-time password was generated and printed once in the backend's start-up log: `docker compose logs backend`). You are asked to choose a new password straight away. The rest of the first-run steps are in the README's [First sign-in and the phone app](../README.md#first-sign-in-and-the-phone-app).

If `localhost:2222` does not load, see [Problems](#problems).

### Find the computer's address on your network

Your phone cannot use `localhost` (that means "this phone"). It needs the computer's address on your Wi-Fi, which looks like `192.168.1.23`.

- **Windows:** run `ipconfig`. Under **Wireless LAN adapter Wi-Fi** (or **Ethernet adapter** if it is on a cable), read **IPv4 Address**. Ignore adapters named *vEthernet*, *WSL* or *Docker*.
- **macOS:** run `ipconfig getifaddr en0` for Wi-Fi (if it prints nothing, try `en1`). Or: System Settings → Wi-Fi → **Details** next to your network.
- **Linux:** run `hostname -I` and take the first address.

### Let the phone in (firewall)

- **Windows:** the Wi-Fi network must be set to **Private** (Settings → Network & internet → Wi-Fi → your network → *Network profile type* → **Private**). Then open PowerShell **as administrator** (right-click PowerShell → *Run as administrator*) and allow the port:

  ```powershell
  New-NetFirewallRule -DisplayName "MoneyMan" -Direction Inbound -Protocol TCP -LocalPort 2222 -Action Allow -Profile Private
  ```

- **macOS:** if the firewall is on (System Settings → Network → Firewall) and asks whether **Docker** may accept incoming connections, choose **Allow**.
- **Linux:** Docker opens the port by itself, and it is reachable even with `ufw` enabled. No step is needed.

If you changed `MONEYMAN_PORT` in `.env`, use that number instead of 2222 everywhere.

### Connect the phone

1. Put the phone on the **same Wi-Fi** as the computer. (A "guest" network usually cannot talk to your other devices.)
2. In the phone's browser, open `http://192.168.1.23:2222/api/version` (your address). You should see a short piece of text with a version number. If not, see [Problems](#problems).
3. Install the Android app from the repository's **Releases** page and, when it asks for the **server address**, enter `http://192.168.1.23:2222`.

**Give the computer a fixed address.** Routers hand out addresses that can change, and then the phone's saved address stops working. In your router's settings, find "DHCP reservation" (or "static lease" or "address reservation") and reserve the computer's current address for it. Router menus differ; search for your router's model plus "DHCP reservation".

**Away from home?** This setup works only on your own network. To use the app anywhere, install a VPN such as [Tailscale](https://tailscale.com/) on the computer and the phone, and use the computer's Tailscale address as the server address. Putting MoneyMan on the open internet needs HTTPS: see [`INSTALLATION.md`, section 8](INSTALLATION.md#8-https).

---

## Part 4. Start it automatically when the computer starts

MoneyMan's containers are set to `restart: unless-stopped`, so **whenever Docker is running, MoneyMan starts by itself**. All you have to arrange is that Docker starts when the computer does.

### Linux: starts at power-on, no sign-in needed

Docker Engine is a system service. Check it is enabled:

```bash
systemctl is-enabled docker
```

It should print `enabled`. If not: `sudo systemctl enable docker containerd`. That is all: after a reboot MoneyMan is back within a minute, before anyone logs in.

### Windows: starts when you sign in

1. Open **Docker Desktop**, click the gear icon (**Settings**) → **General**.
2. Tick **Start Docker Desktop when you sign in to your computer**. Click **Apply**.

Docker Desktop starts when a user signs in, not at power-on. After a restart (a Windows Update will do one), MoneyMan comes back as soon as you sign in. For a computer nobody sits at, you can make Windows sign in by itself: press Windows+R, type `netplwiz`, untick *Users must enter a user name and password to use this computer*, and enter your password. (If that box is missing, open Settings → Accounts → Sign-in options and turn off *For improved security, only allow Windows Hello sign-in for Microsoft accounts*.) Only do this on a computer that is physically safe, since anyone who switches it on gets in. Also set **active hours** (Settings → Windows Update → Advanced options) so updates do not restart it in the middle of the day.

### macOS: starts when you sign in

1. Open **Docker Desktop** → **Settings** (gear icon) → **General**.
2. Tick **Start Docker Desktop when you sign in to your computer**.

Like Windows, this starts at sign-in, not at power-on. After a restart the Mac sits at the login screen until someone signs in. To sign in automatically: System Settings → Users & Groups → **Automatically log in as** your user. This is not available while **FileVault** disk encryption is on. Whether to turn FileVault off for an always-on Mac is your choice: it is a real trade-off with theft protection, and many people prefer to leave FileVault on and sign in by hand after the rare restart.

### Check that it works

Restart the computer. Sign in if you need to. Wait one to two minutes, then open <http://localhost:2222/> on the computer and the phone address from Part 3. If it loads, you are done.

> **If you locked your Plaid secret with a passphrase** (README option B), MoneyMan asks the admin for the passphrase after every restart, which now includes every time the computer restarts. Until you type it in the app, bank syncing is paused.

---

## Part 5. Stop the computer from going to sleep

A sleeping computer cannot answer your phone. Set it to stay awake **while plugged in** (the screen can still turn off).

### Windows

- Settings → System → **Power & battery** → **Screen, sleep & hibernate timeouts** → set **When plugged in, put my device to sleep after** to **Never**.
- Closing the lid: Control Panel → Hardware and Sound → Power Options → **Choose what closing the lid does** → set **When I close the lid** to **Do nothing** under *Plugged in*.

### macOS

- System Settings → **Battery** → **Options** → turn on **Prevent automatic sleeping on power adapter when the display is off** (on older versions: System Settings → *Energy Saver* → *Prevent automatic sleeping when the display is off*).
- A MacBook sleeps when you close the lid unless an external display and keyboard are attached. Leave the lid open and turn the screen brightness down. Advanced: `sudo pmset -a disablesleep 1` stops lid-close sleep (undo it with `sudo pmset -a disablesleep 0`). Never put a running MacBook in a bag: it gets hot.

### Linux

- Desktop: Settings → **Power** → set **Automatic suspend** to off for *plugged in*.
- Closing the lid: run `sudo nano /etc/systemd/logind.conf`, set these two lines (remove any leading `#`), save, then reboot:

  ```
  HandleLidSwitch=ignore
  HandleLidSwitchExternalPower=ignore
  ```

---

## Everyday commands, updates and backups

Run these from the MoneyMan folder.

| Task | Command |
|---|---|
| Is it running? | `docker compose ps` |
| See the log | `docker compose logs -f backend` (Ctrl+C to leave) |
| Stop MoneyMan (keeps your data) | `docker compose stop` |
| Start it again | `docker compose up -d` |
| Restart it | `docker compose restart` |
| **Update to the newest release** | `docker compose up -d` (it re-downloads `:latest` first; database changes are applied automatically) |

A container you stopped by hand stays stopped after a reboot; `up -d` starts it again and it will resume its automatic starts.

**Backups.** The backup container copies the database into `backups/` every night and keeps 30 days. That protects you from mistakes, not from losing the computer. Regularly copy the whole MoneyMan folder's `backups/` folder, plus your `.env` file, to a USB drive or another computer. To restore: [`INSTALLATION.md`, section 11](INSTALLATION.md#11-backups).

**Update the app on the phone too.** After a server update, the app offers its own update from inside (Android always asks you to confirm the install). Update the server first, then the app.

---

## Problems

**`docker: command not found`, or "Cannot connect to the Docker daemon".**
Windows and macOS: Docker Desktop is not running. Open it and wait for "engine running". Linux: `sudo systemctl start docker`, and check you logged out and in again after `usermod`, or put `sudo` before the command.

**`localhost:2222` does not load.**
Run `docker compose ps`: both containers should say *running* (or *Up*). If the backend keeps restarting, read why with `docker compose logs backend`. The usual cause is a blank `JWT_SECRET_KEY` or `APP_ENCRYPTION_KEY` in `.env`: fill it in and run `up -d` again.

**"port is already allocated" or "address already in use".**
Another program uses 2222. Add `MONEYMAN_PORT=2223` (or any free number) to `.env`, run `up -d` again, and use that number in every address and in the Windows firewall rule.

**It loads on the computer but not on the phone.**
Check, in this order: the phone is on the same Wi-Fi (not guest, not mobile data); the address is the computer's current one; on Windows the network is **Private** and the firewall rule exists; the computer is awake. Test in the phone's browser with `http://<address>:2222/api/version`.

**"denied" or "unauthorized" when pulling `ghcr.io/taisamaa/moneyman2`.**
If you run your own copy of the project, make the package public in its GitHub settings. Otherwise open an issue on the repository.

**Windows or macOS: the log says "permission denied" or "unable to open database file".**
Docker Desktop shares folders with the computer in a way that can confuse file permissions. As a fallback, run MoneyMan as the container's root user: add the line `MONEYMAN_RUN_AS_ROOT=1` to `.env` (change the existing `MONEYMAN_RUN_AS_ROOT=0`), then run `docker compose up -d` again.

**It works, but after a reboot nothing is running.**
Docker did not start. Windows and macOS: tick *Start Docker Desktop when you sign in* (Part 4) and sign in. Linux: `systemctl is-enabled docker` must say `enabled`.

**The month changes at the wrong time.**
`TZ` in `.env` is unset or wrong. Fix it and run `up -d` again.

**Everything else:** [`INSTALLATION.md`, section 14](INSTALLATION.md#14-troubleshooting).
