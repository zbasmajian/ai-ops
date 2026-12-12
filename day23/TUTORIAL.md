# Day 23 tutorial: patching applications and servers, the immutable way

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Every company runs software with known vulnerabilities; the question is how fast and how safely it
gets fixed. This day teaches the patching loop that holds up in production: **find** what is
affected (scanners and stored SBOMs), **fix the source** (a pin in `requirements.txt` or a base image
digest, never a running container), **rebuild** an immutable image, **gate** it (scan + SBOM),
and **roll it out** through the normal pipeline (a canary from Day 22, or a rolling update protected
by a PodDisruptionBudget). It also covers the "server" side: draining a node for OS patching without
downtime, and blue/green as the instant-rollback alternative. Afterwards you can answer "who runs
the vulnerable version?" in seconds and ship a fix you can prove and undo.

Learning objectives:

- read a Trivy report by severity and **fixability**, for source files and for an image;
- explain why you never patch a running container, and what to do instead;
- run a patch gate (scan + SBOM, exit code that CI can use) from PowerShell;
- query a folder of SBOMs for a vulnerable package (`sbom_query.py`);
- configure Renovate (and know where Dependabot fits) to deliver updates as pull requests;
- roll out a patch with a rolling update + PDB, a canary, or blue/green; drain a node safely;
- follow the emergency-patch runbook and measure time to patch.

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8.3 GB, 4 CPUs), kind cluster
`kind-ai-ops-training` (Kubernetes v1.37.0, **one node**). The machine was shared with other work
and **ran out of memory** during my checks, so the image build, the Trivy scans and the Renovate
validator were **stopped before they finished**: no image or scan output below is captured; it is
marked **expected (not run)**. What I did run, on copies in `$env:TEMP`: the course's
`test_sbom_query.py` (5 passed) and `sbom_query.py` on the samples (real output in Step 5); the
patch-demo app's tests in `python:3.12-slim` with the old pins (3 passed); the course's OPA tests
(6/6 PASS, see Day 24); `kubectl apply --dry-run=client` of `k8s/patch-demo.yaml`, `pdb.yaml` and
`restricted/` (all valid); `kubectl kustomize` of `gitops/patch-demo` (renders); and
`docker buildx imagetools inspect` of the base image digest (Step 3). Nothing was applied to the
cluster and nothing was pushed.

**All commands are for Windows PowerShell 5.1.** Run them from the patching folder
(`C:\Workspace\aiops-training\day-23-server-and-application-patching\patching`) unless a step says
`cd` somewhere else. Where the course says `student`, use `labadmin`.

