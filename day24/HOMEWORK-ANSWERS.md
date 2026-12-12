# Day 24 homework: answers, in detail

Assignments: `day-24-container-patching/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs\day24\`. Commands are for
Windows PowerShell 5.1.

**Status on 2026-12-11:** run for real: Exercise 5 (my extended policy, **11/11 PASS** in
`openpolicyagent/opa:1.0.0`, plus `opa eval` on a real manifest), client-side dry runs of the
Exercise 3 and 4 manifests (valid). Not run (shared machine, short on memory; nothing applied to the
cluster): the image builds and scans for 1 and 2, the deployments for 3 and 4, the workflow for 6.
Exercise 7's facts were read from the vendors' pages on 2026-12-11 (cited). *Expected* = not captured.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Choose a base | one-page decision | template + method below (needs your numbers) |
| 2 | Multi-stage everything | a converted Dockerfile | [`ex2-multistage/Dockerfile.app`](ex2-multistage/Dockerfile.app) |
| 3 | A root image under restricted | notes | [`ex3-nginx-root.yaml`](ex3-nginx-root.yaml), fix: [`ex3-nginx-unprivileged.yaml`](ex3-nginx-unprivileged.yaml) |
| 4 | DNS for default-deny | a NetworkPolicy | [`ex4-networkpolicy-dns.yaml`](ex4-networkpolicy-dns.yaml) |
| 5 | Extend the policy | rules + tests | [`ex5-policy/`](ex5-policy/) ✅ 11/11 |
| 6 | A scheduled rebuild | a workflow | [`ex6-weekly-rebuild/weekly-rebuild.yaml`](ex6-weekly-rebuild/weekly-rebuild.yaml) + `known-findings.txt` |
| 7 | Read a vendor's terms | notes with citations | below |

---

## Exercise 1: Choose a base for your own app

> Pick an app from earlier days, evaluate two bases, and write a one-page decision with size,
> findings (dated), debug story and risks.

### Solution

App: the Python API from Day 2 (`day-02-docker-basics/python-hello`, `Dockerfile.app`, Flask +
gunicorn + psycopg2-binary). Bases: `python:3.12-slim` (today) vs `python:3.12-alpine`.

```powershell
cd C:\Workspace\aiops-training\day-02-docker-basics\python-hello
docker build -f Dockerfile.app -t hello-py-app:base-slim .
# alpine: same file with another FROM, built from a temp copy of the Dockerfile
(Get-Content -Raw Dockerfile.app) -replace 'python:3\.12-slim', 'python:3.12-alpine' | Set-Content -NoNewline $env:TEMP\Dockerfile.alpine
docker build -f $env:TEMP\Dockerfile.alpine -t hello-py-app:base-alpine .

foreach ($t in 'hello-py-app:base-slim', 'hello-py-app:base-alpine') {
  $mb = [math]::Round([int64](docker image inspect $t --format '{{.Size}}') / 1MB)
  $v = (trivy image -q -f json $t | Out-String | ConvertFrom-Json).Results | ForEach-Object { $_.Vulnerabilities } | Where-Object { $_ }
  "{0,-26} {1,5} MB  CRIT {2}  HIGH {3}  fixable H/C {4}" -f $t, $mb,
    @($v | Where-Object Severity -eq 'CRITICAL').Count, @($v | Where-Object Severity -eq 'HIGH').Count,
    @($v | Where-Object { $_.Severity -in 'HIGH','CRITICAL' -and $_.FixedVersion }).Count
}
"scanned {0} with {1}" -f (Get-Date -Format 'yyyy-MM-dd'), (trivy --version | Select-Object -First 1)
docker run --rm -p 8086:8080 -d --name t hello-py-app:base-alpine; Start-Sleep 3; curl.exe -s http://localhost:8086/healthz; docker rm -f t
```

(`psycopg2-binary` has musl wheels on PyPI for recent versions; if pip starts compiling on
Alpine, that's the Alpine risk showing up: note it.)

### The one-page decision (template; fill in the numbers you measured)

```markdown
# Base image for hello-py-app: python:3.12-slim (decision 2026-12-..)

