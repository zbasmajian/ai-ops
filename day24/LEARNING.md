# LEARNING: Container patching and hardening (Day 24)

A reference for Day 24: choosing and pinning a **base image**, keeping the pin fresh, building
**multi-stage, non-root** images, debugging images with **no shell**, and the runtime layers that
limit damage: **security contexts, Pod Security "restricted", NetworkPolicy, OPA policy**. Uses
Day 23's `patching/containers`, `k8s/restricted`, `policies`. Companion to `day23/LEARNING.md`.
Written for future me. PowerShell 5.1 throughout.

---

## 0. Files and tools

| What | Where |
|---|---|
| 4 base variants of patch-demo | course `patching/containers/Dockerfile.{full,slim,alpine,slim-hardened}` |
| size + HIGH/CRITICAL table | my `compare-bases.ps1` (port of `compare-bases.sh`; trivy.exe + ConvertFrom-Json) |
| Go on distroless | course `containers/go-distroless/Dockerfile` (context `day-07-traefik-ingress/go-api`) |
| restricted namespace + good/bad Deployments + NetworkPolicy | course `k8s/restricted/` |
| policy + tests | course `policies/`; my extended version `ex5-policy/` (11/11 PASS) |
| OPA | `docker run --rm -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 test /p -v` |

---

## 1. Mental model

```
 BUILD TIME                                   RUN TIME
 base: fewer packages = fewer CVEs            pod: runAsNonRoot, readOnlyRootFilesystem, drop ALL,
 pin by digest + bot/rebuild keeps it fresh        no privilege escalation, seccomp RuntimeDefault, no SA token
 multi-stage: tools stay in "build"           namespace: PSA restricted REJECTS pods that don't comply
 numeric USER (non-root)                      network: default-deny + explicit allows (+ DNS!)
 policy in CI: no :latest, limits, no hostNetwork   admission: Gatekeeper/Kyverno (Day 15)
```

- **Pinned ≠ patched.** A digest freezes the base, security fixes included. On 2026-12-11
  `python:3.12-slim` = `sha256:5b5f...` while the course pin (2026-11-05) is `sha256:b18b...`.
- Admission (PSA) checks the **spec**; the kubelet checks the **image** (`runAsNonRoot` + image
  user root → `CreateContainerConfigError`). Two separate gates.
- NetworkPolicies are **additive allow-lists**. Default-deny egress also kills DNS.

---

## 2. Base choice cheat table

| | full | slim | alpine | distroless/static | vendor-hardened |
|---|---|---|---|---|---|
| size | ~1 GB | ~150 MB | ~70 MB | MBs | small |
| shell | bash | sh | busybox sh | none | `-dev` variant only |
| libc | glibc | glibc | **musl** | glibc / none | varies |
| CVE count | high | medium | low | very low | ~0 (rebuilt daily) |
| risk | noise | root by default | wheel/behaviour differences | debug habit | licence/terms, pinning rules |

A decision needs: size, findings **with the scan date + scanner version**, debug story, risks
(Homework 1).

---

## 3. Key commands

```powershell
docker buildx imagetools inspect python:3.12-slim | Select-Object -First 3        # digest today
$d = (docker buildx imagetools inspect python:3.12-slim | Select-String '^Digest:').ToString().Split()[-1]
docker run --rm IMAGE id                                                          # uid?
docker history IMAGE --format '{{.Size}}\t{{.CreatedBy}}'
C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1 -Variants slim, slim-hardened
kubectl -n hardened get events --field-selector reason=FailedCreate              # PSA rejections
kubectl -n NS debug -it POD --image=busybox:1.36 --target=app --profile=restricted -- sh
kubectl create --dry-run=client -o json -f deploy.yaml | docker run --rm -i -v "${PWD}\policies:/p" openpolicyagent/opa:1.0.0 eval -f pretty -d /p -I 'data.patching.images.deny'
```

---

## 4. Gotchas

1. `USER appuser` (a name) can't be verified by `runAsNonRoot`: use `USER 10001:10001`.
2. `readOnlyRootFilesystem: true` → mount an `emptyDir` on `/tmp` (and any cache dir).
3. Ephemeral debug containers are checked by PSA too: `--profile=restricted`, maybe `--custom`
   with `runAsUser`.
4. `-v "${PWD}\policies:/p"`: braces. `> file.json` is UTF-16 in 5.1: pipe with `opa eval -I`.
5. jq filters with `"` break in 5.1: `ConvertFrom-Json` + `Where-Object Severity -eq 'HIGH'`.
6. A Deployment in a restricted namespace is created fine; only its **pods** are refused. "0/1 and
   no error" = look at events.
7. Adding a rule to a policy can break old tests (inputs that were "clean" now violate the new
   rule): fix the test helper, don't weaken the rule. (Hit this in Homework 5: added a memory limit
   to the `deploy()` helper.)
8. `object.get(c, ["resources","limits","memory"], "")` handles a missing block at any level.
9. NetworkPolicy enforcement depends on the CNI: test with a pod, don't trust the docs (course
   says kindnet may not enforce; recent kindnet does).
10. Do the digest refresh on a copy, never in the course folder.

---

## 5. My results (fill in)

| What | Result |
|---|---|
| `compare-bases.ps1` (date, trivy version): full / slim / alpine / slim-hardened: size, HIGH, CRITICAL | ... |
| `id` of slim vs slim-hardened | ... |
| distroless Go image size vs `hello-go-api:1.0` (7.55 MB, scratch) | ... |
| `deploy-root` rejection message | ... |
| NetworkPolicy enforced on my kindnet? (Step 7 test) | ... |
| OPA: course tests | 6/6 PASS (ran 2026-12-11) |
| OPA: my Ex5 tests | 11/11 PASS (ran 2026-12-11) |

### What broke (fill in)

- ...
