# Contributing / Branching Model

## Contributing on GitHub (rules of this repository)

- **Issues:** anyone can open one. Pick the **Bug report** or **Feature request** form. Never paste passwords, `.env` contents, Plaid keys
  or real account numbers.
- **Pull requests:** anyone can open one from a fork, **into `dev` only**. A pull request needs an approval from someone in
  [the contributors list](.github/CONTRIBUTORS.md), every conversation resolved, and the `pr-target` check passing.
- **`main`** only receives the release pull request (`dev` into `main`, titled `Release vX.Y.Z`), merged by the owner. Nobody pushes to
  `main` or `dev` directly.
- Branch names: `feature/<name>` or `bugfix/<name>`, branched from `dev`.

The rest of this file describes the branching model and release process in more detail.

## Branches

```
main        ── stable, tagged releases only (v0.0.1, v0.0.2, ...)
 └─ dev      ── integration branch for the next release
     ├─ feature/<name>  ── one branch per feature, branched from dev,
     │                     merged back into dev via PR
     └─ bugfix/<name>   ── one branch per reported bug, branched from dev,
                            merged back into dev via PR
```

- **`main`** only moves via a PR merge from `dev`, immediately followed by a
  version tag. Nothing is committed to `main` directly. A merge into `main`
  happens once the current `dev` state is identified as an MVP worth
  releasing — see Releasing below.
- **`dev`** is where the next release comes together. Feature/fix branches
  target `dev`, not `main`.
- **`feature/<name>`** — branch from `dev`, do the work, open a PR back into
  `dev`. Delete the branch after merge. See "Feature requirements" below for
  what has to accompany the code.
- **`bugfix/<name>`** — when a bug is reported, branch from `dev`, push the
  fix there, open a PR back into `dev`, and merge once the bug is confirmed
  gone. Delete the branch after merge.

## Feature requirements

Every feature branch breaks its work down into the simplest requirements
possible, each backed by a test case that verifies it. This lives in a
`features/<feature_name>.md` file (see `features/README.md` and
`features/TEMPLATE.md`), added in the same PR as the implementation. Each
file covers: a high-level description of the feature, a requirements/test
case table, and any limitations discovered during implementation or
testing (library quirks, deliberately unhandled edge cases, tooling
constraints). This is a documentation convention enforced through PR
review, not a CI gate.

## Merge gate

This repo is private on GitHub's free plan, which blocks both classic
branch protection and the newer rulesets ("Upgrade to GitHub Pro or make
this repository public to enable this feature") — checked directly against
the API on 2026-09-26, not assumed. So this gate isn't enforced by GitHub;
it's enforced by convention, and Claude follows it as a standing rule
(`.claude/context/invariants.md`) whenever it's the one merging:

- **`feature/<name>`/`bugfix/<name>` → `dev`**: never merge unless that
  branch's Jenkins build (or, if Jenkins is unreachable, a full local
  `pytest tests/ -v` + `flutter analyze --no-fatal-infos` run) is green.
  `dev`'s tip is always expected to be in a passing state — if it somehow
  isn't, fixing that takes priority over starting new work on top of it.
- **A release (`dev` → `main` + tag)**: re-run the full suite fresh against
  `dev`'s tip *and* the release-specific stages — the prod APK build
  (`flutter build apk --release --flavor prod`; the dev flavor is never released)
  and the backend Docker image build — before tagging. A release is never tagged on
  a build that hasn't been verified end to end, not just unit-tested.
- Revisit this section if the repo ever goes public or upgrades to GitHub
  Pro — see `.claude/context/decisions.md`'s 2026-09-25/26 entries for that
  decision's history — at which point the gate can move from "Claude
  follows this rule" to "GitHub blocks the merge button," which is strictly
  stronger.

## Releasing

1. Confirm `dev`'s tip passes the full test suite (see Merge gate above) —
   if Jenkins isn't already green on the latest `dev` commit, run it (or
   the local equivalent) before doing anything else below.
2. Bump the product version in all three places it lives: `kAppVersion` in `frontend/lib/core/app_version.dart`, `version:` in
   `frontend/pubspec.yaml` (`X.Y.Z+N`, and raise `N` so an installed app updates in place) and `APP_VERSION` in `backend/main.py`.
   `frontend/test/core/app_version_test.dart` fails if they differ. `API_VERSION` stays as it is unless the contract breaks.
3. Open a PR from `dev` into `main`.
4. Merge it.
5. Tag the resulting commit on `main`: `git tag -a vX.Y.Z -m "..."` and
   `git push origin vX.Y.Z`.
