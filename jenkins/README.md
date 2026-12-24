# The Jenkins image

CI for MoneyMan runs on a self-hosted Jenkins (see the repo-root `Jenkinsfile`). The `Dockerfile` in this folder extends the official `jenkins/jenkins` image with everything that pipeline needs: Python, Flutter with the Android SDK, the Docker CLI and the GitHub CLI. Versions are pinned on purpose, so a floating tag can't break the build; bump them deliberately.

The pipeline runs on the controller itself, with no separate agent, so the controller image carries the whole toolchain. It builds and pushes images through the **host's** Docker daemon, over the host's socket. No daemon runs inside the container.

## 1. Build the image

On the Docker host that will run Jenkins:

```bash
git clone https://github.com/taisamaa/moneyman2.git
cd moneyman2
docker build -t moneyman-jenkins:local ./jenkins
```

The first build takes a while (the Flutter and Android SDKs are several hundred MB). Later rebuilds reuse Docker's layer cache for everything above a changed `ARG`.

## 2. Find the host's `docker` group ID

The `jenkins` user inside the container needs to use the host's Docker socket without running as root. On the host:

```bash
getent group docker          # docker:x:<GID>:...
# or: stat -c '%g' /var/run/docker.sock
```

Note the number. It differs from machine to machine, so don't copy an example.

## 3. Run it

Keep the named volume (or bind mount) for `/var/jenkins_home`, so jobs, credentials and build history carry over. This image only changes the tools on `PATH`, not Jenkins' own state. With `docker run`, mount the socket and add the group (replace `<GID>`):

```bash
docker run -d \
  --name jenkins \
  --restart unless-stopped \
  -p 8080:8080 \
  -p 50000:50000 \
  -v jenkins_home:/var/jenkins_home \
  -v /var/run/docker.sock:/var/run/docker.sock \
  --group-add <GID> \
  moneyman-jenkins:local
```

With Compose, the equivalent is:

```yaml
services:
  jenkins:
    image: moneyman-jenkins:local
    ports:
      - "8080:8080"
      - "50000:50000"
    volumes:
      - jenkins_home:/var/jenkins_home
      - /var/run/docker.sock:/var/run/docker.sock
    group_add:
      - "<GID>"
volumes:
  jenkins_home:
```

Without the socket mount and the group, the "Build and push backend image" stage fails with a connection error.

## 4. Credentials

The `Jenkinsfile` expects two Jenkins credentials:

- `ghcr-credentials`: a username and a token that can push to `ghcr.io`
- `github-token`: a token the pipeline uses to create the GitHub Release and attach the APK

## 5. Check it

```bash
docker exec jenkins sh -c 'python3 --version; flutter --version; docker version; gh --version'
```

Then run the `main` or `dev` job from the Jenkins UI and watch it get past the tests stage.
