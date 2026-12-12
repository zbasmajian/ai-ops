# Day 32 tutorial: from incident to reviewed PR

## Purpose

Day 32 chains everything from Days 29–31 into one pipeline: an **alert** fires, the pipeline reads
**context**, a **decision** step judges whether it's a code defect, a **fix agent** changes the code
inside a guarded copy, the change is **measured** (tests + coverage), a **pull request** is
prepared, a **different model** reviews it, and a **human** makes the final call. Every step is
logged as a row you could load into ClickHouse, and a budget caps calls, money and time. In a real
company this is what "AI-assisted incident response" should look like: fast for the easy class of
incident, measured, cheap to stop, and never merging on its own. The course code runs it offline on
a tiny sample app; you'll run it, read it stage by stage, watch the guard rails fire, drive it
through a fake gateway, and (your choice) open a real PR in your own Forgejo.

**By the end of this day you can:**

- run the pipeline offline and read its `run.jsonl`, `metrics.json` and `pr.json`
- explain each stage, its guard rail and its production equivalent (the stand-ins)
- show the four stops: triage below 0.5, files outside the allow-list, the budget, the human gate
- run the "real model" path against a fake gateway, including a bad fix and a same-vendor reviewer
- point the PR stage at your Forgejo from Windows (token, port-forward, branch) safely

A step-by-step walkthrough you can do from zero. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-11 on Windows 10, Windows PowerShell 5.1, Python 3.12.10, on a copy of the
course code made with Day 29's `new-workcopy.ps1`. **All commands are for Windows PowerShell 5.1**,
converted from the course's Bash. What I ran that day: the sample app's tests (1 failed, 2 passed,
as the course shows), `pipeline.py --approve-as dana` (with and without Trivy on PATH), the
`--real-models` path against Day 29's `fake_gateway.py` (good fix, bad fix, same-vendor reviewer,
missing model variable), and the pipeline tests (on Windows 9 of 10 pass; the 10th is the
path-separator test bug from Day 29). The outputs below are from those runs. **Not run:** real
models, and the real Forgejo PR (Step 8). I was not allowed to create tokens, branches or PRs in
the shared Forgejo, so Step 8 is written for you to do and its outputs are marked as expected.

