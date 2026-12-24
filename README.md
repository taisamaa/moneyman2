# MoneyMan

A self-hosted personal finance app: your accounts, spending, budgets, goals and investments on a server you run, with an Android app and a web app on top. **FastAPI** + SQLite backend, **Flutter** frontend, optional **Plaid** bank-linking. Nothing leaves your own network unless you turn on Plaid or price lookups. (One small exception: the web app may fetch a fallback font from Google if a name contains emoji or a non-Latin script, which the bundled fonts cannot draw.)

This repo was built using AI

- [What it does](#what-it-does)
- [Statement upload: which banks read](#statement-upload-which-banks-read)
- [No home server? Run it on a laptop or PC](#no-home-server-run-it-on-a-laptop-or-pc)
- [Install it (Docker Compose)](#install-it-docker-compose)
- [Install it with Portainer](#install-it-with-portainer)
- [Every setting you may need to change](#every-setting-you-may-need-to-change)
- [Plaid: three ways to give it your keys](#plaid-three-ways-to-give-it-your-keys)
- [First sign-in and the phone app](#first-sign-in-and-the-phone-app)
- [Updating, backups, HTTPS](#updating-backups-https)
- [Developing](#developing)

---

## What it does

- **Accounts and goals.** Named accounts; goals ("buckets") that earmark money, route incoming deposits by percentage and can have a ceiling; retirement goals that total their linked accounts.
- **Spending.** Transactions entered by hand, imported from a **statement** (PDF, CSV, OFX/QFX) or synced from a bank through Plaid; automatic categories; budgets; a MoneyMap of where money went; expenses spread over several months; shared expenses and repayments; Carefree funds (a monthly allowance that is allowed to go negative and recover; you can also add money to one from an income stream, and what is set aside counts as a Carefree expense in the monthly budget).
- **Statement upload.** A PDF statement is read into transactions and **checked against the statement's own opening and closing balances**. The preview says whether it adds up, and a statement that does not add up needs your confirmation before it is imported. Some banks' layouts read and add up, many do not (the reader says so instead of guessing; [the full list is below](#statement-upload-which-banks-read)), and CSV/OFX always work.
- **Investments.** Holdings with cost basis, gains, savings and retirement views; manual prices or live lookups.
- **Households.** Admin-created accounts (no public sign-up), several **ledgers** on one server (a household, parents, a business) that never see each other, optional two-factor sign-in, app PIN and fingerprint lock.
- **Runs anywhere Docker does.** One container, one SQLite file, nightly backups. The web app is served by the same container.

More: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), [`docs/API.md`](docs/API.md), [`docs/LEDGERS.md`](docs/LEDGERS.md), and the complete deployment guide [`docs/INSTALLATION.md`](docs/INSTALLATION.md).

---

## Statement upload: which banks read

A PDF is read from its page layout, so it does not depend on a bank-specific template, and the result is **checked against the statement's own printed opening and closing balances**. That check, not a hard-coded bank list, decides what you are told. To see how far it goes, the reader was run against **89 real example statements** from banks in the US, UK, Canada, Australia and elsewhere (about one per bank, downloaded by `backend/scripts/fetch_statement_samples.py`, never committed). Results as of this release:

**Reads and adds up (12).** The rows were read and they reproduce the statement's opening and closing balances, so the preview shows "Adds up to the statement" and you can import with confidence.
Bank of America, Bendigo Bank, BMO, Chase, Chime, DCU, First Direct, GO2bank, KeyBank, Prosperity Bank, Standard Chartered, Synovus.

**Reads, but does not add up (37).** Rows were found, but they do not reproduce the balances: a row is missing, doubled or has the wrong sign. The preview says so, lists lines it could not place, and **asks you to confirm** before importing. Check it against your statement, or use your bank's CSV/OFX export instead.
Ally, ANZ, Axis Bank, BOQ, Capital One, CIBC, CommBank, Commerce, Commerce Bank, Credit One Bank, Discover, Fifth Third Bank, Found, HSBC, Huntington, M&T Bank, Marcus, Merrick Bank, Metro Bank, NAB, NatWest, Navy Federal, Netspend, Regions Bank, Royal Bank of Scotland, Schwab, Scotiabank, Starling Bank, Suncorp, Synchrony Bank, Tangerine, U.S. Bank, USAA, Varo, Webster Bank, Wells Fargo, Westpac.

**Reads, but nothing to check against (28).** Rows were found, but the reader could not find an opening and closing balance on the statement, so there is nothing to check them against. The preview shows the rows with **no green or red check and does not ask you to confirm**, so compare them with your statement yourself before importing.
Absa, Bank of China, Barclays, BECU, Cash App, Citi, Citizens Bank, Comerica, Desjardins, Deutsche Bank, EQ Bank, Frost Bank, Green Dot, HSA Bank, IBC Bank, ING, Lloyds, Monzo, N26, Optum Bank, PNC Bank, RBC, Revolut, Simplii Financial, SoFi, TD Bank, Walmart MoneyCard, Woodforest National Bank.

**Nothing read (12).** No transactions could be found in the example (for example a layout the reader does not recognise, or a scanned PDF), so the import says so instead of guessing.
Associated Bank, ATB Financial, Bank of Scotland, Chase (paperless layout), First Citizens, Halifax, Impact Bank, Nationwide, PayPal, Santander, Truist, Wise.

What this does and does not tell you:
- It is **about one example per bank**. Your statement (another account type, a newer layout, several accounts on one PDF) can read better or worse than its bank's example. The balance check is what you can rely on, per statement.
- A bank in the first list can still produce a statement that does not add up, and one in the second can read fine; the preview always tells you which happened.
- **CSV and OFX/QFX exports** are the dependable route for any bank that offers them, including every bank above; they do not depend on the PDF reader.
- Plaid-linked accounts do not need statements; they sync from the bank.
- The list is kept honest by `backend/tests/statement_samples/`: when the reader changes, every sample must read at least as well as before. To re-run it yourself: `cd backend && python scripts/fetch_statement_samples.py && pytest tests/statement_samples`.

---

## No home server? Run it on a laptop or PC

Any computer can host MoneyMan: **Windows** (Intel, AMD or Snapdragon), **macOS** (Intel or Apple silicon) or **Linux**. The image is published for both Intel/AMD and ARM processors, and Docker picks the right one. The short version:

1. **Install Docker** (Docker Desktop on Windows and macOS, Docker Engine on Linux).
2. Make a folder, download `docker-compose.yml` and `.env.example` (saved as `.env`) into it, and fill in the two secrets, your time zone and the admin password.
3. `docker compose up -d`, then open `http://localhost:2222/`.
4. **Start Docker with the computer** (a setting in Docker Desktop on Windows and macOS; already the default on Linux). MoneyMan's containers come back on their own whenever Docker is running.
5. **Stop the computer sleeping** while plugged in, and give it a fixed address on your router so the phone always finds it.

The phone can only reach it while the computer is on and on the same Wi-Fi (or a VPN). Every step, with the exact commands and screens for each system, the firewall step, start-at-boot and troubleshooting: **[`docs/RUN_ON_A_LAPTOP.md`](docs/RUN_ON_A_LAPTOP.md)**.

---

## Install it (Docker Compose)

You need a machine that stays on (a home server, a small VPS, or [a laptop or PC](#no-home-server-run-it-on-a-laptop-or-pc)) with **Docker and the Compose plugin**. It is a single small container plus a backup container.

**1. Get the files.**

```bash
git clone https://github.com/taisamaa/moneyman2.git moneyman
cd moneyman
cp .env.example .env
```

(Without git, download just `docker-compose.yml` and `.env.example` from the repository and rename the second to `.env`. Nothing else is needed on the server: the image holds the app.)

**2. Make the two required secrets.** No Python is needed; the image has it.

```bash
docker run --rm ghcr.io/taisamaa/moneyman2:latest python -c "import secrets; print(secrets.token_urlsafe(48))"
docker run --rm ghcr.io/taisamaa/moneyman2:latest python -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
```

Paste the first line as `JWT_SECRET_KEY` and the second as `APP_ENCRYPTION_KEY` in `.env`. **Keep a copy of `APP_ENCRYPTION_KEY` somewhere safe:** if it is lost, every saved Plaid key and two-factor secret becomes unreadable.

**3. Set the rest.** Open `.env` and at least set `TZ` (your time zone, e.g. `America/Los_Angeles`: the server decides what "today" and "this month" are), and `BOOTSTRAP_ADMIN_PASSWORD`. Every field is explained in [the table below](#every-setting-you-may-need-to-change).

**4. Start it.**

```bash
docker compose up -d
docker compose logs -f backend     # wait for "Application startup complete", then Ctrl+C
```

The server is now at `http://<this machine's address>:2222/` (the web app) and `/docs` (the API). The database is created on first start in `./data`, backups in `./backups`, logs in `./logs`, all next to the compose file.

**5. Sign in** as described in [First sign-in and the phone app](#first-sign-in-and-the-phone-app).

> The image `ghcr.io/taisamaa/moneyman2` must be **public** on GitHub Container Registry for the server to pull it without logging in. If it is not, make the package public in its GitHub settings, or `docker login ghcr.io` on the server first.

---

## Install it with Portainer

The compose file has no `build:` line and no `env_file:`, so it works in Portainer as it is. Every setting is a `${VAR}` that Portainer fills from the stack's own environment variables.

1. **Stacks → Add stack.** Name it `moneyman`.
2. **Build method: Web editor** and paste the whole of `docker-compose.yml`. (Or choose *Repository*, enter your repository URL and the compose path `docker-compose.yml`.)
3. **Change the three volume paths to absolute folders on the host.** Portainer does not run the file from a folder you can see, so `./data` may end up somewhere you did not expect. In the `backend` service, and the same two for `backup`:

   ```yaml
   - /opt/moneyman/data:/app/data
   - /opt/moneyman/backups:/app/backups
   - /opt/moneyman/logs:/app/logs
   ```

   (In the `backup` service the data line ends in `:ro`, keep that.) You do not need to create the folders or set their owner: the container makes them and takes ownership at start-up.
4. **Environment variables → Advanced mode** and paste the contents of your filled-in `.env` (the same `KEY=VALUE` lines). Or add them one by one with *Add environment variable*. The required ones are `JWT_SECRET_KEY` and `APP_ENCRYPTION_KEY`; see [the table](#every-setting-you-may-need-to-change) for the rest.
5. **Deploy the stack.** When the backend and backup containers are both running, open `http://<server>:2222/`.
6. **Updating:** open the stack, **Update the stack**, and tick *Re-pull image* (the compose file already re-pulls `:latest` every time, so this is belt and braces).

A passphrase-locked Plaid secret (below) works the same in Portainer: it is just another environment variable, and its value has no characters Portainer or Compose treat specially.

---

## Every setting you may need to change

Everything is in `.env` (Compose) or the stack's environment variables (Portainer). Nothing is baked into the image. Only the first two are required.

| Setting | Default | What it does |
|---|---|---|
| `JWT_SECRET_KEY` | none, **required** | Signs sign-in sessions. Random text; see step 2. |
| `APP_ENCRYPTION_KEY` | none, **required** | Encrypts Plaid tokens, saved Plaid keys and two-factor secrets in the database. Never change it after you have data. |
| `TZ` | `UTC` | Your time zone as an IANA name (`America/New_York`, `Europe/London`, `Asia/Kolkata`). **Set it**, or the month rolls over hours early. |
| `BOOTSTRAP_ADMIN_USERNAME` | `admin` | The first account, created once on first start. |
| `BOOTSTRAP_ADMIN_PASSWORD` | blank, which means a random one-time password is generated and printed once in the backend's log | The first account's password. You are made to change it at first sign-in either way, but set a real one if the server can be reached by anyone else. |
| `MONEYMAN_PORT` | `2222` | The port on the host. The address people use is `http://<host>:<port>`. |
| `PUBLIC_BASE_URL` | blank | The address people reach the server at (`https://money.example.com`, no trailing slash). Invite and password-reset links are built from it. **Set it on any server reachable from outside your own network; password-reset emails are not sent without it.** |
| `FORWARDED_ALLOW_IPS` | `127.0.0.1` | The reverse proxy's address, if one sits in front, so the sign-in rate limit sees real addresses. Never `*` while the port is also open directly. |
| `PLAID_ENV` | `sandbox` | `sandbox` (Plaid's fake banks, free) or `production` (real banks, needs Plaid's approval). **It must match your keys**: change it and the secret together. Anything else is refused. |
| `PLAID_CLIENT_ID` | blank | Plaid client id for the default ledger. See [Plaid](#plaid-three-ways-to-give-it-your-keys). Not secret. |
| `PLAID_SECRET` | blank | Plaid secret in plain text (option C). Leave blank for options A and B. |
| `PLAID_SECRET_ENC` | blank | Plaid secret locked with a passphrase (option B), made by `scripts/encrypt_plaid_secret.py`. |
| `PLAID_SYNC_ENABLED` | `false` | Syncs linked banks in the background. Off means "Refresh" in the app only. |
| `PLAID_SYNC_INTERVAL_MINUTES` | `30` | How often the background sync runs. |
| `PRICE_API_PROVIDER`, `PRICE_API_KEY`, `PRICE_API_KEY_FALLBACK` | `finnhub`, blank, blank | Live stock and fund prices for the Invest tab (free key at finnhub.io). Without one, enter prices by hand. Also settable in the app. |
| `BACKUP_RETENTION_DAYS` | `30` | How many days of nightly database backups to keep. |
| `CAREFREE_MAX_FUNDS_PER_USER` | `0` (no limit) | How many Carefree funds one member may create. |
| `MAX_UPLOAD_MB` | `10` | The largest statement or CSV an import accepts. |
| `MONEYMAN_RUN_AS_ROOT` | `0` | Set `1` to run the containers as root. Only needed if Docker Desktop reports "permission denied" on the data folder. |

Also in the compose file itself, and worth a look before you deploy: the **image tag** (`:latest`, or pin `:v0.1.0` to control when you update), and the three **volume** lines (`./data`, `./backups`, `./logs`) if you want the data somewhere else.

More variables and the reasoning behind each are in [`docs/INSTALLATION.md`](docs/INSTALLATION.md#environment-variable-reference).

---

## Plaid: three ways to give it your keys

Plaid is **optional**. Without it you type transactions in or upload statements. If you want banks to link and sync, create a free account at [dashboard.plaid.com](https://dashboard.plaid.com) and copy your **client id** and **secret** from Developers → Keys (the Sandbox secret for testing). Then pick one:

**A. Enter them in the app. Nothing secret in your compose file or Portainer. Recommended.**
Leave all `PLAID_*` blank. Sign in as the admin and open **Menu → Administration → Ledgers → Plaid keys → +**, add the client id and secret and choose Sandbox or Production, then give the ledger that key set. They are stored encrypted in the database.

**B. Keep them in `.env`, with the secret locked by a passphrase.**
Run this on any machine with Docker (it asks for your secret and a passphrase; neither is shown or saved):

```bash
docker run --rm -it ghcr.io/taisamaa/moneyman2:latest python scripts/encrypt_plaid_secret.py
```

It prints one line, `PLAID_SECRET_ENC=mm1.…`. Put that line in `.env`, leave `PLAID_SECRET` empty, and set `PLAID_CLIENT_ID` and `PLAID_ENV`. After **every restart** the server starts with Plaid **locked**: sign in as the admin, open **Menu → Administration → Ledgers → Plaid keys**, type the passphrase and tap **Unlock**. The unlocked secret lives in the server's memory only; the passphrase is never stored. Until it is unlocked nothing syncs, and members see that the key is locked. Five wrong passphrases in a row pause unlocking for a minute.
What this does and does not protect: someone who can read your compose file, `.env` or Portainer stack sees only the locked value and cannot use it without the passphrase. It does not help if they can also read your passphrase, or if you reuse a weak one.

**C. Keep them in `.env` in plain text** (`PLAID_CLIENT_ID` and `PLAID_SECRET`). Simplest, no unlock step, but the secret sits in that file.

Whatever is in `.env` is the **default ledger's** keys. Any other ledger, or the default ledger once you give it a key set in the app, uses what the admin sets in the app. A bank always keeps the keys it was linked with.

---

## First sign-in and the phone app

**Web:** open `http://<server>:2222/` and sign in with `BOOTSTRAP_ADMIN_USERNAME` and `BOOTSTRAP_ADMIN_PASSWORD` (if you left the password blank, use the one-time password printed in the backend's log: `docker compose logs backend`). You are asked to choose a new password straight away.

**Android:** download `MoneyMan-<version>.apk` from the repository's **Releases** page, open it on the phone and allow installing from your browser or files app when Android asks. On first launch:

1. **Connect to your backend:** type the server address, for example `http://192.168.1.10:2222` (the machine's address on your home network, not `localhost`). The phone must be able to reach it: same Wi-Fi, a VPN, or your HTTPS address.
2. Sign in with the admin account and choose the new password.
3. Create a 4-digit **PIN** for the app. Fingerprint or face unlock is offered after that.

Later releases update the app from inside itself (it downloads the APK from your own server and checks it before installing). Android always asks you to confirm an install.

**Next, as the admin:** *Menu → Administration → Manage users* to add household members (by invite link or password), *Ledgers* to organise who sees what, and *Plaid keys* if you use Plaid. Then add accounts and either import a statement (*Menu → Import statement*) or link a bank.

---

## Updating, backups, HTTPS

- **Update:** `docker compose up -d`. The compose file re-pulls `:latest` each time; database migrations run automatically at start. Updating the server first, then the app, is the safe order. After a restart with a passphrase-locked Plaid secret, unlock it again.
- **Backups:** a backup container writes a nightly copy of the database to `./backups` and keeps `BACKUP_RETENTION_DAYS` of them. Admins can also back up, restore and read logs from *Administration* in the app. Copy `./backups` and your `.env` (or Portainer variables) somewhere off the machine. Restore steps: [`docs/INSTALLATION.md`](docs/INSTALLATION.md#11-backups).
- **HTTPS:** the app works over plain `http://` on a home network. For anything reachable from the internet put a reverse proxy with HTTPS in front, then set `PUBLIC_BASE_URL` and `FORWARDED_ALLOW_IPS`: [`docs/INSTALLATION.md`](docs/INSTALLATION.md#8-https).
- **Trouble:** [`docs/INSTALLATION.md`](docs/INSTALLATION.md#14-troubleshooting).

---

## Developing

```bash
# Backend (Python 3.11+)
cd backend
python -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
cp .env.example .env        # fill in JWT_SECRET_KEY and APP_ENCRYPTION_KEY
uvicorn main:app --host 0.0.0.0 --port 10000 --reload
pytest tests/ -v

# Frontend (Flutter 3.x)
cd frontend
flutter pub get
flutter run                  # asks for the server address on first launch
flutter analyze --no-fatal-infos
```

A throw-away server with an invented household for driving every screen from a phone: `scripts/test_world.sh up` ([`docs/TEST_WORLD.md`](docs/TEST_WORLD.md)). Branching, merge rules and the release procedure: [`CONTRIBUTING.md`](CONTRIBUTING.md). Releases publish the backend image to GHCR and the production APK to GitHub Releases; the image already contains the web app and the APK the in-app updater serves.

### Layout

```
backend/    FastAPI app: api/ (routes), services/ (logic), models/, schemas/, core/, alembic/ (schema), statement_reader/ (PDF statements)
frontend/   Flutter app (Android and web): lib/screens, lib/services (the one place HTTP is called), lib/widgets
docs/       installation, API, architecture, ledgers, release notes
scripts/    release build and image checks, test world
```

Security notes: secrets (Plaid tokens, saved key sets, two-factor secrets) are encrypted at rest with `APP_ENCRYPTION_KEY`; there is no public sign-up; CORS allows any origin because authentication is by bearer token, not cookies. See [`docs/INSTALLATION.md`](docs/INSTALLATION.md#15-security-notes).
