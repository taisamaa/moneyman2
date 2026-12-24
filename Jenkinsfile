// MoneyMan CI/CD — replaces the retired .github/workflows/*.yml (see
// CONTRIBUTING.md's CI section and git history for what those did; GitHub
// Actions was fully removed from this repo once this pipeline replaced it,
// so this is the one place "passing" is defined now).
//
// Set up as a multibranch pipeline job (env.BRANCH_NAME / env.TAG_NAME come
// from that) with tag discovery enabled in the GitHub branch source so
// pushed vX.Y.Z tags get their own build — see decisions.md's 2026-09-24
// entry for exactly how the job + credentials below were created.
//
// Agent prerequisites — Python, Flutter + Android SDK, Docker CLI, `gh` —
// are baked into jenkins/Dockerfile; see jenkins/README.md to build and
// deploy it. This homelab's Jenkins runs on its own built-in node (no
// separate agent), so that image IS the node that runs this file.
//
// Jenkins credentials configured (Manage Jenkins -> Credentials):
//   - `ghcr-credentials` (Username with password) — a GitHub username +
//     a PAT with write:packages + repo scope, same requirement GHCR always
//     had (see decisions.md's docker-push entries for the exact gotchas:
//     a classic PAT needs BOTH scopes, and docker login succeeding doesn't
//     guarantee push will actually work).
//   - `github-token` (Secret text) — a PAT with repo scope, used by `gh`
//     to create/attach release assets.
//   - `github-credentials` (Username with password) — same PAT, used by the
//     multibranch job's GitHub branch source to scan/clone this private repo.
pipeline {
    agent any

    options {
        disableConcurrentBuilds()
        timestamps()
    }

    environment {
        GHCR_REPO = 'ghcr.io/taisamaa/moneyman2'
        // Tooling lives on the persistent JENKINS_HOME volume
        // (/var/jenkins_home/opt/...), installed live via the script console
        // on 2026-09-25 rather than baked into an image — see decisions.md's
        // entry that day for why (no root in the running container, so this
        // was everything installable without rebuilding/redeploying) and
        // jenkins/Dockerfile for the alternative that bakes the same tools
        // into the image itself, under /opt/... — both are on PATH below so
        // either one just works; an absent directory in PATH is harmless.
        PATH = "/var/jenkins_home/opt/python312/bin:/var/jenkins_home/opt/flutter/bin:/var/jenkins_home/opt/android-sdk/cmdline-tools/latest/bin:/var/jenkins_home/opt/android-sdk/platform-tools:/var/jenkins_home/opt/bin:/opt/flutter/bin:/opt/android-sdk/cmdline-tools/latest/bin:/opt/android-sdk/platform-tools:${PATH}"
        ANDROID_SDK_ROOT = '/var/jenkins_home/opt/android-sdk'
        ANDROID_HOME = '/var/jenkins_home/opt/android-sdk'
    }

    stages {

        // --- Every build: the same two checks tests.yml used to gate PRs with ---
        //
        // Sequential, NOT `parallel` — tried bringing back GH Actions' original
        // side-by-side job layout twice this session and it segfaulted both
        // times under real verification, so this is deliberately reverted, not
        // an oversight. First attempt: blamed cross-job racing (main+dev both
        // building at once, each running its own 2-way parallel = 4 processes),
        // dropped numExecutors 2->1 to fix it at the source, brought parallel
        // back. Re-verified for real rather than trusting the theory — it
        // crashed again, and worse: THIS time both branches died independently
        // (Dart's analysis server: "exited with code -6" / SEGV_MAPERR; pytest:
        // "Fatal Python error: Segmentation fault" mid-suite, faulthandler
        // naming greenlet._greenlet/sqlalchemy.cyextension.*/_cffi_backend as
        // loaded extension modules) — while numExecutors=1 was confirmed live
        // (0 busy/1 idle checked directly). Two unrelated native runtimes
        // (Dart VM, CPython C extensions) both segfaulting under concurrent
        // heavy load points at this host's environment under concurrency
        // generally, not a specific library bug — not something to keep
        // poking at mid-session. The one configuration verified clean twice
        // (500 passed; flutter analyze matching this session's own local run)
        // is exactly this: pytest and flutter analyze never running at the
        // same time. See decisions.md's 2026-09-25 entries for the full,
        // fairly embarrassing back-and-forth.

        stage('Backend tests (pytest)') {
            steps {
                dir('backend') {
                    sh '''
                        python3 -m venv .venv
                        . .venv/bin/activate
                        pip install -q -r requirements-dev.txt
                        pytest tests/ -v
                    '''
                }
            }
        }

        stage('Frontend analyze (flutter analyze)') {
            steps {
                dir('frontend') {
                    sh 'flutter pub get'
                    // Fails on real errors/warnings only — see the matching
                    // note this was copied from in the old tests.yml:
                    // info-level lints (avoid_print, deprecated_member_use,
                    // ...) don't block the gate.
                    sh 'flutter analyze --no-fatal-infos'
                }
            }
        }

        // --- Feature/bugfix branches only: prove the backend image still builds ---
        // (mirrors push-checks.yml's docker-build sanity check — no registry
        // push, just a build, so a broken Dockerfile fails fast on a branch
        // instead of surfacing only at release time. Still excludes main/dev,
        // same as before the Docker-publish-on-release-only change: `docker
        // build` needs the same daemon access as `docker push` (this stage
        // originally failed on this host's docker.sock permission issue the
        // same way the old always-on-dev/main publish did — build-only isn't
        // exempt), so making main/dev run it too would just reintroduce that
        // dependency for ordinary pushes instead of removing it. A feature/
        // bugfix branch already gets this check before ever reaching dev, and
        // a release re-verifies the real build for real (see below) — dev/main
        // don't need their own extra build-only check in between.

        stage('Backend Docker build sanity check') {
            when {
                allOf {
                    not { branch 'main' }
                    not { branch 'dev' }
                    not { buildingTag() }
                }
            }
            steps {
                sh 'docker build -t moneyman-backend:push-check ./backend'
            }
        }

        // --- Tag builds only (vX.Y.Z pushed): the actual release ---
        // A release is a deliberate step (see CONTRIBUTING.md's "Releasing" section:
        // merge dev into main, then tag that commit), not something that happens on
        // every push. So this is the only place the backend image is built and pushed
        // to GHCR, together with the APK build and attach, since they are the same event.

        stage('Release') {
            when { buildingTag() }
            stages {
                stage('Check tag name') {
                    steps {
                        // The tag name reaches shell commands and image names below, on an agent that holds the registry login.
                        // Anything but a plain release tag stops the build before it gets there.
                        sh '''
                            echo "$TAG_NAME" | grep -Eq '^v[0-9]+\\.[0-9]+\\.[0-9]+([.-][0-9A-Za-z.-]+)?$' \\
                              || { echo "Refusing to release from tag '$TAG_NAME': expected vX.Y.Z"; exit 1; }
                        '''
                    }
                }
                stage('Build web app') {
                    steps {
                        dir('frontend') {
                            sh 'flutter pub get'
                            sh 'rm -rf ../backend/web_app && flutter build web --no-web-resources-cdn -t lib/main.dart -o ../backend/web_app'
                        }
                    }
                }
                stage('Build production APK') {
                    steps {
                        // The prod flavor only: the dev app is never released. Staged before the image is built, so the image
                        // carries it for the in-app update (without this an image offers no update).
                        dir('frontend') {
                            sh 'flutter build apk --release --flavor prod'
                        }
                        // Stops here on an agent that signs with another key: its APK could not update anyone's installed app.
                        sh 'scripts/check_apk_signer.sh frontend/build/app/outputs/flutter-apk/app-prod-release.apk'
                        sh 'python3 scripts/stage_app_update.py frontend/build/app/outputs/flutter-apk/app-prod-release.apk "$TAG_NAME" "docs/releases/$TAG_NAME.md"'
                    }
                }
                stage('Build and push backend image') {
                    steps {
                        withCredentials([usernamePassword(
                            credentialsId: 'ghcr-credentials',
                            usernameVariable: 'GHCR_USER',
                            passwordVariable: 'GHCR_TOKEN',
                        )]) {
                            sh '''
                                echo "$GHCR_TOKEN" | docker login ghcr.io -u "$GHCR_USER" --password-stdin
                            '''
                            // Plain `docker build`, not `docker buildx build` —
                            // this agent's docker CLI is the standalone static
                            // binary (see jenkins/Dockerfile), no buildx plugin
                            // installed, and classic build never generates the
                            // provenance/SBOM attestation manifests buildx
                            // defaults to since v0.10 — the exact thing
                            // full-build.yml had to pass --provenance=false
                            // --sbom=false to turn off (see decisions.md) — so
                            // there's nothing to disable here.
                            //
                            // Tagged :latest (what docker-compose.yml
                            // pulls) and :<TAG_NAME> (e.g. :v1.2.3, so a
                            // specific release can be pinned instead of only
                            // ever running whatever :latest currently is).
                            //
                            // This build is Intel/AMD only (no buildx on the agent), so it must never replace a release image
                            // that scripts/build_release.sh already published for Intel/AMD and ARM: if the tag exists in the
                            // registry, stop here and leave it. (Publishing a release from a laptop is the supported path.)
                            // Single-quoted: Groovy must not substitute TAG_NAME into the script text. The shell reads it as
                            // an environment variable, so a tag name can never be run as a command.
                            sh '''
                                if docker manifest inspect "$GHCR_REPO:$TAG_NAME" >/dev/null 2>&1; then
                                    echo "$GHCR_REPO:$TAG_NAME is already published (built for Intel/AMD and ARM by scripts/build_release.sh): not replacing it."
                                else
                                    docker build \\
                                      -t "$GHCR_REPO:latest" \\
                                      -t "$GHCR_REPO:$TAG_NAME" \\
                                      ./backend
                                    scripts/check_prod_image.sh "$GHCR_REPO:$TAG_NAME" "$TAG_NAME"
                                    docker push "$GHCR_REPO:latest"
                                    docker push "$GHCR_REPO:$TAG_NAME"
                                fi
                            '''
                        }
                    }
                }
                stage('Release APKs') {
                    steps {
                        sh '''
                            mkdir -p dist
                            cp frontend/build/app/outputs/flutter-apk/app-prod-release.apk "dist/MoneyMan-${TAG_NAME}-prod.apk"
                        '''
                        withCredentials([string(credentialsId: 'github-token', variable: 'GH_TOKEN')]) {
                            // The release notes live in the repo (docs/releases/<tag>.md) so they are reviewed with the
                            // code and the release page isn't just "APKs for vX.Y.Z." — that one-liner stays only as the
                            // fallback for a tag that has no notes file.
                            sh '''
                                NOTES_FILE="docs/releases/$TAG_NAME.md"
                                if [ -f "$NOTES_FILE" ]; then
                                  gh release view "$TAG_NAME" >/dev/null 2>&1 \
                                    || gh release create "$TAG_NAME" --title "$TAG_NAME" --notes-file "$NOTES_FILE"
                                else
                                  gh release view "$TAG_NAME" >/dev/null 2>&1 \
                                    || gh release create "$TAG_NAME" --title "$TAG_NAME" --notes "APKs for $TAG_NAME."
                                fi
                                gh release upload "$TAG_NAME" "dist/MoneyMan-${TAG_NAME}-prod.apk" --clobber
                            '''
                        }
                    }
                }
            }
        }
    }

    post {
        always {
            cleanWs()
        }
    }
}
