# Day 13 tutorial: CI at scale with a central build.sh

## Purpose

On Day 11 every app got its own 60-line workflow, with the tools installed on every run. Multiply
that by 1,000 repositories and you have 1,000 slightly different pipelines to fix whenever
something changes. Today the logic moves out of the workflows into **one tested script**,
`tools/build.sh`, that detects the stack (Maven, Gradle, Python, Go, Node, .NET) and runs the same
`build`, `test` and `secure` steps everywhere. The tools move into **one baked builder image**, and
image builds move from privileged Docker-in-Docker to a **BuildKit** daemon. Each repo's workflow
shrinks to a few lines. This is how platform teams run CI for hundreds of teams: a paved road
that's easy to use, one place to fix, and one place to make secure. Afterwards you can read and
extend a central build script, test its exit codes, build and publish a builder image, and argue
for or against DinD vs BuildKit.

Learning objectives:

- read `build.sh`: argument parsing, stack detection, steps, dry runs, and its exit-code contract (0 / 1 / 2);
- run it from PowerShell (it's Bash: in a Linux container) on the Python, Java and Go apps;
- extend it with a new stack and test that nothing else broke;
- build the builder image, push it to Nexus and measure a cold vs cached pull;
- deploy a rootless BuildKit daemon and explain DinD vs BuildKit for 1,000 repos;
- explain why a 20-line `central-ci.yaml` replaces Day 11's per-language workflows.

Every file is explained, every command says what it does and what you should see. Homework
solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md); my notes in [`LEARNING.md`](LEARNING.md).
Supporting files here: [`build.sh`](build.sh) (my copy with a Rust stack, Exercise 2) and
[`test-build-sh.sh`](test-build-sh.sh) (Exercise 3).

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8 GB). Really run, with real output
below: `build.sh --help`, the `--dry-run` runs on the Python, Java, Go and Node apps, the "stack not
detected" case, my Rust extension, and `test-build-sh.sh` (4/4 passed on both the original and my
copy), all in a `python:3.12-slim` container. **Not run:** the builder image build (I started it;
it was stopped when the machine ran out of memory), real `build test` runs, the push to Nexus
(scaled to 0, EULA not accepted), the BuildKit deployment and the central workflow (other work was
using the cluster). Those outputs are marked **"lesson's output"** or **"expected (not run)"**.

