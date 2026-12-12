# LEARNING: Server and application patching (Day 23)

A reference for Day 23: the immutable patch loop (**find → fix the source → rebuild → gate →
roll out → verify**), SBOMs as the "who runs it?" database, update bots (Renovate/Dependabot),
and the rollout tools for a patch: rolling update + PDB, canary, blue/green, node drain.
Companion to `day08/LEARNING.md` (Trivy, syft, cosign) and `day22/LEARNING.md` (Flux, Flagger).
Written for future me. PowerShell 5.1 throughout.

---

## 0. Tools

| Tool | Where | Job today |
|---|---|---|
| `trivy` | winget (Day 8) | `fs` = scan requirement files; `image` = scan an image; `--ignore-unfixed --exit-code 1` = a gate |
| `syft` | winget (Day 8) | CycloneDX SBOM per image |
| `patch-gate.ps1` | `heyjobs-labs\day23\` | my PowerShell port of `ci/patch-gate.sh` (fs scan + image scan + SBOM, exit 0/1/2) |
| `sbom_query.py` | course `patching/sbom/` | "who has PKG older than X?" over a folder of SBOMs; exit 1 = found |
| `sbom-store.ps1` | `heyjobs-labs\day23\` | every image the cluster runs → `sha256_<digest>.cdx.json` + `index.csv` |
| Renovate | container `renovate/renovate` or `npx renovate` | update PRs on Forgejo (`RENOVATE_PLATFORM=gitea`) |
| OPA | container `openpolicyagent/opa:1.0.0` | `no-latest.rego` (more on Day 24) |

---

## 1. Mental model

```
 advisory ─▶ FIND (SBOM store + kubectl) ─▶ FIX SOURCE (pin / digest, PR) ─▶ REBUILD (new tag)
        ─▶ GATE (trivy --ignore-unfixed --exit-code 1, SBOM, sign) ─▶ ROLL OUT (canary | rolling+PDB | blue/green)
        ─▶ VERIFY (the DEPLOYED digest; scan that digest; sbom_query exit 0)
```

- **Never patch a running container.** The image is the unit of change.
- Three layers, three owners: my deps (bump pin) / base image (new digest) / node (drain + patch).
- Read a finding on three axes: severity, **fixability** (`Status: fixed`), **exposure**
  (reachable? internet-facing? exploited?). Gate on fixable; decide urgency on exposure.
- Scanners disagree (databases, matching, what they count). Pick one as the gate, use others as a
  second opinion.

---

## 2. Rollout choices for a patch

| | Rolling update | Canary | Blue/green |
|---|---|---|---|
| Extra capacity | `maxSurge` pods | canary pods | 2× |
| Tests with real traffic | no | yes (weights + metrics) | no |
| Rollback speed | a new rollout | automatic | instant (switch selector) |

**PDB**: limits *voluntary* evictions (drain). `minAvailable: 1` of 3 → `ALLOWED DISRUPTIONS 2`.
`minAvailable` = replicas → 0 allowed → a drain can **never** finish (Homework 5). It does not
protect against crashes, OOM kills or `kubectl delete pod`.

**Drain on my single-node kind cluster**: it would evict Traefik, Forgejo, CoreDNS with nowhere to
go. Use `--pod-selector app=patch-demo` and uncordon right after, or a throwaway 3-node cluster
(`kind-drain-lab.yaml`). After uncordon pods don't move back by themselves.

---

## 3. Key commands

```powershell
Compare-Object (Get-Content app\requirements.txt) (Get-Content app\requirements.fixed.txt)   # NOT diff
trivy fs --scanners vuln --severity HIGH,CRITICAL app
trivy image --severity HIGH,CRITICAL --ignore-unfixed patch-demo:1.0.0
C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 patch-demo:1.0.0 ; $LASTEXITCODE
python sbom\sbom_query.py samples --name log4j-core --below 2.17.0 ; $LASTEXITCODE
docker buildx imagetools inspect python:3.12-slim                     # current digest of a tag
kind load docker-image localhost:30500/patch-demo:1.0.1 --name ai-ops-training
kubectl -n patch-demo set image deploy/patch-demo app=localhost:30500/patch-demo:1.0.1
kubectl -n patch-demo get pod -l app=patch-demo -o jsonpath='{.items[*].status.containerStatuses[*].imageID}'; ""
kubectl drain NODE --pod-selector app=patch-demo --ignore-daemonsets --delete-emptydir-data --timeout=60s ; kubectl uncordon NODE
kubectl -n patch-demo patch svc patch-demo-bg --patch-file bg-switch-green.yaml
```

---

## 4. Gotchas

1. **`diff` is `Compare-Object`** in Windows PowerShell: `diff a.txt b.txt` compares the two names.
2. **Quotes inside arguments are stripped** (5.1): `kubectl patch -p '{"spec":...}'` and jsonpath
   `{"\t"}` both break. Checked: jsonpath gives `unrecognized character in action: U+005C '\'`.
   Fix: `--patch-file`, `{\"\t\"}`, or `custom-columns` / `ConvertFrom-Json`.
3. `cmd > file.json` writes UTF-16 in 5.1; other tools choke. `| Set-Content -Encoding ascii` or
   `[IO.File]::WriteAllText`.
4. `bash script.sh` = WSL. Port it (`patch-gate.ps1`) or run it inside a Linux container.
5. The course Dockerfile's base digest (`sha256:b18b...`, read 2026-11-05) still resolves, but on
   2026-12-11 `python:3.12-slim` pointed at `sha256:5b5f...`: pinned ≠ patched. Refreshing it is a
   job (Renovate `docker:pinDigests`, Day 24).
6. `trivy` exits 0 with findings unless `--exit-code 1`.
7. `sbom_query.py` compares versions numerically: fine for semver, wrong for `1:2.3` (Debian
   epochs), `2.0rc1`, Maven qualifiers.
8. `localhost:30500/...` images need Nexus (EULA!) or `kind load` under exactly that name.
9. Memory: Trivy + docker build together on a busy 8 GB machine got killed. One heavy thing at a time.
10. Break-glass `kubectl set image` on a Flux-managed app: Flux undoes it at the next sync unless
    git gets the same change within the hour.

---

## 5. My results (fill in)

| What | Result |
|---|---|
| `trivy fs` on `app` (date, counts by severity) | ... |
| `trivy image patch-demo:1.0.0` OS / Python findings | ... |
| `patch-gate.ps1` 1.0.0 → exit | ... (expected 1) |
| `patch-gate.ps1` 1.0.1 → exit | ... (expected 0) |
| `sbom_query.py samples --name log4j-core --below 2.17.0` | legacy-batch 2.12.4, orders-api 2.14.1, exit 1 (ran 2026-12-11) |
| Drain with PDB min 1: evicted / blocked | ... |
| Canary 1.0.0 → 1.0.1: weights, time | ... |
| Mean time to patch (Homework 7) | ... |

### What broke (fill in)

- ...
