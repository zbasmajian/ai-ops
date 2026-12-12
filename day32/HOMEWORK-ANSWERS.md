# Day 32 homework: answers, in detail

Assignment: `day-32-incident-to-reviewed-pr/homework.md`. The walkthrough it builds on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day32/`.

> Build the pipeline for **one real class of incident in your own system** (not the sample app),
> replacing at least four of the nine stand-ins in the table. Submit the repo, a recorded run
> (`run.jsonl` and `metrics.json`) and a two-page write-up.

This is a build exercise on **your** system with **your** credentials, so I can't produce the
recorded run. Below: a worked design that fits the platform you already have (Day 10: Forgejo +
runner, the `hello-labs` practice repo), code sketches for each replaced stage, the commands to
record and check the run, and a write-up outline. The code sketches are **not run** (they need a
Forgejo token and, for the model stages, an API key); the Forgejo endpoints they use are the ones
Day 10 and the pipeline already use, plus three standard ones marked below.

| Deliverable | In this folder |
|---|---|
| the repo (your fork of the pipeline) | ❌ suggested: a new Forgejo repo `i2pr-pipeline` with a copy of `incident-to-pr\` + `lib\` |
| `run.jsonl` + `metrics.json` | ❌ produced by your run (`--out` folder) |
| two-page write-up | ❌ outline below; suggested file `writeup.md` |

---

## 1. Pick the incident class

Criteria: it happens repeatedly, the evidence is machine-readable, a fix is usually small and
testable, and a wrong fix is cheap to reject.

**My pick for the lab platform: "a test on `main` starts failing after a merge"** in `hello-labs`
(Forgejo Actions runs the tests on every push since Day 10/11). It fits all four criteria, and
everything it needs is reachable through the Forgejo API you already used.

At work, good equivalents: "a dependency bump broke the build", "a lint/type-check rule fails on
main", "a config value out of range after a deploy". Bad first choices: anything involving data
loss, security incidents, or capacity (the fix isn't a code diff).

## 2. Which stand-ins to replace (≥ 4)

| # | Stand-in | Replaced by (my design) | Replaced? |
|---|---|---|---|
| 1 | `fixtures/alert.json` | the newest **failed** Actions run on `main` (Forgejo API) | ✅ |
| 2 | `fixtures/context.json` | that run's job log tail + the last 5 commits on `main` (API) | ✅ |
| 3 | `triage()` rules | rules on real signals: failed after a merge, failing test named in the log, previous run green; same contract (label, probability, reasons) | ✅ (rules, but on real data; Jev optional) |
| 4 | `MOCK_FIX` | a real model via the gateway (`FIX_MODEL`), prompt = failing test + the file it imports | ✅ (needs a key) |
| 5 | temp copy | `git clone` of the real repo into a temp folder; **push** branch `ai/fix-<run-id>` | ✅ |
| 6 | `measure.py` on the copy | same `measure.py`, on the real clone (and the branch push triggers CI too) | ✅ |
| 7 | `pr.json` | real PR via `forgejo_create_pr()` (already in the pipeline) | ✅ |
| 8 | rule-based reviewer | `REVIEW_MODEL` from **another vendor** | ✅ (needs a key) |
| 9 | `--approve-as` | the PR's review state / merged flag, read back from the API | ✅ |

Without an API key you can still replace **1, 2, 3, 5, 6, 7, 9** (seven) and keep the mock fix
and reviewer; that's above the minimum of four. The fix stage then can't fix *your* bug, so use a
mock fix that applies a known patch for the demo, and say so in the write-up.

Also fix the two weaknesses Day 32 showed: **don't open the PR when `first_pass_ci == 0`** (log a
`stopped` instead, or open it as a draft with a "tests failing" title), and **validate the reviewer
choice at start-up**, not after the PR exists.

## 3. Code sketches (not run)

Setup in your fork: `ALLOWED_PATHS` becomes the app files (e.g. `{"greeter.py", "api.py"}`, never
`tests/` or `.forgejo/`). A small helper for the API (stdlib, same style as `pipeline.py`):

```python
FJ = os.environ["FORGEJO_URL"].rstrip("/")            # http://127.0.0.1:3000 via port-forward (TUTORIAL Step 8)
REPO = os.environ["FORGEJO_REPO"]                     # labadmin/hello-apps
TOKEN = os.environ["FORGEJO_TOKEN"]

