# Day 24 tutorial: container patching and hardening

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Day 23 patched what **you** put in an image. Most of the CVEs a scanner finds, though, come from
the **base image** you built on, and most of the damage an attacker can do comes from what the
container is **allowed** to do. This day is about both. You compare bases (full, slim, Alpine,
distroless) by size and findings, pin a base by digest and keep that digest fresh, move build tools
into a throwaway build stage, and debug an image that has no shell. Then you shrink the blast
radius at runtime: non-root, read-only filesystem, no capabilities, Pod Security "restricted",
default-deny NetworkPolicy, and a policy check (OPA) that rejects risky manifests before they ship.
In a company these are the defaults a platform team enforces for every app; afterwards you can
explain each setting, make an app comply, and see exactly why a non-compliant one is rejected.

Learning objectives:

- choose a base image with evidence (size, findings with a date, debug story, risks);
- pin a base by **digest**, read the current digest, and explain how it gets refreshed;
- write a multi-stage Dockerfile that ships no compilers, pip or caches, and runs as non-root;
- debug a shell-less (distroless) container with `kubectl debug`;
- apply Pod Security Admission `restricted` and read a rejection;
- write a default-deny NetworkPolicy with the DNS exception;
- extend and test an OPA (Rego) policy.

**Checked on 2026-12-11** on Windows 10 + Docker Desktop (8.3 GB, 4 CPUs), kind cluster
`kind-ai-ops-training` (Kubernetes v1.37.0, one node, kindnet). The machine was shared and short on
memory, so I **did not build images or run Trivy** (those runs were killed on Day 23's checks);
nothing was applied to the cluster. What I did run: `docker buildx imagetools inspect` for the
current `python:3.12-slim` digest (real output in Step 2); the course's OPA tests (6/6 PASS) and my
extended policy for Homework 5 (11/11 PASS) in `openpolicyagent/opa:1.0.0`; `opa eval` with a
manifest piped in from `kubectl create --dry-run=client -o json` (real output in Step 8); and
`kubectl apply --dry-run=client` on the course's `restricted/` folder and my exercise files (all
valid). Everything else is marked **expected (not run)**.

