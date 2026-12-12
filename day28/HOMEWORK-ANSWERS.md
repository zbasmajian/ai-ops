# Day 28 homework: answers, in detail

Assignments: `day-28-write-good-docs/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day28/`. Commands are
Windows PowerShell 5.1.

**Status on 2026-12-11:** run: the docs gate (my PowerShell port against the course's 7 cases,
7 of 7 ok), and the reading/classification work of Exercise 1. Not run (cluster and memory shared
with other work; agent and PR steps are yours): the site build, the image, the deployment, the PRs.
Those outputs are marked *expected (not run)*.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Classify | five labelled pages | answer below |
| 2 | Break a link | the report + the fix | steps below |
| 3 | A real runbook | `runbook-<service>.md` | ❌ yours: a starting point below |
| 4 | Three ADRs | three ADR files | ❌ yours: model ADRs below |
| 5 | Tame an agent | page + three mistakes | method + what to look for below |
| 6 | The gate in your repo | two PRs | ✅ `check-docs-touched.ps1` + test; workflow below |
| 7 | Deploy the docs | 3 JSON log lines | steps below |
| 8 | Freshness | drift list | steps below |

---

## Exercise 1: Classify

> Take five pages of this course (or your own repo) and label each; for any that mix types, say how
> you would split them.

### Answer

| Page | Type | Mixed? How I'd split it |
|---|---|---|
| `starlight-site/src/content/docs/how-to/roll-back-a-deploy.md` | **how-to** | clean: goal, 3 steps, troubleshooting |
| `starlight-site/src/content/docs/reference/service-reference.md` | **reference** | clean: two tables. (Its last line links to the how-to: fine, a link isn't a mix) |
| `starlight-site/src/content/docs/start/why-docs-as-code.md` | **explanation** | clean: the "why" + a diagram |
| `starlight-site/src/content/docs/start/overview.md` | labelled **tutorial** in its own table, but it's mostly **explanation** (what the site is, how it's organised) plus a **how-to** ("Add a page") | split: `start/overview.md` (explanation) and `how-to/add-a-page.md` (how-to with the `npm` commands). A real tutorial would be "build your first docs page", step by step |
| `heyjobs-labs/day27/TUTORIAL.md` (mine) | **tutorial** with large **reference** blocks (Part E troubleshooting table, Part F cheat sheet) and **explanation** (Part B) | keep the walkthrough as the tutorial; move Part F to `reference/temporal-cli.md`, Part E to `how-to/troubleshoot-temporal.md`, Part B to `explanation/durable-execution.md`, and link them |

Bonus finding: the course's `docs/src/content/docs/days/*.md` "file-by-file guide" pages are
**reference** (tables of files) with a small **how-to** ("How to run it"); that's an acceptable
mix for a generated page, but the "Expected output" belongs with the how-to.

---

## Exercise 2: Break a link on purpose

> Break an internal link, run `npm run build`, read the report, fix it.

### Solution

```powershell
cd C:\Workspace\aiops-training\day-28-write-good-docs\docs-as-code\starlight-site
npm ci
$f = 'src\content\docs\start\why-docs-as-code.md'
(Get-Content $f) -replace '\(/start/overview/\)', '(/start/overveiw/)' | Set-Content $f
npm run build; "exit: $LASTEXITCODE"
```

Expected report (not run; wording from `starlight-links-validator`):

```
✗ Found 1 invalid link in 1 file.
▶ /start/why-docs-as-code/
  └─ /start/overveiw/ - invalid link
exit: 1
```

Also try an **anchor** (`/how-to/roll-back-a-deploy/#stpes`): the validator checks headings too.
Fix: replace back (`-replace 'overveiw', 'overview'`) and build again: exit 0.

