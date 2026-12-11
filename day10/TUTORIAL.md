# Day 10 tutorial: a local platform (Forgejo, a CI runner, and Nexus)

## Purpose

Build a small version of a company's developer platform on your laptop: a Git server with issues and CI (Forgejo), a CI runner that executes the pipelines, and an artifact registry (Nexus). Days 11–13, 22 and later build on this platform, so the parts you need later are marked below.

**By the end of this day you can:**

- run Forgejo on Kubernetes and understand inside vs outside service names
- register a CI runner and run a first workflow (needed later)
- follow the issue → branch → pull request loop, and see what happens when no runner is online
- install Nexus with Docker, Maven and PyPI repositories (needed before Day 11)

A step-by-step walkthrough you can do from zero. Every manifest is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My diagram of the result is in [`platform.md`](platform.md),
my reference notes in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 (8.3 GB for Docker, 4 CPUs),
kind v0.33.0, Kubernetes v1.37.0, with Traefik from Day 7. Versions that ran:
Forgejo `11-rootless`, Forgejo Runner v6.4.0, `docker:27-dind`, **Nexus 3.99.1-01 Community
Edition**. Steps 1–6 and 9 were run for real and the outputs are real. In Steps 7–8 the
repositories were created for real; the publishing commands were **not** run, because Nexus CE now
requires accepting Sonatype's licence (EULA) first, and that's yours to accept (Step 7).

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt). They were converted from
Git Bash on 2026-12-10; the Forgejo, runner and `nexus-repos.ps1` patterns were re-tested in
PowerShell against the running cluster. Nexus wasn't running for that re-test, so the Nexus API
calls in Steps 7–8 are converted but not re-run. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