**All commands are for Windows PowerShell 5.1.** Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 3 hours (the builder image is a big build). **Cost:** nothing.
**Disk/memory:** the builder image is a few GB; close other heavy things while building it.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Running a Bash script from PowerShell](#step-1-running-bash-from-powershell)
  - [Step 2. build.sh, section by section](#step-2-buildsh-section-by-section)
  - [Step 3. Dry runs on four apps](#step-3-dry-runs)
  - [Step 4. The builder image](#step-4-the-builder-image)
  - [Step 5. Real runs inside the builder](#step-5-real-runs)
  - [Step 6. BuildKit in the cluster](#step-6-buildkit-in-the-cluster)
  - [Step 7. The central workflow](#step-7-the-central-workflow)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Days 10–12 done: Forgejo + runner, **Nexus up with the EULA accepted** (Day 11 Part A), the
  `NEXUS_USER` / `NEXUS_PASSWORD` secrets in `hello-apps`.
- `$NX_PW` = your Nexus password, in this window:
  `$NX_PW = [Net.NetworkCredential]::new('', (Read-Host "Nexus password" -AsSecureString)).Password`

## A1. PowerShell rules for today

| # | Rule | Why |
|---|---|---|
| 1 | Don't type `tools/build.sh` or `bash tools/build.sh` | in PowerShell, `bash` starts **WSL's** Bash (or fails), not Git Bash. Run the script in a Linux container (Step 1) |
| 2 | Never pass a Bash one-liner with `"` inside: `docker run ... bash -c 'echo "x"'` | Windows PowerShell 5.1 strips the inner `"`: the script arrives broken (I hit exactly this today: the whole output was `==`). Put it in a `.sh` file and run the file |
| 3 | `echo "exit code: $?"` → `"exit code: $LASTEXITCODE"` | `$?` in PowerShell is True/False; a program's number is `$LASTEXITCODE` |
| 4 | `\| sed -n '1p;4,5p'` → `\| Select-Object -Index 0,3,4` | lines 1, 4, 5 (counted from 0) |
| 5 | `time CMD` → `Measure-Command { CMD \| Out-Host }` | |
| 6 | Saving a transcript: `... 2>&1 \| ForEach-Object { "$_" } \| Tee-Object -Variable t; $t \| Set-Content -Encoding utf8 FILE` | `Tee-Object -FilePath` in 5.1 writes UTF-16 |
| 7 | `.sh` files must have **LF** line endings | CRLF gives `$'\r': command not found` or `bad interpreter`. The course's `.gitattributes` forces LF for `*.sh`; files you write with PowerShell: `[IO.File]::WriteAllText(path, $text.Replace("`r`n", "`n"))` |

---

# Part B: The ideas

## B1. From per-repo YAML to a central script

```
 Day 11:  repo A: python-ci.yaml (60 lines)   repo B: go-ci.yaml (60 lines)   repo C: java-ci.yaml ...
          × 1000 repos = 1000 copies to keep in sync, each installing its own tools

 Day 13:  repo X: ci.yaml (20 lines) ──▶ runs in builder:1 ──▶ build.sh build test secure
                                          (all tools baked)     (detects the stack, one tested script)
```

| Concern | Lives in |
|---|---|
| *When* to run, *where* (runner label, builder image tag) | each repo's tiny `ci.yaml` |
| *What* "build / test / secure" means per stack | `build.sh` (one place; versioned; tested) |
| *Which* tools and versions | the builder image's Dockerfile (one place; rebuilt, scanned, pinned) |
| *How* images are built | BuildKit (a shared service, no privileged containers in jobs) |

Fix a bug or add a security scan once, and every repo gets it with the next builder tag.

## B2. An exit-code contract

`build.sh` promises: **0** = success, **1** = a step failed, **2** = you called it wrong (unknown
argument, no stack detected). CI and wrapper scripts rely on that to tell "your code is broken"
from "the pipeline is misconfigured". Exercise 3 tests it.

## B3. DinD versus BuildKit

| | Docker-in-Docker (Day 10/11) | BuildKit daemon (today) |
|---|---|---|
| What | a full Docker daemon as a **privileged** sidecar per runner | a build-only daemon (`buildkitd`), **rootless**, as a shared service |
| Job talks to it | `DOCKER_HOST=tcp://127.0.0.1:2375` | `BUILDKIT_HOST=tcp://buildkitd.platform...:1234`, with `buildctl` |
| Security | privileged = root on the node if escaped | no privileges, runs as UID 1000 (needs user namespaces) |
| Cache | per runner pod, lost on restart (`emptyDir`) | one cache shared by every job using that daemon |

(Exercise 5 is the full comparison.)

---

# Part C: The walkthrough

## Step 1. Running Bash from PowerShell

`build.sh` starts with `#!/usr/bin/env bash` and calls `python3`, `mvn`, `go`... It needs Linux.
Any image with Bash will do for dry runs; `python:3.12-slim` is already on the machine:

```powershell
cd C:\Workspace\aiops-training
docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash tools/build.sh --help
```

Real output:

```
build.sh: one central build script for every repo.

  build.sh [build] [test] [secure] [measure] [deploy] [docs] [--java|--gradle|--python|--node|--go|--dotnet] [--dir DIR] [--dry-run]

With no step names, runs: build test secure. The stack is auto-detected from the files in DIR
(default: current directory) unless a stack flag forces it.

Exit codes: 0 success, 1 a step failed, 2 usage error or stack not detected.
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/w" -w /w` | the repo root becomes `/w` in the container, and we work there |
| `bash tools/build.sh --help` | run the script with Bash (no need for the execute bit) |

To save typing, a function for this window:

```powershell
function BuildSh { docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash tools/build.sh @args }
BuildSh --help
```

`@args` passes everything after `BuildSh` on to `build.sh`. Run it from the repo root.

## Step 2. build.sh, section by section

File: `tools/build.sh` (~180 lines). The parts that matter:

```bash
set -euo pipefail          # -e: stop at the first failing command; -u: unset variable = error;
                           # pipefail: a failure anywhere in a pipe fails the pipe
DIR="."; STACK=""; DRY_RUN=0; STEPS=()
REPORT_DIR="${REPORT_DIR:-reports}"          # ${VAR:-default}: env var if set, else the default
REGISTRY="${REGISTRY:-localhost:30500}"
TRIVY_SEVERITY="${TRIVY_SEVERITY:-HIGH,CRITICAL}"

usage() { sed -n '2,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }
                           # the help text IS lines 2–9 of the file's header comment, minus "# "
die() { echo "build.sh: $*" >&2; exit 2; }   # usage errors: message on stderr, exit 2
run() {                    # every real command goes through run():
  echo "+ $*"              #   print it (like bash -x)
  if [ "$DRY_RUN" -eq 0 ]; then "$@"; fi     #   and execute it unless --dry-run
}
```

`run` is what makes `--dry-run` trustworthy: the same code path prints instead of executes.

**Arguments** (a `while`/`case` loop): step names are collected in `STEPS`, `--java` ... `--dotnet`
force a stack, `--dir DIR`, `--dry-run`, `-h|--help` → usage + exit 0, anything else → usage on
stderr + `die` (exit 2). No steps given → `build test secure`.

**Stack detection**, first match wins:

```bash
detect_stack() {
  if   [ -f pom.xml ]; then echo java-maven
  elif [ -f build.gradle ] || [ -f build.gradle.kts ]; then echo java-gradle
  elif [ -f requirements.txt ] || [ -f pyproject.toml ]; then echo python
  elif [ -f go.mod ]; then echo go
  elif [ -f package.json ]; then echo node
  elif [ -n "$(find . -maxdepth 3 -name '*.csproj' ...)" ]; then echo dotnet
  else echo ""; fi
}
```

Order matters: a Java project with a `package.json` for its frontend is still `java-maven`.

**Image name and tag:** `NAME` = the folder name (or `$IMAGE_NAME`), `TAG` = `$TAG` or the short
git SHA, or `dev` outside a git repo; `IMAGE=$REGISTRY/$NAME:$TAG`.

**The steps** (`step_build`, `step_test`, `step_secure`, plus `measure`, `deploy`, `docs` used later
in the course):

| Stack | build | test |
|---|---|---|
| java-maven | `mvn -B -DskipTests package` | `mvn -B test`, copy `surefire-reports` + `jacoco.xml` to `reports/` |
| java-gradle | `gradle --no-daemon assemble` | `gradle --no-daemon test jacocoTestReport` |
| python | venv + `pip install -r requirements-dev.txt` (or `requirements.txt`) | `pytest --cov ... --cov-report=xml:reports/coverage.xml --junitxml=reports/junit.xml` |
| node | `npm ci --no-audit --no-fund` | `npm test` |
| go | `go build ./...` | `go test -cover -coverprofile=reports/cover.out ./...` |
| dotnet | `dotnet build` | `dotnet test` with coverage |

Then, if there's a `Dockerfile` (or `Dockerfile.app`, preferred), `build` also builds the image:
with **`buildctl`** if `BUILDKIT_HOST` is set and `buildctl` exists (pushing if `PUSH=true`),
otherwise with **`docker build`**.

`secure` runs `gitleaks detect` (secrets in files **and git history**) and
`trivy fs --scanners vuln,secret --exit-code 1` (vulnerable dependencies), writes both JSON reports
to `reports/`, and exits 1 if either found something.

## Step 3. Dry runs

```powershell
BuildSh --dir day-02-docker-basics/python-hello --dry-run build test
```

Real output (2026-12-11):

```
build.sh: stack=python steps=build test dir=/w/day-02-docker-basics/python-hello image=localhost:30500/python-hello:dev dry-run=1

==> build (python)
+ python3 -m venv .venv
+ .venv/bin/pip install -q -r requirements-dev.txt
+ docker build -f Dockerfile.app -t localhost:30500/python-hello:dev .

==> test (python)
+ .venv/bin/pytest --cov=. --cov-report=term --cov-report=xml:reports/coverage.xml --junitxml=reports/junit.xml

==> done: build test succeeded
```

The lesson shows `:d3b5617` instead of `:dev`: `python:3.12-slim` has no `git`, so the tag falls
back to `dev`. The builder image has git.

The other stacks, first line plus the commands (the lesson's `| sed -n '1p;4,5p'`):

```powershell
foreach ($d in 'day-04-data-services-and-appwrite/java-app', 'day-07-traefik-ingress/go-api', 'day-12-understanding-dependencies/deps/node-hello') {
  BuildSh --dir $d --dry-run build test | Select-Object -Index 0,3,4
}
BuildSh --dir day-03-kind-kubernetes/k8s; "exit code: $LASTEXITCODE"
```

Real output:

```
build.sh: stack=java-maven steps=build test dir=/w/day-04-data-services-and-appwrite/java-app image=localhost:30500/java-app:dev dry-run=1
+ mvn -B -DskipTests package
+ docker build -f Dockerfile -t localhost:30500/java-app:dev .
build.sh: stack=go steps=build test dir=/w/day-07-traefik-ingress/go-api image=localhost:30500/go-api:dev dry-run=1
+ go build ./...
+ docker build -f Dockerfile -t localhost:30500/go-api:dev .
build.sh: stack=node steps=build test dir=/w/day-12-understanding-dependencies/deps/node-hello image=localhost:30500/node-hello:dev dry-run=1
+ npm ci --no-audit --no-fund
+ docker build -f Dockerfile -t localhost:30500/node-hello:dev .
build.sh: could not detect the stack in /w/day-03-kind-kubernetes/k8s (looked for pom.xml, build.gradle, requirements.txt, pyproject.toml, go.mod, package.json, *.csproj)
exit code: 2
```

| Piece | Meaning |
|---|---|
| `foreach ($d in 'a', 'b') { ... }` | Bash `for d in a b; do ...; done` |
| `Select-Object -Index 0,3,4` | keep lines 1, 4 and 5 (0-based) |
| `$LASTEXITCODE` | the exit code of the last program (here the `docker run`, which passes on build.sh's) |

The `k8s` folder has only YAML: no stack, **exit 2**, exactly as the contract says.

## Step 4. The builder image

File: `day-13-ci-at-scale-build-sh/ci/builder/Dockerfile`

```dockerfile
FROM eclipse-temurin:21-jdk                 # Ubuntu + JDK 21 (Java needs the newest toolchain here)
ARG TARGETARCH                              # amd64 / arm64, filled in by BuildKit
ARG KUBECTL_VERSION=v1.32.0                 # every tool version pinned in one place
ARG TRIVY_VERSION=v0.58.1                   # REMOVED from Trivy's downloads (404): override, see below
ARG BUILDKIT_VERSION=v0.18.2
ARG OPA_VERSION=v1.0.0
ARG GITLEAKS_VERSION=8.21.2

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      git curl ca-certificates jq maven python3 python3-venv python3-pip nodejs npm golang-go \
 && rm -rf /var/lib/apt/lists/*             # language toolchains from Ubuntu; delete apt's lists to save space

RUN curl ... trivy/main/contrib/install.sh | sh -s -- -b /usr/local/bin "${TRIVY_VERSION}" \
 && curl -sfLo /usr/local/bin/kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl" \
 && chmod +x /usr/local/bin/kubectl \
 && curl ... buildkit-${BUILDKIT_VERSION}.linux-${TARGETARCH}.tar.gz | tar -xz -C /usr/local bin/buildctl \
                                            # only the client, buildctl; the daemon runs elsewhere (Step 6)
 && case "${TARGETARCH}" in amd64) GL=x64 ;; *) GL="${TARGETARCH}" ;; esac \
                                            # gitleaks names amd64 "x64" in its file names
 && curl ... gitleaks_${GITLEAKS_VERSION}_linux_${GL}.tar.gz | tar -xz -C /usr/local/bin gitleaks \
 && curl -sfLo /usr/local/bin/opa ".../opa_linux_${TARGETARCH}_static" && chmod +x /usr/local/bin/opa

COPY tools/build.sh tools/check-docs-touched.sh /usr/local/bin/      # the central scripts, baked in
RUN chmod +x ... && gitleaks version && trivy --version | head -1 && kubectl version --client | head -1 \
 && buildctl --version && opa version | head -1                       # smoke test: the build fails if a tool is broken
WORKDIR /workspace
```

**Build it from a small context.** The lesson builds from the repo root (`... -t builder:1 .`). The
repo has **no `.dockerignore`** at the root, so Docker would send the whole folder as the build
context: I measured about **205 MB in `docs\`** (its `node_modules`) and **52 MB in
`day-02-docker-basics\`** (a `.venv`), for two small scripts. Copy just those into a temp folder:

```powershell
$CTX = "$env:TEMP\builder-ctx"
New-Item -ItemType Directory -Force "$CTX\tools" | Out-Null
Copy-Item tools\build.sh, tools\check-docs-touched.sh "$CTX\tools\"
Measure-Command {
  docker build --build-arg TRIVY_VERSION=v0.77.0 -f day-13-ci-at-scale-build-sh\ci\builder\Dockerfile -t localhost:30500/builder:1 $CTX | Out-Host
} | Select-Object TotalSeconds
docker images localhost:30500/builder
```

| Piece | Meaning |
|---|---|
| `--build-arg TRIVY_VERSION=v0.77.0` | override the Dockerfile's `ARG` default. The course pins Trivy `v0.58.1`, which can no longer be downloaded (404 since every version before 0.69.3 was removed), so without this the build fails at the Trivy step. If v0.77.0 ever 404s too, take the newest tag from https://github.com/aquasecurity/trivy/releases |
| `-f PATH\Dockerfile` | the Dockerfile can live anywhere; `COPY` paths are relative to the **context** (last argument) |
| `$CTX` with `tools\build.sh` inside | the context mirrors the `tools/` path the Dockerfile expects |
| `-t localhost:30500/builder:1` | named for Nexus' outside address, so it can be pushed as is |

Expected (not run; my build was stopped for lack of memory): several minutes, an image of a few
GB (a JDK, Maven, Python, Node, Go and five static binaries).

Smoke-test it. The lesson's one-liner has `"` inside, which PowerShell 5.1 would break (A1 rule 2),
so put the checks in a file:

```powershell
@'
build.sh --help | head -3
trivy --version | head -1
kubectl version --client | head -1
java -version 2>&1 | head -1
go version
'@.Replace("`r`n", "`n") | Set-Content -NoNewline -Encoding ascii $env:TEMP\smoke.sh
docker run --rm -v "$env:TEMP\smoke.sh:/smoke.sh" localhost:30500/builder:1 bash /smoke.sh
```

`.Replace("`r`n", "`n")` turns Windows line endings into Linux ones (A1 rule 7).

> **Expected problem (not verified): Go version.** `golang-go` from Ubuntu 24.04 (the
> `eclipse-temurin:21-jdk` base) is Go **1.22**, while `go-api/go.mod` says `go 1.23`. Go ≥ 1.21
> then tries to download a 1.23 toolchain, and Debian/Ubuntu builds usually default to
> `GOTOOLCHAIN=local`, which turns that into an error like
> `go: go.mod requires go >= 1.23 (running go 1.22...; GOTOOLCHAIN=local)`. Check `go version` in
> the smoke test. Fixes: run with `-e GOTOOLCHAIN=auto` (downloads 1.23 at job time, slow and
> needs internet), or better, install Go from go.dev in the Dockerfile
> (`curl -sSfL https://go.dev/dl/go1.23.4.linux-${TARGETARCH}.tar.gz | tar -xz -C /usr/local` and
> `ENV PATH=/usr/local/go/bin:$PATH`) and rebuild as `builder:2`.

**Push it to Nexus** (Homework Exercise 4 measures the pulls):

```powershell
$NX_PW | docker login localhost:30500 -u admin --password-stdin
docker push localhost:30500/builder:1
```

## Step 5. Real runs

The builder has the toolchains but **no `docker` CLI**: the `build` step's image build needs
either Docker or a BuildKit daemon. Locally, start a throwaway BuildKit daemon in Docker and point
the builder at it, exactly like the cluster setup in Step 6:

```powershell
docker network create d13
docker run -d --name buildkitd --network d13 --privileged moby/buildkit:v0.18.2 --addr tcp://0.0.0.0:1234
```

(`--privileged` locally keeps it simple; Step 6 does it rootless.) Work on copies, so `.venv`,
`target` and `reports` don't land in the course folders:

```powershell
$C = "$env:TEMP\day13"
New-Item -ItemType Directory -Force $C | Out-Null
Copy-Item -Recurse day-02-docker-basics\python-hello "$C\python-hello"
Remove-Item -Recurse -Force "$C\python-hello\.venv" -ErrorAction SilentlyContinue
Copy-Item -Recurse day-04-data-services-and-appwrite\java-app "$C\java-app"
Copy-Item -Recurse day-07-traefik-ingress\go-api "$C\go-api"

function Builder { docker run --rm --network d13 -e BUILDKIT_HOST=tcp://buildkitd:1234 -e TAG=local `
  -v "${C}:/work" -v maven-repo:/root/.m2 -w /work localhost:30500/builder:1 build.sh @args }
Builder --dir python-hello build test
"exit code: $LASTEXITCODE"
```

| Piece | Meaning |
|---|---|
| `--network d13` | the builder and buildkitd on one Docker network: `buildkitd` resolves by name |
| `-e BUILDKIT_HOST=tcp://buildkitd:1234` | makes `build.sh` use `buildctl` instead of `docker build` |
| `-e TAG=local` | the image tag (the copies aren't git repos) |
| `-v maven-repo:/root/.m2` | the Maven cache volume from Day 9 |
| `build.sh @args` | the builder's baked `build.sh` (it's on PATH) |

Expected (not run): the python run creates the venv, installs, builds the image in BuildKit
(not pushed: `PUSH` isn't `true`), runs pytest (13 passed, ~51 % coverage on Day 9), writes
`python-hello\reports\coverage.xml` and `junit.xml`, then `==> done: build test succeeded`,
exit code 0. The transcripts for all three apps are Homework Exercise 1.

## Step 6. BuildKit in the cluster

File: `day-13-ci-at-scale-build-sh/ci/buildkit.yaml`

```yaml
kind: ConfigMap
metadata: {name: buildkitd-config, namespace: platform}
data:
  buildkitd.toml: |
    [registry."nexus.platform.svc.cluster.local:5000"]
      http = true                    # Nexus' Docker port is plain HTTP
      insecure = true
---
kind: Deployment
metadata: {name: buildkitd, namespace: platform}
spec:
  template:
    spec:
      containers:
        - name: buildkitd
          image: moby/buildkit:v0.18.2-rootless        # the rootless build of BuildKit
          args:
            - --addr
            - tcp://0.0.0.0:1234                       # listen for buildctl on TCP (no TLS: learning only)
            - --config
            - /etc/buildkit/buildkitd.toml
            - --oci-worker-no-process-sandbox          # don't create a PID namespace per build step
                                                       # (rootless can't, without more privileges)
          securityContext:
            seccompProfile: {type: Unconfined}         # allow the syscalls user namespaces need
            appArmorProfile: {type: Unconfined}
            runAsUser: 1000                            # NOT root, NOT privileged: the point of it all
            runAsGroup: 1000
          readinessProbe:
            exec: {command: [buildctl, debug, workers]}   # ready when it can list its workers
          volumeMounts:
            - {name: config, mountPath: /etc/buildkit}
            - {name: cache, mountPath: /home/user/.local/share/buildkit}   # the shared build cache
      volumes:
        - {name: config, configMap: {name: buildkitd-config}}
        - {name: cache, emptyDir: {}}                  # lost on restart; a PVC would keep it
---
kind: Service                                          # buildkitd.platform.svc.cluster.local:1234
spec:
  ports: [{name: grpc, port: 1234, targetPort: 1234}]
```

```powershell
kubectl apply -f day-13-ci-at-scale-build-sh\ci\buildkit.yaml
kubectl -n platform rollout status deploy/buildkitd --timeout=180s
kubectl -n platform logs deploy/buildkitd --tail=5
kubectl -n platform exec deploy/buildkitd -- buildctl --addr tcp://127.0.0.1:1234 debug workers
#  expected (not run):
#  ID                          PLATFORMS
#  xxxxxxxxxxxxxxxxxxxxxxxx    linux/amd64,linux/amd64/v2,...
```

The file's own comment: rootless needs Linux user namespaces on the node, and kind on Docker
Desktop "may or may not" allow it. If the pod crash-loops, read `kubectl -n platform logs
deploy/buildkitd`: messages about `newuidmap`, `uid_map` or `permission denied` mean user
namespaces aren't available. The learning fallback is the rootful image
(`moby/buildkit:v0.18.2`) with `securityContext: {privileged: true}`, which works but gives up the
security advantage over DinD: write that down, it's part of Exercise 5.

## Step 7. The central workflow

File: `day-13-ci-at-scale-build-sh/ci/central-ci.yaml`, the **whole** pipeline of a repo:

```yaml
name: ci
on: [push]
jobs:
  ci:
    runs-on: docker
    container:
      image: nexus.platform.svc.cluster.local:5000/builder:1     # the job runs IN the builder (tools baked)
    env:
      REGISTRY: nexus.platform.svc.cluster.local:5000            # build.sh's image prefix (inside name)
      BUILDKIT_HOST: tcp://buildkitd.platform.svc.cluster.local:1234   # → buildctl, not docker
      TAG: ${{ github.sha }}
      PUSH: "true"                                               # buildctl pushes the image to Nexus
    steps:
      - uses: actions/checkout@v4          # works because the builder has nodejs
      - name: Build, test, secure
        run: build.sh build test secure    # all the logic
      - uses: actions/upload-artifact@v3
        if: always()                       # reports even when a step failed
        with: {name: reports, path: reports/}
```

```powershell
(Get-Content day-11-first-ci-and-kubectl\ci\python-ci.yaml).Count       # 56   (real output)
(Get-Content day-13-ci-at-scale-build-sh\ci\central-ci.yaml).Count      # 23
```

(The lesson's `wc -l` may differ by one: it counts newline characters.) To use it, copy
it as `.forgejo/workflows/ci.yaml` into a repo whose root is **one app** (build.sh runs in the repo
root by default; `hello-apps` has several apps in subfolders, so either add `--dir python-hello`
to the `run:` line or try it in a new one-app repo).

> **Expected problems (not run), worth checking before you push it:**
> 1. **Pulling the job image needs a login**: Nexus refuses anonymous pulls (Day 11), so add
>    `credentials: {username: ${{ secrets.NEXUS_USER }}, password: ${{ secrets.NEXUS_PASSWORD }}}`
>    under `container:`.
> 2. **buildctl's push needs a login too.** `buildctl` reads `~/.docker/config.json`; nothing in
>    the workflow writes one. Add a step before `build.sh`:
>
>    ```yaml
>          - name: Registry credentials for buildctl
>            env: {NEXUS_USER: "${{ secrets.NEXUS_USER }}", NEXUS_PASSWORD: "${{ secrets.NEXUS_PASSWORD }}"}
>            run: |
>              mkdir -p ~/.docker
>              auth=$(printf '%s:%s' "$NEXUS_USER" "$NEXUS_PASSWORD" | base64 -w0)
>              printf '{"auths":{"%s":{"auth":"%s"}}}' "$REGISTRY" "$auth" > ~/.docker/config.json
>    ```
> 3. **gitleaks history** needs the full history: `actions/checkout@v4` with
>    `with: {fetch-depth: 0}` (build.sh's own comment says so).
> 4. `secure` uses `--exit-code 1` for HIGH and CRITICAL: the first run may well fail on known
>    vulnerabilities in the app's pinned packages. That's the gate working; read `reports/trivy-fs.json`.
> 5. Trivy's vulnerability database isn't baked into the builder, so every `secure` run downloads it.

---

# Part D: Clean up

```powershell
docker rm -f buildkitd; docker network rm d13
Remove-Item -Recurse -Force $env:TEMP\day13, $env:TEMP\builder-ctx -ErrorAction SilentlyContinue
Remove-Item $env:TEMP\smoke.sh -ErrorAction SilentlyContinue
kubectl delete -f day-13-ci-at-scale-build-sh\ci\buildkit.yaml          # if you deployed it
# keep localhost:30500/builder:1 (Day 14+ use it), or: docker image rm localhost:30500/builder:1
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `bash: tools/build.sh: No such file` or WSL starts | `bash` in PowerShell = WSL | run it in a container (Step 1) |
| Container output is just `==` or garbled | inner `"` stripped from `bash -c '...'` by PowerShell 5.1 | put the script in a `.sh` file and run the file |
| `$'\r': command not found` / `bad interpreter` | CRLF line endings in a `.sh` | LF only (`.gitattributes`, or `.Replace("`r`n","`n")` when writing) |
| `exit code: True` | `$?` instead of `$LASTEXITCODE` | `$LASTEXITCODE` |
| Builder `docker build` sends hundreds of MB of context | repo root as context, no `.dockerignore` | small context folder (Step 4) |
| `build.sh: line ...: docker: command not found`, exit **127** (not 1) | builder has no docker CLI, `BUILDKIT_HOST` unset | set `BUILDKIT_HOST` + a buildkitd (Step 5) |
| `go: go.mod requires go >= 1.23 (running go 1.22...)` | Ubuntu's Go in the builder | `-e GOTOOLCHAIN=auto`, or Go from go.dev in the Dockerfile (Step 4) |
| node: `npm test` fails, "No tests found" | node-hello's `test` script is `jest` and there are no tests | expected for this demo app |
| `gitleaks is not installed` | `secure` outside the builder | run in the builder image |
| buildkitd pod `CrashLoopBackOff`, `newuidmap`/`permission denied` | no user namespaces for rootless on the kind node | rootful image + `privileged: true` (learning only) |
| `buildctl`: `connection refused` | daemon not ready / wrong `BUILDKIT_HOST` | `rollout status`; `buildctl --addr ... debug workers` |
| buildctl push `401 Unauthorized` | no `~/.docker/config.json` in the job | Step 7 problem 2 |
| Job can't pull `builder:1` | Nexus needs a login | `container.credentials` (Step 7 problem 1) |
| `Tee-Object` transcript shows odd spacing in other tools | UTF-16 file in PowerShell 5.1 | `Tee-Object -Variable t; $t \| Set-Content -Encoding utf8 FILE` |

---

# Part F: Cheat sheet

```powershell
# build.sh from PowerShell (repo root)
function BuildSh { docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash tools/build.sh @args }
BuildSh --help
BuildSh --dir day-02-docker-basics/python-hello --dry-run build test
BuildSh --dir day-03-kind-kubernetes/k8s; $LASTEXITCODE         # 2
docker run --rm -v "${PWD}:/w" -w /w python:3.12-slim bash heyjobs-labs/day13/test-build-sh.sh tools/build.sh

# builder image (small context)
docker build --build-arg TRIVY_VERSION=v0.77.0 -f day-13-ci-at-scale-build-sh\ci\builder\Dockerfile -t localhost:30500/builder:1 $env:TEMP\builder-ctx
docker push localhost:30500/builder:1
docker image inspect localhost:30500/builder:1 --format '{{.Size}}'

# real runs with a local BuildKit
docker network create d13
docker run -d --name buildkitd --network d13 --privileged moby/buildkit:v0.18.2 --addr tcp://0.0.0.0:1234
docker run --rm --network d13 -e BUILDKIT_HOST=tcp://buildkitd:1234 -v "${C}:/work" -w /work localhost:30500/builder:1 build.sh --dir python-hello build test

# BuildKit in the cluster
kubectl apply -f day-13-ci-at-scale-build-sh\ci\buildkit.yaml
kubectl -n platform exec deploy/buildkitd -- buildctl --addr tcp://127.0.0.1:1234 debug workers
```