**Time:** about 3 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The app and its pins](#step-1-the-app)
  - [Step 2. Scan the source](#step-2-scan-the-source)
  - [Step 3. Build and scan the image](#step-3-build-and-scan)
  - [Step 4. The patch gate](#step-4-the-patch-gate)
  - [Step 5. SBOMs: who runs it?](#step-5-sboms)
  - [Step 6. Fix the source: 1.0.1](#step-6-fix)
  - [Step 7. Get the image into the cluster](#step-7-images)
  - [Step 8. Roll it out: rolling update + PDB](#step-8-rolling)
  - [Step 9. Patch a node: cordon and drain](#step-9-drain)
  - [Step 10. Roll it out: the canary (GitOps)](#step-10-canary)
  - [Step 11. Blue/green](#step-11-bluegreen)
  - [Step 12. Updates as pull requests: Renovate and Dependabot](#step-12-renovate)
  - [Step 13. The emergency runbook](#step-13-runbook)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- `docker`, `kubectl`, `kind`, `git`, `python` (3.12), **`trivy`** and **`syft`** (installed on
  Day 8 with winget; `Get-Command trivy, syft` should print two paths).
- For Step 10: Day 22's Flux + Flagger and the `hello-config` repo. Steps 1–9 and 11 don't need them.
- `pip install pytest` once if `python -m pytest` says *No module named pytest*.

### A1. Memory

Building images and running Trivy are the heavy parts (Trivy's database load alone can take a few
hundred MB; a build runs pip inside a container). On my shared machine that day they were killed for
lack of memory, so:

```powershell
kubectl -n platform scale deploy/forgejo-runner --replicas=0     # the CI runner + DinD: not needed today
kubectl -n platform get deploy                                   # nexus should already be 0/0
docker stats --no-stream                                         # see what's eating memory
```

Do one heavy thing at a time (don't build while Trivy scans). If you keep Day 22's Flux/Flagger
running for Step 10, scale them down for the other steps (`kubectl -n flagger-system scale deploy
--all --replicas=0`, back to 1 later), or do Step 10 last.

### A2. PowerShell rules for today

| Rule | Why |
|---|---|
| `$NAME = value`; no `&&` (use `A; if ($?) { B }`) | Windows PowerShell 5.1 |
| `curl.exe`, never `curl` | `curl` = `Invoke-WebRequest` |
| `kubectl patch -p '{"spec":...}'` → use `--patch-file FILE.yaml` | 5.1 strips the inner `"` from arguments to programs. The course's blue/green switch is written that way; I made patch files |
| `-v "${PWD}:/src"` | `"$PWD:/src"` is a parse error |
| `.sh` scripts → my `.ps1` versions | `bash` in PowerShell starts WSL's bash, not Git Bash |
| `diff a b` → `Compare-Object (Get-Content a) (Get-Content b)` | `diff` is an alias for `Compare-Object` in Windows PowerShell and needs objects, not file names |
| `cmd > file.json` writes **UTF-16** in 5.1 | for files other tools read, use `\| Set-Content -Encoding ascii file` or `[IO.File]::WriteAllText` |

---

# Part B: The ideas

## B1. The immutable patch loop

```
 advisory / scanner finding
        │
        ▼
 FIND: who runs it?        stored SBOMs (sbom_query.py)  +  what runs now (kubectl)
        │
        ▼
 FIX THE SOURCE            bump a pin / a base-image digest, in git, reviewed
        │
        ▼
 REBUILD → GATE            new image tag; scan it; SBOM; sign (Day 8)
        │
        ▼
 ROLL OUT                  canary (Day 22) / rolling update + PDB / blue-green
        │
        ▼
 VERIFY                    the DEPLOYED digest is the new one; scanner clean for that digest
```

**Never patch a running container** (`kubectl exec ... apt upgrade`, `pip install -U` in a pod).
The next restart throws it away, and nobody can say what's really running. The image is the unit
of change.

## B2. Three layers to patch, three owners

| Layer | Example | Who fixes it | How |
|---|---|---|---|
| Your dependencies | `urllib3==1.26.18` in `requirements.txt` | the app team | bump the pin, rebuild |
| The base image | `python:3.12-slim` (Debian packages, OpenSSL) | the image owner (platform) | new digest, rebuild everything on it (Day 24) |
| The node | kernel, containerd, kubelet | platform / cloud provider | cordon, drain, patch or replace, uncordon |

## B3. Reading a scanner: severity × fixability × reachability

- **Severity** (CRITICAL/HIGH/...) is the advisory's opinion.
- **Status `fixed`** = a fixed version exists: you can act now. `affected`/`will_not_fix` = nothing
  to upgrade to yet: mitigate or accept, record it. A **gate** therefore uses `--ignore-unfixed`:
  fail only on what you *can* fix.
- **Reachability / exposure**: is the vulnerable code used, is the service internet-facing? This
  decides urgency more than the score (runbook step 0).
- Different scanners use different databases and matching rules: they **disagree**. (Homework 1.)

## B4. Rollout options for a patch

| | Rolling update | Canary (Flagger) | Blue/green |
|---|---|---|---|
| Capacity needed | replicas + `maxSurge` | primary + canary | **2×** |
| Real traffic test before full | no (probes only) | yes, by weight + metrics | no (switch is all-at-once) |
| Rollback | `rollout undo` / git revert, takes a rollout | automatic | **instant**: switch the selector back |
| Protects during node drain | with a **PDB** | with a PDB | with a PDB |

---

# Part C: The walkthrough

```powershell
cd C:\Workspace\aiops-training\day-23-server-and-application-patching\patching
```

## Step 1. The app

`app/app.py` is a tiny Flask service whose only job is to **say which library versions it runs**:

```python
def versions():
    return {name: version(name) for name in ("flask", "requests", "urllib3", "jinja2")}   # installed versions, read at runtime

@app.get("/")            # {"app": "patch-demo", "libs": {...}}  ← the proof of what's deployed
@app.get("/healthz")     # {"status": "ok"}                       ← probes
@app.get("/version")     # APP_VERSION and GIT_SHA from the environment (set at build time)
```

Two pin files:

```powershell
Get-Content app\requirements.txt
Compare-Object (Get-Content app\requirements.txt) (Get-Content app\requirements.fixed.txt)
```

Real output (the files' content):

```
InputObject                                                       SideIndicator
-----------                                                       -------------
# Versions current on 2026-11-05 (resolved with pip; tests pass)... =>
requests==2.34.2                                                  =>
urllib3==2.8.0                                                    =>
jinja2==3.1.6                                                     =>
# Deliberately a few releases behind, with exact pins, ...        <=
requests==2.31.0                                                  <=
urllib3==1.26.18                                                  <=
jinja2==3.1.2                                                     <=
```

| Piece | Meaning |
|---|---|
| `Compare-Object A B` | lines only in A (`<=`) or only in B (`=>`). Same lines (`flask==3.1.3`) aren't shown |
| why not `diff` | in Windows PowerShell `diff` **is** `Compare-Object`, so `diff file1 file2` compares the two *names*, not the files |

`requirements.txt` is "1.0.0, deliberately behind" (old `requests`, `urllib3` 1.x, `jinja2` 3.1.2);
`requirements.fixed.txt` is the patch. Exact pins (`==`) mean the image is reproducible and the
scanner knows exactly what's inside.

`app/Dockerfile`:

```dockerfile
FROM python:3.12-slim@sha256:b18b...ab30     # tag AND digest: the tag is for humans, the digest is what's used
ENV PYTHONUNBUFFERED=1
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt     # deps first: this layer is cached until requirements change
COPY app.py .
ARG APP_VERSION=dev                          # set with --build-arg at build time...
ARG GIT_SHA=unknown
ENV APP_VERSION=$APP_VERSION GIT_SHA=$GIT_SHA  # ...and kept in the image's environment for /version
USER 10001                                   # not root
EXPOSE 8080
CMD ["python", "app.py"]
```

`.dockerignore` keeps `tests`, `__pycache__`, `.git` out of the build context.

Run the tests (no local Flask needed: in a container):

```powershell
docker run --rm -v "${PWD}\app:/src" -w /src python:3.12-slim sh -c "pip install -q -r requirements.txt pytest && python -m pytest -q -p no:cacheprovider"
#  ...                                                                      [100%]
#  3 passed in 10.02s                        ← real output (2026-12-11, on a copy)
```

`&&` is fine here: it's inside `sh -c "..."`, the container's shell runs it. `-p no:cacheprovider`
stops pytest writing a `.pytest_cache` folder into your copy.

## Step 2. Scan the source

Scanning **before building** is the cheapest check: Trivy reads `requirements.txt` directly.

```powershell
trivy fs --scanners vuln --severity HIGH,CRITICAL app
trivy fs --scanners vuln --severity MEDIUM,HIGH,CRITICAL app | Select-Object -First 40
```

| Piece | Meaning |
|---|---|
| `trivy fs DIR` | scan a folder: lock/requirements files, not an image |
| `--scanners vuln` | only known CVEs (not secrets or misconfigurations) |
| `--severity HIGH,CRITICAL` | hide the rest |
| `\| Select-Object -First 40` | the first 40 lines (Bash: `\| head -n 40`) |

Expected shape (not run; the lesson's format, counts are whatever the database says that day):

```
app/requirements.txt (pip)
Total: N (MEDIUM: ..., HIGH: ...)
┌───────────┬────────────────┬──────────┬────────┬───────────────────┬───────────────┐
│  Library  │ Vulnerability  │ Severity │ Status │ Installed Version │ Fixed Version │
├───────────┼────────────────┼──────────┼────────┼───────────────────┼───────────────┤
│ requests  │ CVE-....       │ ...      │ fixed  │ 2.31.0            │ 2.32.x        │
│ urllib3   │ CVE-....       │ ...      │ fixed  │ 1.26.18           │ 1.26.19, 2.2.2│
│ jinja2    │ CVE-....       │ ...      │ fixed  │ 3.1.2             │ 3.1.3 / 3.1.4 │
```

Which advisories apply is the scanner's call: **read the Fixed Version column**. Every row with
`Status: fixed` is something the 1.0.1 pins should clear.

The first run downloads Trivy's database (~100+ MB) into a cache; later runs reuse it.

## Step 3. Build and scan the image

```powershell
docker build -t patch-demo:1.0.0 --build-arg APP_VERSION=1.0.0 app
docker run --rm -d -p 8085:8080 --name pd patch-demo:1.0.0
curl.exe -s http://localhost:8085/
#  {"app":"patch-demo","libs":{"flask":"3.1.3","jinja2":"3.1.2","requests":"2.31.0","urllib3":"1.26.18"}}   (expected)
docker rm -f pd
```

| Piece | Meaning |
|---|---|
| `--build-arg APP_VERSION=1.0.0` | fills the `ARG` → `/version` says 1.0.0 |
| `app` (last argument) | the build context folder (the Dockerfile is in it) |
| `-d -p 8085:8080 --name pd` | in the background, host port 8085 → container 8080, name `pd` |

**The base digest is old on purpose.** The Dockerfile pins the digest read on 2026-11-05. On
2026-12-11 I checked (real output):

```powershell
docker buildx imagetools inspect python:3.12-slim | Select-Object -First 3
#  Name:      docker.io/library/python:3.12-slim
#  MediaType: application/vnd.oci.image.index.v1+json
#  Digest:    sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016     ← current
```

The pinned `sha256:b18b...ab30` still resolves (registries keep old digests), so the build works,
but it's a month of Debian fixes behind. That's Day 24's subject: refreshing digests.

Now scan the **image** (OS packages + Python packages together):

```powershell
trivy image --severity HIGH,CRITICAL patch-demo:1.0.0
trivy image --severity HIGH,CRITICAL --ignore-unfixed patch-demo:1.0.0      # only what you can fix now
```

Expected (not run): two sections, `patch-demo:1.0.0 (debian 13.x)` for OS packages and
`Python (python-pkg)` for the libraries. The Python section shows the same libraries as Step 2;
the OS section depends on the base digest's age.

## Step 4. The patch gate

The course's `ci/patch-gate.sh` is Bash (and sources `tools/versions.env`, a Bash file). My
PowerShell version does the same three things with the `trivy`/`syft` you installed on Day 8:
[`patch-gate.ps1`](patch-gate.ps1).

```powershell
C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 patch-demo:1.0.0
"exit code: $LASTEXITCODE"
```

What it runs:

| Stage | Command | Fails the gate when |
|---|---|---|
| 1 | `trivy fs --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 app` | a fixable HIGH/CRITICAL in the dependency files |
| 2 | `trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 IMAGE` | the same, in the image |
| 3 | `syft IMAGE -o cyclonedx-json=out\patch-demo_1.0.0.cdx.json` | (never: it records the SBOM either way) |

- `--exit-code 1`: Trivy normally exits 0 even with findings; this makes "found something" exit 1,
  which CI understands.
- Both scans always run (stage 1 failing doesn't skip stage 2), and the SBOM is always written:
  you want the evidence even for a failed build.
- `$LASTEXITCODE` holds a program's exit code in PowerShell (Bash: `$?` as a number).
- The script's exit codes: 0 clean, 1 findings, 2 usage/tooling problem. If it says *running
  scripts is disabled*: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once.

Expected for 1.0.0: `GATE FAILED: fixable HIGH/CRITICAL findings (fs=1 image=1)`, exit 1. (Not run.)

## Step 5. SBOMs: who runs it?

An SBOM per image is an inventory. Keep them, and you can answer "who runs log4j-core older than
2.17.0?" without pulling or scanning anything. `sbom/sbom_query.py` does that over a folder of
CycloneDX files:

```powershell
cd sbom
python sbom_query.py samples --name log4j-core --below 2.17.0
"exit code: $LASTEXITCODE"
```

Real output (2026-12-11):

```
legacy-batch    org.apache.logging.log4j:log4j-core    2.12.4
orders-api      org.apache.logging.log4j:log4j-core    2.14.1
2 of 4 SBOMs contain log4j-core older than 2.17.0
exit code: 1
```

(PowerShell may print the last summary line first: it goes to stderr, the matches to stdout.)

How it works (`sbom_query.py`):

| Function | Does |
|---|---|
| `parse_version("2.14.1")` → `(2, 14, 1)` | compare versions as **numbers**, so 2.9 < 2.17 (as text, "2.9" > "2.17") |
| `is_older(a, b)` | pads with zeros: 2.17 vs 2.17.1 → (2,17,0) < (2,17,1) |
| `normalize(name)` | `Jinja2`, `jinja2`, `python_dateutil`/`python-dateutil` compare equal (tools disagree on spelling) |
| `find_matches` | each component with that name and an older version → one hit, with the app name from `metadata.component.name` |
| exit status | **0** nothing matches, **1** something does, **2** bad input: usable as a gate |

The tests:

```powershell
python -m pytest -q
#  .....                                                                    [100%]
#  5 passed in 3.87s                        ← real output
cd ..
```

The docstring is honest about the limit: this numeric comparison is fine for semver-ish versions,
wrong for Debian epochs (`1:2.3`), Python pre-releases (`2.0rc1`) or Maven qualifiers. Real tools
(Trivy reading an SBOM: `trivy sbom FILE`, Grype, Dependency-Track) use ecosystem-aware comparison.

Your own image's SBOM (the gate wrote it), queried the same way:

```powershell
python sbom\sbom_query.py out --name urllib3 --below 2.0.0
#  patch-demo:1.0.0 ... urllib3   1.26.18      (expected: the 1.0.0 SBOM matches)
```

Homework Exercise 2 builds a whole store of these from the cluster.

## Step 6. Fix the source: 1.0.1

In a real repo: branch, change the pins, run the tests, push, review. Here, on a copy of the app:

```powershell
Copy-Item -Recurse app $env:TEMP\patch-demo-app
Copy-Item app\requirements.fixed.txt $env:TEMP\patch-demo-app\requirements.txt -Force
docker run --rm -v "$env:TEMP\patch-demo-app:/src" -w /src python:3.12-slim sh -c "pip install -q -r requirements.txt pytest && python -m pytest -q -p no:cacheprovider"
docker build -t patch-demo:1.0.1 --build-arg APP_VERSION=1.0.1 $env:TEMP\patch-demo-app
C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 patch-demo:1.0.1 $env:TEMP\patch-demo-app
```

Expected (not run): tests pass; the gate prints `GATE PASSED` (unless a new advisory came out after
2026-11-05 for the fixed versions or the old base digest: then it fails, which is the gate doing
its job; read the finding).

Why tests matter for a "just a version bump": `urllib3` 1.x → 2.x is a **major** version. Here
nothing breaks (the app only reports versions), but in real code that's where the risk is.

## Step 7. Get the image into the cluster

The course manifests use `localhost:30500/patch-demo:...` (Nexus from Day 10). Two ways:

**a) Nexus** (needs Nexus scaled up and its licence (EULA) accepted, Day 10 step 7):

```powershell
kubectl -n platform scale deploy/nexus --replicas=1     # ~1.5–3 GB: scale other things down first
docker tag patch-demo:1.0.0 localhost:30500/patch-demo:1.0.0
docker push localhost:30500/patch-demo:1.0.0
```

**b) No registry (lighter):** load the image into the kind node under the same name. Kubernetes
doesn't pull an image it already has when the tag isn't `latest` (`imagePullPolicy: IfNotPresent`
is the default then):

```powershell
foreach ($v in '1.0.0', '1.0.1') {
  docker tag "patch-demo:$v" "localhost:30500/patch-demo:$v"
  kind load docker-image "localhost:30500/patch-demo:$v" --name ai-ops-training
}
```

`foreach ($v in 'a','b') { ... }` runs the block per value. `"patch-demo:$v"` is fine without
braces because `$v` comes last. A colon or letters right **after** a variable are the risk
(`"$v:x"` is read as a scope/drive name, `"$v_x"` as another variable): then write `"${v}"`.

## Step 8. Roll it out: rolling update + PDB

File `k8s/patch-demo.yaml` (namespace, Deployment, Service):

```yaml
spec:
  replicas: 3
  strategy:
    type: RollingUpdate
    rollingUpdate: {maxSurge: 1, maxUnavailable: 0}    # one extra pod at a time, never below 3 ready
  template:
    spec:
      topologySpreadConstraints:                       # spread the 3 pods over nodes...
        - maxSkew: 1
          topologyKey: kubernetes.io/hostname
          whenUnsatisfiable: ScheduleAnyway            # ...if possible (one node: all 3 land on it anyway)
          labelSelector: {matchLabels: {app: patch-demo}}
      containers:
        - image: localhost:30500/patch-demo:1.0.0
          readinessProbe: {httpGet: {path: /healthz, port: 8080}, periodSeconds: 3}   # gates the rollout
          securityContext: {runAsNonRoot: true, allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}, seccompProfile: {type: RuntimeDefault}}
```

`k8s/pdb.yaml`:

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
spec:
  minAvailable: 1                          # VOLUNTARY evictions (drain) must leave ≥ 1 pod running
  selector: {matchLabels: {app: patch-demo}}
```

A PDB only limits **voluntary** disruptions (drain, eviction API). It doesn't stop a crash, an OOM
kill or `kubectl delete pod`.

```powershell
kubectl apply -f k8s\patch-demo.yaml -f k8s\pdb.yaml
kubectl -n patch-demo rollout status deploy/patch-demo
kubectl -n patch-demo get pdb
#  NAME         MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
#  patch-demo   1               N/A               2                     10s        (expected)
```

`ALLOWED DISRUPTIONS 2` = with 3 healthy pods and min 1, two may be evicted right now.

Patch it (the break-glass style; the GitOps way is Step 10):

```powershell
kubectl -n patch-demo set image deploy/patch-demo app=localhost:30500/patch-demo:1.0.1
kubectl -n patch-demo rollout status deploy/patch-demo
kubectl -n patch-demo get pods -o custom-columns=NAME:.metadata.name,IMAGE:.spec.containers[0].image,IMAGEID:.status.containerStatuses[0].imageID
```

**Verify the deployed digest**, not the tag (runbook step 5): `IMAGEID` shows the digest the node
actually runs. Check the libs through the Service from inside the cluster:

```powershell
kubectl -n patch-demo run probe --rm -i --restart=Never --image=curlimages/curl -- curl -s http://patch-demo/
#  {"app":"patch-demo","libs":{... "urllib3":"2.8.0" ...}}        (expected)
```

Roll back if needed: `kubectl -n patch-demo rollout undo deploy/patch-demo` (a new rollout to the
previous ReplicaSet's template).

## Step 9. Patch a node: cordon and drain

The OS/kernel layer: one node at a time, **cordon** (no new pods) → **drain** (evict pods,
respecting PDBs) → patch or replace → **uncordon**.

> **Warning: the course cluster has ONE node**, which also runs Traefik, Forgejo, CoreDNS. A full
> `kubectl drain` of it evicts all of those with nowhere to go. Two safe options:
>
> - **Option 1 (on the course cluster):** limit the drain to patch-demo's pods with
>   `--pod-selector`, and uncordon right after.
> - **Option 2 (realistic):** a throwaway 3-node kind cluster, [`kind-drain-lab.yaml`](kind-drain-lab.yaml)
>   (~1–1.5 GB while it runs).

Option 1:

```powershell
$node = kubectl get nodes -o jsonpath='{.items[0].metadata.name}'      # ai-ops-training-control-plane
kubectl drain $node --pod-selector app=patch-demo --ignore-daemonsets --delete-emptydir-data --timeout=60s
```

| Piece | Meaning |
|---|---|
| `kubectl drain NODE` | cordon the node, then evict its pods through the eviction API (which honours PDBs) |
| `--pod-selector app=patch-demo` | evict **only** these pods (the node is still cordoned for everyone) |
| `--ignore-daemonsets` | DaemonSet pods (kindnet, kube-proxy) can't move; skip them instead of refusing |
| `--delete-emptydir-data` | allow evicting pods with `emptyDir` volumes (their data is lost) |
| `--timeout=60s` | give up after a minute instead of retrying forever |

Expected (not run): two pods are evicted and go `Pending` (the only node is cordoned); the third is
refused with `Cannot evict pod as it would violate the pod's disruption budget`, retried until the
timeout. **The PDB kept one pod serving.** On a real multi-node cluster the evicted pods would start
on another node and the drain would finish.

Then, straight away:

```powershell
kubectl uncordon $node
kubectl get nodes          # STATUS Ready (not "Ready,SchedulingDisabled")
kubectl -n patch-demo get pods     # back to 3 Running
```

Option 2 (all three nodes, the real drain):

```powershell
kind create cluster --name drain-lab --config C:\Workspace\aiops-training\heyjobs-labs\day23\kind-drain-lab.yaml
kubectl config use-context kind-drain-lab
foreach ($v in '1.0.0') { kind load docker-image "localhost:30500/patch-demo:$v" --name drain-lab }
kubectl apply -f k8s\patch-demo.yaml -f k8s\pdb.yaml
kubectl -n patch-demo get pods -o wide                       # spread over the two workers
kubectl drain drain-lab-worker --ignore-daemonsets --delete-emptydir-data --timeout=120s
kubectl -n patch-demo get pods -o wide                       # all on drain-lab-worker2 now
kubectl uncordon drain-lab-worker
kubectl config use-context kind-ai-ops-training              # BACK to the course cluster
kind delete cluster --name drain-lab
```

Note: after uncordon, pods **don't move back** by themselves; the next rollout (or a descheduler)
rebalances them.

## Step 10. Roll it out: the canary (GitOps)

The real path: the patch is a commit in the config repo and Flagger canaries it. Needs Day 22's
Flux, Flagger and load tester. `gitops/patch-demo/` holds a Deployment, IngressRoute and Canary
(same policy as podinfo), and a `kustomization.yaml` that puts them in namespace **`podinfo`** (it
shares Day 22's load tester).

```powershell
$cfg = 'C:\Workspace\aiops-training\heyjobs-labs\hello-config'
Copy-Item -Recurse gitops\patch-demo "$cfg\apps\patch-demo"
cd $cfg
kubectl kustomize apps\patch-demo | Select-String '^kind:|namespace:'      # renders (checked on a copy)
git add apps\patch-demo
git commit -m "Add patch-demo 1.0.0 behind a canary"
git push
```

A Flux Kustomization for it (applied once by hand, like Day 22's `flux-sync.yaml`). Write it with a
here-string and pipe it to kubectl:

```powershell
@'
apiVersion: kustomize.toolkit.fluxcd.io/v1
kind: Kustomization
metadata: {name: apps-patch-demo, namespace: flux-system}
spec:
  interval: 1m
  dependsOn: [{name: infrastructure}]
  sourceRef: {kind: GitRepository, name: hello-config}
  path: ./apps/patch-demo
  prune: true
  timeout: 3m
'@ | kubectl apply -f -
kubectl -n podinfo get canary patch-demo -w             # Initialized
```

| Piece | Meaning |
|---|---|
| `@' ... '@` | a here-string: the text exactly as written. The closing `'@` must be at the start of its line |
| `\| kubectl apply -f -` | `-f -` = read the manifest from the pipe (Bash: a heredoc) |

The patch release:

```powershell
$f = 'apps\patch-demo\deployment.yaml'
(Get-Content -Raw $f) -replace 'patch-demo:1\.0\.0', 'patch-demo:1.0.1' | Set-Content -NoNewline $f
git commit -am "Patch: patch-demo 1.0.1 (requests 2.34.2, urllib3 2.8.0, jinja2 3.1.6)"
git push
kubectl -n podinfo get canary patch-demo -w              # 10, 20, 30, 40, 50, Promoting, Succeeded  (expected)
curl.exe -s http://patch-demo.localhost:8080/            # libs show the new versions
```

Note the time of each moment (detect, commit, merged/pushed, canary `Succeeded`, verified): that's
Homework 7. The rollback is a `git revert` (Homework 6, and Day 22 Step 8).

## Step 11. Blue/green

`k8s/bluegreen.yaml`: two complete Deployments (`patch-demo-blue` = 1.0.0, `patch-demo-green` =
1.0.1, 2 replicas each) and **one** Service `patch-demo-bg` whose selector says `color: blue`. All
traffic goes to blue; green runs but gets nothing until you switch. (It has no Namespace object:
apply `k8s/patch-demo.yaml` first, which creates `patch-demo`.)

```powershell
kubectl apply -f k8s\bluegreen.yaml
kubectl -n patch-demo get endpoints patch-demo-bg        # 2 IPs: the blue pods
```

The course switches with `kubectl patch svc ... -p '{"spec":{"selector":{...}}}'`. **In Windows
PowerShell 5.1 that breaks**: the inner `"` are stripped before kubectl sees them, and kubectl says
the patch is invalid JSON. Use a patch **file** instead: [`bg-switch-green.yaml`](bg-switch-green.yaml):

```yaml
spec:
  selector:
    app: patch-demo-bg
    color: green
```

```powershell
kubectl -n patch-demo patch svc patch-demo-bg --patch-file C:\Workspace\aiops-training\heyjobs-labs\day23\bg-switch-green.yaml
kubectl -n patch-demo get endpoints patch-demo-bg        # now the green pods' IPs
kubectl -n patch-demo patch svc patch-demo-bg --patch-file C:\Workspace\aiops-training\heyjobs-labs\day23\bg-switch-blue.yaml    # instant rollback
```

(The other way: escape the quotes for the program, `-p '{\"spec\":{\"selector\":{\"app\":\"patch-demo-bg\",\"color\":\"green\"}}}'`.
It works, but it's unreadable; the file is also reviewable and can live in git.)

The switch is atomic for **new** connections; already-open keep-alive connections stay on blue until
they close. And blue/green costs **double** the pods during the switch.

## Step 12. Updates as pull requests: Renovate and Dependabot

Nobody should find outdated pins by hand. A bot opens a PR per update; CI tests it; a human (or a
rule) merges.

`renovate.json` (Renovate: works with Forgejo/Gitea, GitLab, GitHub, ...):

```json
{
  "extends": ["config:recommended", "docker:pinDigests"],   // sensible defaults; pin Docker images by digest
  "timezone": "America/Los_Angeles",
  "schedule": ["before 6am on monday"],                      // routine PRs once a week, not all day
  "prConcurrentLimit": 5,                                    // at most 5 open PRs
  "osvVulnerabilityAlerts": true,                            // use the OSV database for security updates
  "vulnerabilityAlerts": {                                   // security fixes skip the schedule:
    "labels": ["security"], "schedule": ["at any time"], "prPriority": 10
  },
  "kubernetes": { "managerFilePatterns": ["/^k8s\\/.*\\.ya?ml$/"] },   // also update image: lines in k8s/*.yaml
  "packageRules": [
    { "matchDepTypes": ["devDependencies"], "matchUpdateTypes": ["patch"], "groupName": "dev tool patches" },
    { "matchUpdateTypes": ["major"], "dependencyDashboardApproval": true },          // majors wait for a human click
    { "matchDatasources": ["docker"], "matchUpdateTypes": ["digest", "patch"], "groupName": "base image refresh" }
  ]
}
```

(JSON has no comments: the `//` notes above are for reading only, the real file has none.)

`dependabot.yml` is GitHub's built-in equivalent (`.github/dependabot.yml`): per ecosystem
(`pip`, `docker`, `github-actions`), a folder and a schedule. On Forgejo it does nothing; use
Renovate.

Running Renovate once against Forgejo, from a container (optional; **not run**, the image is large,
~1–2 GB, and Forgejo needs a token with repo write access for Renovate's user):

```powershell
$RENOVATE_TOKEN = [Net.NetworkCredential]::new('', (Read-Host "Forgejo token for Renovate" -AsSecureString)).Password
docker run --rm --add-host forgejo.localhost:host-gateway `
  -e RENOVATE_PLATFORM=gitea -e RENOVATE_ENDPOINT=http://forgejo.localhost:8080/api/v1 `
  -e "RENOVATE_TOKEN=$RENOVATE_TOKEN" -e RENOVATE_REPOSITORIES=labadmin/hello-apps `
  -e LOG_LEVEL=info renovate/renovate
```

| Piece | Meaning |
|---|---|
| `--add-host forgejo.localhost:host-gateway` | inside the container, `forgejo.localhost` = your machine, so Traefik gets the right `Host` header (`host.docker.internal:8080` would be routed nowhere) |
| `RENOVATE_PLATFORM=gitea` | Forgejo speaks Gitea's API (newer Renovate versions also have a `forgejo` platform; check the docs for yours) |
| `"RENOVATE_TOKEN=$RENOVATE_TOKEN"` | the whole `NAME=value` in quotes so PowerShell inserts the variable |

Validating a config without running Renovate (also not run here; downloads the Renovate npm package):
`npx --yes --package renovate -- renovate-config-validator renovate.json`.

## Step 13. The emergency runbook

`runbooks/emergency-patch.md` is the playbook when it's urgent. The steps, with the PowerShell
versions of its commands:

| Step | What | PowerShell |
|---|---|---|
| 0 Declare | ticket, one lead, advisory ID; severity from **exposure** | — |
| 1 Find | stored SBOMs + what runs now | `python sbom\sbom_query.py <store> --name PKG --below FIXED` and the line below |
| 2 Decide | patch, or mitigate (feature flag, block a path at the ingress, NetworkPolicy, scale to 0) | — |
| 3 Fix | branch, bump, test, push; CI gates; config-repo commit; **don't skip the canary** | Steps 6 and 10 |
| 4 Nodes | one at a time, PDBs first | `kubectl get pdb -A`; Step 9 |
| 5 Verify | the deployed **digest**; scanner clean for it; SBOM query exit 0 | below |
| 6 Close | timeline, time to detect/fix, a regression guard | Homework 7 |

"What runs now": the runbook's jsonpath contains `{"\t"}` and `{"\n"}`. **Typed as-is in
Windows PowerShell 5.1 it fails**: the inner quotes are stripped, kubectl receives `{\t}` and says
`error parsing jsonpath ... unrecognized character in action: U+005C '\'` (I checked this on
2026-12-11). Escaping each quote as `\"` works (also checked):

```powershell
kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{\"\t\"}{.metadata.name}{\"\t\"}{range .spec.containers[*]}{.image}{\" \"}{end}{\"\n\"}{end}'
```

More readable: custom columns, or ConvertFrom-Json:

```powershell
kubectl get pods -A -o custom-columns=NS:.metadata.namespace,POD:.metadata.name,IMAGES:.spec.containers[*].image
(kubectl get pods -A -o json | ConvertFrom-Json).items | ForEach-Object {
  [pscustomobject]@{ ns = $_.metadata.namespace; pod = $_.metadata.name; digest = ($_.status.containerStatuses.imageID -join ' ') }
} | Format-Table -AutoSize
```

Verify (step 5):

```powershell
kubectl -n patch-demo get pod -l app=patch-demo -o jsonpath='{.items[*].status.containerStatuses[*].imageID}'; ""
```

The break-glass rule: if the pipeline itself is broken, `kubectl set image` on the one Deployment
**plus a git commit within the hour** so git matches (otherwise Flux undoes your fix on its next
sync, or worse, the next release silently reverts it).

---

# Part D: Clean up

```powershell
kubectl delete ns patch-demo                       # Steps 8, 9, 11
kubectl get nodes                                  # must say Ready, not SchedulingDisabled (else: kubectl uncordon <node>)
kind delete cluster --name drain-lab               # only if you made it (Step 9, option 2)
kubectl config use-context kind-ai-ops-training
Remove-Item -Recurse -Force $env:TEMP\patch-demo-app, out -ErrorAction SilentlyContinue
docker image rm patch-demo:1.0.0 patch-demo:1.0.1 localhost:30500/patch-demo:1.0.0 localhost:30500/patch-demo:1.0.1
kubectl -n platform scale deploy/forgejo-runner --replicas=1
```

For Step 10: remove `apps/patch-demo` from `hello-config` in a commit (`git rm -r apps\patch-demo`,
commit, push) and `kubectl -n flux-system delete kustomization apps-patch-demo`.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `diff a b` prints `InputObject ... <= a` | `diff` is `Compare-Object` in Windows PowerShell | `Compare-Object (Get-Content a) (Get-Content b)` |
| `bash ci/patch-gate.sh` → WSL error / wrong bash | `bash` in PowerShell = WSL | my `patch-gate.ps1` |
| `patch-gate.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| Trivy very slow the first time | downloading its DB | once; later runs use the cache |
| Trivy/docker build killed, machine freezes | not enough memory | Part A: one heavy thing at a time, runner to 0 |
| `kubectl patch -p '{"spec":...}'`: *invalid character 's' looking for beginning of object key string* | 5.1 stripped the quotes | `--patch-file FILE.yaml` |
| `error parsing jsonpath ... unrecognized character in action: U+005C '\'` | the `{"\t"}` quotes were stripped by 5.1 | `{\"\t\"}`, or `-o custom-columns=...` / `ConvertFrom-Json` |
| Pods `ErrImagePull` for `localhost:30500/...` | Nexus down / image not pushed / not loaded | Step 7: push to Nexus or `kind load` the exact name |
| `kind load`: image not found | you tagged `patch-demo:1.0.0` but load `localhost:30500/...` | `docker tag` first |
| `drain` hangs: *Cannot evict pod as it would violate the pod's disruption budget* | the PDB allows no more evictions | expected (that's the PDB working); fix capacity or the PDB, never `--disable-eviction` in production |
| Everything `Pending` after a drain | single node is cordoned | `kubectl uncordon <node>` |
| Rollout stuck at `1 old replicas are pending termination` | new pod not Ready (probe) | `kubectl -n patch-demo describe pod`; `rollout undo` |
| Canary never starts for patch-demo | Day 22 infra not running / Kustomization not applied | `kubectl -n flux-system get kustomization`; Day 22 |
| `sbom_query.py` exit 2 *no SBOM files* | wrong folder, or files not `*.json` | point it at the folder with `.cdx.json` files |
| SBOM query misses a package | name spelled differently, or a non-semver version | it normalises `-_.` and case; versions like `1:2.3` need an ecosystem-aware tool |

---

# Part F: Cheat sheet

```powershell
# scan
trivy fs --scanners vuln --severity HIGH,CRITICAL app
trivy image --severity HIGH,CRITICAL --ignore-unfixed IMAGE
trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 IMAGE ; $LASTEXITCODE     # as a gate
C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 IMAGE [SRC]

# SBOM
syft IMAGE -o cyclonedx-json=out\NAME.cdx.json
python sbom\sbom_query.py DIR --name PKG --below VERSION ; $LASTEXITCODE                     # 0 none, 1 found
C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1 -Store $HOME\sbom-store        # every running image

# base digest
docker buildx imagetools inspect python:3.12-slim

# images into kind without a registry
kind load docker-image localhost:30500/patch-demo:1.0.1 --name ai-ops-training

# rollouts
kubectl -n NS set image deploy/D app=IMAGE ; kubectl -n NS rollout status deploy/D ; kubectl -n NS rollout undo deploy/D
kubectl -n NS get pod -l app=A -o jsonpath='{.items[*].status.containerStatuses[*].imageID}'; ""

# nodes
kubectl get pdb -A
kubectl cordon NODE ; kubectl drain NODE --ignore-daemonsets --delete-emptydir-data --timeout=5m ; kubectl uncordon NODE

# blue/green
kubectl -n patch-demo patch svc patch-demo-bg --patch-file bg-switch-green.yaml
```
