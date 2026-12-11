# Day 23 homework: answers, in detail

Assignments: `day-23-server-and-application-patching/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs\day23\`. Commands are for
Windows PowerShell 5.1, from the patching folder
(`C:\Workspace\aiops-training\day-23-server-and-application-patching\patching`) unless stated.

**Status on 2026-12-11:** the machine was shared and ran out of memory, so the image builds, the
scans and the Renovate validation I started were killed before finishing; nothing was applied to
the cluster. Run on copies: `sbom_query.py` + its tests, the app tests, client-side dry runs of the
manifests. Everything marked *expected* is not captured output.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Different scanners | a list of differences | commands below; fill in your table |
| 2 | An SBOM store | a script | [`sbom-store.ps1`](sbom-store.ps1) |
| 3 | Renovate rules | an edited `renovate.json` | [`ex3-renovate/renovate.json`](ex3-renovate/renovate.json) + `requirements-dev.txt` |
| 4 | Break it with `:latest` | notes | commands + model answer below |
| 5 | A drain that cannot finish | notes | [`ex5-pdb-min3.yaml`](ex5-pdb-min3.yaml) |
| 6 | Write the rollback | `git revert` + result | below |
| 7 | Mean time to patch | timestamps + total | a template below |

---

## Exercise 1: Different scanners, different answers

> Scan `patch-demo:1.0.0` with Trivy and with a second scanner (Grype, Docker Scout, or your IDE's),
> and list the differences.

### Solution

Build the image first (tutorial Step 3), then save both reports as JSON so you can compare
by CVE ID, not by eye. Grype isn't installed (`Get-Command grype` printed nothing); run it as a
container with the Docker socket, so it reads the local image:

```powershell
New-Item -ItemType Directory -Force C:\Workspace\aiops-training\heyjobs-labs\day23\ex1 | Out-Null
$o = 'C:\Workspace\aiops-training\heyjobs-labs\day23\ex1'

trivy image -q -f json -o "$o\trivy.json" patch-demo:1.0.0
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock anchore/grype:latest patch-demo:1.0.0 -o json |
  Set-Content -Encoding ascii "$o\grype.json"

# the IDs each one found, by severity
$t = (Get-Content -Raw "$o\trivy.json" | ConvertFrom-Json).Results | ForEach-Object { $_.Vulnerabilities } |
  Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ id = $_.VulnerabilityID; pkg = $_.PkgName; sev = $_.Severity; tool = 'trivy' } }
$g = (Get-Content -Raw "$o\grype.json" | ConvertFrom-Json).matches |
  ForEach-Object { [pscustomobject]@{ id = $_.vulnerability.id; pkg = $_.artifact.name; sev = $_.vulnerability.severity.ToUpper(); tool = 'grype' } }

"trivy: {0} findings, grype: {1}" -f @($t).Count, @($g).Count
$t | Group-Object sev | Select-Object Name, Count
$g | Group-Object sev | Select-Object Name, Count
Compare-Object ($t.id | Sort-Object -Unique) ($g.id | Sort-Object -Unique) |
  Select-Object @{n='id';e={$_.InputObject}}, @{n='only in';e={ if ($_.SideIndicator -eq '<=') {'trivy'} else {'grype'} }}
