# Installation guide

How to run MoneyMan on your own server: set up the backend, create accounts and connect the Android app. You need a Linux host with Docker, and an Android phone for the app. No server? A Windows, Mac or Linux laptop works too; follow [RUN_ON_A_LAPTOP.md](RUN_ON_A_LAPTOP.md) instead.

To run the backend for development, see the [README](../README.md).

## Contents

1. [How it fits together](#1-how-it-fits-together)
2. [Prerequisites](#2-prerequisites)
3. [Get the files](#3-get-the-files)
4. [Configure](#4-configure)
5. [The web app](#5-the-web-app)
6. [Start it](#6-start-it)
7. [First sign-in and users](#7-first-sign-in-and-users)
8. [HTTPS](#8-https)
9. [Plaid (optional)](#9-plaid-optional)
10. [The Android app](#10-the-android-app)
11. [Backups](#11-backups)
12. [Day-to-day](#12-day-to-day)
13. [Updating](#13-updating)
14. [Troubleshooting](#14-troubleshooting)
15. [Security notes](#15-security-notes)
16. [A second instance](#16-a-second-instance)

## 1. How it fits together

One backend container serves everything on a single port:

- the REST API under `/api`
- the web app at `/`, the same Flutter app as the Android one, in a browser (the published image includes it)
- interactive API docs at `/docs`

A second small container takes a database backup every night. Both are defined in `docker-compose.yml`. The Android app is separate: you install it on a phone and point it at your server.

There's no separate admin panel. The admin sees extra options (user management, backups, logs, restart) under **Settings → Administration**, and **Ledgers** in the menu.

## 2. Prerequisites

- A Linux host your phone can reach. A server on your home network is enough if you only use the app at home or over a VPN. Anything reachable from the internet needs [HTTPS](#8-https).
- Docker Engine and the Compose plugin (`docker compose version` should print a version).
- An Android 7.0 (API 24) or newer phone. There's no iOS build; you'd have to build from `frontend/` yourself.
- Optional: a Flutter SDK (3.47) if you want to build the web app or the APK yourself.
- Optional: a free [Plaid developer account](https://dashboard.plaid.com/signup) to link banks. Without it, you can type transactions in or import statements (CSV, OFX, PDF).

## 3. Get the files

You only need `docker-compose.yml` and `.env.example` from the repository. Cloning gets you both:

```bash
git clone https://github.com/taisamaa/moneyman2.git
cd moneyman2
git checkout v0.1.0   # a release tag; stay on main for the latest release
```

## 4. Configure

The compose file takes every setting from a `${VAR}`. With plain `docker compose`, copy the example and fill it in (Compose reads a `.env` next to the compose file):

```bash
cp .env.example .env
```

With Portainer, skip the file and paste the same `KEY=VALUE` pairs into the stack's **Environment variables**.

Generate the two required secrets:

```bash
# JWT_SECRET_KEY: signs login sessions
python3 -c "import secrets; print(secrets.token_urlsafe(48))"

# APP_ENCRYPTION_KEY: encrypts Plaid tokens, Plaid key sets, two-factor secrets and the SMTP password
python3 -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
```

Without Python, run either command in the image instead: `docker run --rm ghcr.io/taisamaa/moneyman2:latest python -c "..."`.

**Keep a copy of `APP_ENCRYPTION_KEY` in a password manager.** If you lose or change it, every saved Plaid key, linked bank token and two-factor secret becomes unreadable.

Also set these:

```env
JWT_SECRET_KEY=<first output>
APP_ENCRYPTION_KEY=<second output>
TZ=America/Los_Angeles
BOOTSTRAP_ADMIN_PASSWORD=<a strong password>
```

`TZ` matters. A container runs in UTC, and the server decides what "today" and "this month" are, so without it the month rolls over hours early in the Americas. Use an IANA name for where you live (`Europe/London`, `Asia/Kolkata`). `timedatectl show -p Timezone --value` prints your host's. If you leave `BOOTSTRAP_ADMIN_PASSWORD` blank, a random one is generated (see [step 7](#7-first-sign-in-and-users)).

Never commit `.env`; `.gitignore` already excludes it.

### Environment variable reference

Required:

| Variable | Purpose |
|---|---|
| `JWT_SECRET_KEY` | Signs login sessions. No default. The server logs a warning at start-up if it's shorter than 32 characters |
| `APP_ENCRYPTION_KEY` | Encrypts secrets in the database. No default |

Optional:

| Variable | Default | Purpose |
|---|---|---|
| `TZ` | `UTC` | Server time zone (see above). An unknown name falls back to UTC with a warning in the log |
| `PUBLIC_BASE_URL` | blank | The address people reach the server at, such as `https://money.example.com`, with no trailing slash and no path. Emailed invite and reset links are built from it. **Set it on any server reachable from outside your network.** Left blank, password-reset emails aren't sent at all, because the link would otherwise come from the request's `Host` header, which a caller can forge |
| `FORWARDED_ALLOW_IPS` | `127.0.0.1` | Address of a reverse proxy whose `X-Forwarded-For` header to trust, so the sign-in rate limit sees real client addresses. Comma-separated. Leave it alone when nothing sits in front. Never use `*` while the port is also reachable directly |
| `MONEYMAN_PORT` | `2222` | Host port the server is published on. The app's address is `http://<host>:<port>` |
| `BOOTSTRAP_ADMIN_USERNAME` | `admin` | First account, created on first start-up when the database has no users |
| `BOOTSTRAP_ADMIN_PASSWORD` | blank | Its password. Blank generates a random one-time password and logs it once |
| `CAREFREE_MAX_FUNDS_PER_USER` | `0` | How many Carefree funds one member may create in a ledger (`0` is no limit) |
| `BACKUP_RETENTION_DAYS` | `30` | Days of nightly backups to keep |
| `MAX_UPLOAD_MB` | `10` | Largest statement or CSV an import accepts. Larger gets a `413` |
| `MONEYMAN_RUN_AS_ROOT` | `0` | Set to `1` to run the containers as root. By default they run as an unprivileged user (uid 10001) that takes ownership of its data, backup and log folders at start-up, so no manual `chown` is needed |
| `PLAID_ENV` | `sandbox` | `sandbox` or `production`. Must match the keys below. Anything else is refused when Plaid is used ([step 9](#9-plaid-optional)) |
| `PLAID_CLIENT_ID`, `PLAID_SECRET` | blank | The Plaid keys for the default ledger |
| `PLAID_SECRET_ENC` | blank | The Plaid secret locked with a passphrase, used instead of `PLAID_SECRET` ([step 9](#locking-the-plaid-secret-with-a-passphrase)) |
| `PLAID_SYNC_ENABLED` | `false` | Sync linked banks on a timer |
| `PLAID_SYNC_INTERVAL_MINUTES` | `30` | How often, when sync is enabled |
| `PRICE_API_PROVIDER`, `PRICE_API_KEY`, `PRICE_API_KEY_FALLBACK` | `finnhub`, blank, blank | Stock and fund prices for the Invest tab. A free key from [finnhub.io](https://finnhub.io/register) allows 60 requests a minute. You can also set the key per user in **Settings → Market data**. Without one, you can still enter prices by hand |

## 5. The web app

The published image already includes the web app, so for a normal deploy you can skip this section. If you build the backend image yourself (for example for [a second instance](#16-a-second-instance)), build the web app first and copy it in. `docker build` doesn't build it:

```bash
cd frontend
flutter pub get
flutter build web --no-web-resources-cdn -t lib/main.dart -o build/web_app
cp -r build/web_app ../backend/web_app
```

The server serves the web app at `/` only if `backend/web_app/` exists. Without it the API and phone app still work, but `/` shows nothing useful.

## 6. Start it

The release process publishes the image to `ghcr.io/taisamaa/moneyman2` as `:latest` and `:vX.Y.Z`. To choose when you update, pin a version tag in `docker-compose.yml` instead of `:latest`.

```bash
docker compose up -d
```

This starts the backend and backup containers. Both services have `pull_policy: always`, so `up -d` fetches the current image first. With Portainer, deploy the stack, and use **Update the stack** later.

Check it:

```bash
docker compose logs backend --tail 50
curl http://localhost:2222/api/version
```

The log should show the migrations and then `Application startup complete`. The `curl` should return JSON with the API and app versions. The server listens on host port `2222`, which maps to port 8000 in the container. Change `MONEYMAN_PORT` if 2222 is taken.

## 7. First sign-in and users

Sign in as `admin` (or your `BOOTSTRAP_ADMIN_USERNAME`) with your `BOOTSTRAP_ADMIN_PASSWORD`. If you left that blank, find the one-time password in the backend log, in a line that starts "No BOOTSTRAP_ADMIN_PASSWORD set" (it's also in `./logs/app.log`):

```bash
docker compose logs backend | grep "one-time password"
```

You can sign in from the Android app ([step 10](#10-the-android-app)) or from a browser at `http://<your-server>:2222/`. Every new account has to change its password before doing anything else, and that includes this one. You can turn on two-factor sign-in under **Settings → Two-factor authentication**.

**Users.** Under **Settings → Administration → Manage users** you can:

- **Create an account** (person-add icon). The person gets a temporary password, shown once, and must change it at first sign-in.
- **Send an invite** (QR icon). Better when they can scan a code or tap a link, because they choose their own username and password and you don't pass a password around. Invites are single-use, expire after 72 hours and can be revoked. You pick which ledgers the person joins; with none picked, they join the default one.
- **Reset a password, deactivate a user, or hand over the admin role.** There is only ever one admin. **Make admin** passes the role on, and you become a regular user.

An invite gives you a QR code and a plain link. The QR code is for a phone that already has MoneyMan installed; it also carries your server's address, so it works on a phone that hasn't been pointed at your backend yet. The link opens a page with "Open MoneyMan" and "continue in your browser" options, or the person can paste it under **Have an invite link?** on the sign-in screen. To email invites and password resets, set up SMTP under **Settings → Administration → Instance → Email (SMTP)**, and set `PUBLIC_BASE_URL`.

**Ledgers.** A ledger holds the accounts, spending and budgets that a group shares. Everyone in it sees everything in it; nobody else sees any of it. A fresh install has one, called **Default**, and every new user joins it. That's all a single household needs.

To keep two groups apart on one server, such as your household and your parents', open **Menu → Administration → Ledgers**, create a ledger and add its people. A new ledger starts empty. Someone removed from their last ledger can still sign in, and can ask to join one; you approve requests in the same place. As admin you manage ledgers and membership, but you can't see inside a ledger unless you add yourself. More in [LEDGERS.md](LEDGERS.md).

## 8. HTTPS

The server speaks plain HTTP. That's fine on a trusted home network or a VPN (Tailscale, WireGuard), but not for anything on the internet: passwords and financial data would cross the network unencrypted. Put a reverse proxy that handles TLS in front. [Caddy](https://caddyserver.com/) is the least work, and gets and renews certificates itself:

```
money.example.com {
    reverse_proxy localhost:2222
}
```

Then point the app and your browser at `https://money.example.com`, and set `PUBLIC_BASE_URL` to the same address and `FORWARDED_ALLOW_IPS` to the proxy's address.

## 9. Plaid (optional)

Bank linking is optional. Without it you can type transactions in or import statements.

Plaid keys belong to **ledgers**, and the admin decides which ledger uses which:

- The **default ledger** uses `PLAID_CLIENT_ID`, `PLAID_SECRET` and `PLAID_ENV`, unless the admin gives it a key set in the app.
- **Any other ledger** has no Plaid until the admin adds a key set (**Menu → Administration → Ledgers → Plaid keys**) and assigns it. Ledgers that share a key set share its connection quota.
- A linked bank keeps using the keys it was linked with. A key set can't be deleted while a ledger or a linked bank uses it.

A ledger with no keys can't connect a bank, and its members are pointed at statement import.

### Setting up

1. Sign up at [dashboard.plaid.com](https://dashboard.plaid.com/signup) and copy your **Client ID** and **Sandbox secret**. Sandbox is free and uses fake banks.
2. Enter them as `PLAID_ENV=sandbox`, `PLAID_CLIENT_ID` and `PLAID_SECRET` in `.env`, then run `docker compose up -d` again (a restart picks up the change). Or, as the admin, add them as a key set under **Plaid keys** in the app, which needs no restart and records the environment with the keys.
3. In **Settings**, connect a bank under **Expense accounts (Plaid)**, or a brokerage under **Investment accounts (Plaid)**. The section decides what Plaid asks for and which accounts are offered. In Sandbox, search for "Platypus" and sign in with `user_good` / `pass_good`.
4. For real banks, apply for **Production** access in the Plaid dashboard. Then change `PLAID_ENV` to `production` and replace the secret with your production one, both together: the environment must match the keys, and anything other than `sandbox` or `production` is refused. **Settings → Administration → Instance** counts your production connections against 10, the free allowance the app assumes; check your own Plaid plan.
5. For timed syncing, set `PLAID_SYNC_ENABLED=true` and restart. Otherwise banks sync when you ask.

### Synced or by hand

Each linked account is either **Synced** or **By hand**, and you choose per account under **Settings → Accounts & syncing**. A synced account's data comes from the bank and can't be typed into. A by-hand account keeps its bank link and history, but syncing skips it, and you can edit it like any hand-kept account. Switching back to Synced shows what would change first and lets you merge your typed lines with the bank's.

Synced checking, savings and investment accounts count toward net worth. Synced credit cards and loans don't; they feed the Expenses tab only.

### Brokerage accounts

Brokerage, 401k and IRA accounts appear in the **Invest** tab and in net worth, priced by Plaid, and refresh on every sync. This needs Plaid's **Investments** product enabled for your Plaid account. A bank linked before investments were requested shows an **Enable investments** button in its Settings row. That re-opens Plaid once and doesn't use up another connection.

Plaid doesn't send per-lot purchase dates, so synced accounts show value, cost basis and gain where the brokerage reports one, allocation, dividends and interest, and net contributions, rather than lot-based figures. In a *taxable* brokerage account, the cash-sweep money-market fund (such as SPAXX or FDRXX) is split out into its own read-only "<Brokerage> HYSA" account with its own balance and activity, and left out of the brokerage's holdings so nothing is counted twice. IRA and 401k accounts keep theirs inside.

### History length

New bank connections ask Plaid for its maximum of 730 days of transactions. That's fixed when the bank is linked: a bank linked earlier keeps its original window (Plaid's default is 90 days) unless you disconnect and re-link it, which uses another connection. Anything older has to come from imported statements.

### Locking the Plaid secret with a passphrase

`APP_ENCRYPTION_KEY` sits in the same environment as the secrets it protects, so it can't hide the Plaid secret from someone who can read your compose file or Portainer stack. To keep the secret out of plain text there, lock it with a passphrase:

```bash
docker run --rm -it ghcr.io/taisamaa/moneyman2:latest python scripts/encrypt_plaid_secret.py
```

It asks for the secret and a passphrase (at least 8 characters, asked twice, never stored) and prints one line:

```env
PLAID_SECRET_ENC=mm1.<salt>.<locked secret>
```

Put that line in `.env` or the Portainer variables, leave `PLAID_SECRET` empty, and set `PLAID_CLIENT_ID` and `PLAID_ENV`. The server then starts with Plaid **locked**: sign in as admin, open **Menu → Administration → Ledgers → Plaid keys** and type the passphrase under **Server Plaid key is locked**. The unlocked secret lives in memory only, so every restart locks it again. Until you unlock it, the default ledger can't link or sync banks. Five wrong passphrases in a row pause unlocking for a minute.

This protects the secret from anyone who only reads your configuration, not from someone who also has your passphrase. The simpler option is to leave `PLAID_*` blank and enter the keys under **Plaid keys** in the app, where they're stored encrypted in the database.

## 10. The Android app

Get the APK from the project's GitHub Releases page, or build it:

```bash
cd frontend
flutter pub get
flutter build apk --release --flavor prod -t lib/main.dart
# frontend/build/app/outputs/flutter-apk/app-prod-release.apk
```

Copy it to the phone and install it. You'll need to allow installs from your file manager or browser, because it isn't on the Play Store.

On first launch:

1. Enter your server's address, for example `https://money.example.com` or `http://192.168.1.50:2222`. The app checks the server is compatible first.
2. Sign in. Set a new password if you were given a temporary one, and enter your authenticator code if two-factor is on.
3. Set a 4-digit PIN. Biometric unlock is optional. The PIN locks the app on this phone only; it isn't your account password.

Repeat on each member's phone.

Prefer a browser? The web app at `http://<your-server>:2222/` works with the same sign-in and PIN.

Release APKs are signed with whatever key `frontend/android/key.properties` points at. Without that file, they use the debug key, which has a publicly known password. Android and the in-app updater trust an update only if it has the same key as the installed app, so the key is what protects you from a forged update. For a server other people use, make your own:

```bash
keytool -genkeypair -v -keystore ~/moneyman-release.jks -alias moneyman -keyalg RSA -keysize 4096 -validity 36500
```

```properties
# frontend/android/key.properties (git-ignored; never commit it)
storeFile=/home/you/moneyman-release.jks
storePassword=...
keyAlias=moneyman
keyPassword=...
```

Back up the `.jks` file and its passwords. If you lose them, nobody can update the app; they can only reinstall. A phone with the app signed by the debug key has to uninstall and reinstall once to move to the new key.

## 11. Backups

**Automatic.** The backup container backs up the database every 24 hours, using SQLite's online backup, which is safe on a live database. It deletes backups older than `BACKUP_RETENTION_DAYS`. Backups land in `./backups` next to the compose file.

**From the app.** **Settings → Administration → Instance → Backups → Back up now** takes one on demand, and each backup in the list has a **Restore** button. A restore first takes a safety copy of the live database, then restarts the server so it picks up the restored data.

**From the command line**, if the app is unreachable:

```bash
# list backups
docker compose run --rm backend python scripts/restore_db.py

# restore one
docker compose stop backend
docker compose run --rm backend python scripts/restore_db.py --from ledger_persistence-20260101-070000.db
docker compose start backend
```

`./backups` and `./data` are ordinary folders on the host. Copy them somewhere off the server too; if the server is lost with the only copies, so is your data.

## 12. Day-to-day

**Settings → Administration → Instance** shows backend health (database, disk, uptime), backups, recent logs with a level filter, and a restart button. It also holds the email settings. From the command line:

| Task | Command |
|---|---|
| Logs | `docker compose logs backend` |
| Restart | `docker compose restart backend` |
| Health | `GET /api/admin/health` with an admin token |

The restart button makes the process exit, and Docker's `restart: unless-stopped` brings it back in a few seconds. The backend has no access to the Docker socket, on purpose.

## 13. Updating

```bash
git pull
docker compose up -d
```

`git pull` brings in changes to the compose file and scripts, and `up -d` pulls the current image. If you pinned a version tag, change it first. With Portainer, **Update the stack**.

Database migrations run on start-up and keep your data. The web app is part of the image, so it updates with the server.

**Before you update, check four things.**

- **Take a backup** (**Instance → Back up now**, or copy the `./data` folder). A newer image upgrades the database when it starts, and an older image can't open it afterwards, so going back means restoring that copy.
- **Keep the same secrets.** `APP_ENCRYPTION_KEY` (or `PLAID_TOKEN_ENCRYPTION_KEY`, if that is the name your install has always used) and `JWT_SECRET_KEY` must be the values you already have. A different encryption key makes saved Plaid tokens, key sets and two-factor secrets unreadable. If you mistype it, nothing is lost: put the right one back and restart.
- **Keep the same data folders.** The compose file uses `./data`, `./backups` and `./logs` next to itself. If you changed those to absolute paths (as Portainer needs), change them again in any new copy of the file, or the server starts on an empty database. Your old one is untouched, so point it back and restart.
- **Keep `PLAID_ENV` matching your keys:** `production` or `sandbox`, nothing else.

The Android app updates from your server: the release step puts the production APK in the image, and **Settings → Update the app** installs it. The app also checks about once a day, and you can turn that off there. Android asks for confirmation each time, and your sign-in and PIN stay. Android only installs an update signed with the same key as the installed app (see [step 10](#10-the-android-app)). The dev app (see below) never updates itself this way.

## 14. Troubleshooting

**The phone can't reach the server, but `curl` works on the server.** Almost always a firewall or router issue. Check that the host port (2222 by default) is open to where the phone connects from.

**You lost the first admin password.** The generated one-time password is logged only on the first start. If you've already changed the password and forgotten it, there's no recovery path short of editing the database by hand, so keep it in a password manager.

**A non-admin doesn't see Administration.** That's expected. The backend checks `is_admin` on every one of those actions as well.

**The restart button looks like it hung.** The process exits mid-response, so the call often looks like a network error even when it worked. Wait a few seconds; `/api/version` answering means it's back.

**The web app is blank at `/`.** The image has no web app, which happens when you built it yourself without [step 5](#5-the-web-app). The API and phone app work regardless.

**"denied" when pulling `ghcr.io/taisamaa/moneyman2`.** If you run your own copy of the project, make the package public in its GitHub settings.

**"permission denied" or "unable to open database file" on Docker Desktop (Windows or Mac).** Folder sharing can confuse file permissions. Run as root instead: set `MONEYMAN_RUN_AS_ROOT=1` in `.env` and run `docker compose up -d` again.

## 15. Security notes

- **HTTP by default.** See [step 8](#8-https).
- **CORS** allows all origins, with credentials off. There are no cookies to protect, only bearer tokens, which browsers don't attach on their own.
- **Secrets.** Treat `JWT_SECRET_KEY` and `APP_ENCRYPTION_KEY` like a database password, whether they live in `.env` or in Portainer. Never commit `.env`.
- **No open sign-up.** An account is created only by the admin, or by redeeming a single-use invite that expires after 72 hours.
- **Sign-in protection.** Sign-in is rate-limited per address and per account: 10 wrong passwords, or 10 wrong authenticator codes, lock that account's sign-in for 15 minutes. An authenticator code works once. Changing or resetting a password signs out every other device, and reusing a refresh token that was already rotated signs the account out everywhere. Passwords need at least 8 characters and can't be a very common one or the username. A new or reset account can do nothing but change its temporary password.
- **Emailed links** are built only from `PUBLIC_BASE_URL`. Without it, reset emails aren't sent, and the log says so.
- **Unprivileged container.** The backend runs as uid 10001, not root (see `MONEYMAN_RUN_AS_ROOT`).
- **App PIN.** The 4-digit lock is a convenience lock on the phone: five wrong tries lock it for a cooldown, and the phone's secure storage holds it. The server doesn't enforce it, and it isn't a substitute for your password.
- **Restart.** The backend can only exit its own process. It can't control Docker.

## 16. A second instance

To try Plaid Sandbox or a new build without touching real data, run a second copy next to your real one. Put `docker-compose.yml` and a new `.env` in another folder (or make another Portainer stack), and in that `.env`:

- set a different `MONEYMAN_PORT`, such as `2223`;
- generate its own `JWT_SECRET_KEY` and `APP_ENCRYPTION_KEY`, and never reuse the real ones;
- set `PLAID_ENV=sandbox` and your Plaid **Sandbox** client ID and secret.

The folder (or stack) name keeps the containers apart, and the `./data`, `./backups` and `./logs` folders sit inside it, so nothing is shared. Start it the same way (`docker compose up -d`) and point a phone at its port.

The Android project has two flavors that install as separate apps, so one phone can hold both:

```bash
cd frontend
flutter build apk --release --flavor prod -t lib/main.dart   # "MoneyMan"     -> app-prod-release.apk
flutter build apk --release --flavor dev  -t lib/main.dart   # "MoneyMan Dev" -> app-dev-release.apk
```

Point MoneyMan Dev at the second instance's port on its first launch. The two apps share no settings. Both use the `moneyman://` scheme for invite links, so with both installed, tapping an invite asks which one should open it. The dev app never updates itself from a server.
