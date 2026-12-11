# Day 29 tutorial: AI tools for DevEx, foundations

## Purpose

Day 29 is the "before you buy anything" day of the AI block. It gives you a filter for the steady
stream of new AI tools, a way to measure them by **outcomes** (lead time, rework, escaped defects,
cost per accepted change) instead of token counts, a feel for model **tiers** and what they cost,
and the idea of an **AI gateway**: one OpenAI-compatible endpoint that every script and agent goes
through, so keys, spend and model choice are controlled in one place. In a real company this is
what keeps an AI rollout from turning into a pile of licences nobody can justify. It is also the
setup day for Days 30–32: the `ai-devex` folder you install today holds all their code.

**By the end of this day you can:**

- make a private working copy of `ai-devex` with a venv, and run its 46 tests on Windows (and know
  why one of them fails there and six need Linux)
- read the tiny gateway client (`lib/llm.py`) and the "ask N models" script (`gateway/ask.py`) line
  by line, and run them against a **fake gateway** on your laptop, with no key and no cost
- set a real API key for one PowerShell window only, safely, if you decide to try a real gateway
- read the ClickHouse outcome-metric tables and queries, and run them in a Linux container
- explain why "tokens used" is a cost, never an achievement

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md). Two helper files live next to this one:
[`new-workcopy.ps1`](new-workcopy.ps1) (the working copy) and [`fake_gateway.py`](fake_gateway.py)
(a fake model server); [`show_metrics.py`](show_metrics.py) prints the metric queries' results.

Checked on 2026-12-11 on Windows 10, Windows PowerShell 5.1, Python 3.12.10, Docker Desktop.
**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt); the course writes them
for Bash and they were converted. What I actually ran that day, on a copy in `$env:TEMP`:
`pip install -r requirements.txt` (fails on Windows: chdb, Step 1), the full test suite on Windows
(**39 passed, 1 failed, 1 skipped**, Step 2), `ask.py` without a key and against
`fake_gateway.py` (Step 4) and `new-workcopy.ps1`. The outputs below are from those runs.
**Not completed:** the Linux-container runs in Step 6 (the full suite with chdb, and
`show_metrics.py`). I started the container, but it was stopped while `pip` was still downloading
chdb because the machine ran low on memory (other work was running on it). So the Step 6 outputs are
**expected** (from the course's captured output and the test's own assertions), not captured by me.
**Not run:** anything against a real gateway or a real model (OpenRouter): no key was used and no
money spent. Those commands (Step 5) are converted from the course and marked as not run.