```

| Piece | Meaning |
|---|---|
| `-v /var/run/docker.sock:/var/run/docker.sock` | give the container Docker Desktop's socket, so Grype can read local images (works from PowerShell too) |
| `\| Set-Content -Encoding ascii FILE` | not `> FILE`: in 5.1 that writes UTF-16 |
| `Group-Object sev` | count per severity |
| `Compare-Object (ids A) (ids B)` | IDs only in one tool |
| `@{n='..';e={..}}` | a calculated column for `Select-Object` |

Docker Scout alternative (needs a Docker login): `docker scout cves patch-demo:1.0.0`.

### Model answer: the differences you should expect, and why

| Difference | Why |
|---|---|
| Different totals | different databases (Trivy: its own DB built from NVD + distro trackers + GitHub advisories; Grype: Anchore's feed) and different refresh times |
| Same flaw, different ID | one reports the `GHSA-...` ID, the other the `CVE-...` |
| Different severity for the same CVE | one uses the **distro's** rating (Debian often rates lower), the other NVD's CVSS |
| Findings only one tool has for OS packages | Debian's "unimportant"/`will_not_fix` entries: shown by one, hidden by the other |
| Different "fixed in" | different data sources; some include backported Debian fixes, some don't |

The lesson: **a gate needs one scanner, pinned** (version + DB date recorded), so results are
reproducible; a second scanner is a cross-check for what matters (criticals, reachable code), not a
second gate.

Your table (date, tool versions, counts per severity, IDs only in one): ...

---

## Exercise 2: An SBOM store

> Write a script that, for every image your cluster runs, finds or generates its SBOM into one folder
> named by digest.

### Solution

[`sbom-store.ps1`](sbom-store.ps1). What it does:

1. `kubectl get pods -A -o json | ConvertFrom-Json`: every container status, its `.image` (the tag
   asked for) and `.imageID` (what the node runs, with the **digest**). No jq.
2. Groups by digest: many pods, one image → one SBOM.
3. File name `sha256_<64 hex>.cdx.json` (`:` isn't allowed in Windows file names). Exists → `found`,
   nothing to do: an SBOM of a digest never changes.
4. Generates missing ones with syft: first `registry:<repo>@sha256:<digest>` (the exact bytes from
   the registry), else from the local Docker daemon **only if** its image has that same digest (for
   images loaded with `kind load`). Otherwise `missing`.
5. Writes `index.csv` (digest, image, namespaces, status) and exits 1 if anything is missing.

```powershell
C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1 -Store $HOME\sbom-store -Max 3     # try 3 first
C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1 -Store $HOME\sbom-store            # all
C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1 -Store $HOME\sbom-store            # again: all "found"
python sbom\sbom_query.py $HOME\sbom-store --name openssl --below 3.5.0
Import-Csv $HOME\sbom-store\index.csv | Format-Table
```

Expected (not run; my test run was killed for lack of memory): one line per digest, e.g.
`generated (registry)  sha256:...  codeberg.org/forgejo/forgejo:11-rootless`; `generated (local
docker)` for `hello-*` images; on the second run everything says `found`.

### Things to notice

- **By digest, not tag**: `python:3.12-slim` today and next month are different bytes. The tag is a
  name, the digest is the content.
- `sbom_query.py` reports the app name from `metadata.component.name`. syft fills that with the image
  name, and `index.csv` adds the namespaces: together, "which namespace runs the vulnerable digest".
- In a company, the SBOM is made **at build time** in CI (tutorial Step 4) and stored next to the
  image (cosign attestation, Day 8) or in Dependency-Track. This script is the safety net for what
  nobody attested.

---

## Exercise 3: Renovate rules

> Edit `renovate.json` so that patch updates of a dev-only tool automerge after CI passes, but runtime
> dependencies never do. Check the option names in the Renovate docs.

### Solution

The app has only `requirements.txt` (runtime), and Renovate's pip manager doesn't label pip deps as
"dev". So: put dev tools in their own file, [`ex3-renovate/requirements-dev.txt`](ex3-renovate/requirements-dev.txt)
(`pytest==8.3.3`, never copied into the image), and match by **file**. My
[`ex3-renovate/renovate.json`](ex3-renovate/renovate.json) keeps the course's rules and adds two:

```json
{
  "description": "dev-only tools: patch updates merge themselves, but only when CI is green",
  "matchFileNames": ["app/requirements-dev.txt"],
  "matchUpdateTypes": ["patch"],
  "groupName": "dev tool patches",
  "automerge": true,
  "automergeType": "pr",
  "ignoreTests": false
},
{
  "description": "what ships to production NEVER automerges, whatever an earlier rule said. Last rule wins.",
  "matchFileNames": ["app/requirements.txt", "app/Dockerfile", "k8s/**"],
  "automerge": false
}
```

| Option | Meaning (names as in the Renovate docs' configuration options) |
|---|---|
| `matchFileNames` | apply the rule to dependencies found in these files (globs) |
| `matchUpdateTypes: ["patch"]` | only x.y.**z** bumps (not minor/major/digest) |
| `automerge: true` | Renovate merges the PR itself... |
| `automergeType: "pr"` | ...as a pull request (alternatives: `branch`, `pr-comment`) |
| `ignoreTests: false` | ...**only if the status checks passed** (the default; written out so nobody flips it). With **no** CI checks at all, Renovate won't automerge: that's the safety |
| `packageRules` order | later rules override earlier ones for the same option, so "never" goes last |

Validate it (not run by me: the npm package is big and my run was killed for memory):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day23\ex3-renovate
npx --yes --package renovate -- renovate-config-validator --strict renovate.json
#  INFO: Validating renovate.json
#  INFO: Config validated successfully          (expected)
```

What I did check: the file parses as JSON with 5 package rules
(`(Get-Content -Raw renovate.json | ConvertFrom-Json).packageRules.Count` → 5).

### Things to notice

- Forgejo needs CI to report a **commit status** for "after CI passes" to mean anything: the Day 10
  runner does that for workflows in `.forgejo/workflows/`.