Restore the file exactly as it was afterwards (this is the course's folder, not yours): the
`-replace` + `Set-Content` round trip can change the encoding of non-ASCII characters in Windows
PowerShell 5.1, so keep a copy first: `Copy-Item $f "$f.orig"` before the edit and
`Move-Item -Force "$f.orig" $f` after.

### Things to notice

- The build fails, so CI fails, so the PR can't merge: a link checker that only reports is ignored.
- `errorOnLocalLinks: false` in `astro.config.mjs`: `http://localhost:...` URLs on pages are
  allowed (docs about local labs show them).

---

## Exercise 3: A real runbook

> Write the runbook for one of your own services from `app-docs-template/docs/runbook.md`, and have
> someone (or `/doc-review`) follow it literally.

### A starting point: Forgejo from Day 10 (fill in and test every command)

```markdown
# forgejo runbook

> For the person paged at 03:00. No secrets here: the admin password is in <your password manager entry "Forgejo labadmin">.

## Is it up?
- Health: `curl.exe -s -o NUL -w "%{http_code}" http://forgejo.localhost:8080/api/healthz` → 200
- `kubectl -n platform get pods,deploy,pvc`

## Symptoms and first actions
| Symptom | Likely cause | What to do | Escalate to |
|---|---|---|---|
| CI runs stuck in "Waiting" | runner scaled to 0 / not registered | `kubectl -n platform scale deploy/forgejo-runner --replicas=1`; `kubectl -n platform logs deploy/forgejo-runner -c runner --tail 20` | me |
| pod `ImagePullBackOff` | codeberg.org down | `docker pull codeberg.org/forgejo/forgejo:11-rootless` to test; delete the pod to retry | - |
| 502 from forgejo.localhost | pod not ready / Traefik | `kubectl -n platform describe pod -l app=forgejo`; `kubectl -n traefik get pods` | - |

## Routine tasks
- Restart: `kubectl -n platform rollout restart deploy/forgejo` (Recreate strategy: ~1 min downtime)
- New runner token: `kubectl -n platform exec deploy/forgejo -- forgejo forgejo-cli actions generate-runner-token`
- Backup: `kubectl -n platform exec deploy/forgejo -- forgejo dump ...` (check the flags for your version)

## Dependencies
| Dependency | What breaks | Contact |
|---|---|---|
| PVC forgejo-data (reclaim Delete!) | everything; deleting the namespace deletes the data | me |
```

Review: run `/doc-review docs/runbook.md` (or hand it to a colleague) and note **the first place
they got stuck**; that's the line to fix. Typical first stops: "which window?", a command that
needs a variable set earlier, an alert name that doesn't exist yet.

---

## Exercise 4: Three ADRs

> Three short ADRs for decisions already made: a database, a base image, a deployment tool.

### Model answers (from decisions this course already made; rewrite with your own context)

```markdown
# 0002. Use PostgreSQL as the default application database
- Status: accepted   - Date: 2026-12-11   - Deciders: platform team
## Context
Apps need relational data with transactions; Day 4 ran Postgres 16 as a StatefulSet; Day 25 consolidated duplicated databases into one shared instance. Managed Postgres exists on every cloud.
## Decision
We will use PostgreSQL (16+) for application data, one database and role per app in the shared instance, provisioned by the platform.
## Consequences
One engine to back up, monitor and patch; skills transfer between teams. A noisy neighbour can slow others (Day 25 exercise), so heavy apps get their own instance. Reversal: per-app dump/restore into a dedicated instance.
## Alternatives considered
| Option | Why not |
|---|---|
| MySQL | no advantage for us; the team knows Postgres |
| SQLite per app | no network access, no HA (fine for Forgejo in a lab only) |
| a NoSQL store by default | most of our data is relational |
```

```markdown
# 0003. Build Python images FROM python:3.12-slim pinned by digest
- Status: accepted   - Date: 2026-12-11
## Context
Day 8 scans: the full python image carried far more CVEs; Day 24: tags move, digests don't, and a bot refreshes digests.
## Decision
We will base Python services on python:3.12-slim, pinned by tag AND digest, refreshed by Renovate PRs, rebuilt weekly.
## Consequences
Smaller images and fewer CVEs; reproducible builds. Someone must merge the digest PRs; native wheels may need build tools in a separate build stage. Reversal: change one FROM line.
## Alternatives considered
| Option | Why not |
|---|---|
| python:3.12 (full) | ~5x bigger, many more CVEs |
| distroless python | no shell for debugging; fewer of the team know it |
| alpine | musl breaks many binary wheels |
```

```markdown
# 0004. Deploy to Kubernetes with Flux (GitOps)
- Status: accepted   - Date: 2026-12-11
## Context
Day 22: Flux + Flagger; manual kubectl apply drifted from git; we need audit and rollback.
## Decision
We will deploy every app by committing manifests to the config repo; Flux applies them; nobody runs kubectl apply against shared clusters.
## Consequences
git log = deployment history; rollback = git revert; drift is corrected automatically. Emergencies need the "suspend Flux" step in runbooks. Reversal: stop Flux, apply manifests by hand.
## Alternatives considered
| Option | Why not |
|---|---|
| Argo CD | equally good; we chose the one that pairs with Flagger as used on Day 22 |
| kubectl apply from CI | CI needs cluster-admin credentials; no drift correction |
| Helm from laptops | no audit trail |
```

---

## Exercise 5: Tame an agent

> Have an agent write a how-to page with `/doc-page`. Then find three things it got wrong or could
> not know.

### Method

1. In a repo of yours: copy `docs-as-code/ai/CLAUDE.md` to the root, `ai/claude/*` to `.claude/`,
   and `style-guide.md` to `docs-as-code/style-guide.md` (the commands read it from that path).
2. `/doc-page how-to "Run the hello app on the kind cluster"`.
3. Check **every** fact against the repo and by running it. Write down each mistake as: claim,
   what's true, how you found out.

### What to look for (typical, and what I'd expect on this machine)

| Kind | Example of what an agent writes | What's true here |
|---|---|---|
| a flag | `kubectl rollout status --wait` | there's no `--wait` on `rollout status`; it waits by default, `--timeout` limits it |
| a version | `node:18` / "Astro 4" from training data | the site pins Astro `^7.3.6`, Starlight `^0.42.9`; the image uses `node:22-alpine` |
| a path / shell | `cp`, `export X=...`, `./build.sh`, `~/heyjob-labs` | I use Windows PowerShell 5.1: `Copy-Item`, `$env:X = ...`, `C:\Workspace\...`; `.sh` needs a container |
| an address | `http://localhost:8080` for the app | Traefik routes by host: `http://<app>.localhost:8080` |
| "verified" | output blocks that look captured | nothing labelled "example output" although it ran nothing |

The lesson: the agent's rules (facts from the repo, label un-run output, "check the docs") reduce
these but don't remove them. `/doc-review` + a human following it literally is the gate.

---

## Exercise 6: The gate in your repo

> Copy `check-docs-touched.sh` into a repository you own and wire it as a required check on pull
> requests. Open one PR that fails and one that passes.

### Locally first (run on 2026-12-11)

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day28
.\test-check-docs-touched.ps1
#  ok   code only fails / ok code and docs passes / ok docs only passes / ok waiver trailer passes
#  ok   prose mention is not a waiver / ok non-code change passes / ok unknown ref is a usage error
#  passed=7 failed=0
```

### In `hello-labs` on Forgejo (not run: steps for you)

1. Copy the Bash gate into the repo and add a workflow **without a `paths:` filter**:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
New-Item -ItemType Directory -Force tools, .forgejo\workflows | Out-Null
Copy-Item C:\Workspace\aiops-training\tools\check-docs-touched.sh tools\
@'
name: docs-gate
on: [pull_request]
jobs:
  gate:
    runs-on: docker
    steps:
      - uses: actions/checkout@v4
        with: {fetch-depth: 0}
      - name: Docs gate
        run: bash tools/check-docs-touched.sh "origin/${{ github.base_ref }}"
'@ | Set-Content .forgejo\workflows\docs-gate.yaml
git checkout -b add-docs-gate
git add tools .forgejo\workflows\docs-gate.yaml
git commit -m "CI: docs gate on pull requests" -m "Docs: n/a adds the gate itself"
git push forgejo add-docs-gate
```

   The YAML is a single-quoted here-string, so PowerShell leaves `${{ ... }}` alone. `bash ...`
   here runs **in the Linux job container**, not on your laptop. The executable bit: Windows git
   doesn't set it, so call it with `bash` (or `git update-index --chmod=+x tools/check-docs-touched.sh`).
2. Merge that PR. Then **branch protection**: repo → Settings → Branches → add a rule for `main`,
   enable "Require status checks", choose `docs-gate / gate`.
3. **Failing PR:** a branch changing only `greeter.py` → the check is red with
   `docs gate FAILED: code changed but no documentation did.` and the list of files.
4. **Passing PR:** the same change + a README line (or a second `-m "Docs: n/a <reason>"`) → green.

Record both PR numbers and the gate's log line.

---

## Exercise 7: Deploy the docs

> Build the example docs image, run it at `docs.localhost:8080`, add the Gatus check, and read three
> JSON log lines.

### Solution (tutorial Steps 9–10; not run)

```powershell
cd C:\Workspace\aiops-training
docker build -f day-28-write-good-docs\docs-as-code\deploy\Dockerfile -t docs-site:1.0 .
kind load docker-image docs-site:1.0 --name ai-ops-training
kubectl apply -f day-28-write-good-docs\docs-as-code\deploy\k8s\docs.yaml
kubectl -n docs set image deploy/docs nginx=docs-site:1.0
kubectl -n docs rollout status deploy/docs
curl.exe -s http://docs.localhost:8080/healthz                     # ok
1..3 | ForEach-Object { curl.exe -s -o NUL "http://docs.localhost:8080/start/overview/" }
kubectl -n docs logs -l app=docs --tail 3 | Where-Object { $_ -like '{*' } | ConvertFrom-Json |
  Format-Table time, method, uri, status, bytes, request_time, request_id
```

Gatus: add `deploy/gatus-endpoint.yaml` (name `docs`, group `platform`, `[STATUS] == 200`,
`[RESPONSE_TIME] < 300`) under `endpoints:` and restart Gatus (Day 21). Record the three lines and
the green check.

### Things to notice

- `/healthz` requests from the probes and Gatus are **not** logged (`access_log off`), so you only
  see real page views.
- `request_id` lets you follow one request across Traefik and nginx logs.
- Why `kind load` instead of the file's `localhost:30500/...`: my Nexus is at 0 replicas with the
  EULA not accepted (Day 10). With Nexus working: `docker tag` + `docker push localhost:30500/docs-site:1.0` and no `set image`.

---

## Exercise 8: Freshness

> Run `doc-sync` against your repository by hand (not in CI).

### Solution

With Claude Code, in the repo, after copying `.claude/commands/doc-sync.md`: `/doc-sync`. Or
non-interactively and read-only, like the CI job (flags as in `ci/docs-freshness.yaml`, check
`claude --help` for your version):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\hello-labs
claude -p "Follow .claude/commands/doc-sync.md for the whole repository. Do not edit files. Output a Markdown report only." `
  --permission-mode dontAsk --allowedTools Read Grep Glob "Bash(git log:*)" "Bash(git diff:*)" |
  Out-File -Encoding utf8 $env:TEMP\doc-sync-report.md
```

The manual version of step 1 (what changed in the last 30 days, grouped by top folder):

```powershell
git log --since="30 days ago" --name-only --format= | Where-Object { $_ } |
  Group-Object { ($_ -split '/')[0] } | Sort-Object Count -Descending | Select-Object Count, Name
```

(`--format=` with nothing after `=` prints no commit header, only file names; `Where-Object { $_ }`
drops the blank lines.) Then for each folder, open its README/docs and check each claim against
the code.

### What to record

Each finding as: file, the claim, the evidence (file:line), the proposed edit, and whether you
applied it. Likely finds in `hello-labs`: the README doesn't mention the `.forgejo/workflows`
added on Day 10 or the docs gate from Exercise 6; run instructions still in Bash.
