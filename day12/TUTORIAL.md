# Day 12 tutorial: understanding dependencies

## Purpose

Three "hello world" apps (Node, Python, Java) that print one line each, and yet installing them
downloads hundreds of packages and hundreds of megabytes. Today you measure that, learn the three
files that describe dependencies (the **manifest**, the **lock file**, the **installed folder**),
and see why a CI job that installs everything from scratch on every run is **slow, flaky and
risky**. Then you try the three standard fixes: Docker layer caching, a CI cache keyed on the lock
file, and a "baked" builder image with the dependencies already inside. In a real company,
dependency installation is often the biggest single cost in CI and the main door for supply-chain
attacks, so this is the knowledge behind every "why is CI slow?" and "why did the build break when
nobody changed anything?". Afterwards you can measure an install, read and defend a lock file, order
a Dockerfile so dependencies are cached, and pick between a cache and a baked image.

Learning objectives:

- tell direct from transitive dependencies, and count both for npm, pip and Maven;
- explain manifest vs lock file vs `node_modules` / venv / `~/.m2`, and what goes into git;
- use `npm ci` vs `npm install` correctly, and recognise a lock-file mismatch error;
- measure cold vs warm installs and the size on disk, in PowerShell;
- order a Dockerfile so a source edit doesn't reinstall dependencies, and read `CACHED` in the build output;
- explain the cold / cached / baked CI workflows and when each is the right choice.

Every file is explained, every command says what it does and what you should see. Homework
solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in
[`LEARNING.md`](LEARNING.md).

**Checked on 2026-12-11** on Windows 10, Docker Desktop (8 GB), Node v26.13.0 / npm 11.20.0,
Python 3.12.10. Really run, with real output below: the manifest line counts (Step 1) and running
the apps without their dependencies (Step 2). I started the cold/warm installs, but the machine ran
out of memory (other work was using the cluster at the same time) and they were stopped, so **no
install times, sizes or package counts in this document were measured by me**. They are marked
**"expected (not run)"** or left as `...` for you to fill in. Nothing in the cluster or in Forgejo
was touched. Your numbers will differ anyway: network, disk and antivirus dominate install times.