| | python:3.12-slim | python:3.12-alpine |
|---|---|---|
| Size | ... MB | ... MB |
| Findings (Trivy x.y, scanned 2026-12-..) | CRIT .. / HIGH .. (fixable ..) | CRIT .. / HIGH .. (fixable ..) |
| Debug story | sh, no curl; `kubectl debug` for more | busybox sh + wget |
| libc | glibc (same as dev laptops, CI) | musl (different DNS resolver, malloc, locale behaviour) |
| Build | wheels for everything | wheels for most; a source build needs a build stage with gcc |

Decision: slim, digest-pinned, multi-stage (Ex2), non-root, Renovate digest PRs + weekly rebuild (Ex6).
Why: findings are close once both are fresh; glibc avoids a class of subtle production-only bugs;
the size difference doesn't matter at our scale.
Risks: slim carries Debian packages we don't use (watch the OS findings); revisit distroless-python
if the OS findings dominate the weekly scan.
Reversal: change FROM in one PR; the canary (Day 22) is the safety net.
```

Model reasoning: alpine usually wins on size and raw count, slim on compatibility. A decision is
about risk you can manage, not the smallest number on one day: **write the date and scanner
version** next to every count.

---

## Exercise 2: Multi-stage everything

> Convert one `Dockerfile` so build tools and caches stay in a builder stage.

### Solution

[`ex2-multistage/Dockerfile.app`](ex2-multistage/Dockerfile.app): Day 2's `Dockerfile.app` in two
stages.

| | Before (`Dockerfile.app`) | After |
|---|---|---|
| Stages | 1 | `build` (pip install `--prefix=/install`) + runtime |
| What crosses over | everything | only `/install` → `/usr/local`, plus the app's `.py` files |
| User | root | `USER 10001:10001` |
| Build tools | would stay if added | would stay in `build` (comment shows where `apt-get install build-essential` goes) |
| Bytecode | written at runtime | `PYTHONDONTWRITEBYTECODE=1` (fine with a read-only root filesystem) |

```powershell
cd C:\Workspace\aiops-training\day-02-docker-basics\python-hello
docker build -f C:\Workspace\aiops-training\heyjobs-labs\day24\ex2-multistage\Dockerfile.app -t hello-py-app:1.2-ms .
docker image ls hello-py-app                          # compare sizes with :1.1
docker run --rm hello-py-app:1.2-ms id                # uid=10001 (expected)
docker history hello-py-app:1.2-ms --format '{{.Size}}\t{{.CreatedBy}}' | Select-Object -First 8
docker run --rm -d -p 8087:8080 --name ms hello-py-app:1.2-ms; Start-Sleep 3; curl.exe -s http://localhost:8087/healthz; docker rm -f ms
```

Expected (not run): `id` prints uid 10001; `/healthz` answers; the size is similar or slightly
smaller (the gain here is mostly **what's not there**: pip's work files, and anything a future
compile step would add).

### Things to notice

- Both stages use the same base, so the installed packages match the runtime's Python.
- For a Java app the same idea is bigger: build with `maven:3.9-eclipse-temurin-21`, run on a JRE
  (or a jlink'ed runtime, Day 8): hundreds of MB less.

---

## Exercise 3: Break it, a root image under restricted

> Deploy an image that insists on running as root (for example the stock `nginx` image, which expects
> to bind port 80 as root) into `hardened`.

### Solution

```powershell
kubectl apply -f C:\Workspace\aiops-training\day-23-server-and-application-patching\patching\k8s\restricted\namespace.yaml
kubectl apply -f C:\Workspace\aiops-training\heyjobs-labs\day24\ex3-nginx-root.yaml
kubectl -n hardened get deploy nginx-root
kubectl -n hardened get events --field-selector reason=FailedCreate
```

Expected (not run):

```
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false (...), unrestricted
capabilities (...), runAsNonRoot != true (...), seccompProfile (...)
deployment.apps/nginx-root created

NAME         READY   UP-TO-DATE   AVAILABLE
nginx-root   0/1     0            0

