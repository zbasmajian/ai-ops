# Day 1 tutorial: from a bare laptop to a running Kubernetes cluster

## Purpose

Get a Windows laptop from nothing to a working local Kubernetes cluster, and understand what you just built. Every later day runs on this setup, so it is worth knowing which tool does what and how to stop, start and rebuild the cluster without fear. In a company this is the "developer workstation" baseline every engineer gets on day one.

**By the end of this day you can:**

- install the toolchain (package manager, Docker Desktop, Git, kind, kubectl, k9s)
- create, stop, start and destroy a kind cluster, and read its output
- explain that a kind "node" is just a Docker container
- use the comfort tools (k9s, lazydocker) to look around

A step-by-step walkthrough you can do from zero on a fresh machine. Every command says what it does
and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, with kind v0.33.0, kubectl
v1.37.2 and k9s v0.51.0. The `./tools/kind` outputs below come from my own runs (saved in this
folder as `*-output.txt`); the `kubectl`/`docker` outputs were captured on the `ai-ops-training`
cluster. Ports, pod names and paths will differ on your machine.

**Time:** 1–2 hours the first time (most of it is downloads). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A package manager](#step-1-a-package-manager)
  - [Step 2. Docker Desktop](#step-2-docker-desktop)
  - [Step 3. Git, set up before you clone](#step-3-git-set-up-before-you-clone)
  - [Step 4. Run `./tools/kind start` and watch it fail](#step-4-run-toolskind-start-and-watch-it-fail)
  - [Step 5. Install kind, kubectl and friends](#step-5-install-kind-kubectl-and-friends)
  - [Step 6. Start the cluster, and read the output](#step-6-start-the-cluster-and-read-the-output)
  - [Step 7. Look inside: what a "cluster" actually is here](#step-7-look-inside)
  - [Step 8. The lifecycle: stop, start, destroy](#step-8-the-lifecycle-stop-start-destroy)
  - [Step 9. The comfort tools: k9s and lazydocker](#step-9-the-comfort-tools-k9s-and-lazydocker)
  - [Step 10. Claude Code](#step-10-claude-code)
- [Part D: Stop, resume, clean up](#part-d-stop-resume-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

You need:

- A Windows 10/11 or macOS machine with **at least 16 GB RAM** and ~30 GB free disk. Docker Desktop
  plus a Kubernetes node plus later days' databases are hungry.
- Admin rights (installing Docker Desktop and WSL needs them).
- Virtualization switched on in the BIOS (Windows). Task Manager → Performance → CPU →
  "Virtualization: Enabled". If it says Disabled, Docker Desktop won't start.

**Which terminal:** on Windows use **Git Bash** for everything in this course (it comes with Git,
Step 3). Every script in the repo is bash. PowerShell is fine for `winget install ...` in Steps 1–5,
nothing else. On macOS, use the normal Terminal.

---

# Part B: The ideas

## B1. What we're building today

```
 YOUR LAPTOP
 ├── Docker Desktop  (runs a small Linux VM: WSL2 on Windows, a VM on macOS)
 │     └── Docker engine ("the daemon")
 │           └── container: ai-ops-training-control-plane     ← this ONE container is the whole cluster
 │                 ├── containerd + kubelet                    (a node's normal machinery)
 │                 ├── etcd, kube-apiserver, scheduler, ...    (the control plane, as pods)
 │                 └── your pods (busybox today; apps later)   (containers INSIDE the container)
 │
 ├── kind      → creates/deletes that container            (once, or when you destroy)
 ├── kubectl   → talks to kube-apiserver inside it          (every day)
 └── ./tools/kind → the course's wrapper around docker + kind + kubectl
```

## B2. Vocabulary

| Word | Meaning |
|---|---|
| **Docker daemon** (engine) | the background service that actually runs containers. The `docker` command is only a client that sends it requests. "Docker is installed but not running" = the client exists, the daemon doesn't |
| **Image** | a frozen filesystem + start command, e.g. `kindest/node:v1.37.0` or `busybox` |
| **Container** | a running (or stopped) instance of an image |
| **Kubernetes** | a system that keeps containers running the way you described them in YAML ("I want 1 busybox, always") |
| **Node** | a machine Kubernetes runs pods on. With kind, a node is a Docker container |
| **Control plane** | the "brain": API server, etcd (its database), scheduler, controller manager |
| **Pod** | the smallest thing Kubernetes runs: one or more containers sharing an IP |
| **Deployment** | "keep N copies of this pod running"; it recreates pods that die |
| **kind** | **K**ubernetes **in** **D**ocker: builds a real cluster out of Docker containers |
| **kubectl** | the command-line client for every Kubernetes cluster |
| **kubeconfig / context** | `~/.kube/config` holds cluster addresses + credentials; a *context* picks one. kind's is `kind-ai-ops-training` |

## B3. stop vs destroy, in one table

| | `./tools/kind stop` | `./tools/kind destroy` |
|---|---|---|
| Docker command underneath | `docker stop ai-ops-training-control-plane` | `kind delete cluster --name ai-ops-training` |
| Node container | kept, status `Exited` | deleted |
| etcd data (every object you created) | kept, inside the container's disk | gone |
| Images you loaded into the node | kept | gone |
| Kubeconfig context | kept | removed |
| Host ports (8080/8443/...) | fixed, come back on start | freed; picked again on the next start |
| Undo | `./tools/kind start` | `./tools/kind start` builds a **new, empty** cluster |

That table is the answer to half of today's homework.

---

# Part C: The walkthrough

## Step 1. A package manager

A package manager installs and updates command-line tools with one command each, and puts them on
your `PATH`.

**Windows**: `winget` is built into Windows 10 (21H2+) and 11. Check in PowerShell:

```powershell
winget --version          # → v1.x
```

If it's missing, install "App Installer" from the Microsoft Store.

**macOS**: install Homebrew (from [brew.sh](https://brew.sh)):

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
brew --version            # → Homebrew 4.x
```

## Step 2. Docker Desktop

```powershell
winget install Docker.DockerDesktop        # Windows
```
```bash
brew install --cask docker-desktop          # macOS
```

On Windows the installer enables **WSL2**, the Linux layer Docker's engine runs in. It may ask for a
reboot. Then:

1. Start Docker Desktop from the Start menu and accept the terms.
2. Wait until the bottom-left says **Engine running** (green). First start takes 1–2 minutes.
3. Test it, in Git Bash (after Step 3) or PowerShell:

```bash
docker version --format 'client {{.Client.Version}}  server {{.Server.Version}}'
#  client 29.9.3  server 29.9.3       ← two lines answered = client AND daemon work
docker run --rm hello-world
#  Hello from Docker!
#  This message shows that your installation appears to be working correctly.
```

`docker run --rm hello-world` pulls a tiny image from Docker Hub, runs it, prints the message and
deletes the container (`--rm`). The four steps it prints (client → daemon → pull → create → stream)
are exactly the client/daemon split from B2. My full output is in [`toolchain.txt`](toolchain.txt).

> If `docker version` prints the client and then an error about `dockerDesktopLinuxEngine` or
> `docker.sock`, the **client** is fine and the **daemon** isn't running. That exact error comes
> back in Exercise 4.

## Step 3. Git, set up before you clone

```powershell
winget install Git.Git                     # Windows: also installs Git Bash
```
macOS has git already (`git --version` offers to install the command-line tools).

Open **Git Bash** now and stay in it. Set these **before** cloning:

```bash
git config --global user.name  "Your Name"
git config --global user.email "you@example.com"
git config --global init.defaultBranch main
git config --global core.autocrlf input
```

| Setting | Why |
|---|---|
| `user.name` / `user.email` | stamped on every commit you make |
| `init.defaultBranch main` | new repos start on `main`, not `master` |
| `core.autocrlf input` | **the important one on Windows.** Windows ends lines with CRLF (`\r\n`), Linux with LF (`\n`). With `input`, git never *adds* CR when checking files out. A bash script with CRLF dies with `bash\r: No such file or directory`, and a Dockerfile `RUN` line with CRLF breaks in odd ways |

Clone:

```bash
cd ~                                       # Git Bash: ~ is C:\Users\<you>
git clone https://github.com/railflow/aiops-training
cd aiops-training
ls                                         # day-01-getting-started  day-02-docker-basics ... tools  docs
```

On this machine the repo lives at `C:\Workspace\aiops-training` (`/c/Workspace/aiops-training` in
Git Bash). **All commands below run from the repo root.**

Make your homework repo next to it (the course asks for a separate one so you never edit the clone):

```bash
mkdir -p ~/heyjob-labs/day01 && cd ~/heyjob-labs && git init && cd ~/aiops-training
```

(Mine is `aiops-training/heyjobs-labs/`, pushed to GitHub as `ai-ops`.)

## Step 4. Run `./tools/kind start` and watch it fail

The lesson does this on purpose: run the course script **before** kind and kubectl are installed,
and read what it tells you.

```bash
./tools/kind start
```

The script runs **preflight checks** in order and stops at the first failure:

| Check | What it runs | If it fails |
|---|---|---|
| 1. is docker installed and running | `command -v docker`, then `docker info` | "Docker is installed but the daemon is not running" + how to start it |
| 2. is kubectl installed | `command -v kubectl` | the install command for your OS (`winget install Kubernetes.kubectl` / `brew install kubectl`) |
| 3. is kind installed | `command -v kind` | the install command for your OS |
| 4. test deploy | applies a busybox Deployment and waits for it | likely causes: image pull failed, pod couldn't be scheduled |

`command -v X` prints the path of `X` if it's on `PATH` and fails otherwise. It's the portable bash
way to ask "is this installed?". The script also says loudly **"This script will not install
anything"**: it prints the fix, you run it. That's deliberate: you should know what's on your
machine.

On a fresh machine you'll get ✅ for check 1 and ❌ for check 2 with a `winget`/`brew` line to run.

## Step 5. Install kind, kubectl and friends

```powershell
# Windows (PowerShell or Git Bash)
winget install Kubernetes.kind
winget install Kubernetes.kubectl
winget install Derailed.k9s
winget install JesseDuffield.Lazydocker
winget install jqlang.jq
winget install Helm.Helm                   # used from Day 4/7, install it now
```
```bash
# macOS
brew install kind kubectl k9s lazydocker jq helm
```

**Close and reopen Git Bash** so it sees the new `PATH`. Then check, and save the result (the course
likes evidence):

```bash
{ git --version; docker --version; kind version; kubectl version --client; jq --version; helm version --short; } \
  2>&1 | tee ~/heyjob-labs/day01/toolchain.txt
#  git version 2.56.0.windows.4
#  Docker version 29.9.3, build 5457199
#  kind v0.33.0 go1.26.7 windows/amd64
#  Client Version: v1.37.2
#  Kustomize Version: v5.8.1
#  jq-1.8.2
#  v4.3.1+gc0d08d0                         ← this is HELM's version, not k9s
k9s version --short                        # Version v0.51.0 ...
```

| Tool | What it's for |
|---|---|
| kind | create/delete the cluster |
| kubectl | talk to the cluster (every day from now on) |
| k9s | a terminal UI over kubectl: browse pods, logs, describe with single keys |
| lazydocker | a terminal UI over docker: containers, logs, stats |
| jq | filter JSON (`kubectl ... -o json \| jq ...`) |
| helm | install packaged apps (Traefik, Postgres, ...) from Day 4 on |

> `tools/versions.env` pins the versions the course was written against (e.g. it says kind
> v0.27.0). Newer works fine here (v0.33.0); if something behaves differently from the lesson,
> the version gap is the first thing to check.

## Step 6. Start the cluster, and read the output

```bash
NO_COLOR=1 ./tools/kind start 2>&1 | tee ~/heyjob-labs/day01/start-output.txt
```

| Piece | Meaning |
|---|---|
| `NO_COLOR=1` | an environment variable for this one command: tells the script not to print colour codes, so the saved file is clean text |
| `2>&1` | send error output (stream 2) to the same place as normal output (stream 1), so errors are saved too |
| `\| tee file` | show the output on screen **and** write it to the file |

The first time, kind downloads the `kindest/node` image (~1 GB) and creates the cluster: 1–3 minutes.
Here is my run, section by section ([`start-output.txt`](start-output.txt); this one *resumed* an
existing cluster):

```
🔍 Preflight
  ▶ command -v docker
  → /c/Program Files/Docker/Docker/resources/bin/docker
  ▶ docker info
🐳 check 1: is docker installed and running : ✅ yes
☸️  check 2: is kubectl installed : ✅ yes
📦 check 3: is kind installed : ✅ yes
```
Lines starting with `▶` are the exact commands the script runs. You can run any of them yourself.

```
🚀 Cluster
  ▶ kind get clusters
ℹ️  Cluster ai-ops-training already exists.
  ▶ docker start ai-ops-training-control-plane
  Host ports were fixed when the cluster was created: http 8081, https 8443 (read from docker port).
  ▶ kind export kubeconfig --name ai-ops-training
Set kubectl context to "kind-ai-ops-training"
  ▶ kubectl --context kind-ai-ops-training wait --for=condition=Ready nodes --all --timeout=180s
node/ai-ops-training-control-plane condition met
```
- New cluster: `kind create cluster --config .logs/kind-config.yaml`. Existing one: just
  `docker start` its container. That's the difference between "create" and "resume".
- **Host ports**: the script picks free laptop ports at *create* time (8080 for HTTP, 8443 for
  HTTPS, plus NodePorts 30090/30500/30300/30081) and writes them to `.logs/ports.env`. When I first
  created this cluster, 8080 was busy, so it took **8081**. The ports can't change without
  recreating the cluster: Docker fixes a container's published ports when it's created.
- `kind export kubeconfig` writes the cluster's address and certificate into `~/.kube/config` and
  makes `kind-ai-ops-training` the current context.
- `kubectl wait --for=condition=Ready nodes` blocks until the node reports Ready (up to 180 s).

```
🧪 Test deploy
  ▶ kubectl --context kind-ai-ops-training apply -f -
deployment.apps/busybox unchanged
  ▶ kubectl --context kind-ai-ops-training rollout status deployment/busybox --timeout=180s
deployment "busybox" successfully rolled out
pod/busybox-5f8875dd96-l9zvc condition met
🧪 check 4: test deploy: deploy busybox : ✅ yes

🎉 Cluster: ai-ops-training is up and running.
```
- `apply -f -` reads YAML from stdin. The script pipes in a Deployment: image `busybox`, command
  `sleep infinity` (a container that does nothing, forever: perfect for "can this cluster run a
  pod?").
- `unchanged` = the Deployment already existed exactly like this (it survived the stop/start; see
  Step 8). On a brand-new cluster it says `created`.
- `rollout status` waits until the Deployment's pods are up.

The four ✅ checks and the final `Cluster: ai-ops-training` line are what Exercise 1 asks for.

## Step 7. Look inside

```bash
kubectl get nodes
#  NAME                            STATUS   ROLES           AGE   VERSION
#  ai-ops-training-control-plane   Ready    control-plane   74m   v1.37.0
```
One node, and it's both control plane and worker.

```bash
kubectl get pods                 # pods in the "default" namespace → the busybox pod
kubectl get pods -A              # -A = all namespaces
kubectl get pods -n kube-system
#  coredns-559f6c778d-ckkmm                                1/1   Running   ← cluster DNS (2 copies)
#  etcd-ai-ops-training-control-plane                      1/1   Running   ← the database of every object
#  kindnet-slp84                                           1/1   Running   ← pod networking (kind's CNI)
#  kube-apiserver-ai-ops-training-control-plane            1/1   Running   ← what kubectl talks to
#  kube-controller-manager-ai-ops-training-control-plane   1/1   Running   ← makes "desired" become "actual"
#  kube-proxy-jkk88                                        1/1   Running   ← Service IPs → pod IPs
#  kube-scheduler-ai-ops-training-control-plane            1/1   Running   ← picks a node for each pod
```

Now the Docker side:

```bash
docker ps --filter name=ai-ops-training --format 'table {{.Names}}\t{{.Image}}\t{{.Ports}}'
#  NAMES                           IMAGE                  PORTS
#  ai-ops-training-control-plane   kindest/node:v1.37.0   0.0.0.0:8080->80/tcp, 0.0.0.0:8443->443/tcp,
#                                                         0.0.0.0:30090->30090/tcp, ..., 127.0.0.1:59789->6443/tcp
```

| Published port | What it is |
|---|---|
| `127.0.0.1:59789->6443` | the Kubernetes API. kubectl connects here (random laptop port, localhost only). Not a web page |
| `8080->80`, `8443->443` | the future ingress controller's front door (Day 7) |
| `30090`, `30500`, `30300`, `30081` | NodePorts the course uses on later days |

**Where's busybox in `docker ps`?** Not there. Pods run as containers **inside** the node
container, managed by the node's own containerd. Look with the node's tool:

```bash
docker exec ai-ops-training-control-plane crictl ps
#  CONTAINER      IMAGE          STATE     NAME                      POD
#  ...            ...            Running   kube-scheduler            kube-scheduler-ai-ops-training-control-plane
#  ...            ...            Running   busybox                   busybox-5f8875dd96-...
```
`docker exec <container> <command>` runs a command inside a running container; `crictl` is the
CLI for the node's container runtime. Containers inside a container: that's kind.

## Step 8. The lifecycle: stop, start, destroy

**Stop** (frees CPU/RAM, keeps everything):

```bash
NO_COLOR=1 ./tools/kind stop 2>&1 | tee ~/heyjob-labs/day01/stop-output.txt
#  ▶ docker stop ai-ops-training-control-plane
#  🛑 Stopped cluster ai-ops-training.
NO_COLOR=1 ./tools/kind list 2>&1 | tee ~/heyjob-labs/day01/list-after-stop.txt
#  ▶ kind get clusters
#    • ai-ops-training                     ← still listed
docker ps -a | tee ~/heyjob-labs/day01/docker-ps-after-stop.txt
#  6a25ff3f35dc   kindest/node:v1.37.0   ...   Exited (137) 3 minutes ago   ai-ops-training-control-plane
```
- `kind get clusters` finds clusters by looking for containers with kind's label, **running or
  not**. A stopped container still exists, so the cluster is still listed.
- `docker ps -a`: `-a` includes stopped containers (plain `docker ps` would show nothing).
- `Exited (137)` = 128 + 9: the process was killed with SIGKILL. `docker stop` sends SIGTERM, waits
  10 s, then SIGKILL; systemd inside the node didn't exit in time. Normal for kind.

**Start again:**

```bash
./tools/kind start
#  ℹ️  Cluster ai-ops-training already exists.
#  ▶ docker start ai-ops-training-control-plane
#  deployment.apps/busybox unchanged
kubectl get pods                           # busybox is back
```
The busybox **Deployment** survived because it's stored in etcd, and etcd's files are on the
node container's disk, which `stop` doesn't touch. The *pod* you see may have a new name/restart
count: the containers were killed, and the kubelet restarted them when the node came back.

**Destroy** (deletes everything):

```bash
NO_COLOR=1 ./tools/kind destroy 2>&1 | tee ~/heyjob-labs/day01/destroy-output.txt
#  ▶ kind delete cluster --name ai-ops-training
#  Deleted nodes: ["ai-ops-training-control-plane"]
NO_COLOR=1 ./tools/kind list 2>&1 | tee ~/heyjob-labs/day01/list-after-destroy.txt
#  No kind clusters found.
./tools/kind start                         # builds a brand-new, empty cluster (busybox "created", not "unchanged")
```

> ⚠️ Destroy deletes every app, database and loaded image in the cluster. From Day 3 on that means
> real work. Use `stop` at the end of the day; use `destroy` only when you want a clean slate.

## Step 9. The comfort tools: k9s and lazydocker

**k9s**: a terminal UI over the Kubernetes API, using your current kubectl context.

```bash
k9s
```

| Key | Does |
|---|---|
| `:pods` Enter | list pods (`:deploy`, `:svc`, `:ns`, `:nodes` work the same) |
| `0` | show all namespaces |
| ↑ ↓ | select a row |
| `d` | describe (same as `kubectl describe pod ...`) |
| `l` | logs (`kubectl logs ...`) |
| `s` | shell into the container |
| `Esc` | back |
| `:q` or `Ctrl+C` | quit |

**lazydocker**: the same idea for Docker.

```bash
lazydocker
```
Left side: containers. Select `ai-ops-training-control-plane`; the right side has tabs for
**Logs** (systemd and kubelet booting), **Stats** (CPU/memory graphs) and **Config**. `[` / `]`
switch tabs, `q` quits.

Docker Desktop's own window shows the same container under *Containers*, with a stop/start button
and a log view: handy, but slower than the terminal UIs.

## Step 10. Claude Code

```bash
# Windows (PowerShell):  irm https://claude.ai/install.ps1 | iex
# macOS / Linux / Git Bash:
curl -fsSL https://claude.ai/install.sh | bash
claude --version
cd ~/aiops-training && claude
```

Log in with your Claude account. A good first prompt for today (read-only):

> Explain what the kind node container `ai-ops-training-control-plane` is, in 5 bullets. Don't edit
> anything.

Claude Code can run commands for you, but it asks permission first. Read what it wants to run
before you accept, the same way you'd read `▶` lines from `./tools/kind`.

---

# Part D: Stop, resume, clean up

```bash
./tools/kind stop          # end of the day: frees RAM, keeps everything
./tools/kind start         # next morning: resumes in ~30 s
./tools/kind list          # what clusters exist (running or stopped)
./tools/kind destroy       # only when you want a clean slate
```

Docker Desktop must be running for all of them. After you (re)start Docker Desktop, give the node
1–3 minutes before kubectl answers.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `check 1 ... ❌ no`, `failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine` | Docker Desktop (the daemon) isn't running | start Docker Desktop, wait for *Engine running*, check with `docker info` |
| Docker Desktop says *WSL is unresponsive* / hangs on *Starting* | WSL2 stuck | PowerShell as admin: `wsl --shutdown`, then start Docker Desktop again |
| `bash\r: No such file or directory` | the repo was cloned with CRLF line endings | `git config --global core.autocrlf input`, delete and re-clone |
| `kind: command not found` right after `winget install` | this terminal has the old `PATH` | close and reopen Git Bash |
| `The connection to the server 127.0.0.1:xxxxx was refused` | node not up yet (just started Docker) or cluster stopped | wait a minute; `./tools/kind start` |
| `current-context is not set` | wrong terminal (WSL has its own `~/.kube/config`) or cluster destroyed | use Git Bash; `kubectl config use-context kind-ai-ops-training` |
| Ingress port is 8081, not 8080 | 8080 was busy when the cluster was created | fine; the ports are in `.logs/ports.env`. To force: `./tools/kind destroy` then `KIND_HTTP_PORT=8080 ./tools/kind start` |
| busybox `ImagePullBackOff` | no internet / Docker Hub rate limit | check network; `kubectl describe pod -l app=busybox` shows the pull error |

---

# Part F: Cheat sheet

```bash
# Docker
docker version                 # client + daemon versions (daemon missing = not running)
docker info                    # daemon details; fails if it's down
docker ps / docker ps -a       # running / all containers
docker exec <ctr> <cmd>        # run a command inside a container

# Course cluster
./tools/kind start | stop | list | destroy
cat .logs/ports.env            # the host ports this cluster got

# kubectl
kubectl config current-context # → kind-ai-ops-training
kubectl get nodes
kubectl get pods -A            # every pod in every namespace
kubectl describe pod <name>    # details + events (why isn't it running?)
kubectl logs <pod>             # its output

# Look inside the node
docker exec ai-ops-training-control-plane crictl ps

# Saving evidence
NO_COLOR=1 <command> 2>&1 | tee file.txt
```