def fj(path, method="GET", body=None, raw=False):
    req = urllib.request.Request(f"{FJ}/api/v1/repos/{REPO}{path}", method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "token " + TOKEN, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        data = r.read()
    return data.decode(errors="replace") if raw else json.loads(data)
```

**1 + 2. Alert and context** (`/actions/tasks` is what Day 10 used; `/commits` is standard):

```python
def fetch_alert():
    runs = fj("/actions/tasks")["workflow_runs"]
    failed = [r for r in runs if r["head_branch"] == "main" and r["status"] == "failure"]
    if not failed:
        return None
    r = failed[0]                                         # newest first
    return {"id": f"run-{r['run_number']}", "name": "main-tests-failing", "sha": r["head_sha"],
            "description": f"Actions run {r['run_number']} failed on main at {r['head_sha'][:7]}"}

def fetch_context(alert):
    commits = fj("/commits?sha=main&limit=5")
    previous_green = ...                                  # the run before it on main: status == "success"?
    return {"recent_commits": [c["commit"]["message"].splitlines()[0] for c in commits],
            "previous_run_green": previous_green,
            "log_tail": "...last 60 lines of the job log, from the UI's log URL..."}
```

**3. Triage on real signals** (same output contract as before):

```python
def triage(alert, ctx):
    p, reasons = 0.3, []
    if ctx["previous_run_green"]:          p += 0.35; reasons.append("main was green on the previous run")
    if "FAILED tests/" in ctx["log_tail"]: p += 0.25; reasons.append("a named test failed (not infra)")
    if any(w in ctx["log_tail"].lower() for w in ("timeout", "connection refused", "no space left")):
        p -= 0.4; reasons.append("looks like infrastructure: route to a human")
    return {"label": "code_defect" if p >= 0.5 else "not_code", "probability": round(min(max(p, 0), 0.99), 2), "reasons": reasons}
```

**5. Clone and push** (in Python the token goes in an argument list, so no PowerShell quoting issue;
it's sent as a header, never written into the remote URL or `.git/config`):

```python
auth = ["-c", f"http.extraHeader=Authorization: token {TOKEN}"]
subprocess.run(["git", *auth, "clone", f"{FJ}/{REPO}.git", app], check=True)
# ... fix_agent(app, ...) ... changed_files ... measure ...
subprocess.run(["git", "-C", app, "checkout", "-b", branch], check=True)
subprocess.run(["git", "-C", app, "commit", "-am", f"Fix: {alert['name']}", "-m", f"Alert {alert['id']}"], check=True)
subprocess.run(["git", *auth, "-C", app, "push", "origin", branch], check=True)
```

`changed_files()` must then ignore `.git\` (add it to the skip list), or every run "changes" files
outside the allow-list.

**9. The human gate, read back** (`/pulls/{n}` and `/pulls/{n}/reviews` are standard Forgejo API):

```python
def human_decision(pr_number):
    pr = fj(f"/pulls/{pr_number}")
    if pr.get("merged"):
        return "approve"
    states = [r["state"] for r in fj(f"/pulls/{pr_number}/reviews")]
    if "REQUEST_CHANGES" in states or pr["state"] == "closed":
        return "request_changes"
    return None                                            # still waiting: run a second command later
```

Run it twice: `python pipeline.py --out runs\<date>` opens the PR and stops at
`awaiting-human`; after you've reviewed/merged in the UI, a small `--record-human <pr>` mode appends
a `human-gate` event and rewrites `metrics.json` with `reviewer_human_agree`.

## 4. Recording and checking the run

```powershell
cd <your fork>
.\.venv\Scripts\Activate.ps1
kubectl -n platform port-forward svc/forgejo 3000:3000          # window 2
$env:FORGEJO_URL = 'http://127.0.0.1:3000'; $env:FORGEJO_REPO = 'labadmin/hello-apps'
$env:FORGEJO_TOKEN = [Net.NetworkCredential]::new('', (Read-Host "Forgejo token" -AsSecureString)).Password
# only if you use real models:
$env:OPENROUTER_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "OpenRouter API key" -AsSecureString)).Password
$env:FIX_MODEL = '<vendor-a/model>'; $env:REVIEW_MODEL = '<vendor-b/model>'

# make the incident happen: break a function on main (a commit through a normal PR), let CI fail
python pipeline.py --out runs\2026-12-xx --real-models
Get-Content runs\2026-12-xx\run.jsonl | ForEach-Object { $_ | ConvertFrom-Json } | Format-Table t, stage
Get-Content runs\2026-12-xx\metrics.json

Remove-Item Env:\FORGEJO_TOKEN, Env:\OPENROUTER_API_KEY, Env:\FIX_MODEL, Env:\REVIEW_MODEL
```

Before submitting, check the recorded files contain **no secrets**:
`Select-String -Path runs\*\*.json* -Pattern 'token|sk-|Bearer'` should print nothing.
Record at least one run where a guard rail fires (e.g. an infra-looking failure → triage stops it).

## 5. The two-page write-up (outline)

1. **Incident class** (3–4 lines): what, how often, cost today (minutes from red main to fix).
2. **Diagram** (Mermaid): the nine stages, which are real and which are still stand-ins.
3. **Stand-ins replaced**: the table from section 2 with ✅/❌ and one line each on how.
4. **The recorded run**: the stage table from `run.jsonl`, `metrics.json`, the PR link.
5. **Guard rails**: which ones fired in which run; budget used vs limit.
6. **What broke / what I changed**: e.g. gating the PR on `first_pass_ci`, reviewer validation
   at start-up, `.git` in `changed_files`, Windows: `diff.exe`, CRLF, `*.localhost`.
7. **Honesty**: what was measured (one or two runs, not a rate), what was mocked, what a model
   decided vs rules, what I'd need before letting it run unattended (sandbox Job from Day 30,
   decision thresholds from Day 31 on ≥ 100 labelled incidents, reviewer–human agreement over
   time).
8. **Production mapping**: Temporal workflow with one activity per stage, rows into ClickHouse
   `ai.incidents` / `ai.changes`, alert from Keep instead of polling Actions.

### Things to notice

- Four replaced stand-ins is the minimum; the strongest submissions replace the **evidence**
  stages (alert, context, measure, human) with real data, because those make the metrics real.
- One recorded run proves the plumbing, not the value. Say so, and say what N runs you'd need.
- Never let the token or key appear in `run.jsonl`: the run record is meant to be shared.
