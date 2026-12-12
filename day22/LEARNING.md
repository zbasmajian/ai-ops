# LEARNING: GitOps with Flux, progressive delivery with Flagger (Day 22)

A reference for Day 22: how a **pull-based GitOps** controller (Flux) keeps the cluster equal to
a Git repository, how a tool gets installed *from git* (`HelmRelease`), and how **Flagger** turns a
release into a measured canary that promotes or rolls back by itself. Companion to
`argocd-gitops/LEARNING.md` (same idea, other tool) and `day10/LEARNING.md` (Forgejo, where the
config repo lives). Written for future me. PowerShell 5.1 throughout.

---

## 0. What runs where

| Thing | Where | Notes |
|---|---|---|
| Config repo `hello-config` | `heyjobs-labs\hello-config` → Forgejo `labadmin/hello-config` (private) | the ONLY way to change what runs |
| Flux v2.10.0 controllers | ns `flux-system` | `install.yaml` from the GitHub release; 7 controllers, I only need source, kustomize, helm, notification |
| Flux CLI (optional) | `$HOME\tools\flux\flux.exe` | GitHub release zip; `$env:Path += ";$HOME\tools\flux"` |
| Flagger 1.45.0 + Prometheus v2.41.0 | ns `flagger-system` | installed BY Flux from `infrastructure/flagger.yaml` |
| flagger-loadtester 0.39.0 | ns `podinfo` | runs `hey`/`curl` for the webhooks, Service port 80 |
| podinfo | ns `podinfo`, <http://podinfo.localhost:8080> | `podinfo` (canary, usually 0 pods) + `podinfo-primary` (serves) |
| Flux's Git credentials | Secret `flux-system/forgejo-auth` (`username`, `password` = read-only token) | never in git |

---

## 1. Mental model

```
 me ──git push──▶ Forgejo (hello-config) ◀──poll 1m── source-controller ──artifact──▶ kustomize-controller ──apply──▶ cluster
                                                                                     helm-controller (HelmReleases)
                                     the Deployment's pod template changed
                                                     │
                                                     ▼
 Flagger: scale canary up → pre-rollout smoke test → every 15s: load test + check Prometheus (Traefik metrics)
          ok → weight +10 ... 50 → promote (copy spec to -primary)      3 fails → 100% primary, canary 0, Failed
```

- **Flux decides WHAT should run** (= git). **Flagger decides HOW FAST the new thing gets traffic**
  (= metrics).
- Flagger rolls back **traffic**, not **git**. After a failed canary, git and the live primary
  disagree until I `git revert`.
- `prune: true` = removing a file from git removes the object. Deleting a Flux Kustomization with
  prune on deletes what it applied.
