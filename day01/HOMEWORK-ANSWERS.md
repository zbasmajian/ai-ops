# Day 1 homework: answers, in detail

Assignments: `day-01-getting-started/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day01/`. Run every command
from the repo root (`aiops-training/`), in Git Bash.

The `./tools/kind` outputs quoted below are my real runs, saved in this folder. Pod names, ports and
container IDs will differ on your machine.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Get `./tools/kind start` to succeed | `start-output.txt` | ✅ `start-output.txt` (and an identical `start2-output.txt`) |
| 2 | Run the full lifecycle | `*.txt` + `notes.md` | ✅ the five `.txt` files · ❌ `notes.md` missing (model answer below) |
| 3 | Tool tour | `tools.md` | ✅ `tools.md` (+ `day01.md`, a longer list) |
| 4 | Break it on purpose | `docker-down.txt` + 2 lines in `notes.md` | ⚠️ saved as `start-after-docker-stopped-output.txt` (it's actually a `list` run); notes lines missing |

---

## Exercise 1: Get `./tools/kind start` to succeed

> Run `./tools/kind start` until it succeeds and capture the plain-text output. Deliverable: four
> "yes" checks and the final "Cluster: ai-ops-training" line.

### Solution

```bash
cd ~/aiops-training
NO_COLOR=1 ./tools/kind start 2>&1 | tee ~/heyjob-labs/day01/start-output.txt
```

- `NO_COLOR=1`: no ANSI colour codes in the file (otherwise it's full of `\e[1;32m`).
- `2>&1`: error messages go into the file too. Without it, a failure would be on screen but missing
  from the evidence.
- `tee`: screen **and** file.

"Until it succeeds" means: run it, read the first ❌, do what its 💡 line says (install kubectl,
install kind, start Docker), run it again. The script never installs anything itself.

### Proof (from `start-output.txt`)

```
🐳 check 1: is docker installed and running : ✅ yes
☸️  check 2: is kubectl installed : ✅ yes
📦 check 3: is kind installed : ✅ yes
...
🧪 check 4: test deploy: deploy busybox : ✅ yes
...
🎉 Cluster: ai-ops-training is up and running.
```

Four yes checks and the final line: done.

### What each check proves

| Check | Proves | Command behind it |
|---|---|---|
| 1 | the docker client exists **and** the daemon answers | `command -v docker` + `docker info` |
| 2 | kubectl is on `PATH` | `command -v kubectl` |
| 3 | kind is on `PATH` (and prints its version) | `command -v kind` + `kind version` |
| 4 | the cluster can actually run a workload: API up, scheduler works, image pull works, container starts | `kubectl apply` busybox, `rollout status`, `wait --for=condition=Ready pod` |

Check 4 is the only one that proves the *cluster* works; 1–3 only prove tools are installed.

---

## Exercise 2: Run the full lifecycle

> Run `stop`, `list`, `docker ps -a`, `start`, `destroy`, `list` in order, saving each output with
> `tee`, then recreate the cluster. Write `notes.md` with three sentences.

### Solution

```bash
L=~/heyjob-labs/day01
NO_COLOR=1 ./tools/kind stop    2>&1 | tee $L/stop-output.txt
NO_COLOR=1 ./tools/kind list    2>&1 | tee $L/list-after-stop.txt
docker ps -a                    2>&1 | tee $L/docker-ps-after-stop.txt
NO_COLOR=1 ./tools/kind start   2>&1 | tee $L/start2-output.txt
NO_COLOR=1 ./tools/kind destroy 2>&1 | tee $L/destroy-output.txt
NO_COLOR=1 ./tools/kind list    2>&1 | tee $L/list-after-destroy.txt
./tools/kind start                                    # recreate: a NEW, empty cluster
```

### Proof

After `stop` (`stop-output.txt`, `list-after-stop.txt`, `docker-ps-after-stop.txt`):

```
  ▶ docker stop ai-ops-training-control-plane
🛑 Stopped cluster ai-ops-training.

  ▶ kind get clusters
  • ai-ops-training                                   ← still listed

6a25ff3f35dc   kindest/node:v1.37.0   ...   Exited (137) 3 minutes ago   ai-ops-training-control-plane
```

After `start` (`start2-output.txt`):

```
ℹ️  Cluster ai-ops-training already exists.
  ▶ docker start ai-ops-training-control-plane
deployment.apps/busybox unchanged                     ← it was still there
pod/busybox-5f8875dd96-l9zvc condition met
```

After `destroy` (`destroy-output.txt`, `list-after-destroy.txt`):

```
  ▶ kind delete cluster --name ai-ops-training
Deleted nodes: ["ai-ops-training-control-plane"]
No kind clusters found.
```

### `notes.md`: model answer

(This file isn't in the folder yet. Copy this in, or write your own from it.)

```markdown
# Day 1 notes

1. After `stop`, `./tools/kind list` still showed `ai-ops-training`, because `stop` only runs
   `docker stop` on the node container; the container still exists (status `Exited (137)` in
   `docker ps -a`), and `kind get clusters` finds clusters by their containers, running or not.
2. After the restart the busybox pod was still there (`deployment.apps/busybox unchanged`), because
   the Deployment is stored in etcd, whose data lives on the node container's disk, which `stop`
   keeps; the kubelet simply restarted the pod's container when the node came back.
3. `destroy` runs `kind delete cluster`, which deletes the node container itself and with it etcd
   (every object), all loaded images, the published host ports and the kubeconfig context; `stop`
   removes none of that, only the running processes.
```

### Things to notice

- **`Exited (137)`**: 137 = 128 + 9 (SIGKILL). `docker stop` asks nicely (SIGTERM), waits 10 s,
  then kills. systemd inside the node doesn't always exit in 10 s. Harmless.
- **`unchanged` vs `created`**: the busybox line tells you whether the cluster is the old one or a
  fresh one. After the final recreate it says `created`.
- **Ports**: after `destroy` + `start`, the script picks host ports again. That's the only way to
  change them (see TUTORIAL Part E).

---

## Exercise 3: Tool tour

> In k9s: `:pods`, select busybox, `d`, `Esc`, `l`, `:q`. Open lazydocker and look at the node
> container's logs and stats. Ask Claude Code to explain the kind node container in 5 bullets.
> Deliverable: `tools.md`, one line per tool + Claude's bullets + whether you agree.

### Solution

```bash
k9s                       # :pods Enter → ↓ to busybox → d → Esc → l → Esc → :q Enter
lazydocker                # select ai-ops-training-control-plane → Logs tab → Stats tab → q
cd ~/aiops-training && claude
#  > Explain what the kind node container is in 5 bullets. Don't edit anything.
```

What you see:

| Where | What |
|---|---|
| k9s `d` on busybox | the `kubectl describe` view: image `busybox`, command `sleep infinity`, node `ai-ops-training-control-plane`, and **Events** at the bottom (Scheduled → Pulling → Pulled → Created → Started) |
| k9s `l` | empty: `sleep infinity` prints nothing. Empty logs are the *right* answer here |
| lazydocker Logs | systemd boot messages, containerd and kubelet starting: the node is a mini Linux machine |
| lazydocker Stats | ~0.5–2 GB memory and a few % CPU at idle; it's the whole control plane |

### My `tools.md` (in this folder) covers all five tools

| Tool | Used it for | Liked |
|---|---|---|
| k9s | browsing the cluster: context, namespaces, pods, logs, describe | everything is a keystroke away |
| lazydocker | containers, images, logs, stats, including the node container | one screen for everything, stop/restart = one key |
| Docker Desktop | the engine on WSL that hosts the node; recovering after "WSL is unresponsive" | once healthy, `start` resumed the cluster with nothing lost |
| Terminal (Git Bash) | running the scripts and saving output with `tee` | `NO_COLOR=1 … \| tee` makes a clean record |
| Claude Code | running commands, diagnosing failures, explaining output | explained *why*, checked before anything destructive |

Claude's 5 bullets (in `tools.md`), and whether I agree:

1. **A Docker container acting as a Kubernetes node** (not a VM), built from `kindest/node:v1.37.0`.
   Agree: `docker ps` shows exactly that image.
2. **A small Linux system inside**: systemd, containerd, kubelet. Agree: that's what lazydocker's
   log tab shows, and why the API needs a few seconds after `docker start`.
3. **It's the control plane**: etcd, API server, scheduler, controller manager run as pods in
   `kube-system`. Agree: `kubectl get pods -n kube-system` lists them with the node's name.
4. **It's also the worker**: busybox runs inside it, nested, which is why `docker ps` doesn't show
   busybox. Agree: `docker exec ai-ops-training-control-plane crictl ps` does show it.
5. **Its lifecycle is the cluster's**: stop keeps, destroy deletes, and its published ports are how
   you reach it. Agree, with one correction: the bullet says ingress is on 8081/8443. That was true
   for *that* cluster (8080 was busy when it was created); the current one got 8080/8443. The
   ports are per cluster, read them from `.logs/ports.env`.

### A correction for `day01.md`

`day01.md` lists **k9s (v4.3.1)**. That's Helm's version: the last line of `toolchain.txt`
(`v4.3.1+gc0d08d0`) is from `helm version --short`. k9s on this machine is **v0.51.0**
(`k9s version --short`).

---

## Exercise 4: Break it on purpose

> Quit Docker Desktop, run `./tools/kind list` into `docker-down.txt`, restart Docker Desktop,
> re-run `list`. Deliverable: `docker-down.txt` + two lines in `notes.md`.

### Solution

```bash
# 1. Quit Docker Desktop: tray icon → Quit Docker Desktop. Wait until the icon is gone.
NO_COLOR=1 ./tools/kind list 2>&1 | tee ~/heyjob-labs/day01/docker-down.txt
# 2. Start Docker Desktop, wait for "Engine running"
./tools/kind list
```

### Proof

My run is saved as `start-after-docker-stopped-output.txt` (despite the name, the box at the top
says `📋 list`; it's exactly what Exercise 4 asks for; rename it with
`git mv start-after-docker-stopped-output.txt docker-down.txt`):

```
🐳 check 1: is docker installed and running : ❌ no
❌ Docker is installed but the daemon is not running.
💡 Start your Docker daemon, then check with: docker info
This command never starts Docker. Start it yourself, then run this again.
⚠️  docker info said:
failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine; check if the
path is correct and if the daemon is running: open //./pipe/dockerDesktopLinuxEngine: The system
cannot find the file specified.
```

After restarting Docker Desktop, `list` shows `• ai-ops-training` again: quitting Docker
Desktop stops the node container, it doesn't delete it.

### The two lines for `notes.md`: model answer

```markdown
4. With Docker Desktop quit, check 1 ("is docker installed and running") failed: `command -v docker`
   still found the client, but `docker info` couldn't reach the daemon's pipe
   `//./pipe/dockerDesktopLinuxEngine`, so the script stopped before checks 2-3.
5. The hint that applied was "Docker is installed but the daemon is not running → Start your Docker
   daemon, then check with: docker info"; `list` never starts Docker itself (only `start` tries to).
```

### Why this matters

The error names the exact thing that's missing: the **named pipe**
`//./pipe/dockerDesktopLinuxEngine` is how the docker client on Windows reaches the daemon (on
macOS/Linux it's the socket `/var/run/docker.sock`). "Cannot find the file" = nobody is listening.
Every later "the cluster is broken" moment starts with the same question: **is the daemon
running?** `docker info` answers it in one second.