6. Build and check the production artifacts with `scripts/build_release.sh` (it builds the web app and the **prod** APK from this checkout,
   stages the APK, builds the backend image and runs `scripts/check_prod_image.sh`). Never push an image the check has not passed.
7. With the commands it prints: push `:vX.Y.Z` and `:latest`, and cut the GitHub Release from the tag (`gh release create vX.Y.Z`),
   attaching that same APK.

### Multi-architecture image

The backend image is published for **linux/amd64 and linux/arm64** under one tag, so it runs natively on Intel/AMD PCs, Apple-silicon Macs,
Snapdragon (Windows-on-ARM) PCs and Raspberry Pis (`docs/RUN_ON_A_LAPTOP.md` tells people to expect that). `scripts/build_release.sh` builds both
and `scripts/check_prod_image.sh` checks each (`CHECK_PLATFORMS`). It needs, once per machine:

```bash
# buildx plugin (a single binary: https://github.com/docker/buildx/releases, into ~/.docker/cli-plugins/docker-buildx, mode 755)
docker run --privileged --rm tonistiigi/binfmt --install arm64     # QEMU for the ARM half; lasts until reboot
```

and Docker's containerd image store (the default from Docker 29; without it a multi-platform image cannot be kept locally). The build passes `--provenance=false --sbom=false`, so the registry lists exactly two platforms and no `unknown/unknown` attestation entries (the
Jenkins build avoided them the same way, see `decisions.md`). Never push a
single-platform image over a release tag: an ARM machine that pulls it gets an `exec format error` or a slow emulated run. The Jenkins release
stage therefore does not publish an image whose tag already exists in the registry.

### Development work stays out of production

Dev and test material lives in the repo but never in what is shipped:

| Shipped | Must not contain | Enforced by |
|---|---|---|
| Backend image | tests, dev requirements, test-world / Sandbox scripts, local databases, logs, env files | `backend/.dockerignore` (an allowlist) and `scripts/check_prod_image.sh` |
| Web app in that image | an earlier build | `build_release.sh` rebuilds it from the checkout; the check compares its version |
| Android app | only the `prod` flavor is released; the `dev` flavor is a separate app that never updates itself from a server | `AppUpdater.supported`, and the release steps above |

Test-only scripts go in `scripts/testworld/`, not under `backend/` or `frontend/lib`.

### Planning the next release

Right after a release is tagged **and its release notes are final**, start the next one: create
`docs/planned/vX.Y.(Z+1).md` (a patch bump) — or `vX.(Y+1).0` if it is a minor release, `v(X+1).0.0` if it is major
(the owner decides which) — one file holding everything intended for that release (work items with a "done when",
plus a "candidates" list). Add to it as items come up. When the release ships, move the result into
`docs/releases/vX.Y.Z.md` (this is the file the tag build publishes as the release notes), delete the planned file,
and start the next one. Anything deferred from the old file moves to the new one or to `docs/FEATURE_BACKLOG.md`.

Version tags (`vX.Y.Z`) track *product releases* and are independent from
`API_VERSION`/`MIN_FRONTEND` in `backend/main.py` — those track the backend
request/response *contract* the Flutter client checks against
(`GET /api/version`), and only bump when a breaking API change ships. A
release tag can bump without the API contract changing at all.

## CI

Runs on a self-hosted Jenkins instance (homelab), driven by the single
`Jenkinsfile` at the repo root — a multibranch pipeline job picks it up on
every branch and tag push, no separate workflow files needed. Stages:

| When | What runs |
|---|---|
| Every push, any branch | backend pytest + `flutter analyze` |
| Feature/bugfix branch push | + backend Docker build sanity check (build only, no push) |
| Tag push (`vX.Y.Z`) — i.e. a release | + build the web app, build and push the backend image to GHCR (`:latest` and `:<tag>`), build the prod APK (only), and attach it to that tag's GitHub Release |

Only a release (a pushed `vX.Y.Z` tag) publishes a Docker image, and only feature and bugfix branches run the build-only image check. A plain push or merge to `dev` or `main` never touches Docker, because even a build without a push needs the same daemon access as a push.

See the `Jenkinsfile`'s own header comment for agent prerequisites (Python,
Flutter + Android SDK, Docker) and the Jenkins credentials it expects
(`ghcr-credentials`, `github-token`).

This replaced a GitHub Actions setup (`.github/workflows/`) that's no
longer in the repo — GitHub billing repeatedly blocked those runs from
even starting, so CI moved to self-hosted infra instead of staying
permanently red. `git log`/`git tag`s from before this move still
reference the old workflow names in commit messages; that history wasn't
rewritten.