**Time:** about 2 hours. **Cost:** nothing (Step 5 is optional and costs a few cents of your own
credit if you do it).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A working copy and a venv](#step-1-a-working-copy-and-a-venv)
  - [Step 2. Run the tests](#step-2-run-the-tests)
  - [Step 3. The gateway client, `lib/llm.py`](#step-3-the-gateway-client)
  - [Step 4. Ask two models, against a fake gateway](#step-4-ask-two-models-fake-gateway)
  - [Step 5. (Optional, costs money) A real gateway](#step-5-a-real-gateway)
  - [Step 6. Outcome metrics in ClickHouse](#step-6-outcome-metrics-in-clickhouse)
  - [Step 7. A map of `ai-devex` for Days 30–32](#step-7-a-map-of-ai-devex)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- **Python 3.12** as `python` (`python --version`). On Windows there is usually no `python3`;
  the course's `python3 x.py` is `python x.py` here (or `py -3 x.py`).
- **Docker Desktop** running (only for Step 6).
- **No API key needed.** Everything in the course folder has an offline mode, and the tests use
  local fake servers. Only the optional Step 5 talks to a real model.
- The course folder: `C:\Workspace\aiops-training\day-29-ai-tools-foundations\ai-devex\`.
  Days 30, 31 and 32 have **no files of their own**: they all use this folder.

## A1. PowerShell rules for Days 29–32

The course's commands are Bash. These are the differences that bite in these four days; every
command below already follows them.

| # | Rule | Why |
|---|---|---|
| 1 | `python`, not `python3`; activate a venv with `.\.venv\Scripts\Activate.ps1` | Windows' Python installer makes `python.exe` and `py.exe`, no `python3.exe` (the Store stub may answer instead and do nothing useful). Venvs have `Scripts\`, not `bin/` |
| 2 | Set environment variables as `$env:NAME = 'value'`, remove them with `Remove-Item Env:\NAME` | Bash's one-shot `NAME=x python y.py` doesn't exist in PowerShell. The variable stays set until you remove it or close the window, so remove keys when done |
| 3 | Don't put JSON with `"` inside in a **program argument** | Windows PowerShell 5.1 strips the inner double quotes when it starts a program, so `python x.py '{"a":1}'` arrives as `{a:1}`. Send JSON through the **pipe** (stdin) instead: quotes survive there (Day 31 uses this) |
| 4 | When a program will read a file you produce, write it with `Out-File -Encoding ascii` (plain ASCII text) or `[IO.File]::WriteAllText(path, text)` (UTF-8, no BOM) | `>` in Windows PowerShell 5.1 writes UTF-16LE, `Out-File -Encoding utf8` and `Set-Content -Encoding utf8` add a byte-order mark (BOM). Python's `json` and the course's front-matter checkers fail on both |
| 5 | `curl.exe`, never `curl`; `Invoke-RestMethod` for JSON APIs | `curl` is an alias for `Invoke-WebRequest` in 5.1 |
| 6 | No `&&` / `\|\|`: `A; if ($?) { B }` | 5.1 doesn't have them (PowerShell 7 does) |
| 7 | Line continuation is a backtick `` ` `` as the very last character | Bash uses `\` |
| 8 | `bash x.sh` would start **WSL's** bash | translate scripts to PowerShell or run them in a Linux container |

---

# Part B: The ideas

## B1. A filter for shiny things

Every week there's a new AI tool someone wants to try. Without a filter, a team ends up with five
overlapping licences and no idea which one helped. The lesson's own checklist is on the course
site (not in the repo); this is my version, and it's the shape the homework asks for:

| Question | What a good answer looks like |
|---|---|
| 1. What problem, with a number? | "PR review waits 9 h median" (from data), not "reviews are slow" |
| 2. What is the baseline today? | measured before the trial, same metric, same team |
| 3. Which **outcome** metric should move, how far, by when? | "median review turnaround −30 % in 6 weeks" |
| 4. What does it cost all-in? | licence + tokens + integration time + **review time of its output** |
| 5. What data leaves the company? | code, logs, customer data? Retention, training opt-out, region |
| 6. What can it touch? | read-only? push rights? secrets? network? (Day 30: sandbox) |
| 7. How do we get out? | standard interfaces (OpenAI-compatible API, MCP, plain git) vs lock-in |
| 8. How mature is it? | GA vs beta vs "alpha API"; who maintains it |
| 9. Owner and end date | one named person; a date when the trial is judged |
| → **Decision** | **try** (with a metric, owner, end date), **park** (revisit date), or **ignore** |

Two habits matter more than the questions: write down **who said it** ("the vendor says 55 %
faster" is not "we measured 55 % faster"), and decide the success metric **before** the trial.

## B2. Outcome metrics, not token counts

"We used 40 million tokens this month" says how much you spent, not what you got. The course's
`metrics/001_ai_tables.sql` stores one row per **change** (PR), per **incident** and per **test per
day**, and the queries compute outcomes:

| Outcome | Column(s) it comes from | Classic name |
|---|---|---|
| Lead time (first commit → merged) | `first_commit_at`, `merged_at` | DORA lead time for changes |
| Review turnaround | `opened_at`, `first_review_at` | |
| CI passed first time | `ci_first_pass` | |
| Rework (a follow-up fix within 7 days on the same lines) | `reworked` | |
| Escaped defect (linked to an incident or revert) | `escaped_defect` | |
| Change failure (deploy needed rollback/hotfix) | `caused_failure` | DORA change failure rate |
| Cost per **clean** accepted change | `cost_usd`, `reworked`, `escaped_defect` | |
| Time to resolve incidents, human vs AI-assisted | `ai.incidents` | DORA time to restore |
| Flaky-test rate | `ai.test_runs` | |

`tokens` is kept as a column, with the comment *"keep it; just never report it as an achievement"*.
The `tokens_vs_outcomes` query is the **Goodhart check**: if you reward token use, people burn
tokens. Compare spend with outcomes per repo and you usually find no relationship.

Each row also has `author_kind` (`human` / `ai` / `mixed`) and `model_tier`, so you can compare
like with like. Be careful: AI-authored PRs are often the *easy* ones, so a raw comparison flatters
them. Compare on similar work, or over time for the same team.

## B3. Models and tiers

Models come in rough price/capability **tiers**; the table column `model_tier` uses three:

| Tier | Typical use | Price |
|---|---|---|
| `frontier` | hard reasoning, unfamiliar code, design | the most per token |
| `mid` | everyday coding, reviews, summaries | several times cheaper |
| `small` | classification, extraction, routing, formatting | cheapest, fastest |

The skill is **routing**: send each task to the cheapest tier that passes your eval (Day 31), and
measure **cost per accepted change**, not cost per call. A cheap model that needs three retries and
a human fix is expensive.

**Prices change monthly.** The course code contains no model ids and no prices on purpose
(`lib/llm.py`: *"they change"*). Look them up on the day, write the date next to each number, and
list model ids from the gateway (`GET /models`), not from blog posts. Two price features matter
for cost models: input vs output tokens are priced differently (output is usually several times
dearer), and **prompt caching** makes a repeated prefix (system prompt, the same repo context)
much cheaper on the second call. Both are in the Day 29 homework.

## B4. An AI gateway

```
 scripts, agents, CI jobs ──▶  AI gateway (one URL, one key per team)  ──▶  vendor A, vendor B, local model
                               - OpenAI-compatible /v1/chat/completions
                               - who called, which model, tokens, cost  ──▶  usage log → ClickHouse
                               - allow-list of models, budgets, fallbacks
```

Without a gateway, every tool has its own key and its own bill. With one, you can switch vendors by
changing a model name, cap spend per team, and join usage to outcomes. The course uses
**OpenRouter** (a hosted gateway) for the labs; companies also run their own (LiteLLM, Portkey,
Kong/Envoy AI gateways, cloud vendors' own). The course says keys come from **OpenBao** (Day 16);
here you type them into the window (Step 5).

All course code talks to the gateway through **one** function, `lib/llm.py`'s `chat()`. That's
what makes the fake gateway in Step 4 possible: change one URL and every script talks to your
laptop instead.

---

# Part C: The walkthrough

## Step 1. A working copy and a venv

The course's way is to work inside the course folder. I use a **copy** so I can edit specs, skills
and the pipeline for the homework without touching the course repo. The copy needs two folders,
because the Day 32 pipeline finds its coverage tool at `..\..\..\capstone\measure\measure.py`.

```powershell
C:\Workspace\aiops-training\heyjobs-labs\day29\new-workcopy.ps1
#  creating the venv in C:\Users\<you>\aidevex-work\day-29-ai-tools-foundations\ai-devex\.venv ...
#
#  done. Next:
#    cd C:\Users\<you>\aidevex-work\day-29-ai-tools-foundations\ai-devex
#    .\.venv\Scripts\Activate.ps1
#    python -m pytest tests -q
```

What the script does (read it, it's short): [`new-workcopy.ps1`](new-workcopy.ps1)

| Line in the script | What it does |
|---|---|
| `param([string]$Dest = "$HOME\aidevex-work", [switch]$Force)` | where the copy goes (default `C:\Users\<you>\aidevex-work`); `-Force` starts over |
| `Copy-Item -Recurse ...\ai-devex ...` and `...\capstone\measure ...` | the two folders, in the same relative position as in the course repo |
| `Get-ChildItem ... \| Where-Object Name -in '__pycache__', ... \| Remove-Item` | drop caches and old outputs if the course folder had any |
| `python -m venv "$app\.venv"` | a private Python for this folder |
| `& "$app\.venv\Scripts\python.exe" -m pip install -q pytest pytest-cov pyyaml` | install the test tools into that venv (`&` = "run this program") |

If it says *"running scripts is disabled on this system"*: `Set-ExecutionPolicy -Scope CurrentUser
RemoteSigned`, once, then run it again.

Then:

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"     # used in all four days
cd $AI
.\.venv\Scripts\Activate.ps1                     # prompt now starts with (.venv)
```

**Why the script doesn't run `pip install -r requirements.txt`** (the course's line): that file
lists `pytest`, `pytest-cov`, `chdb` and `pyyaml`, and **chdb** (embedded ClickHouse) has no
Windows build. On Windows it fails like this (I tried it):

```powershell
pip install -r requirements.txt
#  ERROR: Cannot install -r requirements.txt (line 3) because these package versions have conflicting dependencies.
#      chdb 4.1.5 depends on chdb-core>=26.1.0
#      ...
#  ERROR: ResolutionImpossible: ...
```

pip can't find a `chdb-core` for Windows, so it gives up on the whole list and installs **nothing**.
The script installs the other three; the ClickHouse tests run in a Linux container in Step 6.

## Step 2. Run the tests

```powershell
python -m pytest tests -q
#  ....................F....................s
#  ================================== FAILURES ===================================
#  ________________ test_guardrail_stops_an_agent_that_edits_tests _______________
#  E       assert ('stopped' == 'stopped'
#  E           stopped and 'tests/test_pricing.py' in "guardrail: agent changed files outside ['pricing.py']: ['pricing.py', 'tests\\\\test_pricing.py']")
#  ...
#  FAILED tests/test_incident_to_pr.py::test_guardrail_stops_an_agent_that_edits_tests
#  1 failed, 39 passed, 1 skipped in 292.91s (0:04:52)
```

| Piece | Meaning |
|---|---|
| `python -m pytest` | run pytest with **this** Python (the venv's), so it sees the venv's packages |
| `tests` | only the `tests\` folder (the sample app in `incident-to-pr\sample-app\` has its own tests, run by the pipeline) |
| `-q` | quiet: one character per test (`.` pass, `F` fail, `s` skip) |

All three non-green results are Windows-specific and expected:

- **1 skipped** = `tests/test_metrics_sql.py`. Its first line is `pytest.importorskip("chdb")`: no
  chdb, so the whole file (6 tests) is skipped as one. Step 6 runs it in Linux.
- **1 failed** = a path-separator bug **in the test**, not in the pipeline. The guardrail worked:
  it stopped the run and named the edited test file. But on Windows that name is
  `tests\test_pricing.py` (backslash), and the test looks for `tests/test_pricing.py`. On Linux
  (Step 6) it passes. 39 + 1 + 6 = the README's 46 tests.
- **~5 minutes** is slow. Most of it is the Day 32 pipeline tests: each pipeline run calls the
  course's `measure.py` twice, which runs pytest with coverage **and `trivy fs` if Trivy is on your
  PATH** (it is on mine, from Day 8). See Part E for how to hide it.

To run one file, or one test: `python -m pytest tests\test_gateway.py -q`,
`python -m pytest tests -q -k guardrail` (`-k` = only tests whose name contains the word).

## Step 3. The gateway client

File: `lib/llm.py` (44 lines, standard library only).

```python
DEFAULT_BASE = "https://openrouter.ai/api/v1"            # used when nothing else says where to go

def api_key():
    k = os.environ.get("OPENROUTER_API_KEY") or os.environ.get("LLM_API_KEY")    # key ONLY from the environment
    if not k:
        raise LLMError("no API key: export OPENROUTER_API_KEY (...)")             # a clear error, not a 401 later
    return k

def chat(model, messages, *, max_tokens=512, temperature=0, base_url=None, timeout=60, extra=None):
    base = (base_url or os.environ.get("LLM_BASE_URL") or DEFAULT_BASE).rstrip("/")
          # where to send it: the argument, else $env:LLM_BASE_URL, else OpenRouter
    body = {"model": model, "messages": messages, "max_tokens": max_tokens, "temperature": temperature}
          # the OpenAI chat format: model id + a list of {"role": "user", "content": "..."}
          # max_tokens caps the answer length (and so the cost); temperature 0 = as repeatable as it gets
    body.update(extra or {})                             # vendor extras, e.g. {"reasoning": ...}
    req = urllib.request.Request(base + "/chat/completions", data=json.dumps(body).encode(), method="POST",
                                 headers={"Authorization": "Bearer " + api_key(), "Content-Type": "application/json"})
    t0 = time.time()
    ...urlopen(req, timeout=timeout)...                  # HTTPError → "HTTP 401 from ...", URLError → "cannot reach ..."
    text = data["choices"][0]["message"]["content"] or ""    # the answer text, in the OpenAI response shape
    return {"text": text, "usage": data.get("usage", {}), "latency_s": time.time() - t0, "model": data.get("model", model)}
          # usage = {"prompt_tokens", "completion_tokens", and "cost" if the gateway reports it}
```

Three design choices worth copying:

1. **No model ids in the library.** Callers pass them in. Model names change every few months.
2. **The key only from the environment**, never a parameter that could end up in a file.
3. **One URL switch** (`LLM_BASE_URL` or `base_url=`). The tests point it at a fake server; you'll
   point it at `fake_gateway.py`; a company points it at its own gateway.

The test that proves the request shape, `tests/test_gateway.py`, starts a fake server
(`tests/conftest.py`, fixture `fake_server`), calls `chat()`, and checks the server saw path
`/v1/chat/completions`, header `Bearer test-key-not-real`, `temperature 0`. That's the only kind of
"verified" the course claims for the gateway code: *request shape and parsing against a local fake
server, never against a real gateway* (`ai-devex/README.md`).

## Step 4. Ask two models, fake gateway

File: `gateway/ask.py`. It sends the **same prompt to each `--model`** and prints latency, tokens,
cost and the answer, so you can compare models side by side.

```python
ap.add_argument("prompt")                                   # the question (one argument, in quotes)
ap.add_argument("--model", action="append", required=True)  # repeatable: --model a --model b
ap.add_argument("--base-url")                               # any OpenAI-compatible server
ap.add_argument("--max-tokens", type=int, default=256)
for m in a.model:
    r = llm.chat(m, [{"role": "user", "content": a.prompt}], max_tokens=a.max_tokens, base_url=a.base_url)
    print(f"[{m}] {r['latency_s']:.2f}s  in={u.get('prompt_tokens')} out={u.get('completion_tokens')} cost={u.get('cost', 'n/a')}")
    # an error for one model prints "[model] ERROR: ..." to stderr, sets exit code 1, and goes on to the next
```

**First, without a key** (make sure none is set in this window):

```powershell
cd $AI
Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_API_KEY -ErrorAction SilentlyContinue
python gateway\ask.py "Explain a Kubernetes Job in one sentence." --model fake/careful --base-url http://127.0.0.1:8099/v1
#  [fake/careful] ERROR: no API key: export OPENROUTER_API_KEY (from OpenBao or your password manager; never type it into a file in git)
$LASTEXITCODE        # 1
```

`$LASTEXITCODE` is the exit code of the last program (Bash: `$?` holds it as a number; in
PowerShell `$?` is only true/false). The message says `export`: that's Bash; PowerShell's version
is rule 2.

**Now with the fake gateway.** [`fake_gateway.py`](fake_gateway.py) is a small server I wrote for
these notes (standard library, about 120 lines). It speaks the same API as OpenRouter, answers with
canned text, and prints every request it gets. It is **not a model**: it shows you the plumbing.
Open a **second PowerShell window** for it:

```powershell
# window 2
python C:\Workspace\aiops-training\heyjobs-labs\day29\fake_gateway.py
#  fake gateway on http://127.0.0.1:8099/v1  (Ctrl+C to stop; NOT a real model)
```

Back in window 1:

```powershell
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'          # any text: the fake server only checks that there is one
(Invoke-RestMethod http://127.0.0.1:8099/v1/models).data.id
#  fake/careful
#  fake/sloppy
#  other/reviewer
python gateway\ask.py "Explain a Kubernetes Job in one sentence." --model fake/careful --model fake/sloppy --base-url http://127.0.0.1:8099/v1
#  [fake/careful] 0.23s  in=10 out=20 cost=0.0
#  (fake answer from fake_gateway.py for model fake/careful: no real model was called)
#
#  [fake/sloppy] 0.00s  in=10 out=20 cost=0.0
#  (fake answer from fake_gateway.py for model fake/sloppy: no real model was called)
```

| Piece | Meaning |
|---|---|
| `$env:OPENROUTER_API_KEY = '...'` | an **environment variable** for this window: programs started from it (python) can read it. A plain `$KEY = ...` would be visible to PowerShell only |
| `(Invoke-RestMethod URL).data.id` | GET the model list, parse the JSON, take `id` of every item in `data` (Bash: `curl -s URL \| jq -r '.data[].id'`) |
| `--model a --model b` | the same prompt to both |
| `in=10 out=20` | token counts as the server reported them (the fake one estimates 4 characters per token) |
| `cost=0.0` | the gateway's own cost figure; OpenRouter can report one per call. `n/a` means the server sent none |

Window 2 shows what arrived:

```
chat       model=fake/careful     prompt='Explain a Kubernetes Job in one sentence.'
chat       model=fake/sloppy      prompt='Explain a Kubernetes Job in one sentence.'
```

And the error you get when nothing listens (stop window 2 with Ctrl+C, then run ask.py again):

```
[fake/careful] ERROR: cannot reach http://127.0.0.1:8099/v1: [WinError 10061] No connection could be made because the target machine actively refused it
```

The fake gateway is reused on Days 31 and 32: `run_evals.py`, `classify.py jev` and the incident
pipeline's `--real-models` all go through `lib/llm.py`, so they all work against it.

When you're done: `Remove-Item Env:\OPENROUTER_API_KEY`.

## Step 5. A real gateway

> **Not run by me** (no key, no spend). The commands are converted from the course and the
> OpenRouter docs. Expect to adjust small things, and expect to pay a few cents.

1. Create a key in your OpenRouter account (Keys page), with a small **credit limit** on the key.
   Never paste it into a file in a git repo.
2. Put it into this window only, without echoing it:

   ```powershell
   $env:OPENROUTER_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "OpenRouter API key" -AsSecureString)).Password
   ```

   | Piece | Meaning |
   |---|---|
   | `Read-Host "..." -AsSecureString` | ask for the key without showing what you type (Bash: `read -rs`) |
   | `[Net.NetworkCredential]::new('', ...).Password` | turn the hidden input back into plain text, so it can go into the environment variable |
   | `$env:OPENROUTER_API_KEY = ...` | the variable `lib/llm.py` reads. It lives until you close the window or remove it |

3. Pick two model ids **from the gateway**, today. The model list is public:

   ```powershell
   (Invoke-RestMethod https://openrouter.ai/api/v1/models).data |
     Select-Object -First 30 id, @{n='usd_per_M_in'; e={[double]$_.pricing.prompt * 1e6}}, @{n='usd_per_M_out'; e={[double]$_.pricing.completion * 1e6}}
   ```

   `@{n=...; e={...}}` is a **calculated column**: name `n`, value from the script block `e`
   (`$_` is the current model). The `pricing` fields are USD per token as strings, so `[double]`
   converts and `* 1e6` gives USD per million tokens. Write the date next to whatever you copy.

4. Ask two of them (one from each of two vendors, one cheaper tier):

   ```powershell
   Remove-Item Env:\LLM_BASE_URL -ErrorAction SilentlyContinue        # make sure no fake URL is left over
   python gateway\ask.py "Explain a Kubernetes Job in one sentence." --model <slug-a> --model <slug-b>
   ```

   Expect a line `[<slug-a>] 1.84s in=... out=... cost=...` and an answer per model. Compare: the
   cost per answer, the latency, and whether the cheaper answer is good enough. That's the tier
   question in one command.

5. Remove the key: `Remove-Item Env:\OPENROUTER_API_KEY`.

(Any OpenAI-compatible server works the same way: `--base-url http://127.0.0.1:11434/v1` for a
local Ollama, or your company's gateway URL plus its key in `$env:LLM_API_KEY`.)

## Step 6. Outcome metrics in ClickHouse

File: `metrics/001_ai_tables.sql`, three tables in database `ai`. The parts that matter:

```sql
CREATE TABLE IF NOT EXISTS ai.changes                -- ONE ROW PER CHANGE (PR)
(
    change_id String, repo LowCardinality(String),   -- LowCardinality = dictionary-encoded: good for few distinct values
    author_kind LowCardinality(String),              -- 'human' | 'ai' | 'mixed'
    model_tier  LowCardinality(String),              -- 'frontier' | 'mid' | 'small' | '' for human
    first_commit_at DateTime64(3, 'UTC'), opened_at DateTime64(3, 'UTC'),        -- milliseconds, always UTC
    first_review_at Nullable(DateTime64(3, 'UTC')),  -- Nullable: "not happened yet" is not the same as 0
    merged_at Nullable(...), deployed_at Nullable(...),
    ci_first_pass UInt8,                             -- 1/0 flags: avg() of them = a rate
    review_rounds UInt16, reworked UInt8, escaped_defect UInt8, caused_failure UInt8,
    cost_usd Float64,                                -- gateway spend attributed to this change
    tokens UInt64,                                   -- "keep it; just never report it as an achievement"
    coverage_delta Float32, mutation_delta Float32   -- percentage points the change added
)
ENGINE = MergeTree ORDER BY (repo, opened_at);       -- stored sorted by repo, then time: fast per-repo time ranges

CREATE TABLE IF NOT EXISTS ai.incidents (incident_id, repo, opened_at, resolved_at Nullable, resolved_by  -- 'human' | 'ai-assisted')
CREATE TABLE IF NOT EXISTS ai.test_runs (day Date, test_id, runs UInt32, flaky_runs UInt32)   -- failed then passed on retry, no code change
```

File: `metrics/queries.sql`, seven named queries (`-- name: ...` above each, so the test can find
them by name). Two to read closely:

```sql
-- name: lead_time_hours_by_author
SELECT author_kind,
       count() AS merged,
       round(quantile(0.5)(dateDiff('minute', first_commit_at, merged_at)) / 60, 2) AS median_lead_h,   -- median
       round(quantile(0.9)(dateDiff('minute', first_commit_at, merged_at)) / 60, 2) AS p90_lead_h       -- the slow tail
FROM ai.changes WHERE merged_at IS NOT NULL GROUP BY author_kind ORDER BY author_kind;

-- name: cost_per_accepted_change
SELECT model_tier, count() AS merged, round(sum(cost_usd), 4) AS spend_usd,
       round(sum(cost_usd) / count(), 4) AS usd_per_merged_change,
       round(sum(cost_usd) / nullIf(countIf(reworked = 0 AND escaped_defect = 0), 0), 4) AS usd_per_clean_change
       -- divide by CLEAN changes only; nullIf(x, 0) turns 0 into NULL so "no clean change" shows NULL, not a division error
FROM ai.changes WHERE author_kind = 'ai' AND merged_at IS NOT NULL GROUP BY model_tier ORDER BY model_tier;
```

Medians and p90, not averages: lead times have a long tail, and one PR that sat over a holiday
would drag an average.

**Run the metric tests in Linux.** Mount the working copy's **parent of both folders** (the test
suite includes the pipeline, which needs `capstone\measure`):

```powershell
cd $HOME\aidevex-work
docker run --rm -v "${PWD}:/src" -w /src/day-29-ai-tools-foundations/ai-devex python:3.12-slim `
  sh -c "pip install -q --root-user-action=ignore --disable-pip-version-check -r requirements.txt && python -m pytest tests -q -p no:cacheprovider"
#  ..............................................                           [100%]
#  46 passed in ...s          ← EXPECTED (the README's "Last run: 46 tests passed"); my run was stopped, see "Checked on"
```

Give Docker Desktop some headroom first: the chdb wheel is large and pip unpacks it in memory.
Close other heavy containers if the run gets killed.

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/src"` | mount the current folder at `/src`. Braces required: in `"$PWD:/src"` PowerShell reads `$PWD:` as part of the name |
| `-w /src/day-29-.../ai-devex` | start there (Linux path, forward slashes) |
| `sh -c "... && ..."` | the container's Linux shell runs this, so `&&` is fine here |
| `pip install -r requirements.txt` | in Linux chdb **does** install |
| `-p no:cacheprovider` | don't write `.pytest_cache` into your folder |
| `--root-user-action=ignore` | silence pip's "running as root" warning (containers run as root) |

The `.venv` folder is mounted too, but Linux Python ignores a Windows venv; nothing in it is used.

Only the metric file, as in the course page: replace the last part with
`python -m pytest tests/test_metrics_sql.py -q -p no:cacheprovider` → `6 passed`.

**See the results, not just "passed".** The tests only assert numbers. To look at the tables the
queries produce, run [`show_metrics.py`](show_metrics.py): it creates the tables, inserts the same
six made-up changes, two incidents and three test-run rows as the test, and prints every query.

```powershell
cd $AI
docker run --rm -v "${PWD}:/src" -v "C:\Workspace\aiops-training\heyjobs-labs\day29:/labs" -w /src python:3.12-slim `
  sh -c "pip install -q --root-user-action=ignore --disable-pip-version-check chdb && python /labs/show_metrics.py metrics"
```

Part of what it should print. **Not captured** (my container run was stopped, see "Checked on"):
the numbers are worked out by hand from the seeded rows and match what `tests/test_metrics_sql.py`
asserts (human median 15 h, AI median 9 h, mid has no clean change); the p90 values and the table
borders are my expectation of ClickHouse's `PrettyCompact` format and may look slightly different.

```
== lead_time_hours_by_author
┌─author_kind─┬─merged─┬─median_lead_h─┬─p90_lead_h─┐
│ ai          │      4 │             9 │       11.4 │
│ human       │      2 │            15 │         19 │
└─────────────┴────────┴───────────────┴────────────┘

== cost_per_accepted_change
┌─model_tier─┬─merged─┬─spend_usd─┬─usd_per_merged_change─┬─usd_per_clean_change─┐
│ frontier   │      1 │         2 │                     2 │                    2 │
│ mid        │      2 │         1 │                   0.5 │                 ᴺᵁᴸᴸ │
│ small      │      1 │       0.1 │                   0.1 │                  0.1 │
└────────────┴────────┴───────────┴───────────────────────┴──────────────────────┘
```

Read `mid`: cheapest per merged change after `small`, but **both** of its changes were reworked, so
its cost per *clean* change is undefined (NULL): it never produced one. That's the whole argument
for outcome metrics in one row. (Made-up data: 6 rows prove the SQL, not anything about AI.)

Where the real rows would come from (from the SQL file's comment): Forgejo webhooks (PR opened,
reviewed, merged), CI results (first pass, coverage), the gateway's usage log (cost, tokens), the
incident tool (Day 20's Keep). That's homework 2.

## Step 7. A map of `ai-devex`

| Folder | What it is | Day | Runs on Windows? |
|---|---|---|---|
| `lib/`, `gateway/` | the gateway client, "ask N models" | 29 | yes |
| `metrics/` | outcome tables + queries | 29 | in a Linux container (chdb) |
| `sandbox/` | `check_job.py`: lint an agent-sandbox Job + NetworkPolicy | 30 | yes |
| `skills/` | `check_skills.py`: lint a skills registry, find unused skills | 30 | yes (mind the BOM, Day 30) |
| `specs/` | spec template + `check_spec.py` | 31 | yes (mind the BOM) |
| `evals/` | 5 tasks, deterministic checks, mock models | 31 | yes |
| `decision/` | flaky-test triage: dataset, heuristic + Jev backends, thresholds | 31 | yes (mind encodings) |
| `incident-to-pr/` | alert → triage → fix → measure → PR → reviewer → human gate | 32 | yes (slow if Trivy is on PATH) |
| `tests/` | 46 tests for all of it | all | 39 on Windows, 46 in Linux |

---

# Part D: Clean up

```powershell
Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_API_KEY, Env:\LLM_BASE_URL -ErrorAction SilentlyContinue
deactivate                                   # leave the venv (only if it's active)
# stop fake_gateway.py: Ctrl+C in its window
```

**Keep `$HOME\aidevex-work`**: Days 30–32 use it. When you've finished Day 32:
`Remove-Item -Recurse -Force $HOME\aidevex-work`. The `python:3.12-slim` image can stay (Day 9
used it too); `docker image rm python:3.12-slim` if you want the space back.

If you ran anything inside the **course** folder instead of the copy: `git -C
C:\Workspace\aiops-training status` shows what was left (`.venv`, `__pycache__`, `.pytest_cache`
and `out\` are git-ignored, so it should be clean).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `pip install -r requirements.txt`: `ResolutionImpossible` ... `chdb-core` | chdb has no Windows wheel; pip installs nothing at all | `pip install pytest pytest-cov pyyaml`; run ClickHouse tests in the container (Step 6) |
| `1 skipped` for `test_metrics_sql.py` | no chdb in the Windows venv | expected; 6 tests run in Linux |
| `test_guardrail_stops_an_agent_that_edits_tests` fails with `tests\\test_pricing.py` in the message | the test expects `/`, Windows paths have `\` | expected on Windows; the guardrail itself worked. Passes in Linux |
| Tests or the pipeline take minutes | `measure.py` runs `trivy fs` on every measurement when `trivy` is on PATH | for this window: `$env:PATH = ($env:PATH -split ';' \| Where-Object { $_ -notlike '*WinGet\Links*' }) -join ';'` (hides everything winget linked, jq too, until you close the window) |
| `python3: The term 'python3' is not recognized` (or the Microsoft Store opens) | no `python3` on Windows | `python` or `py -3` |
| `Activate.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `ERROR: no API key: export OPENROUTER_API_KEY` | not set in **this** window | `$env:OPENROUTER_API_KEY = ...` (Step 4 fake, Step 5 real) |
| `cannot reach http://127.0.0.1:8099/v1: [WinError 10061]` | `fake_gateway.py` isn't running | start it in a second window |
| `HTTP 401 from https://openrouter.ai/api/v1` | wrong/expired key, or the fake key went to the real gateway | check which URL: `$env:LLM_BASE_URL`; re-enter the key |
| ask.py talks to the fake server when you wanted the real one | `$env:LLM_BASE_URL` still set from earlier | `Remove-Item Env:\LLM_BASE_URL` |
| `cost=n/a` | the server sent no `usage.cost` | look up the gateway's usage/cost option, or compute from tokens × price |
| docker: `Variable reference is not valid. ':' was not followed by...` | `"$PWD:/src"` | `"${PWD}:/src"` |
| container: `file or directory not found: tests` / pipeline tests fail with `measure.py` errors | mounted only `ai-devex`, so `capstone/measure` is missing | mount `$HOME\aidevex-work` (the parent of both) as in Step 6 |
| `new-workcopy.ps1`: `... already exists` | a copy is there | use it, or `-Force` to start over (loses your edits) |

---

# Part F: Cheat sheet

```powershell
# one-time: working copy + venv (no chdb on Windows)
C:\Workspace\aiops-training\heyjobs-labs\day29\new-workcopy.ps1
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1

# tests: Windows (39 pass, 1 fail by path separator, 1 skip) and Linux (46 pass)
python -m pytest tests -q
cd $HOME\aidevex-work; docker run --rm -v "${PWD}:/src" -w /src/day-29-ai-tools-foundations/ai-devex python:3.12-slim sh -c "pip install -q -r requirements.txt && python -m pytest tests -q -p no:cacheprovider"

# fake gateway (window 2) + ask
python C:\Workspace\aiops-training\heyjobs-labs\day29\fake_gateway.py
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'
python gateway\ask.py "question" --model fake/careful --model fake/sloppy --base-url http://127.0.0.1:8099/v1

# real gateway (costs money)
$env:OPENROUTER_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "OpenRouter API key" -AsSecureString)).Password
(Invoke-RestMethod https://openrouter.ai/api/v1/models).data | Select-Object -First 30 id
python gateway\ask.py "question" --model <slug-a> --model <slug-b>
Remove-Item Env:\OPENROUTER_API_KEY

# metrics queries, printed (Linux container)
docker run --rm -v "${PWD}:/src" -v "C:\Workspace\aiops-training\heyjobs-labs\day29:/labs" -w /src python:3.12-slim sh -c "pip install -q chdb && python /labs/show_metrics.py metrics"

# Bash ↔ PowerShell
#   python3 ↔ python      . .venv/bin/activate ↔ .\.venv\Scripts\Activate.ps1
#   export K=v ↔ $env:K = 'v'      unset K ↔ Remove-Item Env:\K
#   curl -s URL | jq -r '.data[].id' ↔ (Invoke-RestMethod URL).data.id
```