- Security PRs (`vulnerabilityAlerts`) for runtime deps still come "at any time", but a human merges.
- `platformAutomerge` (default on) lets the platform merge when checks pass, if the platform
  supports it; otherwise Renovate merges on its next run.

---

## Exercise 4: Break it with `:latest`

> Change the deployment to `image: ...patch-demo:latest`, push an image tagged `latest` with the old
> pins, deploy, then push a fixed image to the **same** tag and watch what the cluster does (and what
> a node that already cached the old one does if `imagePullPolicy: IfNotPresent`).

### Solution

Needs a registry (Nexus, EULA accepted): `kind load` can't show this, there's no pull. In a scratch
namespace:

```powershell
docker tag patch-demo:1.0.0 localhost:30500/patch-demo:latest
docker push localhost:30500/patch-demo:latest
kubectl create namespace latest-lab
kubectl -n latest-lab create deployment pd --image=localhost:30500/patch-demo:latest --replicas=2
kubectl -n latest-lab rollout status deploy/pd
kubectl -n latest-lab get pods -o custom-columns=NAME:.metadata.name,DIGEST:.status.containerStatuses[0].imageID

# "fix" it under the SAME tag
docker tag patch-demo:1.0.1 localhost:30500/patch-demo:latest
docker push localhost:30500/patch-demo:latest
kubectl -n latest-lab get deploy pd -o jsonpath='{.metadata.generation}'; ""       # unchanged
kubectl -n latest-lab get pods -o custom-columns=NAME:.metadata.name,DIGEST:.status.containerStatuses[0].imageID

# now with IfNotPresent, and a pod restart
@'
spec:
  template:
    spec:
      containers:
        - name: patch-demo
          imagePullPolicy: IfNotPresent
'@ | Set-Content -Encoding ascii $env:TEMP\ifnp.yaml
kubectl -n latest-lab patch deploy pd --patch-file $env:TEMP\ifnp.yaml      # (a rollout: new template)
kubectl -n latest-lab get pods -o custom-columns=NAME:.metadata.name,DIGEST:.status.containerStatuses[0].imageID
```

(`kubectl create deployment pd` names the container after the image's last path part,
`patch-demo`: check with `kubectl -n latest-lab get deploy pd -o yaml`.)

### Model answer (expected; not run)

- After pushing the fixed image to `:latest`, **nothing happens**. The Deployment's spec didn't
  change (`image: ...:latest` is the same string), so there's no rollout; the running pods keep the
  old digest. Git/Flux don't see a change either.
- For `:latest`, Kubernetes defaults `imagePullPolicy` to **Always**: a pod created later (scale up,
  crash, eviction) pulls the **new** digest. So you now have **two versions running under one name**,
  and which one a pod gets depends on when it started.
- With **`IfNotPresent`**, a node that already has *a* `:latest` uses its cached copy: new pods on
  that node keep running the **old, vulnerable** bytes indefinitely, while pods on a fresh node get
  the new one. The patch "deployed" and didn't.
- Rollback is impossible to express: "go back to latest" means nothing.
- The fix: immutable tags (`1.0.1`) or digests, and the policy from `policies/no-latest.rego` in CI
  or admission (Day 24 extends it). Verify by **digest** (`imageID`), never by tag.

Clean up: `kubectl delete ns latest-lab`.

---

## Exercise 5: A drain that cannot finish

> Set the PodDisruptionBudget to `minAvailable: 3` with 3 replicas, then drain a node.

### Solution

[`ex5-pdb-min3.yaml`](ex5-pdb-min3.yaml) replaces the PDB (same name). On the course cluster, keep
the drain limited to patch-demo's pods (tutorial Step 9: one node!):

```powershell
kubectl apply -f k8s\patch-demo.yaml
kubectl apply -f C:\Workspace\aiops-training\heyjobs-labs\day23\ex5-pdb-min3.yaml
kubectl -n patch-demo get pdb
#  NAME         MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS
#  patch-demo   3               N/A               0                        (expected)
$node = kubectl get nodes -o jsonpath='{.items[0].metadata.name}'
kubectl drain $node --pod-selector app=patch-demo --ignore-daemonsets --delete-emptydir-data --timeout=60s
kubectl uncordon $node
```

Expected (not run):

```
node/ai-ops-training-control-plane cordoned
evicting pod patch-demo/patch-demo-...
error when evicting pods/"patch-demo-..." -n "patch-demo" (will retry after 5s): Cannot evict pod as it would violate the pod's disruption budget.
... (repeats for all three) ...
error: unable to drain node "ai-ops-training-control-plane" due to error: ... global timeout reached: 1m0s
```

Exit code non-zero, the node stays **cordoned** (so uncordon!), all 3 pods still running.

### Model answer