... Error creating: pods "nginx-root-..." is forbidden: violates PodSecurity "restricted:latest": ...
```

**Second layer:** even if you add every field restricted asks for (`runAsNonRoot: true`, drop ALL,
...) to the stock nginx, it still can't run: the kubelet refuses (*image will run as root*); with
`runAsUser: 101` forced, nginx fails to bind port 80 without `NET_BIND_SERVICE` and can't write
`/var/cache/nginx` with a read-only filesystem. **The image has to be built for non-root.**

The fix: [`ex3-nginx-unprivileged.yaml`](ex3-nginx-unprivileged.yaml): `nginxinc/nginx-unprivileged`
(listens on 8080, runs as UID 101, writes under `/tmp`) with every restricted field and an
`emptyDir` on `/tmp`. Expected: admitted, `1/1 Running`.

```powershell
kubectl apply -f C:\Workspace\aiops-training\heyjobs-labs\day24\ex3-nginx-unprivileged.yaml
kubectl -n hardened rollout status deploy/nginx-nonroot
```

Both files pass `kubectl apply --dry-run=client` (checked); the client dry run does **not** run
admission, so it can't show the rejection: only a real apply (or `--dry-run=server`) does.

Model notes: PSA protects the namespace from **mistakes**, not just attackers. Roll it out with
`warn`/`audit` first (the labels in `namespace.yaml`), fix what warns, then `enforce`. Preview a
namespace before enforcing: `kubectl label --dry-run=server --overwrite ns NS
pod-security.kubernetes.io/enforce=restricted` lists the existing pods that would violate it.

---

## Exercise 4: DNS for the default-deny namespace

> Extend the NetworkPolicy so pods in `hardened` can resolve names (egress to kube-dns on port 53)
> and nothing else.

### Solution

[`ex4-networkpolicy-dns.yaml`](ex4-networkpolicy-dns.yaml), added next to the course's
`default-deny-all` and `allow-from-traefik`:

```yaml
spec:
  podSelector: {}                         # all pods in hardened
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels: {kubernetes.io/metadata.name: kube-system}
          podSelector:
            matchLabels: {k8s-app: kube-dns}         # SAME list item as namespaceSelector = AND
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
```

- `namespaceSelector` + `podSelector` **in one item** = pods labelled `k8s-app: kube-dns` in
  `kube-system`. As two separate items (`- namespaceSelector`, `- podSelector`) it would mean "any
  pod in kube-system OR any kube-dns pod in hardened": a classic mistake.
- Both UDP and TCP 53: big answers and retries use TCP.
- Check the CoreDNS label on your cluster: `kubectl -n kube-system get pods --show-labels` (kind's
  CoreDNS pods carry `k8s-app=kube-dns`).
- "Nothing else": with `default-deny-all` in place, this is the only egress rule, so DNS works and
  every other connection is still blocked.

Test (with an enforcing CNI; tutorial Step 7 shows how to check):

```powershell
kubectl apply -f C:\Workspace\aiops-training\heyjobs-labs\day24\ex4-networkpolicy-dns.yaml
@'
apiVersion: v1
kind: Pod
metadata: {name: dnstest, namespace: hardened}
spec:
  securityContext: {runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: t
      image: busybox:1.36
      command: ["sleep", "3600"]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
'@ | kubectl apply -f -
kubectl -n hardened wait --for=condition=Ready pod/dnstest --timeout=60s
kubectl -n hardened exec dnstest -- nslookup kubernetes.default.svc.cluster.local     # answers: DNS allowed
kubectl -n hardened exec dnstest -- wget -qO- -T 3 http://forgejo.platform.svc.cluster.local:3000/api/healthz
#  wget: download timed out             ← resolved, but the connection itself is denied (expected)
kubectl -n hardened delete pod dnstest
```

(The test pod sets the restricted fields itself, otherwise `hardened` refuses it.)

---

## Exercise 5: Extend the policy

> Add rules to `no-latest.rego` that deny `hostNetwork: true` and containers with no
> `resources.limits.memory`, each with a test.

### Solution

[`ex5-policy/no-latest.rego`](ex5-policy/no-latest.rego): the course policy plus:

```rego
deny contains msg if {
	input.spec.template.spec.hostNetwork == true
	msg := "pod uses hostNetwork: true"
}

deny contains msg if {
	some c in containers
	object.get(c, ["resources", "limits", "memory"], "") == ""
	msg := sprintf("container %q has no resources.limits.memory", [c.name])
}
```

- `hostNetwork` is a **pod** field (`spec.template.spec`), not per container.
- `object.get(obj, path, default)` walks the path and returns the default if **any** step is
  missing: no `resources`, no `limits`, or no `memory` all give `""`. (`not c.resources.limits.memory`
  works too; `object.get` also catches an explicit empty string.)

[`ex5-policy/no-latest_test.rego`](ex5-policy/no-latest_test.rego): the course's six tests + five
new ones (hostNetwork true denied, hostNetwork false allowed, no memory limit denied, CPU-only limit
still denied, a compliant app + a non-compliant sidecar → exactly the sidecar is named).

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day24\ex5-policy
docker run --rm -v "${PWD}:/p" openpolicyagent/opa:1.0.0 test /p -v
```

Real output (2026-12-11):

```
data.patching.images_test.test_pinned_tag_is_allowed: PASS
data.patching.images_test.test_digest_only_is_allowed: PASS
data.patching.images_test.test_latest_is_denied: PASS
data.patching.images_test.test_no_tag_is_denied: PASS
data.patching.images_test.test_registry_port_is_not_mistaken_for_a_tag: PASS
data.patching.images_test.test_warn_when_not_digest_pinned: PASS
data.patching.images_test.test_host_network_is_denied: PASS
data.patching.images_test.test_host_network_false_is_allowed: PASS
data.patching.images_test.test_missing_memory_limit_is_denied: PASS
data.patching.images_test.test_cpu_limit_only_is_still_denied: PASS
data.patching.images_test.test_every_container_is_checked: PASS
--------------------------------------------------------------------------------
PASS: 11/11
```

And against a real manifest (the course's `deploy-root.yaml`, which has no limits), real output:

```powershell
kubectl create --dry-run=client -o json -f C:\Workspace\aiops-training\day-23-server-and-application-patching\patching\k8s\restricted\deploy-root.yaml |
  docker run --rm -i -v "${PWD}:/p" openpolicyagent/opa:1.0.0 eval -f pretty -d /p -I 'data.patching.images.deny'
#  [
#    "container \"app\" has no resources.limits.memory"
#  ]
```

### Things to notice

- **The old tests changed.** The course's `deploy(image)` helper made containers without limits;
  with the new rule, `test_latest_is_denied` would now see **2** denies, not 1. I gave the helper a
  memory limit so each old test still tests one thing. When a new rule breaks old tests, fix the
  fixtures, not the rule.
- Tests use `json.patch` to add `hostNetwork` to the standard fixture, so the fixture stays in one
  place.
- Exact-set assertions (`images.deny == {"..."}`) prove the **message** too, not just a count.

---

## Exercise 6: A scheduled rebuild

> Write the workflow that rebuilds, scans, and fails loudly when the weekly scan finds something new.

### Solution

[`ex6-weekly-rebuild/weekly-rebuild.yaml`](ex6-weekly-rebuild/weekly-rebuild.yaml) (Forgejo
Actions, `.forgejo/workflows/`), for a repo whose `app/` is patch-demo, and the accepted-findings
baseline [`known-findings.txt`](ex6-weekly-rebuild/known-findings.txt) (goes to
`security/known-findings.txt`).

| Step | What and why |
|---|---|
| `on: schedule: cron "0 5 * * 1"` + `workflow_dispatch` | Mondays 05:00 UTC, plus a manual button for testing |
| Tools | the Day 10 runner's job container (`node:20-bookworm`) has no docker CLI or trivy: download pinned versions. `DOCKER_HOST=tcp://127.0.0.1:2375` = the runner's DinD sidecar (`network: host`) |
| `docker build --pull --no-cache` | `--pull` re-reads the base tag/digest, `--no-cache` re-runs every layer: OS and pip fixes actually land |
| `trivy image --severity HIGH,CRITICAL --ignore-unfixed --format json` | only what can be fixed, as data |
| Compare (Python) | IDs found − IDs in `security/known-findings.txt` = **new**. Prints them, exit 1 if any. Also reports baseline entries no longer found (clean them up) |
| `if: failure()` → open an issue | "loudly": a red run nobody looks at isn't loud. It POSTs a Forgejo issue with the new IDs through the API, with the job token |

Why a **baseline** and not "fail on any finding": an unfixable or accepted finding would make the job
red every week; people learn to ignore red. Failing only on **new** keeps the signal. Each baseline
line needs a reason and an expiry, so acceptance is reviewed, not forever.

Not run. Things to check when you try it: the job token's permission to create issues (if it can't,
create a repo secret with a token that can, and use `${{ secrets.NAME }}`); whether your Forgejo
version runs `schedule` triggers (scheduled runs use the default branch's copy of the file); the
run link in the issue body uses the run **number**, which may differ from Forgejo's URL index.

To try it once without waiting for Monday: push it, then **Actions → weekly-rebuild → Run workflow**
(`workflow_dispatch`). Scale the runner back up first:
`kubectl -n platform scale deploy/forgejo-runner --replicas=1`.

---

## Exercise 7: Read a vendor's terms

> Pick one hardened-image vendor and one Bitnami-style catalogue, and write down what is free, what is
> paid, which tags you can pin, and how updates are delivered. Cite the page and date.

### Solution (read on 2026-12-11; terms change, re-read before relying on this)

**Chainguard Containers** (hardened-image vendor). Page: "Containers on Starter",
<https://www.chainguard.dev/docs/chainguard/containers/reference/catalog-starter>.

| Question | What the page says (2026-12-11) |
|---|---|
| Free | a **Starter** plan: you pick **five non-FIPS images**, and "once chosen, these images cannot be swapped or replaced during the lifetime of the free plan" |
| Paid | FIPS images, "EOL/EmeritOSS image versions", the CVE SLA ("Chainguard's CVE SLA does not apply to container images obtained through Starter") |
| Tags you can pin | the page's pull example uses `:latest`; it does **not** state which version tags Starter includes. Check the catalog/pricing pages before planning to pin a version tag; you can always pin the **digest** of what you pulled |
| Updates | Starter images get the same "standard hardening, rebuild, and CVE-remediation processes" as paid ones; the page gives no schedule. (Linked pages: "How we build and test", "Keeping containers updated") |

**Bitnami** (catalogue). Sources: Docker's blog "Broadcom's New Bitnami Restrictions? Migrate Easily
with Docker" (<https://www.docker.com/blog/broadcoms-new-bitnami-restrictions-migrate-easily-with-docker/>),
Broadcom's community post "How to prepare for the Bitnami changes coming soon" (2025-08-18,
<https://community.broadcom.com/tanzu/blogs/beltran-rueda-borrego/2025/08/18/how-to-prepare-for-the-bitnami-changes-coming-soon>),
and the repository README <https://github.com/bitnami/containers>.

| Question | What the sources say |
|---|---|
| What changed | from **2025-08-28**, most versioned images moved behind a paid subscription (**Bitnami Secure Images**, BSI); the public `docker.io/bitnami` catalogue was scheduled for deletion on **2025-09-29** (postponed to that date) |
| Free | a `bitnamisecure` org with hardened images, **only `:latest` tags**, "intended for development purposes only"; old images frozen in **`bitnamilegacy`** (no more updates) |
| Paid | BSI: versioned tags, updates, "some data is only available with commercial subscriptions to BSI" (README) |
| Tags you can pin | free: only `:latest` (pin its digest if you must, but it never gets fixes); legacy: old version tags, **frozen** |
| Updates | BSI subscribers get updated versioned images; free `latest` moves; `bitnamilegacy` gets none |

My own machine shows the consequence: `bitnamilegacy/minio:latest` and
`bitnamilegacy/minio-client:latest` are in `docker images`, i.e. frozen images with no future fixes.

### What to take from it (model notes)

- "Free" is often **latest-only**: you can't pin a version and still get patches. Pinning a digest of
  a free `latest` = reproducible but frozen.
- Write down **who rebuilds, how often, and what the SLA is**, before choosing. A catalogue
  disappearing (Bitnami 2025) is a supply-chain incident: mirror what you use into your own registry
  (Nexus) and keep the Dockerfiles to rebuild yourself.
- Cite page + date, as above: these pages change.