- Two "Kustomization"s: `kustomization.yaml` (kustomize's file list) vs Flux's
  `kustomize.toolkit.fluxcd.io/Kustomization` (a cluster object that applies a folder).

Flux vs ArgoCD (from my ArgoCD lab):

| | Flux | ArgoCD |
|---|---|---|
| "watch this repo + apply that path" | `GitRepository` + `Kustomization` | one `Application` |
| UI | none (CLI / kubectl) | web UI |
| Helm | `HelmRelease` object, real `helm install` | renders with `helm template`, applies manifests |
| Force a re-check | `flux reconcile ... --with-source` or the `reconcile.fluxcd.io/requestedAt` annotation | hard refresh annotation |
| Self-management | `flux bootstrap` (not used here) | app-of-apps |

---

## 2. Rolling update math (Homework 1)

`maxSurge` = how many pods **above** `replicas` may exist; rounds **up** for %.
`maxUnavailable` = how many **below** `replicas` may be not-available; rounds **down** for %.

| replicas 4 | max pods at once | min available | may be unavailable |
|---|---|---|---|
| `maxSurge: 50%, maxUnavailable: 0` | 4 + 2 = **6** | 4 | **0** |
| `maxSurge: 0, maxUnavailable: 1` | **4** | 3 | **1** |
| default (`25%`, `25%`) | 4 + 1 = 5 | 3 | 1 |

Surge = needs spare capacity, no loss of serving pods. Unavailable = no extra capacity, temporary
loss of one pod's worth. On a full cluster, surge pods go `Pending` and the rollout stalls.

---

## 3. Key commands

```powershell
# Flux status
kubectl -n flux-system get gitrepository,kustomization ; kubectl get helmrelease -A
kubectl -n flux-system describe gitrepository hello-config            # the "why" is in Conditions/Events
kubectl -n flux-system get kustomization apps -o jsonpath='{.status.lastAppliedRevision}'; ""
kubectl -n flux-system annotate gitrepository hello-config "reconcile.fluxcd.io/requestedAt=$(Get-Date -Format o)" --overwrite
flux get all -A ; flux reconcile kustomization apps --with-source ; flux logs --level=error

# A release = a commit
(Get-Content -Raw $f) -replace 'podinfo:6\.7\.1', 'podinfo:6.8.0' | Set-Content -NoNewline $f
git commit -am "Release podinfo 6.8.0"; if ($?) { git push }

# Canary
kubectl -n podinfo get canary podinfo -w
kubectl -n podinfo describe canary podinfo                            # Events = the whole story
kubectl -n flagger-system logs deploy/flagger --tail=50
kubectl -n podinfo exec deploy/flagger-loadtester -- hey -z 1m -q 10 -c 2 -host podinfo.localhost http://traefik.traefik/status/500

# What users get, in a loop
while ($true) { (Invoke-RestMethod http://127.0.0.1:8080/version -Headers @{ Host = 'podinfo.localhost' }).version; Start-Sleep -Milliseconds 500 }
```

---

## 4. The Canary fields I need to remember

| Field | Meaning | Today |
|---|---|---|
| `analysis.interval` | time between checks/steps | 15s |
| `analysis.threshold` | failed checks before rollback | 3 |
| `analysis.stepWeight` / `maxWeight` | traffic step / ceiling before promotion | 10 / 50 → 10,20,30,40,50 |
| `metrics[].thresholdRange` | `min` for success rate (%), `max` for duration (ms, p99) | ≥ 99%, ≤ 500 ms |
| webhook `pre-rollout` | before any traffic (smoke test) | `curl .../version \| grep -q version` |
| webhook `rollout` | every interval (load) | `hey -z 5m ...` |
| webhook `event` | every Flagger event, as JSON POST | Homework 6 (Keep) |
| `progressDeadlineSeconds` | canary pods must be ready in time | 120 |

Time for a clean promotion ≈ (maxWeight / stepWeight) × interval + promotion ≈ 5 × 15 s + ~30 s.
Time to roll back ≈ threshold × interval ≈ 45 s.

No traffic = no metric values = **failed check**. That's why there's a load tester.

---

## 5. Gotchas (PowerShell + Flux + Flagger)

1. `"flux_$v_windows.zip"` → `flux_.zip`. PowerShell reads `$v_windows` as one name. Write
   `"flux_${v}_windows.zip"`. (Checked.)
2. Edit a file in place without changing its line endings: `(Get-Content -Raw f) -replace ... |
   Set-Content -NoNewline f`. No BOM, LF kept (checked in 5.1).
3. `kubectl ... -o jsonpath=...` prints no newline: append `; ""`.
4. Don't put the token in the git remote URL (the course does, then removes it). Git Credential
   Manager handles it.
5. `helm upgrade` without `--version` upgrades the chart to the latest. Always pin.
6. My Traefik (chart 43.1.0) **already** has the Prometheus annotations and the `metrics` entry
   point on 9100: the lesson's Traefik upgrade was not needed. Check before changing things.
7. With a Canary, **don't** ship your own Service named like the Deployment: Flagger creates and
   owns `<app>`, `<app>-primary`, `<app>-canary`. The IngressRoute points at the
   `TraefikService` `<app>`.
8. A private repo makes Flux's Secret matter (a public repo with a wrong Secret may still clone, so
   the "break it" exercise teaches nothing).
9. Memory: the runner first (`kubectl -n platform scale deploy/forgejo-runner --replicas=0`), then
   the three unused Flux controllers.
10. `kubectl patch -p '{"a":1}'` breaks in PowerShell 5.1 (inner quotes stripped): use
    `--patch-file`.

---

## 6. My results (fill in)

| What | Result |
|---|---|
| Flux installed, `flux check` | ... |
| `hello-config` pushed, first revision Flux stored | `main@sha1:...` |
| Time from `apply flux-sync.yaml` to `apps` Ready | ... min |
| Release 6.8.0: weights seen, in order | ... |
| Time from push to `Succeeded` | ... |
| Rollback with 500s: success rate Flagger reported, time to `Failed` | ... |
| After `git revert`: `lastAppliedRevision` = my commit? | ... |
| Peak memory of the kind node (`docker stats`) | ... |

### What broke (fill in)

- ...
- ...