**Time:** about 2.5 hours (+1 hour for Step 8). **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The sample app and its bug](#step-1-the-sample-app)
  - [Step 2. The incident: alert and context](#step-2-the-incident)
  - [Step 3. `pipeline.py`, stage by stage](#step-3-pipelinepy-stage-by-stage)
  - [Step 4. Run it offline](#step-4-run-it-offline)
  - [Step 5. Read the run record](#step-5-read-the-run-record)
  - [Step 6. The guard rails, one by one](#step-6-the-guard-rails)
  - [Step 7. The real-model path, through the fake gateway](#step-7-the-real-model-path)
  - [Step 8. (You) Open a real PR in your Forgejo](#step-8-a-real-pr-in-forgejo)
  - [Step 9. From stand-ins to production](#step-9-from-stand-ins-to-production)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 29's working copy and venv (`heyjobs-labs\day29\new-workcopy.ps1`). It contains both
  `ai-devex` and `capstone\measure`: the pipeline measures with the course's real `measure.py` at
  `..\..\..\capstone\measure\measure.py`, so running from a copy of `ai-devex` alone fails.

  ```powershell
  $AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"
  cd $AI
  .\.venv\Scripts\Activate.ps1                    # pytest + pytest-cov are needed by measure.py
  ```

- **A `diff` program on PATH.** The pipeline builds the PR's diff by running `diff -u`. Windows has
  none by default; Git for Windows ships one. Check:

  ```powershell
  Get-Command diff.exe -ErrorAction SilentlyContinue      # (plain "diff" in PowerShell is an alias of Compare-Object)
  # nothing? add Git's tools for this window:
  $env:PATH += ';C:\Program Files\Git\usr\bin'
  ```

  Without it the run crashes after the measure stage with
  `FileNotFoundError: [WinError 2] The system cannot find the file specified`.
- **Optional, for speed:** if `trivy` is on your PATH (Day 8), `measure.py` runs `trivy fs` on
  every measurement; that took a run from ~17 s to ~31 s on my machine. To skip it for this window:
  `$env:PATH = ($env:PATH -split ';' | Where-Object { $_ -notlike '*WinGet\Links*' }) -join ';'`
  (hides everything winget linked, jq included, until you close the window).
- For Step 7: Day 29's `fake_gateway.py`. For Step 8: your Day 10 Forgejo and `kubectl`.

---

# Part B: The ideas

## B1. The chain

```
 alert ─▶ context ─▶ triage ──p<0.5──▶ stop: route to a human
                       │p≥0.5
                       ▼
            copy of the repo ─▶ baseline measure ─▶ FIX AGENT ─▶ changed files ⊆ allow-list? ──no──▶ stop
                                                                     │yes
                                                                     ▼
                       measure again ─▶ PR (opened, or written to pr.json) ─▶ REVIEWER (other vendor) ─▶ HUMAN GATE
   every stage ─▶ run.jsonl (one JSON row per event)          budget: max $, max calls, max seconds ─▶ stop
                                                              metrics.json: time_to_pr, cost, first-pass CI, agreement
```

## B2. Why each guard rail exists

| Guard rail | Without it |
|---|---|
| **Triage threshold** (decision model, Day 31) | an agent "fixes" an outage caused by a full disk, burning money and making noise |
| **Work on a copy** | the agent edits the real checkout |
| **Allow-list of files** (`ALLOWED_PATHS = {"pricing.py"}`) | the agent "fixes" the failing test by editing the **test** |
| **Measure before and after** with the real tool | "it's fixed" means "the model said so" |
| **Budget** (calls, $, seconds) | a loop of retries costs $50 overnight |
| **Different-vendor reviewer** (Day 30) | the author model approves its own blind spots |
| **Human gate** | nobody is accountable for what merges |
| **Run record** | no way to measure, audit, or improve any of it |

## B3. Stand-ins

The course code is one plain script with offline stand-ins for every external system, so it runs on
a laptop: fixture files for the alert and the context, rules for triage, a canned fix, a rule-based
reviewer, a JSON file instead of a PR, a command-line flag for the human. Step 9 lists them with
the real system each stands for; the homework is to replace at least four.

---

# Part C: The walkthrough

## Step 1. The sample app

`incident-to-pr/sample-app/pricing.py`:

```python
def apply_discount(cents: int, pct: int) -> int:
    """Price in integer cents after a percentage discount, rounded down to a whole cent."""
    return cents * (100 - pct) / 100            # BUG: "/" is true division in Python 3 → a float (1699.15)

def total(items: list[int], pct: int = 0) -> int:
    return apply_discount(sum(items), pct)
```

The fix is one character: `//` (floor division → an int, rounded down). `tests/test_pricing.py`
checks `apply_discount(1999, 15) == 1699` and that it's an `int`; `conftest.py` only puts the
folder on `sys.path` so `import pricing` works.

```powershell
cd $AI\incident-to-pr\sample-app
python -m pytest -q
cd ..
```

```
FAILED tests/test_pricing.py::test_discount_is_whole_cents - assert 1699.15 =...
1 failed, 2 passed in 0.52s
```

(The course writes `cd incident-to-pr/sample-app && python -m pytest -q; cd ..`: `&&` doesn't
exist in Windows PowerShell 5.1, hence three lines.)

## Step 2. The incident

`fixtures/alert.json`: what the alerting tool (Keep, Day 20) would send:

```json
{"id": "alert-4711", "name": "checkout-total-not-integer", "severity": "high", "service": "pricing",
 "fired_at": "2026-11-05T09:12:03Z",
 "description": "Orders API returned 400: total_cents must be an integer (got 1699.15) for order o-88213"}
```

`fixtures/context.json`: what a read-only ClickHouse query over logs and deploys (Days 17–19)
would return:

```json
{"error_log_samples": ["400 total_cents must be an integer (got 1699.15)", "..."],
 "first_seen": "2026-11-05T09:10:41Z", "count_last_hour": 37,
 "deploys_last_24h": [{"sha": "c0ffee1", "at": "2026-11-05T08:55:00Z", "change": "pricing: float discounts"}],
 "same_error_before_deploy": 0}
```

The story: a deploy at 08:55 ("float discounts"), the first error at 09:10, 37 in the last hour,
never seen before that deploy. Strong signal of a code defect.

## Step 3. `pipeline.py`, stage by stage

```python
MEASURE = os.path.join(HERE, "..", "..", "..", "capstone", "measure", "measure.py")   # the course's real measuring tool
ALLOWED_PATHS = {"pricing.py"}                    # the ONLY file the agent may change

class Budget:                                     # max_usd=0.50, max_calls=6, max_seconds=600
    def charge(self, usd=0.0):                    # called once per model call; raises BudgetExceeded past any limit

class Run:                                        # append-only log: out\run.jsonl, one JSON object per event
    def log(self, stage, **kw):                   # also prints "[  0.00s] stage  key=value ..."

def triage(alert, context):                       # stand-in for a decision model; same contract as Day 31: label, probability, reasons
    p = 0.3
    + 0.35 if the error was never seen before the last deploy
    + 0.2  if there was a deploy in the last 24 h
    + 0.1  if ≥ 10 errors in the last hour       → 0.95 here; "code_defect" if ≥ 0.5

def fix_agent(workdir, alert, context, budget, real_model=None):
    # real model: prompt = alert + context + the whole pricing.py, "reply with the complete corrected file
    #   in one ```python block ... Do not edit tests."; charge the budget; take the code block
    # offline: charge 0, write MOCK_FIX (the "//" version)

def changed_files(orig, new):                     # compare every file byte by byte (ignoring caches and reports)

def measure(workdir):                             # run measure.py: pytest + coverage (+ trivy if on PATH) → one JSON document

def reviewer(diff_text, files, m, real_model=None, author_model=None, budget=None):
    # real: refuse if same model or same vendor (Day 30); ask "APPROVE or REQUEST_CHANGES" on line 1
    # offline rule-based: request changes if files outside the allow-list, tests still fail, or coverage < 80 %

def forgejo_create_pr(base_url, token, repo, head, base, title, body):
    # POST {base_url}/api/v1/repos/{repo}/pulls, header "Authorization: token <token>"
    # "The branch must already be pushed." Not run against a real Forgejo by the author.

def run_pipeline(out_dir, *, real_models=False, approve_as=None, budget=None):
    alert, context → log; triage → log; p < 0.5 → "stopped"
    copy sample-app to a temp folder (i2pr-*); baseline = measure()
    fix_agent(); files = changed_files(); outside ALLOWED_PATHS → "stopped"
    after = measure(); first_pass = build ok and 0 failures
    diff -u original vs fixed → the PR body + diff
    FORGEJO_URL + FORGEJO_TOKEN + FORGEJO_REPO set → open a PR; else write out\pr.json
    reviewer(); human gate: "awaiting-human", or "decided" with --approve-as NAME
    metrics.json: time_to_pr_s, cost_usd, calls, first_pass_ci, reviewer_decision, human_decision, reviewer_human_agree
```

Command line: `--out DIR` (default `incident-to-pr\out`), `--real-models`, `--approve-as NAME`,
`--max-usd`.

## Step 4. Run it offline

```powershell
cd $AI\incident-to-pr
python pipeline.py --approve-as dana
```

My run (Trivy hidden from PATH; ~31 s total with it):

```
[   0.00s] alert      id=alert-4711 name=checkout-total-not-integer
[   0.00s] context    source=fixtures/context.json (real: read-only ClickHouse query) errors_last_hour=37
[   0.00s] triage     label=code_defect probability=0.95
[   7.49s] baseline   tests_failed=1 coverage=93.33
[   7.50s] fix        files=pricing.py cost=0.0
[  11.80s] measure    tests_failed=0 coverage=100.0 first_pass_ci=1
[  16.60s] pr         written_to=C:\Users\<you>\aidevex-work\...\incident-to-pr\out\pr.json note=no FORGEJO_* env: wrote the PR instead of opening it
[  16.60s] review     decision=approve reviewer=mock:rule-based comments=diff is small, tests pass, coverage ok (mock rule-based reviewer)
[  16.60s] human-gate status=decided by=dana
[  16.60s] metrics    time_to_pr_s=16.597 cost_usd=0.0 calls=1 first_pass_ci=1 reviewer_decision=approve human_decision=approve reviewer_human_agree=True
```

Same stages and values as the course's `captured-output.txt`; only the times differ (the author's
whole run took 0.7 s; each `measure.py` call starts pytest with coverage, which is slower on
Windows). `--approve-as dana` records a human decision so the agreement metric can be computed;
without it the gate stays `awaiting-human` and the human fields are `None`.

## Step 5. Read the run record

```powershell
Get-Content out\run.jsonl | ForEach-Object { $_ | ConvertFrom-Json } | Format-Table t, stage -AutoSize
Get-Content out\metrics.json
(Get-Content out\pr.json -Raw | ConvertFrom-Json).diff
```

| Piece | Meaning |
|---|---|
| `ForEach-Object { $_ \| ConvertFrom-Json }` | one object per line (JSON Lines) |
| `Format-Table t, stage` | a table of two columns; other columns differ per stage |
| `Get-Content FILE -Raw \| ConvertFrom-Json` | one JSON document (the whole file) → an object; `.diff` is its field |

`metrics.json` (mine):

```json
{ "time_to_pr_s": 16.597, "cost_usd": 0.0, "calls": 1, "first_pass_ci": 1,
  "reviewer_decision": "approve", "human_decision": "approve", "reviewer_human_agree": true }
```

These are the per-run versions of Day 29's outcome metrics: time to PR (lead time), cost, CI first
pass, and **reviewer–human agreement** (if they agree 98 % of the time over months, the reviewer is
trustworthy for this incident class; if not, it's noise).

The diff in `pr.json`, on my machine:

```diff
--- a/pricing.py
+++ b/pricing.py
@@ -1,7 +1,7 @@
-def apply_discount(cents: int, pct: int) -> int:
-    """Price in integer cents after a percentage discount, rounded down to a whole cent."""
-    return cents * (100 - pct) / 100
...
+    return cents * (100 - pct) // 100
...
```

**All 7 lines** appear changed although only one is. Windows effect: the course files have LF line
endings, and the pipeline writes the fixed file in text mode, which on Windows means CRLF. `diff`
sees every line as different. On Linux it's a one-line diff. (A real pipeline commits through git,
whose line-ending settings decide; check `git config core.autocrlf`.)

## Step 6. The guard rails

The tests demonstrate each stop without you editing the pipeline. Run them by name:

```powershell
cd $AI
python -m pytest tests\test_incident_to_pr.py -q -k "budget or low_probability or different_model or mock_reviewer or forgejo"
#  5 passed, 5 deselected in 65.34s
python -m pytest tests\test_incident_to_pr.py -q -k guardrail
#  1 failed   ← on Windows only: the test expects 'tests/test_pricing.py', Windows says 'tests\test_pricing.py'
```

| Test | What it proves |
|---|---|
| `test_low_probability_triage_does_not_start_an_agent` | triage 0.2 → `stopped`, no `fix` stage |
| `test_guardrail_stops_an_agent_that_edits_tests` | a "sneaky" agent that also rewrites the test → `stopped ... guardrail: agent changed files outside ['pricing.py']`, no `measure` stage. **It works on Windows**; only the test's string check fails (Day 29 Step 2) |
| `test_budget_stops_the_run` | `Budget(max_calls=0)` → `stopped ... budget exceeded` |
| `test_reviewer_must_be_a_different_model_and_vendor` | `acme/big` reviewing `acme/small` → `ValueError` |
| `test_mock_reviewer_rejects_out_of_scope_or_failing_changes` | rule-based reviewer: extra file or failing tests → `request_changes` |
| `test_forgejo_pr_request_shape` | the PR request: path `/api/v1/repos/o/r/pulls`, header `token tok`, body head/base/title/body |
| `test_original_sample_app_is_never_modified` | the agent only ever touched the temp copy |

Why `--max-usd 0` on the command line doesn't trigger the stop: the mock agent and the fake gateway
both report a cost of $0.00, and the check is `usd > max_usd` (0 > 0 is false). The budget bites on
real costs, on the number of calls (6), and on time (600 s). The test sets `max_calls=0` to show it.

## Step 7. The real-model path

`--real-models` sends the fix prompt to `$env:FIX_MODEL` and the review to `$env:REVIEW_MODEL`
through `lib/llm.py`. Point that at the fake gateway (window 2:
`python C:\Workspace\aiops-training\heyjobs-labs\day29\fake_gateway.py`):

```powershell
cd $AI\incident-to-pr
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'
$env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'
$env:FIX_MODEL = 'fake/careful'
$env:REVIEW_MODEL = 'other/reviewer'
python pipeline.py --real-models --out "$env:TEMP\run-real"
```

```
[   0.00s] triage     label=code_defect probability=0.95
[  30.49s] baseline   tests_failed=1 coverage=93.33
[  30.69s] fix        files=pricing.py cost=0.0
[  39.34s] measure    tests_failed=0 coverage=100.0 first_pass_ci=1
[  39.77s] pr         written_to=...\run-real\pr.json note=no FORGEJO_* env: wrote the PR instead of opening it
[  39.91s] review     decision=approve reviewer=other/reviewer comments=APPROVE - (fake) small diff, tests pass, coverage did not drop
[  39.91s] human-gate status=awaiting-human by=-
[  39.91s] metrics    time_to_pr_s=39.773 cost_usd=0.0 calls=2 first_pass_ci=1 reviewer_decision=approve human_decision=None reviewer_human_agree=None
```

`calls=2`: one fix, one review, both through the "gateway" (window 2 prints both requests).

**A bad fix.** `fake/sloppy` returns code that still uses `/`:

```powershell
$env:FIX_MODEL = 'fake/sloppy'
python pipeline.py --real-models --out "$env:TEMP\run-sloppy"
#  [  14.28s] measure    tests_failed=1 coverage=93.33 first_pass_ci=0
#  [  15.01s] pr         written_to=...\run-sloppy\pr.json ...
#  [  15.77s] review     decision=approve reviewer=other/reviewer comments=APPROVE - (fake) ...
#  [  15.78s] human-gate status=awaiting-human by=-
```

Two lessons in four lines. **The pipeline prepares a PR even though the tests still fail**: nothing
between `measure` and `pr` checks `first_pass_ci`. And a reviewer that always says APPROVE (my fake
one does) waves it through. Only the human gate and the `first_pass_ci=0` in the record stand in
the way. A real pipeline should stop (or at least label the PR "tests failing") before opening it.

**Same-vendor reviewer:**

```powershell
$env:FIX_MODEL = 'fake/careful'; $env:REVIEW_MODEL = 'fake/sloppy'
python pipeline.py --real-models --out "$env:TEMP\run-same"
#  ValueError: reviewer must be a different model, and preferably from a different vendor, than the author
```

Note **when** it fails: after the `pr` stage. With Forgejo configured, the PR would already be open
when the run crashes. Checking the reviewer choice at start-up would be better.

**Missing variable:** without `FIX_MODEL` → `--real-models needs FIX_MODEL and REVIEW_MODEL (two
different models)`.

Clean up the variables:
`Remove-Item Env:\FIX_MODEL, Env:\REVIEW_MODEL, Env:\OPENROUTER_API_KEY, Env:\LLM_BASE_URL -ErrorAction SilentlyContinue`.

**With real models** (not run by me, costs cents): set the key as in Day 29 Step 5, don't set
`LLM_BASE_URL`, pick two ids **from two different vendors** from the gateway's model list, and
keep the default `--max-usd 0.50`.

## Step 8. A real PR in Forgejo

> **For you to do; not run by me** (I may not create tokens, branches or PRs in the shared
> Forgejo). The commands follow the pipeline's code and Day 10's patterns; outputs are expected,
> not captured.

What the pipeline does with Forgejo: one `POST /api/v1/repos/{owner}/{repo}/pulls` with `head`
`ai/fix-alert-4711`, `base` `main`. It **does not push** anything: *"The branch must already be
pushed."* So you prepare a repo and a branch first, and the PR shows whatever is on that branch.

**1. A repo with the sample app.** In the Forgejo UI (<http://forgejo.localhost:8080>, as
`labadmin`): **+ → New repository**, name `pricing-demo`, "Initialize repository" **unchecked**.
Then:

```powershell
$D = "$env:TEMP\pricing-demo"
Copy-Item -Recurse $AI\incident-to-pr\sample-app $D
cd $D
Get-ChildItem -Recurse -Directory -Force -Include __pycache__, .pytest_cache, reports | Remove-Item -Recurse -Force
git init -b main
git add .
git commit -m "Sample pricing app"
git remote add forgejo http://forgejo.localhost:8080/labadmin/pricing-demo.git
git push forgejo main
```

**2. The fix branch.** The pipeline's agent works in a temp folder and deletes it, so make the
branch yourself (this stands in for "the agent pushes its branch"):

```powershell
git checkout -b ai/fix-alert-4711
[IO.File]::WriteAllText("$D\pricing.py", (Get-Content pricing.py -Raw).Replace('/ 100', '// 100'))
git commit -am "Fix: round discounts down to whole cents" -m "Alert alert-4711"
git push forgejo ai/fix-alert-4711
```

`.Replace('/ 100', '// 100')` is a plain text replace (not regex). `WriteAllText` keeps it UTF-8
without BOM.

**3. A token.** Forgejo UI → your avatar → **Settings → Applications → Generate new token**. Name
`i2pr-pipeline`; permissions: **repository: Read and write** (that covers pull requests). Copy it
now: it's shown once. Don't put it in a file.

**4. A route Python can use.** Python's `urllib` asks Windows to resolve `forgejo.localhost`,
which fails (I checked: `getaddrinfo failed`). `http://127.0.0.1:8080` doesn't work either, because
Traefik routes by host name and Python would send `Host: 127.0.0.1:8080`. Use a port-forward to the
Service, in **window 3**:

```powershell
kubectl -n platform port-forward svc/forgejo 3000:3000
#  Forwarding from 127.0.0.1:3000 -> 3000
```

(Ctrl+C stops it. It changes nothing in the cluster.)

**5. Run with Forgejo.** Window 1:

```powershell
cd $AI\incident-to-pr
$env:FORGEJO_URL   = 'http://127.0.0.1:3000'
$env:FORGEJO_REPO  = 'labadmin/pricing-demo'
$env:FORGEJO_TOKEN = [Net.NetworkCredential]::new('', (Read-Host "Forgejo token" -AsSecureString)).Password
python pipeline.py --approve-as labadmin
```

Expected (not captured): the `pr` line changes to

```
[  ...s] pr         url=http://forgejo.platform.svc.cluster.local:3000/labadmin/pricing-demo/pulls/1
```

The URL uses Forgejo's **inside** name (its `ROOT_URL`, Day 10); open it as
`http://forgejo.localhost:8080/labadmin/pricing-demo/pulls/1`. The PR has the pipeline's title
(`Fix: checkout-total-not-integer`) and body (triage, tests before/after, coverage, "drafted by an
AI agent. A human must review and merge."). Then **review and merge it yourself in the UI**: that
is the human gate, for real.

| If you see | It means |
|---|---|
| `urllib.error.HTTPError: HTTP Error 401` | token wrong, or `token ` prefix rejected: re-enter it |
| `HTTP Error 403` | token lacks repository write permission |
| `HTTP Error 404` / `422` | repo name wrong, or the branch `ai/fix-alert-4711` isn't pushed |
| `HTTP Error 409` | a PR for that branch is already open (second run) |
| `URLError ... 10061` | the port-forward isn't running |

The pipeline doesn't catch these: they end the run with a Python traceback.

**6. Clean up:** `Remove-Item Env:\FORGEJO_URL, Env:\FORGEJO_REPO, Env:\FORGEJO_TOKEN`; Ctrl+C the
port-forward; in the UI delete the token (Settings → Applications), and if you like the repo
(Settings → Danger zone).

## Step 9. From stand-ins to production

My list (the lesson's table of nine stand-ins is on the course site, not in the repo; compare it):

| # | Stand-in in `pipeline.py` | In production | Course day |
|---|---|---|---|
| 1 | `fixtures/alert.json` | an alert webhook from Keep / Alertmanager | 20 |
| 2 | `fixtures/context.json` | a read-only ClickHouse query: error counts, first seen, deploys | 17–19 |
| 3 | `triage()` rules | a decision model (Jev) with `hi`/`lo` and a human band | 31 |
| 4 | `MOCK_FIX` | a real model through the gateway, agent harness, budget | 29, 34 |
| 5 | `tempfile` copy on the laptop | a sandbox Job: clone, per-run token, push an `ai/*` branch | 30 |
| 6 | `measure.py` on the laptop | CI on the pushed branch (Forgejo Actions), results read back | 11, capstone |
| 7 | `pr.json` | a real PR via the Forgejo API (Step 8) | 10 |
| 8 | rule-based reviewer | a different-vendor model posting a review on the PR | 30 |
| 9 | `--approve-as NAME` | the PR review/merge by a human, read back from the API, with branch protection | 10 |
| + | `run.jsonl` / `metrics.json` | rows in ClickHouse (`ai.changes`, `ai.incidents`) | 29 |
| + | one plain script | a Temporal workflow, each stage an activity with retries and timeouts | 27 |

---

# Part D: Clean up

```powershell
Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_BASE_URL, Env:\FIX_MODEL, Env:\REVIEW_MODEL, Env:\FORGEJO_URL, Env:\FORGEJO_REPO, Env:\FORGEJO_TOKEN -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force "$env:TEMP\run-real", "$env:TEMP\run-sloppy", "$env:TEMP\run-same", "$env:TEMP\pricing-demo" -ErrorAction SilentlyContinue
Get-ChildItem $env:TEMP -Directory -Filter 'i2pr-*' | Remove-Item -Recurse -Force     # see below
deactivate
```

The pipeline deletes its temp folder (`i2pr-*`) only when it reaches the end. Runs that stop early
(guard rail, budget, low triage, the same-vendor crash) and every test run that stops leave one
behind in `$env:TEMP`; my test runs left several.

When you're done with Days 29–32: `Remove-Item -Recurse -Force $HOME\aidevex-work`.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `FileNotFoundError: [WinError 2]` right after the `measure` line | no `diff.exe` on PATH (the pipeline runs `diff -u`) | `$env:PATH += ';C:\Program Files\Git\usr\bin'` |
| `baseline tests_failed=None coverage=None` | `measure.py` not found (copied only `ai-devex`) or pytest-cov missing | use the working copy with `capstone\measure`; activate the venv |
| each measure takes 10+ s | Trivy on PATH, `measure.py` runs `trivy fs` | hide it for the window (Part A) |
| the PR diff shows every line changed | CRLF (written on Windows) vs LF (original) | expected on Windows; compare with Linux |
| `--real-models needs FIX_MODEL and REVIEW_MODEL` | a variable not set | set both, two different vendors |
| `ValueError: reviewer must be a different model ...` | same model or same `vendor/` prefix | pick a reviewer from another vendor |
| `review decision=approve` although `first_pass_ci=0` | the pipeline doesn't gate on tests; the reviewer approved | that's the lesson: the human gate catches it; fix the pipeline in the homework |
| `urlopen error [Errno 11001] getaddrinfo failed` with `FORGEJO_URL=http://forgejo.localhost:8080` | Python can't resolve `*.localhost` on Windows | port-forward, `FORGEJO_URL=http://127.0.0.1:3000` |
| Forgejo `HTTP Error 404/422` | branch not pushed / repo name | push `ai/fix-alert-4711` first |
| `test_guardrail_stops_an_agent_that_edits_tests` fails | `\` vs `/` in the test's assertion | expected on Windows; passes in Linux |
| `i2pr-*` folders pile up in `%TEMP%` | early stops don't clean up | delete them (Part D) |

---

# Part F: Cheat sheet

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1
$env:PATH += ';C:\Program Files\Git\usr\bin'                       # diff.exe, if missing

cd $AI\incident-to-pr\sample-app; python -m pytest -q; cd ..       # 1 failed, 2 passed
python pipeline.py                                                 # offline, stops at the human gate
python pipeline.py --approve-as dana                               # + human decision → agreement metric
Get-Content out\run.jsonl | ForEach-Object { $_ | ConvertFrom-Json } | Format-Table t, stage
Get-Content out\metrics.json

# real-model path via the fake gateway
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'; $env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'
$env:FIX_MODEL = 'fake/careful'; $env:REVIEW_MODEL = 'other/reviewer'
python pipeline.py --real-models --out "$env:TEMP\run-real"

# real PR (branch pushed first, port-forward running)
kubectl -n platform port-forward svc/forgejo 3000:3000
$env:FORGEJO_URL = 'http://127.0.0.1:3000'; $env:FORGEJO_REPO = 'labadmin/pricing-demo'
$env:FORGEJO_TOKEN = [Net.NetworkCredential]::new('', (Read-Host "Forgejo token" -AsSecureString)).Password
python pipeline.py --approve-as labadmin
```
