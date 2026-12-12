# Day 2 tutorial: Docker basics, from `docker run` to your own registry

## Purpose

Learn containers properly: run images, write your own Dockerfiles for Python, Java and Go, and make them small and fast to rebuild. Containers are how almost every company ships software today, and image size and build speed directly affect CI time, cost and security.

**By the end of this day you can:**

- run and manage the container lifecycle (run, stop, logs, exec, rm)
- write a Dockerfile, and a multi-stage one that keeps build tools out of the final image
- shrink images (jlink for Java, `scratch` for Go) and read layers with `docker history`
- use the build cache on purpose, and push to a local registry and Docker Hub

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 (containerd image store) + Git Bash.
The run, history, shell and registry outputs below are real; the sizes are from my builds
(`sizes.md`). Container IDs, hashes and timings will differ on your machine.

**Time:** about 2 hours. **Cost:** nothing (a free Docker Hub account for Step 9).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Run someone else's image](#step-1-run-someone-elses-image)
  - [Step 2. The container lifecycle](#step-2-the-container-lifecycle)
  - [Step 3. Your first Dockerfile (Python)](#step-3-your-first-dockerfile-python)
  - [Step 4. Multi-stage builds (Java)](#step-4-multi-stage-builds-java)
  - [Step 5. A smaller Java runtime with jlink](#step-5-a-smaller-java-runtime-with-jlink)
  - [Step 6. From scratch (Go)](#step-6-from-scratch-go)
  - [Step 7. Layers and `docker history`](#step-7-layers-and-docker-history)
  - [Step 8. The build cache](#step-8-the-build-cache)
  - [Step 9. Registries: local and Docker Hub](#step-9-registries-local-and-docker-hub)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 1 done: Docker Desktop running (`docker info` works). The cluster isn't needed today.
- **Git Bash** for every command (PowerShell's `>` writes UTF-16 files and its `curl` is a
  different program; both bite in Step 2).
- Commands run from the repo root unless a line starts with `cd`.

Copy the course examples into your homework folder, so you never edit the course clone:

```bash
mkdir -p ~/heyjob-labs/day02 && cd ~/heyjob-labs/day02
cp -r ~/aiops-training/day-02-docker-basics/{python-hello,java-hello,go-hello} .
```

---

# Part B: The ideas

## B1. Container vs virtual machine

```
   VIRTUAL MACHINES                          CONTAINERS
 ┌───────┐ ┌───────┐                    ┌───────┐ ┌───────┐
 │ app   │ │ app   │                    │ app   │ │ app   │
 │ libs  │ │ libs  │                    │ libs  │ │ libs  │   ← image: app + its files
 │ KERNEL│ │ KERNEL│  ← each VM boots   └───┬───┘ └───┬───┘
 └───┬───┘ └───┬───┘    its own OS          └─────┬───┘
  hypervisor                               ONE shared Linux kernel  ← containers are just
  hardware                                 hardware                    isolated processes
```

A container is a **normal Linux process** that the kernel fences off: its own view of files
(mount namespace), processes (PID namespace), network (net namespace), plus CPU/memory limits
(cgroups). No OS boots, so it starts in milliseconds and uses only the memory the app uses.
On Windows/macOS, Docker Desktop runs one small Linux VM, and every container shares *its* kernel.

## B2. Image, layer, container

| Word | Meaning |
|---|---|
| **Image** | a read-only stack of **layers** + metadata (start command, env vars, working dir). `python:3.12-slim`, `hello-go:1.0` |
| **Layer** | the filesystem changes made by one Dockerfile instruction (`RUN`, `COPY`, ...). Shared between images that have it |
| **Container** | an image + a thin **writable layer** on top + a running process. Many containers can share one image |
| **Tag** | a human name for an image version: `hello-py:1.0`. Movable: tomorrow `1.0` may point elsewhere |
| **Digest** | `sha256:...` of the image manifest. Immutable: the same digest is always the same bytes |
| **Registry** | a server that stores images: Docker Hub, GHCR, a `registry:2` on your laptop |

```
 container "hw-web"     [ writable layer ]   ← your edits go here; deleted by docker rm
                        ─────────────────
 image nginx:1.27       [ layer 7 ] read-only
                        [  ...    ] read-only
                        [ layer 1 ] read-only (debian base)
```

That picture explains Exercise 1 completely.

---

# Part C: The walkthrough

## Step 1. Run someone else's image

```bash
docker run -d --name hw-web -p 8090:80 nginx:1.27
```

| Piece | Meaning |
|---|---|
| `docker run` | create a container from an image **and** start it (= `docker create` + `docker start`) |
| `-d` | detached: run in the background, give me my terminal back. Prints the new container's ID |
| `--name hw-web` | a name instead of a random one like `eager_turing`. Names are unique per machine |
| `-p 8090:80` | publish: laptop port **8090** → container port **80** (nginx listens on 80 inside). Order is always `HOST:CONTAINER` |
| `nginx:1.27` | the image. Not on your machine yet → Docker pulls it from Docker Hub first |

```bash
curl -s http://localhost:8090 | grep -o '<title>.*</title>'
#  <title>Welcome to nginx!</title>
docker ps                         # running containers: hw-web, Up X seconds, 0.0.0.0:8090->80/tcp
docker logs hw-web                # nginx's startup lines + one access-log line per request
#  172.17.0.1 - - [...] "GET / HTTP/1.1" 200 615 "-" "curl/8.x" "-"
```

`docker logs` shows what the container's main process wrote to stdout/stderr. nginx's official
image links its log files to stdout for exactly this reason. `172.17.0.1` is the Docker bridge
gateway: from inside the container, your curl comes from there.

## Step 2. The container lifecycle

```bash
docker exec -it hw-web bash                         # open a shell INSIDE the running container
#  root@202d59719c87:/#
echo "Hello <your name>" > /usr/share/nginx/html/index.html
exit
curl -s http://localhost:8090                       # Hello <your name>
```

`docker exec` runs an extra process in an **existing** container. `-i` keeps stdin open, `-t`
gives it a terminal, so you get an interactive shell. (The nginx image has no text editor, so
`echo >` is the editor.)

Now the lifecycle:

```bash
docker stop hw-web && docker start hw-web && curl -s http://localhost:8090
#  Hello <your name>          ← survived: same container, same writable layer
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 nginx:1.27
curl -s http://localhost:8090 | grep -o '<title>.*</title>'
#  <title>Welcome to nginx!</title>   ← gone: rm deleted the writable layer, the image never changed
```

| Command | The container | Its writable layer |
|---|---|---|
| `docker stop` | process stopped (SIGTERM, then SIGKILL after 10 s), container kept | kept |
| `docker start` | same container runs again | kept |
| `docker rm -f` | stopped if running (`-f`) and **deleted** | **deleted** |

**Keeping data across `rm`: a bind mount.** Put the file on the laptop and mount the folder in:

```bash
docker rm -f hw-web
mkdir -p site && printf 'Hello <your name>\n' > site/index.html
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
docker rm -f hw-web
docker run -d --name hw-web -p 8090:80 -v "$(pwd)/site:/usr/share/nginx/html:ro" nginx:1.27
curl -s http://localhost:8090                       # Hello <your name>   ← survives rm
```

`-v HOST_PATH:CONTAINER_PATH:ro` makes the laptop folder appear at the container path, read-only
(`ro`). The container's own files at that path are hidden while the mount is there. Nothing about
the page lives in the container anymore, so deleting the container can't delete it.

> Volumes vs bind mounts: a **bind mount** is a folder you choose on the host (great for config and
> dev). A **named volume** (`-v mydata:/var/lib/postgresql/data`) is storage Docker manages for you
> (the right choice for databases, Day 4).

## Step 3. Your first Dockerfile (Python)

File: `day-02-docker-basics/python-hello/Dockerfile`

```dockerfile
FROM python:3.12-slim          # start from Debian-slim + Python 3.12 (an official image)
ENV PYTHONUNBUFFERED=1         # print() goes out immediately → docker logs/kubectl logs show it live
WORKDIR /app                   # cd /app (creates it); later relative paths are inside /app
COPY hello.py .                # copy from the BUILD CONTEXT (this folder) into /app
CMD ["python", "hello.py"]     # what runs when a container starts (overridable)
```

`hello.py` prints one line using two environment variables: `NAME` (default `world`) and
`LOOP_SECONDS` (0 = print once and exit, like a script; 10 = print every 10 s forever, like a
service; Day 3 uses this).

```bash
cd day-02-docker-basics/python-hello
docker build -t hello-py:1.0 .
docker run --rm hello-py:1.0
#  Hello, world! from Python 3.12.16 on 6eddbc6bc196
docker run --rm -e NAME=Student hello-py:1.0
#  Hello, Student! from Python 3.12.16 on 026ffec5f3cc
```

| Piece | Meaning |
|---|---|
| `-t hello-py:1.0` | tag the result |
| `.` | the **build context**: the folder whose files `COPY` can see. Sent to the daemon at the start of every build |
| `--rm` | delete the container when it exits (otherwise exited containers pile up in `docker ps -a`) |
| `-e NAME=Student` | set an environment variable in the container |
| `on 6eddbc6bc196` | the hostname = the container's short ID. A different one every run: a new container each time |

**`CMD` vs `ENTRYPOINT`:** `CMD` is a *default* command: `docker run hello-py:1.0 python -V` replaces
it. `ENTRYPOINT` is *the* program; anything after the image name becomes its **arguments**. Keep
that in mind for Step 6.

## Step 4. Multi-stage builds (Java)

File: `day-02-docker-basics/java-hello/Dockerfile`

```dockerfile
# Stage 1: compile with the full JDK.
FROM eclipse-temurin:21-jdk AS build      # JDK = compiler + runtime (~400+ MB); "AS build" names the stage
WORKDIR /src
COPY Hello.java .
RUN javac -d /out Hello.java              # compile → /out/Hello.class

# Stage 2: run on the (smaller) JRE image. The compiler never ships.
FROM eclipse-temurin:21-jre               # a NEW, clean image: runtime only
WORKDIR /app
COPY --from=build /out/Hello.class .      # take ONLY the compiled class from stage 1
CMD ["java", "-cp", "/app", "Hello"]
```

The final image is only the **last** stage. Everything in stage 1 (JDK, source, build tools) is
thrown away; `COPY --from=build` is the only bridge. That's a **multi-stage build**: build tools
stay out of production images, which makes them smaller and leaves less to attack.

```bash
cd day-02-docker-basics/java-hello
docker build -t hello-java:1.0 .
docker run --rm hello-java:1.0
#  Hello, world! from Java 21.0.13.1 on a24367676595
```

## Step 5. A smaller Java runtime with jlink

File: `day-02-docker-basics/java-hello/Dockerfile.jlink`

```dockerfile
FROM eclipse-temurin:21-jdk AS build
WORKDIR /src
COPY Hello.java .
RUN javac -d /out Hello.java
RUN jlink --add-modules java.base \                       # build a JRE with ONLY the java.base module
      --strip-debug --no-man-pages --no-header-files \    # drop what a server never needs
      --compress=zip-6 \
      --output /jre

FROM ubuntu:24.04                                          # same OS the temurin images use (glibc must match)
COPY --from=build /jre /opt/jre
COPY --from=build /out/Hello.class /app/Hello.class
ENTRYPOINT ["/opt/jre/bin/java", "-cp", "/app", "Hello"]
```

The full JRE ships ~70 modules (XML, SQL, desktop/AWT, ...). This program only uses `java.base`
(strings, `System`, `InetAddress`). `jlink` assembles a runtime with just that. For a real app, ask
`jdeps --print-module-deps app.jar` which modules it needs.

```bash
docker build -f Dockerfile.jlink -t hello-java:jlink .     # -f: use this Dockerfile instead of ./Dockerfile
docker run --rm hello-java:jlink
#  Hello, world! from Java 21.0.13.1 on 648ce83afd00
docker images hello-java
#  IMAGE              ID             DISK USAGE   CONTENT SIZE
#  hello-java:1.0     772b154c0c29        480MB          122MB
#  hello-java:jlink   9b09fdb1fcc8        180MB         51.1MB
```

> **Two size columns** (Docker 29 with the containerd image store): *DISK USAGE* = unpacked on
> disk; *CONTENT SIZE* = compressed, roughly what a pull downloads. Older Docker shows one `SIZE`
> (the unpacked one). Compare like with like.

## Step 6. From scratch (Go)

File: `day-02-docker-basics/go-hello/Dockerfile`

```dockerfile
FROM golang:1.23 AS build
WORKDIR /src
COPY go.mod .
COPY main.go .
RUN CGO_ENABLED=0 go build -ldflags="-s -w" -o /hello .
#   CGO_ENABLED=0    → pure Go, no C library calls → a STATIC binary that needs no libc
#   -ldflags="-s -w" → strip the symbol table and debug info → smaller binary

FROM scratch                       # the EMPTY image: no OS, no shell, no libc, nothing
COPY --from=build /hello /hello
ENTRYPOINT ["/hello"]
```

```bash
cd day-02-docker-basics/go-hello
docker build -t hello-go:1.0 .
docker run --rm hello-go:1.0
#  Hello, world! from Go go1.23.12 on ae76b79c941a
docker images hello-go
#  hello-go:1.0   f89e9a4bd4b2   2.08MB   654kB          ← 2 MB, against 180–480 MB above
```

Is there a shell? The lesson tries `docker run --rm -it hello-go:1.0 sh`. Watch what actually
happens:

```bash
docker run --rm hello-go:1.0 sh
#  Hello, world! from Go go1.23.12 on e414054ae1f0      ← NOT an error: "sh" became an ARGUMENT to /hello
docker run --rm --entrypoint sh hello-go:1.0 -c 'echo ok'
#  exec: "sh": executable file not found in $PATH       ← THIS is the proof: no shell in the image
```

Because the Dockerfile uses `ENTRYPOINT`, words after the image name are passed to `/hello`, which
ignores them. To replace the program you need `--entrypoint`. (With `-it` in a non-interactive
terminal you'd only get "cannot attach stdin to a TTY-enabled container"; that's about the
terminal, not the image.)

What `scratch` costs you: no shell to debug with, no CA certificates (HTTPS calls fail unless you
copy them in), no `/etc/passwd` (so no named non-root user), no timezone data.
`gcr.io/distroless/static` is the usual middle ground: those files included, still no shell.

## Step 7. Layers and `docker history`

```bash
docker history hello-go:1.0
#  IMAGE          CREATED       CREATED BY                      SIZE
#  f89e9a4bd4b2   3 weeks ago   ENTRYPOINT ["/hello"]           0B       ← metadata only
#  <missing>      3 weeks ago   COPY /hello /hello # buildkit   1.43MB   ← the only real layer
docker history hello-py:1.0 | head -8
#  a9b302c4d6ea   CMD ["python" "hello.py"]                       0B
#  <missing>      COPY hello.py . # buildkit                      12.3kB   ← your layer
#  <missing>      WORKDIR /app                                    8.19kB
#  <missing>      ENV PYTHONUNBUFFERED=1                          0B
#  <missing>      CMD ["python3"]                                 0B       ← from here down: python:3.12-slim
#  <missing>      RUN /bin/sh -c set -eux;   savedAptMark=...      41.4MB
```

- One row per instruction, newest on top. `0B` rows (`CMD`, `ENV`) only change metadata.
- `<missing>` isn't an error: those layers came from a pull or an earlier stage, so there's no
  local intermediate image ID for them.
- The Go image has 2 rows because `scratch` contributes none and the build stage is discarded.
- Layers are **shared**: ten images `FROM python:3.12-slim` store its layers once.

## Step 8. The build cache

Docker reuses a layer if the instruction is the same **and** its inputs are the same (for `COPY`,
the files' content; for `RUN`, the command text and the layer below). The moment one layer is
rebuilt, **every layer after it is rebuilt too**.

```bash
cd ~/heyjob-labs/day02/python-hello
docker build -t hello-py:cache1 .        # first time: work
docker build -t hello-py:cache1 .        # again: every step says CACHED, ~instant
echo '# change' >> hello.py
docker build -t hello-py:cache2 .        # FROM/ENV/WORKDIR cached; COPY hello.py and after rebuilt
```

The trap, with a slow step:

```dockerfile
COPY hello.py .
RUN pip install --no-cache-dir flask==3.0.3    # BAD: every code edit re-installs flask
```
```dockerfile
RUN pip install --no-cache-dir flask==3.0.3    # GOOD: cached until this line changes
COPY hello.py .
```

My measured numbers (`cache.md`): the same one-line edit to `hello.py` rebuilt in **~18.7 s** with
the install above the `COPY` and **~35–37 s** with it below. The real-world pattern is in the
course's `Dockerfile.app`:

```dockerfile
COPY requirements.txt .                         # changes rarely
RUN pip install --no-cache-dir -r requirements.txt   # cached until requirements.txt changes
COPY hello.py hello_db.py appwrite_hello.py greeter.py api.py ./   # changes often, cheap
```

**Rule:** order instructions from least to most frequently changing; copy the dependency list and
install it *before* copying the source.

Also: a `.dockerignore` file keeps junk (`.git`, `.venv`, `__pycache__`) out of the build context,
so it doesn't slow the upload or bust `COPY . .` caches.

## Step 9. Registries: local and Docker Hub

A registry speaks a simple HTTP API (`/v2/...`). Run one locally:

```bash
docker run -d --name hw-registry -p 5000:5000 registry:2
```

An image's **name says where it lives**: `localhost:5000/hello-go:1.0` = registry `localhost:5000`,
repository `hello-go`, tag `1.0`. No registry part = Docker Hub (`docker.io/library/...`).
So "pushing somewhere" = tag it with that registry's name, then push:

```bash
docker tag hello-go:1.0 localhost:5000/hello-go:1.0       # a second NAME for the same image (same ID)
docker push localhost:5000/hello-go:1.0
#  d23a7bf870b1: Pushed
#  1.0: digest: sha256:f89e9a4bd4b2... size: 479
docker tag hello-py:1.0 localhost:5000/hello-py:1.0 && docker push localhost:5000/hello-py:1.0

curl -s localhost:5000/v2/_catalog                  # {"repositories":["hello-go","hello-py"]}
curl -s localhost:5000/v2/hello-go/tags/list        # {"name":"hello-go","tags":["1.0"]}
```

Pull it back, **properly**. `docker rmi localhost:5000/hello-go:1.0` alone only removes a *name*:
the layers stay on disk under `hello-go:1.0`, so a "pull" afterwards downloads nothing. Remove every
name, then pull:

```bash
docker rmi localhost:5000/hello-go:1.0 hello-go:1.0
#  Untagged: localhost:5000/hello-go:1.0
#  Untagged: hello-go:1.0
#  Deleted: sha256:f89e9a4bd4b2...            ← "Deleted" = the image is really gone now
docker pull localhost:5000/hello-go:1.0
#  d23a7bf870b1: Pull complete
#  Digest: sha256:f89e9a4bd4b2...             ← same digest as the push: same bytes
docker run --rm localhost:5000/hello-go:1.0   # Hello, world! from Go go1.23.12 on 7adf1b07dce1
docker tag localhost:5000/hello-go:1.0 hello-go:1.0     # give it its short name back
```

`localhost` registries may use plain HTTP; any other host must be HTTPS (or listed under
`insecure-registries` in Docker's settings).

**Docker Hub:**

```bash
docker login                                       # your Docker Hub username + an access token
docker tag hello-py:1.0 <your-user>/hello-py:1.0
docker push <your-user>/hello-py:1.0
#  → https://hub.docker.com/r/<your-user>/hello-py
docker rmi <your-user>/hello-py:1.0 hello-py:1.0 localhost:5000/hello-py:1.0
docker pull <your-user>/hello-py:1.0
```

Create the access token at hub.docker.com → Account settings → Personal access tokens, and paste it
as the password. Public repos can be pulled by anyone.

---

# Part D: Clean up

```bash
docker rm -f hw-web hw-registry
docker rmi hello-py:cache1 hello-py:cache2         # experiment images
docker system df                                    # how much space images/containers/cache use
docker image prune                                  # delete dangling (untagged) images
docker builder prune                                # delete the build cache (next builds are slow again)
```

Keep `hello-py:1.0`, `hello-java:1.0`, `hello-go:1.0`: Day 3 loads them into the cluster.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Conflict. The container name "/hw-web" is already in use` | names are unique, the old one still exists (maybe stopped) | `docker rm -f hw-web` |
| `Bind for 0.0.0.0:8090 failed: port is already allocated` | another container/program has 8090 | `docker ps` to find it, or use another port |
| curl gets "connection reset"/empty reply | wrong container port (`-p 8090:89`) | nginx listens on 80: `-p 8090:80` |
| Page shows `��H e l l o` | `index.html` written by PowerShell `>` (UTF-16 + BOM) | write it from Git Bash: `printf 'Hello\n' > site/index.html` |
| Bind-mounted page is the nginx default or 403 | wrong host path: `$(pwd)` was another folder, or `site/` is empty | `docker inspect hw-web --format '{{json .Mounts}}'` |
| `exec: "sh": executable file not found` | the image has no shell (scratch/distroless) | expected; debug with logs, or `--entrypoint` into a different image |
| `docker run IMAGE sh` just runs the app | the image uses `ENTRYPOINT`, so `sh` is an argument | `docker run --entrypoint sh IMAGE` |
| Build re-runs `pip install` on every edit | `COPY` of source is above the install | dependencies first (Step 8) |
| `denied: requested access to the resource is denied` on push | not logged in, or the name doesn't start with **your** username | `docker login`; tag as `<your-user>/...` |
| `http: server gave HTTP response to HTTPS client` | pushing to a non-localhost plain-HTTP registry | use `localhost:5000`, or add it to insecure-registries |

---

# Part F: Cheat sheet

```bash
# Run
docker run -d --name N -p HOST:CTR -e K=V -v /host:/ctr:ro IMAGE
docker run --rm IMAGE                     # one-shot, auto-delete
docker run --rm --entrypoint sh IMAGE -c 'cmd'
docker exec -it N bash                    # shell into a running container
docker logs -f N                          # follow output
docker stop N / docker start N / docker rm -f N
docker ps / docker ps -a

# Build
docker build -t NAME:TAG .                # Dockerfile in .
docker build -f Dockerfile.x -t NAME:TAG .
docker history NAME:TAG                   # layers
docker images NAME                        # sizes
docker image inspect NAME:TAG --format '{{.Size}}'

# Registry
docker tag SRC REGISTRY/REPO:TAG
docker push REGISTRY/REPO:TAG
docker pull REGISTRY/REPO:TAG
curl -s localhost:5000/v2/_catalog
curl -s localhost:5000/v2/REPO/tags/list

# Space
docker system df / docker image prune / docker builder prune
```
