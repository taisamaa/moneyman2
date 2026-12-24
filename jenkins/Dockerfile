# MoneyMan Jenkins image: the official Jenkins controller plus everything the
# repo-root Jenkinsfile needs. Pipelines run on the controller itself (no
# separate agent), so it carries the whole toolchain: Python (backend pytest),
# Flutter and the Android SDK (frontend analyze, build and APKs), the Docker CLI
# (image build and push; it talks to the HOST's daemon over a mounted socket, and
# no daemon runs in here) and the GitHub CLI (release asset upload).
#
# Every version below is pinned to what is known to work with this repo
# (frontend/android/app/build.gradle.kts: compileSdk 36, targetSdk <= 35,
# minSdk >= 23). Bump them deliberately and never float to "latest" or "stable":
# a floating Flutter tag can break the build with no way to pin around it.
#
# Build: docker build -t moneyman-jenkins:local ./jenkins
# Run:   see jenkins/README.md. Keep the same JENKINS_HOME volume so jobs,
#        credentials and build history carry over.
FROM jenkins/jenkins:2.541.3-jdk17

USER root

# --- Python (backend pytest stage) ---
RUN apt-get update && apt-get install -y --no-install-recommends \
      python3 python3-venv python3-pip \
    && rm -rf /var/lib/apt/lists/*

# --- Docker CLI only — no daemon in this image; the container this image
# runs as needs /var/run/docker.sock mounted from the host, and the jenkins
# user needs access to it (see jenkins/README.md's --group-add note) ---
ARG DOCKER_CLI_VERSION=29.1.3
RUN curl -fsSL "https://download.docker.com/linux/static/stable/x86_64/docker-${DOCKER_CLI_VERSION}.tgz" \
      -o /tmp/docker.tgz \
    && tar -xzf /tmp/docker.tgz -C /tmp \
    && mv /tmp/docker/docker /usr/local/bin/docker \
    && rm -rf /tmp/docker /tmp/docker.tgz \
    && chmod +x /usr/local/bin/docker

# --- GitHub CLI (release asset upload in the Release APKs stage) ---
ARG GH_CLI_VERSION=2.101.0
RUN curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_CLI_VERSION}/gh_${GH_CLI_VERSION}_linux_amd64.tar.gz" \
      -o /tmp/gh.tgz \
    && tar -xzf /tmp/gh.tgz -C /tmp \
    && mv "/tmp/gh_${GH_CLI_VERSION}_linux_amd64/bin/gh" /usr/local/bin/gh \
    && rm -rf /tmp/gh.tgz "/tmp/gh_${GH_CLI_VERSION}_linux_amd64" \
    && chmod +x /usr/local/bin/gh

# --- Flutter SDK + Android SDK (frontend analyze/build web/build apk stages) ---
ARG FLUTTER_VERSION=3.47.4
ENV FLUTTER_HOME=/opt/flutter
ENV ANDROID_SDK_ROOT=/opt/android-sdk
ENV PATH="${FLUTTER_HOME}/bin:${ANDROID_SDK_ROOT}/cmdline-tools/latest/bin:${ANDROID_SDK_ROOT}/platform-tools:${PATH}"

RUN apt-get update && apt-get install -y --no-install-recommends \
      unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
      -o /tmp/flutter.tar.xz \
    && tar -xJf /tmp/flutter.tar.xz -C /opt \
    && rm /tmp/flutter.tar.xz

# "latest" here names the cmdline-tools BUILD (Google's own zip filename
# convention, not a floating tag) — the tool itself resolves and installs the
# exact, pinned SDK component versions listed below.
ARG ANDROID_CMDLINE_TOOLS_BUILD=13114758
RUN mkdir -p "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && curl -fsSL "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip" \
      -o /tmp/cmdline-tools.zip \
    && unzip -q /tmp/cmdline-tools.zip -d "${ANDROID_SDK_ROOT}/cmdline-tools" \
    && mv "${ANDROID_SDK_ROOT}/cmdline-tools/cmdline-tools" "${ANDROID_SDK_ROOT}/cmdline-tools/latest" \
    && rm /tmp/cmdline-tools.zip

RUN yes | sdkmanager --licenses >/dev/null \
    && sdkmanager \
      "platform-tools" \
      "platforms;android-36" \
      "platforms;android-35" \
      "platforms;android-34" \
      "build-tools;36.0.0" \
      "ndk;28.2.13676358"

RUN chown -R jenkins:jenkins "${FLUTTER_HOME}" "${ANDROID_SDK_ROOT}"

USER jenkins

RUN flutter config --no-analytics \
    && flutter precache --android --web