**All commands are for Windows PowerShell 5.1.** Run them from
`C:\Workspace\aiops-training\day-23-server-and-application-patching\patching` (this day has no
files of its own; it uses Day 23's `containers/`, `k8s/restricted/` and `policies/`) unless a step
says otherwise.

**Time:** about 3 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Four bases for one app](#step-1-four-bases)
  - [Step 2. Pin by digest, and refresh it](#step-2-digests)
  - [Step 3. Multi-stage and non-root: slim-hardened](#step-3-slim-hardened)
  - [Step 4. No OS at all: Go on distroless](#step-4-distroless)
  - [Step 5. Pod Security "restricted"](#step-5-pod-security)
  - [Step 6. Debugging a container with no shell](#step-6-debug)
  - [Step 7. Default-deny networking](#step-7-networkpolicy)
  - [Step 8. Policy as code: OPA](#step-8-opa)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 23 done or at least read (the patch-demo app, `trivy`, `syft`).
- `docker`, `kubectl`, `kind`, `trivy`. OPA runs in a container (`openpolicyagent/opa:1.0.0`, the
  course pin; ~30 MB).
- **Memory.** Four image builds plus four Trivy scans is the heavy part. Scale down first and do
  one thing at a time:

  ```powershell
  kubectl -n platform scale deploy/forgejo-runner --replicas=0      # CI runner + DinD
  kubectl -n platform get deploy                                    # nexus 0/0
  ```

  If Day 22's Flux/Flagger still run, scale `flagger-system` to 0 for today too
  (`kubectl -n flagger-system scale deploy --all --replicas=0`).

PowerShell rules that matter today: `-v "${PWD}:/p"` (braces), `curl.exe`, no `&&`, and no JSON
with `"` inside arguments to programs (use files). `> file` writes UTF-16 in 5.1: pipe to
`Set-Content -Encoding ascii` for files other tools read.

---

# Part B: The ideas

## B1. What's in a base image, and why it matters

| Base | What's inside | Typical size (Python app) | Debug story | Watch out |
|---|---|---|---|---|
| `python:3.12` (full) | Debian + compilers + hundreds of packages | ~1 GB | everything (bash, apt, curl) | many CVEs in things you never use |
| `python:3.12-slim` | Debian, minimal packages | ~150–200 MB | `sh`, no curl | still a full OS userland; root by default |
| `python:3.12-alpine` | Alpine (musl libc, busybox) | ~60–100 MB | `sh` (busybox) | musl ≠ glibc: some wheels must compile, subtle behaviour differences |
| distroless / "static" | no shell, no package manager; libc + CA certs + tzdata (or nothing) | a few MB + your binary | **none**: `kubectl debug` | you need a different debug habit |
| vendor-hardened (Chainguard, Docker Hardened Images, ...) | minimal, rebuilt daily, often 0 known CVEs | small | usually a `-dev` variant with a shell | terms: what's free, what tags you can pin (Homework 7) |

Fewer packages = fewer CVEs to triage, smaller attack surface, faster pulls. The cost is
debuggability and sometimes compatibility.

## B2. Tag vs digest

`python:3.12-slim` is a **moving name**: it's re-pointed every time Debian or Python ships a fix.
`python:3.12-slim@sha256:...` is **one exact image**, forever.

- Pin the digest → builds are reproducible, nothing changes behind your back.
- But a pinned digest **never gets security fixes** by itself. So: pin + a bot (Renovate
  `docker:pinDigests`, Day 23) that opens a PR with the new digest + a weekly rebuild (Homework 6).

## B3. Defence in depth at runtime

```
 image:      non-root USER, no shell/pip/compilers           (what an attacker finds inside)
 pod spec:   runAsNonRoot, readOnlyRootFilesystem, drop ALL capabilities,
             allowPrivilegeEscalation: false, seccomp RuntimeDefault, no SA token   (what the process may do)
 namespace:  Pod Security "restricted" = the API server REJECTS pods without the above
 network:    default-deny + explicit allows                  (where it can talk to)
 pipeline:   OPA policy: no :latest, no privileged, limits set (stop it before it's even applied)
```

Each layer catches what the one before missed.

---

# Part C: The walkthrough

```powershell
cd C:\Workspace\aiops-training\day-23-server-and-application-patching\patching
```

## Step 1. Four bases for one app

Four Dockerfiles in `containers/`, all building the same app with `app/` as the build context and
the **fixed** pins (`requirements.fixed.txt`):

| File | `FROM` | Notes |
|---|---|---|
| `Dockerfile.full` | `python:3.12` | the convenient default; compilers and all |
| `Dockerfile.slim` | `python:3.12-slim` | same Debian family, fewer packages; **root** (no `USER`) |
| `Dockerfile.alpine` | `python:3.12-alpine` | musl libc |
| `Dockerfile.slim-hardened` | `python:3.12-slim@sha256:...` twice | digest-pinned, multi-stage, non-root (Step 3) |

The course's `compare-bases.sh` is Bash + jq + a Trivy container. My PowerShell version:
[`compare-bases.ps1`](compare-bases.ps1). Start with two variants (less memory), then all four:

```powershell
C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1 -Variants slim, slim-hardened
C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1
```

What it does per variant:

| Line | Meaning |
|---|---|
| `docker build -q -f containers\Dockerfile.$v -t patch-demo:base-$v app` | build; `-q` prints only the image ID (thrown away with `Out-Null`) |
| `docker image inspect TAG --format '{{.Size}}'` | the image size in bytes |
| `trivy image -q -f json TAG \| Out-String \| ConvertFrom-Json` | scan, as JSON, into PowerShell objects (`Out-String` joins the lines first) |
| `.Results \| ForEach-Object { $_.Vulnerabilities }` | every finding of every section (OS + Python) |
| `Where-Object Severity -eq 'HIGH'` | count per severity (Bash used `jq 'select(.Severity=="HIGH")'`, which breaks in 5.1) |

Expected shape (not run; **your numbers are the result**, write the date next to them):

```
2026-12-12 10:00  (trivy 0.xx.x)
VARIANT           SIZE_MB   HIGH  CRITICAL
full                 1100     ..        ..        ← biggest, most findings
slim                  150     ..        ..
alpine                 70     ..        ..        ← smallest, usually fewest OS findings
slim-hardened         150     ..        ..        ← slim size; old pinned digest can mean MORE findings than plain slim
```

Two things to look for: the full image's findings are mostly in packages the app never uses, and
`slim-hardened` (pinned to a digest from 2026-11-05) may show **more** OS findings than `slim`
(latest digest). Hardened is about *what runs and how*, not freshness: you still have to refresh
the pin (Step 2).

## Step 2. Pin by digest, and refresh it

Read the digest a tag points to **today**, without pulling the image:

```powershell
docker buildx imagetools inspect python:3.12-slim | Select-Object -First 3
```

Real output on 2026-12-11:

```
Name:      docker.io/library/python:3.12-slim
MediaType: application/vnd.oci.image.index.v1+json
Digest:    sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016
```

| Piece | Meaning |
|---|---|
| `imagetools inspect` | ask the registry about a tag (no download) |
| `MediaType: ...image.index...` | this digest is a **multi-platform index** (amd64, arm64, ...): pin this one, and each machine still gets its own platform |
| `Digest:` | what goes after `@` in `FROM python:3.12-slim@sha256:...` |

The course pinned `sha256:b18b261e...ab30` (read 2026-11-05). It still resolves (I checked), so
old builds stay reproducible, but it's no longer what the tag means: a month of Debian security
fixes is missing. **Refreshing** = replacing the digest in a reviewed PR:

```powershell
$d = (docker buildx imagetools inspect python:3.12-slim | Select-String '^Digest:').ToString().Split()[-1]
$d                                                       # sha256:5b5f...
$f = "$env:TEMP\Dockerfile.slim-hardened"                # a COPY: the course folder stays untouched
Copy-Item containers\Dockerfile.slim-hardened $f
(Get-Content -Raw $f) -replace 'python:3\.12-slim@sha256:[0-9a-f]{64}', "python:3.12-slim@$d" | Set-Content -NoNewline $f
```

| Piece | Meaning |
|---|---|
| `Select-String '^Digest:'` | the line that starts with `Digest:` |
| `.ToString().Split()[-1]` | as text, split on spaces, take the last word |
| `-replace '...@sha256:[0-9a-f]{64}', "...@$d"` | replace any digest (64 hex characters) with the new one; double quotes so `$d` is inserted |

In practice Renovate does this (`"extends": ["docker:pinDigests"]`), and a scheduled rebuild
(Homework 6) catches the weeks between.

## Step 3. Multi-stage and non-root: slim-hardened

`containers/Dockerfile.slim-hardened`, line by line:

```dockerfile
FROM python:3.12-slim@sha256:b18b...ab30 AS build      # stage 1, named "build"
WORKDIR /w
COPY requirements.fixed.txt requirements.txt
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt
                                                       # install into /install instead of /usr/local, so the
                                                       # result is ONE folder we can copy; no pip cache kept

FROM python:3.12-slim@sha256:b18b...ab30               # stage 2: a fresh copy of the same base
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1       # logs not buffered; no .pyc writes (the filesystem is read-only later)
COPY --from=build /install /usr/local                  # only the installed packages cross over
WORKDIR /app
COPY app.py .
USER 10001:10001                                       # numeric UID:GID: Kubernetes can VERIFY it's not root
EXPOSE 8080
CMD ["python", "app.py"]
```

- Everything done in `build` (pip's work files, anything you `apt-get install` to compile wheels)
  is **not** in the final image. Only `COPY --from=build` crosses over.
- **Numeric** `USER`: `runAsNonRoot: true` can only check a number. With `USER appuser` (a name)
  the kubelet can't prove it isn't 0 and refuses to start the container.
- Both stages use the same digest so the Python version and ABI match.

```powershell
docker build -f containers\Dockerfile.slim-hardened -t patch-demo:base-slim-hardened app
docker run --rm patch-demo:base-slim-hardened id
#  uid=10001 gid=10001 groups=10001                     (expected)
docker run --rm patch-demo:base-slim id
#  uid=0(root) gid=0(root) groups=0(root)               (expected: slim runs as root)
docker history patch-demo:base-slim-hardened --format '{{.Size}}\t{{.CreatedBy}}' | Select-Object -First 6
```

`docker history` lists the layers: no `pip install` layer in the final image, only the `COPY
--from=build`.

(Note: `pip` itself is still in the image: it's part of the `python:3.12-slim` base. Removing it
would need a distroless Python base such as `gcr.io/distroless/python3`, with its own trade-offs.)

## Step 4. No OS at all: Go on distroless

`containers/go-distroless/Dockerfile` builds the Day 7 Go API:

```dockerfile
FROM golang:1.23 AS build
WORKDIR /src
COPY go.mod .
COPY main.go .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /goapi .
        # CGO_ENABLED=0: a STATIC binary, needs no libc at runtime
        # -trimpath: no build-machine paths in the binary; -s -w: strip debug symbols (smaller)
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5...f7ab
        # CA certificates, tzdata, /etc/passwd with a "nonroot" user (65532). No shell, no package manager.
COPY --from=build /goapi /goapi
EXPOSE 8080
USER nonroot:nonroot
ENTRYPOINT ["/goapi"]
```

Build context is the Go app's folder:

```powershell
cd C:\Workspace\aiops-training
docker build -f day-23-server-and-application-patching\patching\containers\go-distroless\Dockerfile -t hello-go-api:distroless day-07-traefik-ingress\go-api
docker image ls hello-go-api                                   # compare with hello-go-api:1.0 (7.55 MB, FROM scratch)
docker run --rm --entrypoint sh hello-go-api:distroless       # fails: no shell
#  ... exec: "sh": executable file not found in $PATH            (expected)
trivy image hello-go-api:distroless                            # very few or no OS findings; Go stdlib findings show under "gobinary"
cd day-23-server-and-application-patching\patching
```

Day 7's own Dockerfile used `FROM scratch` (truly empty). Distroless `static` adds CA
certificates (for HTTPS calls), timezone data and a non-root user entry: the things a scratch image
usually turns out to need.

## Step 5. Pod Security "restricted"

`k8s/restricted/namespace.yaml`:

```yaml
metadata:
  name: hardened
  labels:
    pod-security.kubernetes.io/enforce: restricted        # REJECT pods that don't meet "restricted"
    pod-security.kubernetes.io/enforce-version: latest    # the rules of the cluster's own version
    pod-security.kubernetes.io/warn: restricted           # also print a warning on kubectl apply
    pod-security.kubernetes.io/audit: restricted          # and record it in the audit log
```

Pod Security Admission is built into the API server: no install. "restricted" requires, for every
container: `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]`,
`seccompProfile` `RuntimeDefault` (or `Localhost`), no privileged, no host namespaces/ports/paths,
only safe volume types.

The images (the manifests use `localhost:30500/patch-demo:base-slim` and `...:base-slim-hardened`):
load them into kind under those names (or push to Nexus, Day 23 Step 7):

```powershell
foreach ($v in 'slim', 'slim-hardened') {
  docker tag "patch-demo:base-$v" "localhost:30500/patch-demo:base-$v"
  kind load docker-image "localhost:30500/patch-demo:base-$v" --name ai-ops-training
}
kubectl apply -f k8s\restricted\namespace.yaml
kubectl apply -f k8s\restricted\deploy-root.yaml
```

Expected (not run; the warning format is standard):

```
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (container "app" must set
securityContext.allowPrivilegeEscalation=false), unrestricted capabilities (container "app" must set
securityContext.capabilities.drop=["ALL"]), runAsNonRoot != true (pod or container "app" must set
securityContext.runAsNonRoot=true), seccompProfile (pod or container "app" must set securityContext.seccompProfile.type
to "RuntimeDefault" or "Localhost")
deployment.apps/demo-root created
```

The **Deployment** is accepted (it's not a pod); its **pods** are rejected. See it:

```powershell
kubectl -n hardened get deploy demo-root               # READY 0/1
kubectl -n hardened get events --field-selector reason=FailedCreate
#  ... Error creating: pods "demo-root-..." is forbidden: violates PodSecurity "restricted:latest": ...
```

Now the compliant one, `k8s/restricted/deploy-restricted.yaml`:

```yaml
spec:
  replicas: 2
  template:
    spec:
      automountServiceAccountToken: false     # no Kubernetes API token mounted: the app never calls the API
      securityContext:                        # POD level: applies to all containers
        runAsNonRoot: true
        runAsUser: 10001
        runAsGroup: 10001
        seccompProfile: {type: RuntimeDefault}   # the container runtime's default syscall filter
      containers:
        - name: app
          image: localhost:30500/patch-demo:base-slim-hardened
          securityContext:                    # CONTAINER level
            allowPrivilegeEscalation: false   # no setuid tricks to gain root
            readOnlyRootFilesystem: true      # the image can't be modified at runtime
            capabilities: {drop: [ALL]}       # not even the default Linux capabilities
          resources:
            requests: {cpu: 20m, memory: 64Mi}
            limits: {memory: 128Mi}
          volumeMounts:
            - {name: tmp, mountPath: /tmp}    # the ONE writable place (Python and libraries want a /tmp)
      volumes:
        - name: tmp
          emptyDir: {sizeLimit: 16Mi}         # in-pod scratch space, capped
```

```powershell
kubectl apply -f k8s\restricted\deploy-restricted.yaml        # no warning
kubectl -n hardened rollout status deploy/demo-restricted
kubectl -n hardened get pods
```

What if you point `deploy-restricted.yaml` at `base-slim` (root image) instead? Admission passes
(the **spec** says non-root), but the kubelet refuses to start it: `CreateContainerConfigError`,
*container has runAsNonRoot and image will run as root*. Two different checks: admission reads the
YAML, the kubelet checks the image.

## Step 6. Debugging a container with no shell

`kubectl exec ... -- sh` needs a shell in the image. Distroless images have none. `kubectl debug`
adds an **ephemeral container** with tools to a running pod; `--target` puts it in the app
container's process namespace (you see its processes, and its files under `/proc/1/root`).

In a normal namespace:

```powershell
$pod = kubectl -n hardened get pod -l app=demo-restricted -o jsonpath='{.items[0].metadata.name}'
kubectl -n hardened debug -it $pod --image=busybox:1.36 --target=app -- sh
```

In `hardened` that is **rejected too**: Pod Security also checks ephemeral containers, and a
default busybox runs as root. Use the `restricted` debug profile, which fills in the required
security fields:

```powershell
kubectl -n hardened debug -it $pod --image=busybox:1.36 --target=app --profile=restricted -- sh
```

busybox's default user is root, so with `runAsNonRoot` it may still refuse to start (*image will
run as root*). Then give it a numeric user with a custom profile file (`--custom`, a partial
container spec; check `kubectl debug --help` on your version):

```powershell
@'
securityContext:
  runAsUser: 65534
  runAsNonRoot: true
'@ | Set-Content -Encoding ascii $env:TEMP\debug-nonroot.yaml
kubectl -n hardened debug -it $pod --image=busybox:1.36 --target=app --profile=restricted --custom=$env:TEMP\debug-nonroot.yaml -- sh
```

Inside (expected, not run):

```
/ $ ps                         # PID 1 is "python app.py": the app's process, visible thanks to --target
/ $ ls /proc/1/root/app        # the app container's files (if permissions allow)
/ $ wget -qO- localhost:8080/healthz     # same network namespace: the app answers on localhost
```

Ephemeral containers can't be removed from a pod; they stay listed (stopped) until the pod is
replaced. That's fine: it's a debugging tool, and the next rollout cleans it up.

## Step 7. Default-deny networking

`k8s/restricted/networkpolicy.yaml`:

```yaml
kind: NetworkPolicy
metadata: {name: default-deny-all, namespace: hardened}
spec:
  podSelector: {}                      # every pod in the namespace
  policyTypes: [Ingress, Egress]       # ...and no rules listed = nothing in, nothing out
---
kind: NetworkPolicy
metadata: {name: allow-from-traefik, namespace: hardened}
spec:
  podSelector: {matchLabels: {app: demo-restricted}}
  policyTypes: [Ingress]
  ingress:
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: traefik}}   # every namespace has this label automatically
      ports: [{port: 8080}]
```

Policies **add up** (a pod is allowed what *any* policy selecting it allows). So: deny all, then
one allow per real need.

```powershell
kubectl apply -f k8s\restricted\networkpolicy.yaml
kubectl -n hardened get networkpolicy
```

**Is it enforced?** Only if the CNI implements NetworkPolicy. The course file says kindnet "may
not" and points to Calico (Day 6). Recent kind releases' kindnet does implement NetworkPolicy, and
my cluster runs `kindnetd:v20260820`, but **test it** instead of trusting either note. From a test
pod *outside* `hardened`, the app should now be unreachable:

```powershell
$ip = kubectl -n hardened get pod -l app=demo-restricted -o jsonpath='{.items[0].status.podIP}'
kubectl run np-test --rm -i --restart=Never --image=busybox:1.36 -- wget -qO- -T 3 "http://${ip}:8080/healthz"
#  enforced:     wget: download timed out          (expected with an enforcing CNI)
#  not enforced: {"status":"ok"}
```

(`"http://${ip}:8080/..."`: braces, because `$ip:` would be read as a scope/drive name. `-T 3`:
give up after 3 s.)

Default-deny **egress** also blocks DNS: a pod in `hardened` can't even resolve names now. That's
Homework 4.

## Step 8. Policy as code: OPA

`policies/no-latest.rego` (package `patching.images`) checks a Deployment's containers:

| Rule | Denies |
|---|---|
| `untagged(image)` | an image with neither `:tag` nor `@digest` (implicitly `:latest`). It checks only the **last path segment** for `:`, so `localhost:30500/app` (a port, no tag) is still "untagged" |
| `endswith(c.image, ":latest")` | an explicit `:latest` |
| `c.securityContext.privileged == true` | privileged containers |
| `warn` (not deny) | not pinned by digest: the stricter rule, switch it on when the pipeline pins everything |

Rego reading guide: `deny contains msg if { ... }` = "add `msg` to the set `deny` for every way
the body can be true"; `some c in containers` = "for each container"; `sprintf("%q", ...)` = quoted
string.

The tests (`no-latest_test.rego`) build fake inputs and assert how many denies come out. Run them
(the course file says "NOT RUN when this file was written": I ran them):

```powershell
docker run --rm -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 test /p -v
```

Real output (2026-12-11):

```
data.patching.images_test.test_pinned_tag_is_allowed: PASS
data.patching.images_test.test_digest_only_is_allowed: PASS
data.patching.images_test.test_latest_is_denied: PASS
data.patching.images_test.test_no_tag_is_denied: PASS
data.patching.images_test.test_registry_port_is_not_mistaken_for_a_tag: PASS
data.patching.images_test.test_warn_when_not_digest_pinned: PASS
--------------------------------------------------------------------------------
PASS: 6/6
```

Check a real manifest without writing a file: render it to JSON with kubectl and **pipe** it in
(`-I` = read the input from stdin, `docker run -i` = keep stdin open):

```powershell
kubectl create --dry-run=client -o json -f k8s\restricted\deploy-root.yaml |
  docker run --rm -i -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 eval -f pretty -d /p -I 'data.patching.images.deny'
#  []                        ← the course policy finds nothing wrong: the image has a tag, nothing privileged
```

With my extended policy (Homework 5: also memory limits and hostNetwork), the same command, real
output:

```
[
  "container \"app\" has no resources.limits.memory"
]
```

| Piece | Meaning |
|---|---|
| `kubectl create --dry-run=client -o json -f FILE` | parse the YAML and print it as JSON; nothing is sent to the cluster |
| `\| docker run -i ...` | PowerShell passes the text to the container's stdin |
| `eval -d /p -I 'data.patching.images.deny'` | load the policies in `/p`, read the input from stdin, print the `deny` set |
| why not `> deploy.json` then `-i deploy.json` | Windows PowerShell 5.1's `>` writes UTF-16; OPA would reject the file. (If you want a file: `... \| Set-Content -Encoding ascii deploy.json`) |

Where this runs for real: in CI (`conftest test` / `opa eval` on rendered manifests: fail the
PR) and at admission (Gatekeeper or Kyverno: Day 15) so nothing bypasses the pipeline.

---

# Part D: Clean up

```powershell
kubectl delete ns hardened
docker image rm patch-demo:base-full patch-demo:base-slim patch-demo:base-alpine patch-demo:base-slim-hardened hello-go-api:distroless 2>$null
docker image rm localhost:30500/patch-demo:base-slim localhost:30500/patch-demo:base-slim-hardened 2>$null
Remove-Item $env:TEMP\debug-nonroot.yaml -ErrorAction SilentlyContinue
kubectl -n platform scale deploy/forgejo-runner --replicas=1
```

Step 2's digest edit belongs on a copy (or in your own app repo), not in the course folder. If you
did edit the course file, put the original line back by hand.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `compare-bases.ps1`: `run me from the patching folder` | wrong current folder | `cd ...\day-23-server-and-application-patching\patching` |
| Alpine build fails compiling a wheel | musl: no prebuilt wheel for that package | that's the Alpine risk; add build deps in a build stage or stay on slim |
| `CreateContainerConfigError`: *container has runAsNonRoot and image will run as root* | image's `USER` is root, or a **name** instead of a number | numeric `USER 10001:10001` in the image, or `runAsUser` in the spec |
| *image has non-numeric user (appuser), cannot verify user is non-root* | `USER appuser` | use the UID |
| App crashes with *Read-only file system* | `readOnlyRootFilesystem: true` and it writes somewhere | mount an `emptyDir` there (`/tmp`, a cache dir) |
| Deployment `0/1`, no pods, no error on apply | Pod Security rejected the pods | `kubectl -n hardened get events --field-selector reason=FailedCreate` |
| `kubectl debug` in `hardened`: *violates PodSecurity* | ephemeral containers are checked too | `--profile=restricted` (+ `--custom` with a numeric `runAsUser`) |
| `kubectl exec ... -- sh`: *executable file not found* | distroless: no shell | `kubectl debug --target=...` |
| NetworkPolicy applied but traffic still flows | CNI doesn't enforce | test it (Step 7); Calico setup from Day 6 |
| Everything in `hardened` fails to resolve names | default-deny egress blocks DNS | Homework 4's DNS policy |
| `opa eval -i deploy.json`: *invalid character 'ÿ'* / *'\x00'* | the file is UTF-16 (5.1's `>`) | pipe with `-I`, or `Set-Content -Encoding ascii` |
| `"$PWD:/p"`: *Variable reference is not valid* | PowerShell parses `$PWD:` | `"${PWD}:/p"` |
| `imagetools inspect` digest ≠ the one in your Dockerfile | the tag moved (it always does) | that's expected; refresh by PR (Step 2) |

---

# Part F: Cheat sheet

```powershell
# bases
C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1 [-Variants slim, alpine]
docker buildx imagetools inspect python:3.12-slim              # current digest of a tag
docker run --rm IMAGE id                                       # who does it run as?
docker history IMAGE --format '{{.Size}}\t{{.CreatedBy}}'      # what each layer added

# kind without a registry
kind load docker-image localhost:30500/IMG:TAG --name ai-ops-training

# Pod Security
kubectl label ns NS pod-security.kubernetes.io/enforce=restricted --overwrite
kubectl label --dry-run=server --overwrite ns NS pod-security.kubernetes.io/enforce=restricted   # what WOULD be rejected
kubectl -n NS get events --field-selector reason=FailedCreate

# debug without a shell
kubectl -n NS debug -it POD --image=busybox:1.36 --target=CONTAINER --profile=restricted -- sh

# OPA
docker run --rm -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 test /p -v
kubectl create --dry-run=client -o json -f FILE.yaml | docker run --rm -i -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 eval -f pretty -d /p -I 'data.patching.images.deny'
```