**All commands are for Windows PowerShell 5.1.** Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 2 hours. **Cost:** nothing. **Disk:** about 1.5 GB of downloads and installs (deleted in Part D).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Three manifests](#step-1-three-manifests)
  - [Step 2. Run them without dependencies](#step-2-run-them-without-dependencies)
  - [Step 3. Node: install, measure, look inside](#step-3-node)
  - [Step 4. Python: the same](#step-4-python)
  - [Step 5. Java: the same, with Maven in a container](#step-5-java)
  - [Step 6. Lock files: npm ci versus npm install](#step-6-lock-files)
  - [Step 7. Docker layer caching](#step-7-docker-layer-caching)
  - [Step 8. Dependencies in CI: cold, cached, baked](#step-8-dependencies-in-ci)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

| Tool | Check | Mine |
|---|---|---|
| Node + npm | `node --version; npm --version` | v26.13.0, 11.20.0 |
| Python 3.12 | `python --version` | 3.12.10 |
| Docker | `docker version` | Desktop, used for Java (my local Maven 3.3.9 is too old for Spring Boot 3) |

**Work on a copy.** Exercise 2 breaks a lock file on purpose, and the course repo isn't yours to edit:

```powershell
$W = "$env:TEMP\day12"
Remove-Item -Recurse -Force $W -ErrorAction SilentlyContinue
Copy-Item -Recurse C:\Workspace\aiops-training\day-12-understanding-dependencies\deps $W
Get-ChildItem $W -Name
#  .forgejo  java-maven  node-hello  python-hello
```

`$W` is just a short name for the work folder; set it again in a new window.

## A1. PowerShell versions of today's Bash

| Bash (lesson) | PowerShell |
|---|---|
| `wc -l FILE` | `(Get-Content FILE).Count` |
| `time CMD` | `Measure-Command { CMD } \| Select-Object TotalSeconds` (add `\| Out-Host` inside to still see CMD's output) |
| `du -sh DIR` | `"{0:N1} MB" -f ((Get-ChildItem DIR -Recurse -File -Force \| Measure-Object Length -Sum).Sum / 1MB)` |
| `ls DIR \| wc -l` | `(Get-ChildItem DIR -Directory).Count` |
| `cmd \| wc -l` | `(cmd \| Measure-Object -Line).Lines` |
| `mkdir -p /tmp/x` | `New-Item -ItemType Directory -Force $env:TEMP\x` |
| `git checkout FILE` (restore) | on a copy: `Copy-Item ORIGINAL FILE -Force` |

> `Measure-Object -Line` skips **empty** lines; `(Get-Content F).Count` counts all of them. For
> `pom.xml` that's 80 vs 84 lines.

---

# Part B: The ideas

## B1. Direct and transitive

```
 your code ──imports──▶ express (direct: you wrote it in package.json)
                          └─▶ body-parser ─▶ raw-body ─▶ iconv-lite ...   (transitive: express needs them)
```

You list maybe 10–30 **direct** dependencies. Each brings its own, and so on: the **transitive**
closure is what gets installed. It's normal for it to be 10–30× larger than your list. Every one of
those packages is code you run and trust, written by someone you don't know.

## B2. Three files per ecosystem

| | Manifest (what you want) | Lock (exactly what you got) | Installed (the bytes) | In git? |
|---|---|---|---|---|
| Node | `package.json` (`"lodash": "4.17.21"`, or ranges like `^4.17.0`) | `package-lock.json`: every package, exact version, download URL, **integrity hash** | `node_modules/` | manifest + lock: **yes**; `node_modules`: **no** |
| Python | `requirements.txt` (here all `==` pinned, direct ones only) | none by default (pip-tools / `pip freeze` / uv / poetry make one) | the venv `site-packages/` | requirements: yes; venv: no |
| Java | `pom.xml` (versions, here partly inherited from the Spring Boot parent's BOM) | none; Maven resolves the same versions from the pom, ranges are rare | `~/.m2/repository` (cache), `target/lib` | pom: yes; `.m2`, `target`: no |

- The **lock file** makes installs **reproducible** (same versions on every machine and in CI) and
  **verifiable** (hashes: a tampered download fails).
- The **installed folder** is big, platform-specific (native binaries for Windows vs Linux) and
  can always be recreated from the lock file. That's why it's never committed.

## B3. Why a cold CI install is a problem

1. **Slow**: hundreds of MB downloaded on every run, into a container that's thrown away (Day 11).
2. **Flaky**: every run depends on npmjs.org, PyPI, Maven Central, GitHub... being up and fast.
   One timeout, one rate limit, and the build fails without any code change.
3. **Risky**: every run fetches code from the internet. A compromised or removed package
   (left-pad, event-stream, ua-parser-js, xz) reaches you the next time you install, unless your
   lock file and a registry you control (Nexus, Day 10) stand in between.

## B4. Three fixes

| Fix | How | Helps with | Limit |
|---|---|---|---|
| **Layered Dockerfile** | copy the manifest + lock, install, *then* copy the source | rebuilds after a code edit reuse the install layer | any lock change = full reinstall |
| **BuildKit cache mount** | `RUN --mount=type=cache,target=/root/.npm npm ci` | even a full reinstall reuses the download cache | per builder; not in the image |
| **CI cache** | `actions/cache` with key = hash of the lock file | warm downloads between CI runs | needs cache storage on the runner; a miss is as slow as cold |
| **Baked builder image** | an image with the dependencies installed; the job runs inside it | no install step at all; no internet needed at job time | rebuild + push it whenever the lock changes |

---

# Part C: The walkthrough

## Step 1. Three manifests

```powershell
cd $W
foreach ($f in 'node-hello\package.json', 'python-hello\requirements.txt', 'java-maven\pom.xml') {
  "{0,5}  {1}" -f (Get-Content $f).Count, $f
}
#     49  node-hello\package.json             ← real output, 2026-12-11
#     11  python-hello\requirements.txt
#     84  java-maven\pom.xml
Get-Content node-hello\index.js
```

| Piece | Meaning |
|---|---|
| `foreach ($f in 'a', 'b') { ... }` | run the block for each file name |
| `(Get-Content $f).Count` | number of lines (Bash `wc -l`) |
| `"{0,5}  {1}" -f n, name` | right-align the number in 5 characters, then the name |

The lesson printed 48 / 11 / 103: `wc -l` counts newline characters (a last line without a newline
isn't counted), and the pom has changed since the lesson was written. Line counts aren't dependency
counts anyway:

| Project | Direct dependencies (count them in the manifest) |
|---|---|
| node-hello | 20 in `dependencies` + 12 in `devDependencies` = **32** |
| python-hello | **11** lines, one package each |
| java-maven | **13** `<dependency>` entries, plus the `spring-boot-starter-parent` parent |

`index.js` uses only 3 of the 32 (`lodash`, `moment`, `uuid`); `hello.py` uses 4 of 11; `Main.java`
2 of 13. The rest is there to make the point: unused dependencies still cost install time, disk
and attack surface.

## Step 2. Run them without dependencies

```powershell
node node-hello\index.js
python python-hello\hello.py
```

Real output (2026-12-11):

```
Error: Cannot find module 'lodash'
Require stack:
- C:\Users\...\Temp\day12\node-hello\index.js
...
    import numpy as np
ModuleNotFoundError: No module named 'numpy'
```

(The lesson shows `No module named 'pandas'`; mine stopped at `numpy` because it's imported first.)
Java fails the same way at compile time (`package com.google.common.base does not exist`). Source
code alone doesn't run: the dependencies are part of the program.

## Step 3. Node

**Cold install** (empty cache), timed. `--cache` points npm at a fresh, empty cache folder, so this
is truly cold even if your normal npm cache has these packages:

```powershell
cd $W\node-hello
$cold = Measure-Command { npm ci --no-audit --no-fund --cache $W\npm-cache | Out-Host }
"cold: {0:N1} s" -f $cold.TotalSeconds
node index.js
#  Hello from node at 2026-12-11 10:15 id 6f1c...        (expected shape)
```

| Piece | Meaning |
|---|---|
| `npm ci` | "clean install": delete `node_modules`, install **exactly** what `package-lock.json` says. Fails if the lock doesn't match `package.json` |
| `--no-audit --no-fund` | skip the vulnerability audit and funding messages (faster, quieter) |
| `--cache DIR` | where npm keeps downloaded tarballs (default `%LOCALAPPDATA%\npm-cache`) |
| `Measure-Command { ... \| Out-Host }` | time the block; `Out-Host` still shows npm's output (otherwise `Measure-Command` swallows it) |

**Warm install**: same cache, `node_modules` deleted (`npm ci` does that itself):

```powershell
$warm = Measure-Command { npm ci --no-audit --no-fund --cache $W\npm-cache | Out-Host }
"warm: {0:N1} s" -f $warm.TotalSeconds
```

Warm is faster because nothing is downloaded, but not instant: npm still unpacks and writes tens of
thousands of small files. On Windows, Defender scanning each file makes this part much slower than
on Linux.

**Measure:**

```powershell
"{0:N1} MB" -f ((Get-ChildItem node_modules -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)
(Get-ChildItem node_modules -Directory).Count            # top-level folders (scoped @x\y count as one)
npm ls --depth=0                                         # your 32 direct dependencies, with versions
(npm ls --all --parseable | Measure-Object -Line).Lines  # every installed package, transitive included
```

Expected (not run): `node_modules` in the **hundreds of MB**, several hundred top-level folders,
`npm ls --all` around a thousand lines. The dev tools (webpack, babel, jest, eslint, typescript)
are most of it; Exercise 4 finds the biggest ones. Without them:
`npm ci --omit=dev` is what the production Dockerfile does.

## Step 4. Python

```powershell
cd $W\python-hello
python -m venv .venv
$env:PIP_CACHE_DIR = "$W\pip-cache"                       # fresh, empty cache = cold
$cold = Measure-Command { .\.venv\Scripts\pip install -r requirements.txt | Out-Host }
"cold: {0:N1} s" -f $cold.TotalSeconds
.\.venv\Scripts\python hello.py
```

| Piece | Meaning |
|---|---|
| `python -m venv .venv` | a private Python environment in `.venv\` (Day 9) |
| `$env:PIP_CACHE_DIR = ...` | point pip's download cache at an empty folder, for this window only |
| `.\.venv\Scripts\pip install -r requirements.txt` | install into the venv without activating it |

Warm: delete the venv, keep the cache, install again:

```powershell
Remove-Item -Recurse -Force .venv; python -m venv .venv
$warm = Measure-Command { .\.venv\Scripts\pip install -r requirements.txt | Out-Host }
"warm: {0:N1} s" -f $warm.TotalSeconds
"{0:N1} MB" -f ((Get-ChildItem .venv -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)
(.\.venv\Scripts\pip list --format=freeze | Measure-Object -Line).Lines    # installed packages
Remove-Item Env:\PIP_CACHE_DIR                             # back to pip's normal cache
```

Expected (not run): ~11 direct packages become several dozen installed ones (numpy, pandas, scipy,
scikit-learn, matplotlib, boto3/botocore and their helpers), and the venv is in the **hundreds of
MB**: scipy, numpy, pandas and scikit-learn ship compiled C/Fortran code (**wheels**), botocore
ships JSON descriptions of every AWS API.

## Step 5. Java

My local Maven is 3.3.9 (too old for Spring Boot 3.3), so Maven runs in a container. A **new,
empty volume** makes the first run cold:

```powershell
cd $W\java-maven
docker volume create m2-day12 | Out-Null
$cold = Measure-Command {
  docker run --rm -v "${PWD}:/src" -v m2-day12:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 `
    mvn -B -q dependency:copy-dependencies '-DoutputDirectory=target/lib' | Out-Host
}
"cold: {0:N1} s" -f $cold.TotalSeconds
Remove-Item -Recurse -Force target
$warm = Measure-Command {
  docker run --rm -v "${PWD}:/src" -v m2-day12:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 `
    mvn -B -q dependency:copy-dependencies '-DoutputDirectory=target/lib' | Out-Host
}
"warm: {0:N1} s" -f $warm.TotalSeconds
(Get-ChildItem target\lib -Filter *.jar).Count                                     # installed jars
"{0:N1} MB" -f ((Get-ChildItem target\lib -File | Measure-Object Length -Sum).Sum / 1MB)
docker run --rm -v m2-day12:/m alpine du -sh /m/repository                          # the whole cache
docker run --rm -v "${PWD}:/src" -v m2-day12:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 `
  sh -c "mvn -B -q compile && java -cp 'target/classes:target/lib/*' hello.Main"
#  Hello from java (Guava + commons-lang3 found on the classpath)    (expected)
```

| Piece | Meaning |
|---|---|
| `docker volume create m2-day12` | an empty named volume for this lesson's Maven cache, so "cold" really is cold (your `maven-repo` volume from Day 9 stays untouched) |
| `dependency:copy-dependencies '-DoutputDirectory=target/lib'` | resolve every dependency and copy the jars into `target/lib`. Quoted: rule from Day 9 (`-D...` with a dot gets split otherwise) |
| `du -sh /m/repository` | size of the Maven cache, inside a throwaway Linux container |
| `'target/classes:target/lib/*'` | the Linux classpath (`:`-separated) inside `sh -c "..."` |

Expected (not run): 13 direct entries become **dozens of jars** (Spring, Hibernate, Tomcat, Jackson,
Guava...); the `.m2` cache is bigger than `target/lib` because it also holds Maven's own plugins
and every pom.

Your table for Exercise 1 (fill in):

| | Node | Python | Java |
|---|---|---|---|
| Direct dependencies | 32 | 11 | 13 |
| Installed packages | ... | ... | ... |
| Size on disk | ... | ... | ... (`target/lib`) / ... (`.m2`) |
| Install, cold | ... s | ... s | ... s |
| Install, warm | ... s | ... s | ... s |

## Step 6. Lock files

```powershell
cd $W\node-hello
git check-ignore -v package-lock.json; if (-not $?) { "package-lock.json is NOT ignored (correct)" }
Get-Content .gitignore
#  node_modules/
#  dist/
#  npm-debug.log*
```

(`git check-ignore` works here only if `$W` is inside a git repo; it isn't, so look at `.gitignore`:
`node_modules/` is ignored, `package-lock.json` is not. In the course repo:
`git -C C:\Workspace\aiops-training check-ignore -v day-12-understanding-dependencies/deps/node-hello/package-lock.json`
prints nothing and fails, which is the "not ignored" answer.)

**`npm ci` vs `npm install`:**

| | `npm ci` | `npm install` |
|---|---|---|
| Reads | `package-lock.json` (must match `package.json`) | `package.json`, uses the lock as a guide |
| Changes the lock file | never | yes, when `package.json` asks for something else |
| Mismatch | **fails** | "fixes" it by resolving again and rewriting the lock |
| Existing `node_modules` | deleted first | updated in place |
| Use in | **CI, Dockerfiles** | your laptop, when you *mean* to change dependencies |

Breaking things on purpose is Homework Exercise 2 (with the PowerShell commands to edit and
restore the files).

## Step 7. Docker layer caching

Three Dockerfiles for the same app, in `node-hello/`:

`Dockerfile.naive`:

```dockerfile
FROM node:22-bookworm-slim
WORKDIR /app
COPY . .                         # source AND manifests in one layer...
RUN npm install --omit=dev       # ...so ANY file change invalidates this install
CMD ["node", "index.js"]
```

`Dockerfile` (layered):

```dockerfile
FROM node:22-bookworm-slim
WORKDIR /app
COPY package.json package-lock.json ./   # 1. only the manifests
RUN npm ci --omit=dev                    # 2. install: cached until a manifest changes
COPY index.js ./                         # 3. the source, last
CMD ["node", "index.js"]
```

`Dockerfile.cachemount`:

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22-bookworm-slim
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --omit=dev
          # BuildKit keeps /root/.npm between builds (not in the image): a changed lock
          # re-runs this layer, but most tarballs are already downloaded
COPY index.js ./
CMD ["node", "index.js"]
```

Each line of a Dockerfile is a **layer**; Docker reuses a layer from cache if the instruction and
everything it copies are unchanged, **and all layers before it were reused**. The first changed
layer and everything after it are rebuilt. `.dockerignore` (here: `node_modules`, `.git`,
`Dockerfile*`) keeps your local `node_modules` out of `COPY . .`.

```powershell
cd $W\node-hello
Remove-Item -Recurse -Force node_modules -ErrorAction SilentlyContinue
Measure-Command { docker build --progress=plain -t node-hello:layered . 2>&1 | Out-Host } | Select-Object TotalSeconds
Add-Content index.js 'console.log("edited");'
Measure-Command { docker build --progress=plain -t node-hello:layered . 2>&1 | Out-Host } | Select-Object TotalSeconds
```

| Piece | Meaning |
|---|---|
| `--progress=plain` | print every step as plain lines, including `CACHED` markers |
| `2>&1 \| Out-Host` | BuildKit writes progress to stderr; show it as normal output |
| `Add-Content index.js '...'` | append a line: a source-only change |

Expected (not run) in the second build:

```
#5 [2/4] WORKDIR /app                                  CACHED
#6 [3/4] COPY package.json package-lock.json ./        CACHED
#7 [4/4] RUN npm ci --omit=dev                         CACHED
#8 [5/5] COPY index.js ./                              (rebuilt, ~0.1 s)
```

Do the same with `-f Dockerfile.naive`: there `COPY . .` changes, so `npm install` runs again.
Adding a dependency to `package.json` invalidates the install layer even in the layered file
(Homework Exercise 3).

## Step 8. Dependencies in CI

The three workflows in `deps/.forgejo/workflows/` run the same installs in Forgejo. They expect the
`deps` folders at the root of `hello-apps`:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
New-Item -ItemType Directory -Force deps | Out-Null
foreach ($p in 'node-hello', 'python-hello', 'java-maven') {
  Copy-Item -Recurse C:\Workspace\aiops-training\day-12-understanding-dependencies\deps\$p deps\$p
}
Copy-Item C:\Workspace\aiops-training\day-12-understanding-dependencies\deps\.forgejo\workflows\deps-cold.yaml .forgejo\workflows\
git add deps .forgejo\workflows\deps-cold.yaml
git commit -m "Day 12: cold dependency installs in CI"
git push forgejo main
```

(The guide says "with the three deps/ folders at its root", but every `working-directory:` is
`deps/<project>`, so they go **under a `deps/` folder**, as above.)

**`deps-cold.yaml`**: three jobs (node, python, java), each starts from a bare `node:20-bookworm`
container, installs, and prints the time:

```yaml
      - name: Install and run (timed)
        working-directory: deps/node-hello
        run: |
          start=$(date +%s)                          # seconds since 1970
          npm ci --no-audit --no-fund
          echo "npm ci took $(( $(date +%s) - start ))s"   # bash arithmetic: now - start
          du -sh node_modules
          node index.js
```

Note: `on: [push]` without `paths:`, so it runs on **every** push to the repo, and with
`capacity: 1` the three jobs run one after another.

> **Expected problem (not run):** the `java` job installs `maven default-jdk-headless` from Debian 12,
> which is **JDK 17**, but the pom sets `<java.version>21</java.version>` (the Spring Boot parent
> turns that into the compiler's `release` setting), so
> `mvn -B -q compile` should fail with `release version 21 not supported`. The dependency download
> before it (the part being timed) still works. Fix: install a JDK 21 as in my Day 11
> `java-ci.yaml`, or run the job in a container with Java 21.

**`deps-cache.yaml`**: adds a cache in front of `npm ci`:

```yaml
      - uses: actions/cache@v4
        with:
          path: ~/.npm                                         # npm's download cache in the job container
          key: npm-${{ hashFiles('deps/node-hello/package-lock.json') }}   # changes when the lock changes
```

At the end of a successful job the runner saves `~/.npm` under that key; the next job with the same
key restores it first, so `npm ci` downloads nothing. A changed lock = a new key = a miss (cold
again). It needs the runner's built-in cache server; as the file says, support depends on the
runner version. If the log shows `Cache not found` on every run, the cache isn't being saved.

**`deps-baked.yaml`**: no install at all. First bake the dependencies into an image and push it
to Nexus (needs Nexus up and the EULA accepted, Day 10/11):

```powershell
cd C:\Workspace\aiops-training\day-12-understanding-dependencies\deps\node-hello
docker build -f Dockerfile.builder -t localhost:30500/builder-node:1 .
$NX_PW | docker login localhost:30500 -u admin --password-stdin
docker push localhost:30500/builder-node:1
```

`Dockerfile.builder` runs `npm ci` (with dev dependencies) into `/opt/deps/node_modules`. The job
then uses it as its container, under the **inside** name, and just links the folder:

```yaml
    container:
      image: nexus.platform.svc.cluster.local:5000/builder-node:1
    steps:
      - uses: actions/checkout@v4
      - run: |
          ln -s /opt/deps/node_modules node_modules     # use the baked folder
          node index.js
```

> **Expected problem (not run):** Nexus' `docker-hosted` refuses anonymous pulls (Day 11), so the
> runner can't pull the job image without credentials. Add them to the job container:
>
> ```yaml
>     container:
>       image: nexus.platform.svc.cluster.local:5000/builder-node:1
>       credentials:
>         username: ${{ secrets.NEXUS_USER }}
>         password: ${{ secrets.NEXUS_PASSWORD }}
> ```

The tag `:1` should really be tied to the lock file (the Dockerfile comment says so): e.g. the first
12 characters of its hash, so a dependency change produces a new image and old jobs keep theirs:

```powershell
$LOCKHASH = (Get-FileHash package-lock.json -Algorithm SHA256).Hash.Substring(0,12).ToLower()
docker build -f Dockerfile.builder -t "localhost:30500/builder-node:$LOCKHASH" .
```

Record the "npm ci took ...s" lines of the three workflows: that's Homework Exercise 6.

---

# Part D: Clean up

```powershell
cd C:\Workspace\aiops-training
Remove-Item -Recurse -Force $env:TEMP\day12 -ErrorAction SilentlyContinue      # copies, node_modules, venv, caches
docker volume rm m2-day12
docker image rm node-hello:layered node-hello:naive node-hello:cachemount -ErrorAction SilentlyContinue
docker builder prune -f            # BuildKit cache (including cache mounts); optional
```

In `hello-apps`, keep or delete the `deps/` folder and the workflows. `deps-cold.yaml` runs on
every push, so disable it in the Actions page when you're done measuring.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Cannot find module 'lodash'` | no `node_modules` | `npm ci` in that folder |
| `npm ci`: `can only install packages when your package.json and package-lock.json are in sync` | manifest and lock disagree | restore the lock, or `npm install` deliberately and commit the new lock |
| `npm ci`: `EINTEGRITY` / `sha512-... integrity checksum failed` | the lock's hash doesn't match the download | the lock was edited or the package changed: restore the lock |
| `npm ci` very slow on Windows | many small files + antivirus | expected; or run it in a Linux container |
| `ModuleNotFoundError: numpy` | packages not in the venv you're using | `.\.venv\Scripts\python`, or activate the venv |
| pip tries to compile something for minutes | no wheel for your Python version | use Python 3.12 (wheels exist for all pins here) |
| `.\.venv\Scripts\Activate.ps1 cannot be loaded` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` (or call `.venv\Scripts\pip` directly, as above) |
| Maven: `Unknown lifecycle phase "lib"` or similar | an unquoted `-D...=target/lib` got split | quote every `-D...` |
| Local `mvn`: plugin needs Maven 3.6.3 | old Maven 3.3.9 | use the container |
| `Measure-Command` shows nothing of the command's output | it captures output | add `\| Out-Host` inside the braces |
| `docker build` shows no `CACHED` lines | default progress output collapses them | `--progress=plain` |
| `"$PWD:/src"`: variable reference not valid | PowerShell parses `$PWD:` | `"${PWD}:/src"` |
| `deps-cold` java job: `release version 21 not supported` | Debian 12 has JDK 17 | JDK 21 (Step 8 note) |
| `deps-baked`: `pull access denied` / `unauthorized` | Nexus requires login | `container.credentials` (Step 8 note) |
| `deps-cache`: `Cache not found` every time | runner cache server not reachable / disabled | check the runner log; fall back to the baked image |

---

# Part F: Cheat sheet

```powershell
# count, time, size
(Get-Content package.json).Count
Measure-Command { npm ci --no-audit --no-fund | Out-Host } | Select-Object TotalSeconds
"{0:N1} MB" -f ((Get-ChildItem node_modules -Recurse -File -Force | Measure-Object Length -Sum).Sum / 1MB)
npm ls --depth=0;  (npm ls --all --parseable | Measure-Object -Line).Lines
# cold vs warm
npm ci --cache $env:TEMP\npm-cold            # empty cache = cold
$env:PIP_CACHE_DIR = "$env:TEMP\pip-cold"    # same for pip
docker volume create m2-cold                 # same for Maven in a container
# lock files
npm ci            # CI: exactly the lock, fails on mismatch
npm install       # laptop: may rewrite the lock
# Docker cache
docker build --progress=plain -t x .        # look for CACHED
# builder image tagged by lock hash
$LOCKHASH = (Get-FileHash package-lock.json).Hash.Substring(0,12).ToLower()
```