- `ALLOWED DISRUPTIONS 0`: the eviction API refuses every eviction, forever. Without `--timeout`
  the drain retries forever. A node-patching automation (or a cloud node-pool upgrade) gets stuck
  here; managed Kubernetes upgrades typically wait for a while and then either fail or force it.
- A PDB should allow at least one disruption: `minAvailable: N-1` or `maxUnavailable: 1`, plus
  enough replicas and spare capacity for the evicted pod to start elsewhere.
- Find blockers before a maintenance window: `kubectl get pdb -A` and look for `ALLOWED DISRUPTIONS 0`.
- Don't "fix" it with `kubectl drain --disable-eviction` (deletes pods ignoring PDBs): that's the
  outage the PDB existed to prevent. Change the PDB (in git) with the app owner.

---

## Exercise 6: Write the rollback

> Produce a rollback for patch 1.0.1: a `git revert`, and the observed result.

### Solution

After tutorial Step 10 (1.0.1 promoted via the canary, from the commit "Patch: patch-demo 1.0.1"):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-config
git log --oneline -3 -- apps\patch-demo
$c = git log -1 --format=%H --grep "patch-demo 1.0.1"        # the patch commit's full hash
git revert --no-edit $c
git show --stat HEAD                                          # one file, one line: 1.0.1 → 1.0.0
git push
kubectl -n podinfo get canary patch-demo -w
```

| Piece | Meaning |
|---|---|
| `git log -- apps\patch-demo` | only commits that touched that folder |
| `--grep "..."` | find a commit by its message |
| `git revert --no-edit HASH` | a new commit that undoes exactly that commit, even if others came after it |

Expected (not run): Flux applies the revert within a minute; Flagger sees a new revision (image
`1.0.0`) and runs it **through the canary** like any release (10…50%, `Succeeded`): a rollback is
just another release, with the same safety. `curl.exe -s http://patch-demo.localhost:8080/` shows
`urllib3 1.26.18` again.

### Things to notice

- Rolling back a **security** patch re-opens the vulnerability. Write down why and for how long
  (a rollback for a broken patch is normal; a "permanent" one needs a mitigation from the runbook).
- Flagger's automatic rollback (Day 22) covers "the patch is bad in the first minutes". `git revert`
  covers "it was promoted and we found a problem later".

Observed (fill in): weights, time to `Succeeded`, the libs `/` reported: ...

---

## Exercise 7: Mean time to patch

> Record timestamps for detect, fix commit, merged, canary done, verified in your dry run, and compute
> the total.

### Solution

Take the times from the tools, not from memory:

| Moment | Where the timestamp comes from (PowerShell) |
|---|---|
| detect | when `patch-gate.ps1 patch-demo:1.0.0` failed: `Get-Date` right after, or the SBOM file's `(Get-Item out\patch-demo_1.0.0.cdx.json).LastWriteTime` |
| fix commit | `git log -1 --format=%cI <hash>` (committer date, ISO 8601) |
| merged | the merge commit's `%cI` (or the push time if you pushed to main directly) |
| canary done | `kubectl -n podinfo get canary patch-demo -o jsonpath='{.status.lastTransitionTime}'` when status is `Succeeded` |
| verified | when the deployed `imageID` was the 1.0.1 digest and `sbom_query.py` exited 0: `Get-Date` |

```powershell
$t = [ordered]@{
  detect   = [datetime]'2026-12-12T10:00:00'      # replace with yours
  commit   = [datetime]'2026-12-12T10:12:00'
  merged   = [datetime]'2026-12-12T10:20:00'
  canary   = [datetime]'2026-12-12T10:24:30'
  verified = [datetime]'2026-12-12T10:27:00'
}
$names = @($t.Keys)
for ($i = 1; $i -lt $names.Count; $i++) {
  "{0,-9} -> {1,-9} {2,6:N1} min" -f $names[$i-1], $names[$i], ($t[$names[$i]] - $t[$names[$i-1]]).TotalMinutes
}
"TOTAL (detect -> verified): {0:N1} min" -f ($t.verified - $t.detect).TotalMinutes
```

(The times above are placeholders to show the arithmetic, not a measurement.)

| Piece | Meaning |
|---|---|
| `[ordered]@{...}` | a hashtable that keeps the order you wrote |
| `[datetime]'...'` | turn text into a date |
| `(a - b).TotalMinutes` | the difference as minutes |
| `{2,6:N1}` | slot 2, 6 wide, a number with 1 decimal |

### Model notes

- In a dry run the canary and the build dominate (minutes). In a real incident, **detect** and
  **decide** dominate (hours or days): who owns it, is it reachable, is there a fixed version. The
  SBOM store and a named owner per app are what shrink those.
- Report it per stage, not only the total: that shows where to invest.

Your numbers: ...
