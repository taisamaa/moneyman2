# Pinned to Debian bookworm on purpose, not the floating `python:3.11-slim` tag.
# A newer Debian base once produced an image that failed on a real self-hosted
# Docker host with `exec format error` on every binary, while the bookworm-based
# images kept running on the same host. Move off bookworm only deliberately,
# after testing the new base on the actual deploy host.
FROM python:3.11-slim-bookworm

# Links the published GHCR package to this repository.
LABEL org.opencontainers.image.source="https://github.com/taisamaa/moneyman2" \
      org.opencontainers.image.description="MoneyMan: a self-hosted personal finance backend (FastAPI + SQLite)" \
      org.opencontainers.image.licenses="Apache-2.0"

# Prevent Python from writing .pyc files to disk and ensure logs print immediately
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1

# Set the working directory inside the container
WORKDIR /app

# No compiler toolchain on purpose: build-essential added ~300 MB (gcc, g++, perl) to the final
# image. Every compiled dependency in requirements.txt ships a prebuilt wheel, and the one
# source-only package (plaid-python) is pure Python. If a future dependency needs a compiler,
# this build fails right here rather than quietly pulling the toolchain back into production.

# Copy requirements first to leverage Docker build caching
COPY requirements.txt .

# Upgrade pip and install Python packages
RUN pip install --no-cache-dir --upgrade pip \
    && pip install --no-cache-dir -r requirements.txt

# Copy the rest of the backend source code into the container. This includes
# web_app/ (the built Flutter-web app, main.py's guarded StaticFiles mount at
# "/") IF it's been built and placed here first — see docs/INSTALLATION.md.
#
# Deliberately NOT built inside this Dockerfile: an earlier version tried a
# multi-stage build compiling the Flutter frontend with a Flutter SDK Docker
# image, but every available cirruslabs/flutter tag hit a different
# real-world failure on a live deploy (a floating `:stable` tag pointing at a
# too-old Dart SDK, no per-patch tags to pin to instead, and the image
# starting in a detached-HEAD state `flutter upgrade` refuses to run from) —
# not worth the fragility for something that only needs rebuilding when the
# frontend's Dart code actually changes, not every backend change.
COPY . .

# An unprivileged account for the server to run as. The entrypoint starts as root only to hand the data folders to it, then drops
# privileges (setpriv, from util-linux, already in this image). Set MONEYMAN_RUN_AS_ROOT=1 to keep the old run-as-root behaviour.
RUN groupadd --gid 10001 moneyman && useradd --uid 10001 --gid 10001 --no-create-home --shell /usr/sbin/nologin moneyman \
    && chmod +x /app/docker-entrypoint.sh
ENTRYPOINT ["/app/docker-entrypoint.sh"]

# Expose port 10000 to the outside world
EXPOSE 10000

# Default fallback command to run the application if started without Compose
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "10000"]