**Time:** about 3 hours (image pulls are a big part). **Cost:** nothing. **Memory:** Nexus alone
wants 1.5–3 GB; close other heavy things.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The namespace and Forgejo](#step-1-forgejo)
  - [Step 2. An admin user and a repository](#step-2-admin-and-repo)
  - [Step 3. The runner](#step-3-the-runner)
  - [Step 4. A first workflow](#step-4-a-first-workflow)
  - [Step 5. Issue → branch → pull request](#step-5-issue-to-pr)
  - [Step 6. When the runner is gone](#step-6-no-runner)
  - [Step 7. Nexus](#step-7-nexus)
  - [Step 8. Publish an image, a jar and a wheel](#step-8-publish)
  - [Step 9. Where the data lives](#step-9-data)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- The Day 7 cluster (`kind-ai-ops-training`) with **Traefik** on host port 8080, and the NodePorts
  `30081` and `30500` in the kind config (they are in the Day 7 config).
- `kubectl`, `git`, `docker` (Day 1). `curl.exe` ships with Windows 10.
- Enough memory:

  ```powershell
  docker info --format 'Memory: {{.MemTotal}} bytes, CPUs: {{.NCPU}}'
  #  Memory: 8330461184 bytes, CPUs: 4          ← ~8 GB was enough for everything below
  ```

## A1. Four PowerShell rules for this day

The lesson's commands were written for Git Bash. These are the four differences that matter
today; every command below already follows them.

| # | Rule | Why |
|---|---|---|
| 1 | Set variables as `$NAME = value` | `NAME=value` (Bash) gives *"The term 'NAME=...' is not recognized"* |
| 2 | Write **`curl.exe`**, never `curl` | in Windows PowerShell `curl` is an alias for `Invoke-WebRequest`, which has different options (`-s`, `-u` and `-o` fail) |
| 3 | Talk to the Forgejo **API** with `Invoke-RestMethod` at `http://127.0.0.1:8080` plus a `Host: forgejo.localhost` header | browsers, `curl.exe` and git resolve `*.localhost` to your machine by themselves; **Windows' own name lookup doesn't**, so `Invoke-RestMethod http://forgejo.localhost:8080` fails with *"The remote name could not be resolved"*. Sending the hostname as a header is exactly what a browser does: Traefik routes on that header (see the Day 10 Ingress) |
| 4 | Don't pass JSON or jq filters with `"` inside to programs (`curl.exe -d '{"a":1}'`, `jq '.x=="y"'`) | Windows PowerShell 5.1 **strips the inner double quotes** when it calls a program, so the JSON or filter arrives broken. Send JSON with `Invoke-RestMethod -Body` instead (it's a PowerShell command, so nothing is stripped), and filter with `Where-Object` instead of jq |

And: PowerShell continues a long line with a **backtick** `` ` `` at the very end (Bash: `\`).

---

# Part B: The ideas

## B1. What a company's "inner loop" platform is

```
 developer ──push──▶  Git server  ──"a job is waiting"──▶  CI runners  ──publish──▶  artifact registry
                     (code, issues,                       (run the            (images, jars, wheels:
                      PRs, CI config)                      pipelines)          what deploys pull)
```

| Box | Here | In a company |
|---|---|---|
| Git server + issues + CI control plane | **Forgejo** | GitHub Enterprise, GitLab, Bitbucket |
| CI workers | **Forgejo Runner** (+ Docker-in-Docker) | GitHub Actions runners, GitLab runners, Jenkins agents |
| Artifact registry | **Nexus** | Artifactory, Nexus Pro, ECR/GAR + CodeArtifact |

Running them yourself shows how they connect: how a runner finds work, why a job can wait forever,
what has to be backed up.

## B2. Two names for everything

Every service here has **an inside name and an outside name**:

| Who calls | Forgejo | Nexus |
|---|---|---|
| Pods (the runner, job containers) | `forgejo.platform.svc.cluster.local:3000` | `nexus.platform.svc.cluster.local:8081` / `:5000` |
| You, on the laptop | `http://forgejo.localhost:8080` (Traefik Ingress) | `http://localhost:30081` / `localhost:30500` (NodePort) |

The inside name only resolves inside the cluster; the outside name only makes sense from the host.
You'll see both in the outputs below.

How `forgejo.localhost:8080` reaches Forgejo's port 3000: host 8080 → kind node port 80
(`extraPortMappings` in the kind config) → Traefik (`hostPort: 80`) → the Ingress rule for host
`forgejo.localhost` → Service `forgejo:3000` → the pod's port 3000.

## B3. How CI runners get work: they *pull*

The runner isn't called by Forgejo. It **polls** Forgejo: "anything for labels `docker`,
`ubuntu-latest`?". A pushed workflow becomes a queued job; a runner with a matching label takes
it. No matching runner online → the job waits. Step 6 shows this.

---

# Part C: The walkthrough

## Step 1. Forgejo

```powershell
cd C:\Workspace\aiops-training
kubectl apply -f day-10-local-platform\platform\00-namespace.yaml
kubectl apply -f day-10-local-platform\platform\forgejo.yaml
kubectl -n platform rollout status deploy/forgejo --timeout=300s
```

File: `day-10-local-platform/platform/forgejo.yaml`, four objects.

```yaml
apiVersion: v1
kind: PersistentVolumeClaim               # 1. disk for repos, the SQLite DB, CI logs
metadata: {name: forgejo-data, namespace: platform}
spec:
  accessModes: [ReadWriteOnce]            # one node at a time
  resources: {requests: {storage: 2Gi}}
---
apiVersion: apps/v1
kind: Deployment                          # 2. the Forgejo server
metadata: {name: forgejo, namespace: platform, labels: {app: forgejo}}
spec:
  replicas: 1
  strategy: {type: Recreate}              # stop the old pod BEFORE starting the new one:
                                          #   two pods must never write one SQLite file / RWO disk
  selector: {matchLabels: {app: forgejo}}
  template:
    metadata: {labels: {app: forgejo}}
    spec:
      securityContext: {fsGroup: 1000}    # files on the volume get group 1000 = the rootless image's user
      containers:
        - name: forgejo
          image: codeberg.org/forgejo/forgejo:11-rootless     # major version 11, runs as non-root
          env:                            # FORGEJO__<section>__<KEY> = a line in app.ini
            - {name: FORGEJO__server__DOMAIN, value: forgejo.platform.svc.cluster.local}
            - {name: FORGEJO__server__ROOT_URL, value: "http://forgejo.platform.svc.cluster.local:3000/"}
                                          #   the URL Forgejo hands out (clone URLs, links). Set to the
                                          #   IN-CLUSTER name so job containers can clone from it.
            - {name: FORGEJO__server__HTTP_PORT, value: "3000"}
            - {name: FORGEJO__server__DISABLE_SSH, value: "true"}      # HTTP(S) git only
            - {name: FORGEJO__database__DB_TYPE, value: sqlite3}       # a file, no DB server (learning only)
            - {name: FORGEJO__security__INSTALL_LOCK, value: "true"}   # skip the web install wizard
            - {name: FORGEJO__actions__ENABLED, value: "true"}         # turn on Forgejo Actions (CI)
            - {name: FORGEJO__service__DISABLE_REGISTRATION, value: "true"}  # nobody can sign up; admins create users
          ports: [{containerPort: 3000}]
          readinessProbe: {httpGet: {path: /api/healthz, port: 3000}, initialDelaySeconds: 10, periodSeconds: 5}
          resources:
            requests: {cpu: 100m, memory: 256Mi}
            limits: {memory: 768Mi}
          volumeMounts:
            - {name: data, mountPath: /var/lib/gitea}                  # Forgejo is a Gitea fork: same paths
      volumes:
        - name: data
          persistentVolumeClaim: {claimName: forgejo-data}
---
apiVersion: v1
kind: Service                             # 3. stable in-cluster name: forgejo.platform.svc:3000
metadata: {name: forgejo, namespace: platform}
spec:
  selector: {app: forgejo}
  ports: [{name: http, port: 3000, targetPort: 3000}]
---
apiVersion: networking.k8s.io/v1
kind: Ingress                             # 4. outside name: forgejo.localhost → Traefik → Service
metadata: {name: forgejo, namespace: platform}
spec:
  ingressClassName: traefik
  rules:
    - host: forgejo.localhost
      http:
        paths:
          - path: /
            pathType: Prefix
            backend: {service: {name: forgejo, port: {number: 3000}}}
```

```powershell
kubectl -n platform get pods,svc,pvc,ingress
#  pod/forgejo-5cdbd6d6b5-44v2n   1/1   Running
#  service/forgejo   ClusterIP   10.96.252.51   <none>   3000/TCP
#  persistentvolumeclaim/forgejo-data   Bound   pvc-f1969139-...   2Gi   RWO   standard
#  ingress.networking.k8s.io/forgejo   traefik   forgejo.localhost   80
curl.exe -s -o NUL -w "%{http_code}`n" http://forgejo.localhost:8080/api/healthz     # 200
```

| Piece | Meaning |
|---|---|
| `curl.exe` | the real curl (rule 2) |
| `-s` | silent: no progress bar |
| `-o NUL` | throw the response body away (`NUL` is Windows' `/dev/null`) |
| ``-w "%{http_code}`n"`` | print only the HTTP status code, then a newline (`` `n `` is PowerShell's newline) |

> **What happened to me:** the first pull failed: Codeberg (Forgejo's image host) answered
> `connection refused`, then `503 Service Unavailable`. The pod sat in `ImagePullBackOff` for 5
> minutes. `docker pull` on the host worked a minute later, and deleting the pod made the kubelet
> retry and succeed. (`kind load docker-image` failed with `content digest ... not found`, the usual
> multi-platform image problem.) A third-party image host is a dependency of your platform: a real
> company mirrors these images into its own registry (Nexus!).

## Step 2. An admin user and a repository

Registration is disabled, so create the admin with Forgejo's CLI inside the pod:

```powershell
$FJ_PW = [Net.NetworkCredential]::new('', (Read-Host "new Forgejo admin password" -AsSecureString)).Password
kubectl -n platform exec deploy/forgejo -- forgejo admin user create `
  --username labadmin --password $FJ_PW --email labadmin@example.invalid `
  --admin --must-change-password=false
#  New user 'labadmin' has been successfully created!
```

| Piece | Meaning |
|---|---|
| `Read-Host "..." -AsSecureString` | ask for the password without showing what you type (Bash: `read -rsp`) |
| `[Net.NetworkCredential]::new('', ...).Password` | turn that hidden input back into plain text in `$FJ_PW`, so it can be passed to `kubectl` |
| `kubectl -n platform exec deploy/forgejo -- forgejo admin user create ...` | run Forgejo's own admin tool inside the Forgejo pod; everything after `--` runs in the container |
| `` ` `` at line ends | the command continues on the next line |

`$FJ_PW` lives only in this PowerShell window. Avoid a `"` in the password: it's awkward to pass
through to programs in Windows PowerShell.

Open <http://forgejo.localhost:8080> and sign in. Now **create the repository**. Easiest in the
UI: **+ → New repository**, name `hello-apps`, leave **"Initialize repository" unchecked** (an
initial README would make your first push be rejected), **Create repository**. Or with the REST API
(`/api/v1`, basic auth):

```powershell
$FJ   = 'http://127.0.0.1:8080/api/v1'
$FJ_H = @{
  Host          = 'forgejo.localhost'
  Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("labadmin:$FJ_PW"))
}
Invoke-RestMethod -Method Post "$FJ/user/repos" -Headers $FJ_H -ContentType application/json `
  -Body '{"name":"hello-apps"}' | Select-Object full_name, clone_url
#  full_name            clone_url
#  ---------            ---------
#  labadmin/hello-apps  http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-apps.git   ← the INSIDE name (ROOT_URL)
```

| Piece | Meaning |
|---|---|
| `$FJ = 'http://127.0.0.1:8080/api/v1'` | Forgejo's API, reached by IP because PowerShell can't resolve `forgejo.localhost` (rule 3) |
| `Host = 'forgejo.localhost'` | tells Traefik which app you want: it routes on this header |
| `Authorization = 'Basic ' + base64("user:password")` | **basic auth**: what `curl -u user:password` builds for you |
| `Invoke-RestMethod -Method Post ... -Body '{...}'` | send JSON and turn the JSON answer into an object |
| `Select-Object full_name, clone_url` | show just those two fields (Bash used `jq -r '.full_name, .clone_url'`) |

Keep `$FJ` and `$FJ_H`: Step 4 uses them again.

That clone URL doesn't work from your laptop. From the host, use the outside name (git resolves
`forgejo.localhost` itself):

> ⚠️ **The folder must be its own git repository.** If it sits inside another repo (like
> `heyjobs-labs`) and has no `.git` of its own, git silently uses the outer repo: the remote, your
> commits and your pushes all go to the wrong place, and a workflow in a subfolder never runs.
> Check with `git rev-parse --show-toplevel`: it must print the practice folder itself. If not:
> `git init -b main` inside it (and keep it out of the outer repo, e.g. a `hello-labs/` line in the
> outer repo's `.git\info\exclude`).

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs     # its own git repo; mine has greeter.py + tests/
git rev-parse --show-toplevel                              # must print ...\hello-labs itself
git branch --show-current                                  # must print main (else see the note)
git remote add forgejo http://forgejo.localhost:8080/labadmin/hello-apps.git
git push forgejo main                  # Git Credential Manager asks for labadmin + the password
```

- `git remote add forgejo URL`: give the Forgejo repo the short name `forgejo` in this local repo.
- If your branch is called `master`: `git push forgejo master:main` (push local `master` as `main`).
- `remote: Push to create is not enabled for users` + `403`: the repository doesn't exist yet.
  Forgejo doesn't create repos on push; create `hello-apps` first (above), then push again.

## Step 3. The runner

A runner must **register** with Forgejo using a token, once:

```powershell
cd C:\Workspace\aiops-training
$RUNNER_TOKEN = kubectl -n platform exec deploy/forgejo -- forgejo forgejo-cli actions generate-runner-token
$RUNNER_TOKEN                          # check: one long string of letters and numbers
kubectl -n platform create secret generic runner-token --from-literal=token="$RUNNER_TOKEN"
kubectl apply -f day-10-local-platform\platform\runner.yaml
kubectl -n platform rollout status deploy/forgejo-runner --timeout=300s
```

| Line | What it does |
|---|---|
| `$RUNNER_TOKEN = kubectl ... generate-runner-token` | run Forgejo's CLI in its pod to make a one-time **registration token** (the runner's "invite code"), and keep the output in a variable (Bash: `RUNNER_TOKEN=$(...)`) |
| `kubectl create secret generic runner-token --from-literal=token=...` | store it as a Kubernetes Secret, so the runner reads it without it being written in the YAML |
| `kubectl apply -f runner.yaml` | create the runner; on first start it registers with the token, then waits for jobs |
| `rollout status ... --timeout=300s` | wait until the runner pod is up (or give up after 5 minutes) |

If `create secret` says *"already exists"* (a retry), run
`kubectl -n platform delete secret runner-token` and repeat that line.

File: `day-10-local-platform/platform/runner.yaml`

```yaml
kind: ConfigMap
metadata: {name: runner-config, namespace: platform}
data:
  config.yml: |
    runner:
      file: /data/.runner          # where the registration (ID + secret) is saved
      capacity: 1                  # ONE job at a time
      timeout: 3h
    container:
      network: host                # job containers share the pod's network (so they resolve *.svc names)
      docker_host: "-"             # don't mount the Docker socket into job containers
  start.sh: |
    #!/bin/sh
    set -eu
    cd /data
    if [ ! -f /data/.runner ]; then                    # not registered yet? register once
      forgejo-runner register --no-interactive \
        --instance "http://forgejo.platform.svc.cluster.local:3000" \
        --token "$RUNNER_TOKEN" --name kind-runner \
        --labels "docker:docker://node:20-bookworm,ubuntu-latest:docker://node:20-bookworm"
                                   # label "docker" (and "ubuntu-latest") = run the job in a node:20-bookworm container
    fi
    exec forgejo-runner daemon --config /config/config.yml     # then poll for jobs forever
---
kind: Deployment
metadata: {name: forgejo-runner, namespace: platform}
spec:
  replicas: 1
  template:
    spec:
      containers:
        - name: runner                                  # the agent: polls Forgejo, starts job containers
          image: code.forgejo.org/forgejo/runner:6
          command: ["/bin/sh", "/config/start.sh"]
          env:
            - {name: DOCKER_HOST, value: "tcp://127.0.0.1:2375"}      # talk to the sidecar's Docker
            - name: RUNNER_TOKEN
              valueFrom: {secretKeyRef: {name: runner-token, key: token}}
          volumeMounts:
            - {name: config, mountPath: /config}
            - {name: data, mountPath: /data}
        - name: dind                                    # sidecar: a whole Docker daemon in the pod
          image: docker:27-dind
          args: ["--insecure-registry=nexus.platform.svc.cluster.local:5000"]   # allow plain-HTTP pushes to Nexus
          env:
            - {name: DOCKER_TLS_CERTDIR, value: ""}     # listen on plain TCP 2375 (no TLS)
          securityContext: {privileged: true}           # DinD needs full privileges: learning only
          resources: {limits: {memory: 2Gi}}
      volumes:
        - {name: config, configMap: {name: runner-config}}
        - {name: data, emptyDir: {}}                    # registration + image cache die with the pod (see Step 6)
```

(The `start.sh` inside the ConfigMap is a Linux shell script that runs *in the container*, so it
stays Bash-style. Only the commands you type change.)

Both containers in one pod share `localhost`, so `tcp://127.0.0.1:2375` reaches the sidecar.

```powershell
kubectl -n platform logs deploy/forgejo-runner -c runner --tail=15
#  level=info msg="Starting runner daemon"
#  Error: cannot ping the docker daemon ... Cannot connect to the Docker daemon at tcp://127.0.0.1:2375
#  ... (restart) ...
#  level=info msg="runner: kind-runner, with version: v6.4.0, with labels: [docker ubuntu-latest], declared successfully"
#  level=info msg="[poller 0] launched"
```

The first error is a **startup race**: the runner started before `dind` was listening, exited, and
Kubernetes restarted it (`RESTARTS 3`) until it worked. Harmless here; a real fix is a startup
check that waits for the Docker port.

## Step 4. A first workflow

File: `day-10-local-platform/platform/workflows/hello.yaml`. GitHub Actions syntax, read by Forgejo
from `.forgejo/workflows/`:

```yaml
name: hello
on: [push]                       # run on every push, to any branch
jobs:
  hello:
    runs-on: docker              # a runner LABEL: our runner registered "docker"
    steps:
      - uses: actions/checkout@v4          # clone the repo into the job container
      - name: Say hello
        run: |
          echo "Hello from a Forgejo Actions job"
          uname -a
          ls -la
```

In your repo folder (the one you pushed in Step 2):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
New-Item -ItemType Directory -Force .forgejo\workflows | Out-Null
Copy-Item C:\Workspace\aiops-training\day-10-local-platform\platform\workflows\hello.yaml .forgejo\workflows\
git add .forgejo
git commit -m "Add a hello workflow"
git push forgejo main
```

| Line | Bash equivalent | What it does |
|---|---|---|
| `New-Item -ItemType Directory -Force DIR \| Out-Null` | `mkdir -p DIR` | create the folder (and parents); `-Force` = no error if it exists; `Out-Null` hides the listing |
| `Copy-Item FILE DIR\` | `cp FILE DIR/` | copy the workflow in |
| three separate `git` lines | `a && b && c` | PowerShell 5.1 has no `&&`; if one fails, don't run the next |

Watch it at <http://forgejo.localhost:8080/labadmin/hello-apps/actions>, or with the API (uses
`$FJ` / `$FJ_H` from Step 2; in a new window, set them again):

```powershell
(Invoke-RestMethod "$FJ/repos/labadmin/hello-apps/actions/tasks" -Headers $FJ_H).workflow_runs |
  ForEach-Object { "run $($_.run_number) $($_.status) $($_.head_branch) $($_.head_sha.Substring(0,7))" }
#  run 1 running main 09e4d79       ... about 5 minutes later ...
#  run 1 success main 09e4d79
```

- `(Invoke-RestMethod ...).workflow_runs`: the answer is an object; take its `workflow_runs` list.
- `ForEach-Object { "..." }`: one line of text per run. `$_` is the current run; `$(...)` inside
  a string inserts a value; `.Substring(0,7)` is the short commit ID (Bash's jq: `.head_sha[0:7]`).

The job log (from the UI, or `.../actions/runs/1/jobs/0/logs`):

```
🚀  Start image=node:20-bookworm
  🐳  docker pull image=node:20-bookworm          ← the slow part the first time (~400 MB)
  ☁  git clone 'https://data.forgejo.org/actions/checkout' # ref=v4     ← actions come from data.forgejo.org
⭐ Run Main actions/checkout@v4
[command]/usr/bin/git remote add origin http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-apps
⭐ Run Main Say hello
Hello from a Forgejo Actions job
Linux forgejo-runner-847786d979-f5z42 6.18.58.1-microsoft-standard-WSL2 ... x86_64 GNU/Linux
total 24 ...
🏁  Job succeeded
```

Notice: the job clones from the **inside** name (that's why `ROOT_URL` is set to it), and `uname`
prints the **runner pod's** name because of `network: host`.

## Step 5. Issue → branch → pull request

The everyday loop. In the UI: **Issues → New issue**, "Add /healthz test". It gets number **#1**.

```powershell
git checkout -b add-healthz-test
# ... add the test ...
git commit -am "Add /healthz test" -m "Fixes #1"
git push forgejo add-healthz-test
#  remote: Create a new pull request for 'add-healthz-test':
#  remote:   http://forgejo.platform.svc.cluster.local:3000/labadmin/hello-apps/compare/main...add-healthz-test
```

Two `-m` options make a two-paragraph commit message: the title, a blank line, then `Fixes #1`.
(The Bash version typed a newline inside the quotes; two `-m` is the same result and works in any
shell.)

The suggested link uses the inside name again: open it as `http://forgejo.localhost:8080/...`.
Create the pull request (**Pull requests → New**, `add-healthz-test` → `main`). It gets number
**#2**: issues and PRs share one number sequence. The branch push also triggered run 2 (`on: push`),
which passed in **26 s**: the image was already cached.

On the issue page you'll see both references: "referenced this issue from a commit" and "a pull
request". **Merge the PR, and issue #1 closes by itself**: `Fixes #N` (also `Closes`, `Resolves`)
in a commit that reaches the default branch closes the issue.

## Step 6. No runner

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0
# push something (I merged the PR, which pushes a merge commit to main)
```

The Actions page shows the new run as **Waiting**, with the hint "**No matching online runner with
label: docker**". It stays like that forever: nothing fails, nothing times out.

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=1
kubectl -n platform logs deploy/forgejo-runner -c runner -f      # Ctrl+C to stop following
#  11:17:17 runner: kind-runner ... declared successfully
#  11:17:20 task 3 repo is labadmin/hello-apps ...          ← picked up 3 s after coming back
```

What I measured: merged at 11:15:50, waiting until the runner came back at 11:17:17, done at
11:21:40. That's **4 minutes** to run, against 26 s for run 2, because the runner's `/data` and the
DinD image cache are `emptyDir`: a new pod re-registers and pulls `node:20-bookworm` again.

> The `/actions/tasks` API lists only jobs a runner has **taken**. A waiting run isn't in it (my
> run 3 was invisible there until the runner came back). Use the web page to see the queue.

## Step 7. Nexus

```powershell
cd C:\Workspace\aiops-training
kubectl apply -f day-10-local-platform\platform\nexus.yaml
kubectl -n platform rollout status deploy/nexus --timeout=600s      # 2–5 minutes: it's a big Java app
```

File: `day-10-local-platform/platform/nexus.yaml`

```yaml
kind: PersistentVolumeClaim
metadata: {name: nexus-data, namespace: platform}
spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 5Gi}}}     # all artifacts + its DB
---
kind: Deployment
spec:
  strategy: {type: Recreate}                     # one writer on the data dir
  template:
    spec:
      securityContext: {fsGroup: 200}            # the nexus user's group in the image
      containers:
        - name: nexus
          image: sonatype/nexus3:latest          # pin a real tag in tools/versions.env ("latest" moves)
          env:
            - name: INSTALL4J_ADD_VM_PARAMS
              value: "-Xms1g -Xmx1g -XX:MaxDirectMemorySize=1g"     # cap the JVM to fit a laptop
          ports:
            - {name: ui, containerPort: 8081}    # web UI + REST API + Maven/PyPI repos (under /repository/...)
            - {name: docker, containerPort: 5000}   # Docker registry: Docker needs its own port per repo
          readinessProbe:
            httpGet: {path: /service/rest/v1/status, port: 8081}
            initialDelaySeconds: 60
            failureThreshold: 30                 # allow up to 60 + 30×10 s to start
          resources:
            requests: {cpu: 250m, memory: 1536Mi}
            limits: {memory: 3Gi}
          volumeMounts: [{name: data, mountPath: /nexus-data}]
---
kind: Service
spec:
  type: NodePort                                 # reachable from the host, through the kind port mappings
  ports:
    - {name: ui, port: 8081, targetPort: 8081, nodePort: 30081}
    - {name: docker, port: 5000, targetPort: 5000, nodePort: 30500}
```

Nexus is reached at plain `localhost:30081` (a NodePort, no Traefik), so `Invoke-RestMethod` can
use the normal URL; no `Host` header trick needed.

**First login.** Nexus writes a random admin password into its data directory on first start.
Read it, choose your own, and set it through the API:

```powershell
$NX_INIT = kubectl -n platform exec deploy/nexus -- cat /nexus-data/admin.password
$NEXUS_PASSWORD = [Net.NetworkCredential]::new('', (Read-Host "new Nexus admin password" -AsSecureString)).Password
$env:NEXUS_PASSWORD = $NEXUS_PASSWORD           # for the script and docker -e below
function Get-NexusAuth($pw) { @{ Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$pw")) } }
$NX = 'http://localhost:30081/service/rest/v1'

(Invoke-WebRequest -UseBasicParsing -Method Put "$NX/security/users/admin/change-password" `
  -Headers (Get-NexusAuth $NX_INIT) -ContentType text/plain -Body $NEXUS_PASSWORD).StatusCode    # 204
$NX_AUTH = Get-NexusAuth $NEXUS_PASSWORD        # from now on, log in with the new password
```

| Piece | Meaning |
|---|---|
| `$NX_INIT = kubectl exec ... cat /nexus-data/admin.password` | read the one-time password from inside the pod. (No path problem in PowerShell: Git Bash needed `MSYS_NO_PATHCONV=1` here) |
| `$env:NEXUS_PASSWORD = ...` | also put it in an **environment variable**, which programs started from this window can read (`$NEXUS_PASSWORD` alone is only a PowerShell variable) |
| `function Get-NexusAuth($pw) {...}` | a small helper that builds the basic-auth header for user `admin` |
| `Invoke-WebRequest ... -Method Put .../change-password -Body $NEXUS_PASSWORD` | change the admin password; the body is the new password as plain text |
| `.StatusCode` → `204` | "No Content": success with nothing to say |

(Or sign in at <http://localhost:30081> with `admin` + that password: the onboarding wizard asks
for a new password, anonymous access, and **the licence**.)

**The repositories.** The course's `nexus-repos.sh` is a Bash script (in PowerShell, `bash` even
starts WSL's Bash, not Git Bash). Use the PowerShell version, which sends the same three requests:
[`nexus-repos.ps1`](nexus-repos.ps1).

```powershell
.\heyjobs-labs\day10\nexus-repos.ps1
#  POST docker/hosted -> HTTP 201         ← 201 = created (first run)
#  POST maven/hosted -> HTTP 400          ← maven-releases already exists in a new Nexus: OK
#  POST pypi/hosted -> HTTP 201
# running it again prints HTTP 400 for all three: "already exists"

(Invoke-RestMethod "$NX/repositories" -Headers $NX_AUTH) | Where-Object type -eq hosted | Format-Table name, format
#  name            format
#  ----            ------
#  maven-releases  maven2
#  maven-snapshots maven2
#  nuget-hosted    nuget
#  docker-hosted   docker
#  pypi-hosted     pypi
```

- The script reads the password from `$env:NEXUS_PASSWORD` and sends three REST calls. It
  accepts 400 ("already exists"), so it's safe to run twice. If it says *"running scripts is
  disabled"*: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once.
- `Where-Object type -eq hosted` keeps only hosted repositories (Bash used jq's
  `select(.type=="hosted")`, which breaks in PowerShell: rule 4).
- The **parentheses around `Invoke-RestMethod`** matter: in Windows PowerShell 5.1, when the API
  answers with a JSON list, `Invoke-RestMethod` passes the whole list down the pipe as *one* item,
  so `Where-Object` finds nothing and you get an empty table. `( ... )` runs the call first and
  then sends the items one by one.

**Docker login needs two more things:**

```powershell
# 1. the Docker Bearer Token realm, or docker login is refused
Invoke-RestMethod -Method Put "$NX/security/realms/active" -Headers $NX_AUTH -ContentType application/json `
  -Body '["NexusAuthenticatingRealm","DockerToken"]'          # no output = OK (204)
# 2. the licence
$NEXUS_PASSWORD | docker login localhost:30500 -u admin --password-stdin
#  Error response from daemon: login attempt to http://localhost:30500/v2/ failed with status: 403 Forbidden
curl.exe -s -u "admin:$NEXUS_PASSWORD" http://localhost:30500/v2/
#  You must accept the End User License Agreement (EULA) through the onboarding wizard or REST API
#  before proceeding. See https://links.sonatype.com/products/nxrm3/docs/ce-onboarding for details.
```

- `$NEXUS_PASSWORD | docker login ... --password-stdin`: hand the password to Docker through the
  pipe instead of the command line (Bash: `printf '%s' "$NEXUS_PASSWORD" | ...`).
- `curl.exe -u "admin:..."` is fine here: no JSON, no inner quotes.

**Recent Nexus Community Edition (3.99 here) refuses all uploads until the EULA is accepted.**
That's a legal agreement between you and Sonatype, so I stopped here. Read it and accept it in the
UI (sign in as admin → the onboarding wizard), or through the REST API described at the link. Then
Step 8 works. (Docker allows plain HTTP to `localhost:*` registries, so no `insecure-registries`
setting is needed on the laptop.)

## Step 8. Publish

> Not run by me (the EULA, Step 7). These are the standard commands for each format; expect to
> adjust small things. They use `$NEXUS_PASSWORD` / `$env:NEXUS_PASSWORD` from Step 7.

**An image** (Docker repository on port 30500):

```powershell
docker tag hello-py-app:1.1 localhost:30500/hello-py-app:1.1
docker push localhost:30500/hello-py-app:1.1
```

**A jar** (Maven repository under `/repository/maven-releases/`). Credentials go in a
`settings.xml` that reads them from the environment:

```powershell
$settings = @'
<settings><servers><server>
  <id>nexus</id><username>admin</username><password>${env.NEXUS_PASSWORD}</password>
</server></servers></settings>
'@
[IO.File]::WriteAllText("$env:TEMP\settings.xml", $settings)       # UTF-8 without a BOM

cd C:\Workspace\aiops-training\day-04-data-services-and-appwrite\java-app      # any Maven project
docker run --rm -e NEXUS_PASSWORD -v "${PWD}:/src" -v "$env:TEMP\settings.xml:/s.xml" -v maven-repo:/root/.m2 -w /src `
  maven:3.9-eclipse-temurin-21 mvn -B -s /s.xml package deploy:deploy-file '-DskipTests' `
  '-Dfile=target/app.jar' '-DgroupId=com.example' '-DartifactId=hello-java-app' '-Dversion=1.0.0' '-Dpackaging=jar' `
  '-DrepositoryId=nexus' '-Durl=http://host.docker.internal:30081/repository/maven-releases/'
```

| Piece | Meaning |
|---|---|
| `@' ... '@` | a here-string: the XML exactly as written. Single quotes, so PowerShell leaves `${env.NEXUS_PASSWORD}` alone for **Maven** to fill in |
| `[IO.File]::WriteAllText(...)` | write the file **without** a byte-order mark (`Set-Content -Encoding utf8` in PowerShell 5.1 adds one, and XML parsers can choke on it) |
| `-e NEXUS_PASSWORD` | pass the environment variable of that name into the container (set in Step 7 as `$env:NEXUS_PASSWORD`) |
| `"${PWD}:/src"` | the current folder, mounted at `/src`. The braces matter: `"$PWD:/src"` breaks in PowerShell |
| `'-Dversion=1.0.0'` in quotes | Windows PowerShell splits an unquoted `-Dname=value` at the first `.` (`-Dversion=1` + `.0.0`). Quoting every `-D...` avoids it |

`host.docker.internal` = "the host" from inside a Docker Desktop container. In a real project you'd
put `<distributionManagement>` in the POM and run `mvn deploy`.

**A wheel** (PyPI repository). The package: `day-10-local-platform/pypkg/` (`pyproject.toml` says
name `hello-greeter`, version `0.1.0`, code in `src/hello_greeter/`):

```powershell
cd C:\Workspace\aiops-training\day-10-local-platform\pypkg
docker run --rm -e TWINE_USERNAME=admin -e "TWINE_PASSWORD=$NEXUS_PASSWORD" -v "${PWD}:/src" -w /src python:3.12-slim sh -c `
  "pip install -q build twine && python -m build && twine upload --repository-url http://host.docker.internal:30081/repository/pypi-hosted/ dist/*"
# install it back (replace PASSWORD):
pip install --index-url http://admin:PASSWORD@localhost:30081/repository/pypi-hosted/simple/ hello-greeter
```

The `&&` here is fine: it's inside `sh -c "..."`, so the container's Linux shell runs it.

**List everything:**

```powershell
foreach ($r in 'docker-hosted', 'maven-releases', 'pypi-hosted') {
  "== $r"
  (Invoke-RestMethod "$NX/components?repository=$r" -Headers $NX_AUTH).items | ForEach-Object {
    $group = if ($_.group) { $_.group } else { '-' }
    "{0}  {1}  {2}  {3} asset(s)" -f $group, $_.name, $_.version, @($_.assets).Count
  }
}
```

- `foreach ($r in 'a', 'b', 'c') { ... }`: run the block once per repository name (Bash: `for r in a b c; do ...; done`).
- `"{0}  {1}" -f a, b`: fill the numbered slots with the values (like Python's `.format`).
- `@($_.assets).Count`: how many files the component has; `@(...)` makes it a list even when
  there's only one.

## Step 9. Where the data lives

```powershell
kubectl -n platform get pvc
#  forgejo-data   Bound   pvc-f1969139-...   2Gi   RWO   standard
#  nexus-data     Bound   pvc-93d6e650-...   5Gi   RWO   standard
kubectl get pv -o custom-columns=CLAIM:.spec.claimRef.name,PATH:.spec.hostPath.path,RECLAIM:.spec.persistentVolumeReclaimPolicy
#  nexus-data     /var/local-path-provisioner/pvc-93d6e650-..._platform_nexus-data     Delete
#  forgejo-data   /var/local-path-provisioner/pvc-f1969139-..._platform_forgejo-data   Delete
```

The volumes are **folders inside the kind node container**, with reclaim policy **Delete**:
deleting the PVC (or the namespace, or the cluster) deletes the data. Inside:

| Forgejo `/var/lib/gitea` | | Nexus `/nexus-data` | |
|---|---|---|---|
| `data/gitea.db` | the SQLite DB: users, issues, PRs, CI history | `db/` | the database: repository config, users, component metadata |
| `git/repositories/<owner>/<repo>.git` | bare git repos | `blobs/` | the artifacts' bytes |
| `actions_log/`, `actions_artifacts/` | CI logs and artifacts | `etc/`, `keystores/` | config and keys |
| `packages/`, `jwt/`, `indexers/`, `queues/` | package registry, signing keys, search index, queues | `log/`, `tmp/` | not worth backing up |

---

# Part D: Clean up

```powershell
kubectl delete ns platform                  # everything above, PVCs (and so the data) included
docker logout localhost:30500
Remove-Item $env:TEMP\settings.xml -ErrorAction SilentlyContinue
Remove-Item Env:\NEXUS_PASSWORD -ErrorAction SilentlyContinue      # forget the password in this window
```

I did exactly this after capturing the outputs: the cluster is back to `apps` + `traefik`.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'NAME=$(...)' is not recognized` | Bash variable syntax in PowerShell | `$NAME = command` (rule 1) |
| `curl`: `A parameter cannot be found that matches parameter name 's'` | `curl` is `Invoke-WebRequest` in Windows PowerShell | type `curl.exe` (rule 2) |
| `Invoke-RestMethod`: `The remote name could not be resolved: 'forgejo.localhost'` | Windows doesn't resolve `*.localhost` (browsers, curl and git do it themselves) | `http://127.0.0.1:8080/...` with `-Headers @{ Host = 'forgejo.localhost' }` (rule 3) |
| jq: `hosted/0 is not defined`, or the server says the JSON is invalid | PowerShell 5.1 stripped the `"` inside your argument | `Invoke-RestMethod -Body` for JSON, `Where-Object` instead of jq (rule 4) |
| `git push`: `Push to create is not enabled for users` + `403` | the repository doesn't exist in Forgejo yet | create it (UI or API, Step 2), push again |
| `git push forgejo main` says "Everything up-to-date" and no workflow runs | the practice folder isn't its own repo: git used an outer repo | `git rev-parse --show-toplevel`; `git init -b main` in the practice folder (Step 2 note) |
| Git: `warning: failed to probe 'http://forgejo.localhost:8080/' to detect provider` | Git Credential Manager uses Windows' resolver, which can't resolve `*.localhost` (harmless) | `git config --global credential.http://forgejo.localhost:8080.provider generic` |
| `git push` rejected, `fetch first` / non-fast-forward | the repo was created **with** "Initialize repository" (a README) | delete and recreate it without, or `git pull forgejo main --allow-unrelated-histories` first |
| `create secret`: `already exists` | a retry of Step 3 | `kubectl -n platform delete secret runner-token`, then again |
| `...nexus-repos.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| Maven: `Unknown lifecycle phase ".0.0"` | `-Dversion=1.0.0` split at the dot | quote it: `'-Dversion=1.0.0'` |
| Forgejo `ImagePullBackOff`, `codeberg.org ... 503` / `connection refused` | Codeberg busy or down | wait; `docker pull` it on the host to check; delete the pod to retry |
| `kind load`: `content digest ... not found` | multi-platform image | let the cluster pull it, or `docker save` the single platform |
| Clone URL / PR link `forgejo.platform.svc...` doesn't open | that's the inside name (ROOT_URL) | replace with `forgejo.localhost:8080` |
| Runner `cannot ping the docker daemon` then restarts | started before the DinD sidecar | wait; it recovers by itself |
| Run stuck in **Waiting**, "No matching online runner with label" | no runner, or the labels don't match `runs-on` | scale the runner up; check its labels in the log |
| A run takes ~5 min every time the runner restarts | `emptyDir` image cache | expected here; a PVC for DinD's `/var/lib/docker` keeps it |
| `/actions/tasks` doesn't show a queued run | it lists only taken jobs | use the web Actions page |
| Nexus pod `0/1 Running` for minutes | slow start (probe waits up to ~6 min) | wait; `kubectl -n platform logs deploy/nexus -f` |
| `docker login localhost:30500`: 403 | **EULA not accepted** (or DockerToken realm off) | accept in the UI; enable the realm (Step 7) |
| `nexus-repos.ps1`: HTTP 400 | the repository exists already | fine; anything else prints the error body and stops |
| `Invoke-RestMethod ... \| Where-Object ...` prints nothing, but the data exists | PowerShell 5.1 sends a JSON list down the pipe as one item | wrap the call: `(Invoke-RestMethod ...) \| Where-Object ...` |
| Nexus OOMKilled / node slow | not enough memory | give Docker ≥ 8 GB; stop other workloads |

---

# Part F: Cheat sheet

```powershell
# Forgejo
kubectl -n platform exec deploy/forgejo -- forgejo admin user create --username U --password P --email E --admin --must-change-password=false
kubectl -n platform exec deploy/forgejo -- forgejo forgejo-cli actions generate-runner-token
$FJ = 'http://127.0.0.1:8080/api/v1'
$FJ_H = @{ Host = 'forgejo.localhost'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes('U:P')) }
Invoke-RestMethod "$FJ/repos/U/REPO/actions/tasks" -Headers $FJ_H
Invoke-RestMethod "$FJ/repos/U/REPO/issues" -Headers $FJ_H
curl.exe -u U:P http://forgejo.localhost:8080/api/v1/repos/U/REPO/issues      # curl.exe works too (no JSON body)
# Runner
kubectl -n platform scale deploy/forgejo-runner --replicas=0     # or 1
kubectl -n platform logs deploy/forgejo-runner -c runner -f
# Nexus
kubectl -n platform exec deploy/nexus -- cat /nexus-data/admin.password
.\heyjobs-labs\day10\nexus-repos.ps1                              # needs $env:NEXUS_PASSWORD
curl.exe -u admin:P http://localhost:30081/service/rest/v1/repositories
curl.exe -u admin:P "http://localhost:30081/service/rest/v1/components?repository=docker-hosted"
docker login localhost:30500     # after the EULA + DockerToken realm
# Storage
kubectl -n platform get pvc
```
