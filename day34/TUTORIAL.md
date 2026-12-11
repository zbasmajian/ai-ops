# Day 34 tutorial: building an agent harness (hand-rolled versus Google ADK)

## Purpose

An "AI agent" in a company is mostly not the model: it's the **harness** around it. That's the
loop that calls the model, runs the tools it asks for, and decides when to stop. The harness also
enforces budgets and timeouts, survives a 429 or a malformed reply, resumes after the pod is
OOM-killed, never opens two pull requests, and waits for a human before anything irreversible.
Today's job raises the test coverage of 100+ repositories, one Kubernetes Job per repository, and
opens a PR for each. It's written twice: once as a loop you write yourself, once with Google's
Agent Development Kit (ADK). A scripted mock stands in for the model, so it all runs offline and
for free. The point is to see **which of the 18 failure cases a framework takes off your hands and
which stay yours**. Afterwards you can read an agent loop and list what it's missing, run a
fan-out of agent Jobs with chaos injected, and argue "framework or not" with line counts instead
of opinions.

Learning objectives:

- explain the agent loop (model → tool call → result → model ...) and the ways a naive one fails
- name the 18 concerns (`C01`–`C18`) and find each one in both engines' code
- run both engines as worker processes with injected faults, and read their `RESULT` lines
- understand the fan-out orchestrator: one Job per repo, concurrency cap, retries with a budget, a ledger
- run the course's test suite in a Linux container from PowerShell, and know why it can't run natively on Windows
- connect a real model later, safely (session-only keys, cost limits)

A step-by-step walkthrough from zero. Homework answers: [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My notes: [`LEARNING.md`](LEARNING.md).

**Checked on 2026-12-11, and what that means.** I read all the code and tests, and converted every
command to Windows PowerShell 5.1. I **ran nothing** for Day 34. The machine was shared with other
jobs that day, and Docker/memory were too tight for the ADK install plus a 4-minute, 75-test suite.
The test count (75 in the README: about 50 test functions, several parametrised)
and all outputs below are **the course's**, quoted from its README and course page, and marked
*course capture* or *expected*. Two things from reading the code are certain, though: the suite
cannot run natively on Windows. `tests/fake_kubectl.py` imports `fcntl` (Linux/macOS only), and
`adk/run_repo.py` calls `loop.add_signal_handler(...)`, which raises `NotImplementedError` on
Windows. So everything runs in a Linux container here. Nothing touches the cluster unless you
run Step 8 yourself.

**Time:** about 3 hours. **Cost:** nothing with the mock model. A real model costs money (Step 9).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A build context and an image](#step-1-image)
  - [Step 2. The naive loop, and why it breaks](#step-2-naive-loop)
  - [Step 3. The hand-rolled harness, concern by concern](#step-3-hand-rolled)
  - [Step 4. One worker, the way a Job runs it](#step-4-one-worker)
  - [Step 5. The same agent with ADK](#step-5-adk)
  - [Step 6. The fan-out orchestrator](#step-6-orchestrator)
  - [Step 7. The tests and the concern counter](#step-7-tests)
  - [Step 8. Optional: on the kind cluster](#step-8-kind)
  - [Step 9. Optional: a real model](#step-9-real-model)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop with ~3 GB free for this day (the image is `python:3.12-slim` + git + google-adk).
- The course folder `C:\Workspace\aiops-training\day-34-agent-harness-adk\agent-harness-adk`, and
  `C:\Workspace\aiops-training\capstone\gen\generate.py` (the workers stamp out fake repositories with it).
- Read the Day 34 course page first; this tutorial is the hands-on part.

## A1. Why a container, not a venv, today

| Problem on Windows | Where | Effect |
|---|---|---|
| `import fcntl` | `tests/fake_kubectl.py` (the fake cluster the orchestrator tests use) | `ModuleNotFoundError: No module named 'fcntl'`: all orchestrator tests fail |
| `loop.add_signal_handler(signal.SIGTERM, ...)` | `adk/run_repo.py` | `NotImplementedError` on Windows' event loop: every ADK worker run crashes |
| `start_new_session=True`, SIGTERM forwarding | `fake_kubectl.py` | POSIX process groups |
| `run-on-kind.sh` | Bash | in PowerShell, `bash` = WSL |

The real thing runs in Linux pods anyway, so a Linux container is also the honest test.

---

# Part B: The ideas

## B1. The agent loop

```
 history = [task]
 loop:
   reply = model(history, tool schemas)        ← costs money, may 429, may return garbage
   if reply has no tool call: stop             ← who decides "done"? the model. Can you trust it?
   result = run the tool it named(args)        ← may not exist, may hang, may crash, may be irreversible
   history += [reply, result]                  ← grows every turn: context limit, cost
```

Everything interesting is in the comments. The course catalogues **18 concerns**; each appears in
the code between `# >> Cnn name` and `# << Cnn` markers, so `tools/count_concerns.py` can count
the lines each one costs in each engine:

| | Concern | | Concern |
|---|---|---|---|
| C01 | concurrency, rate limits and backoff | C10 | timeouts per step and per job |
| C02 | idempotent job creation | C11 | partial failures: record, move on |
| C03 | TTL and cleanup | C12 | checkpoint, resume and session persistence |
| C04 | eviction, OOM and preemption | C13 | fan-in aggregation |
| C05 | retry with a budget and exponential backoff | C14 | PR and branch dedup |
| C06 | loop termination | C15 | sandbox isolation and secrets |
| C07 | tool dispatch, tool errors, malformed output | C16 | structured logging and tracing |
| C08 | context growth and compaction | C17 | human approval |
| C09 | token and cost budgets | C18 | graceful cancellation |

## B2. Three layers

```
 fanout/orchestrator.py   ONE process, kubectl only: 1 Job per repo, cap, retries, ledger, summary   (yours in both engines)
        │ kubectl apply Job
        ▼
 worker (one per repo)    hand_rolled/agent_loop.py   OR   adk/run_repo.py (+ pipeline.py, tools.py, models.py)
        │ calls
        ▼
 common/                  repo_tools (pytest+coverage, safe file writer, git, FileForge), mock_llm, faults, approval
```

Worker contract (both engines): environment in (`REPO_NAME`, `TARGET_COVERAGE`, `MAX_STEPS`,
`BUDGET_USD`, `CHAOS`, `LLM_MODE`, ...), one line `RESULT {json}` on stdout, JSON logs on stderr,
exit codes `0` finished (see `status`), `75` retry later, `137` killed (OOM), `143` cancelled, `1` crash.

## B3. The mock model

`common/mock_llm.py: decide(role, history, target, faults)` is a **rule-based policy**, not a model:
run tests → write tests for the least-covered functions → run tests → ... → commit → open PR. Faults
(`CHAOS`) make it misbehave like real models do: `stuck` (repeats itself), `bad_test`,
`bad_tool` (typo'd tool name), `malformed_json`, `malformed_args`, plus process faults
`rate_limit:N`, `oom@K`, `crash@K`, `hang`, `die_at_test@K`. Price: a made-up
`PRICE_PER_1K_TOKENS = 0.002`. Only the arithmetic matters.

---

# Part C: The walkthrough

## Step 1. Image

The course's `Dockerfile` builds from the **repository root** (it needs `capstone/gen` too). The
root holds every day's files (and a `cosign.key`), so instead give Docker a small build context with
just the two folders it needs:

```powershell
$ctx = "$env:TEMP\d34-ctx"
Remove-Item -Recurse -Force $ctx -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force "$ctx\capstone" | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-34-agent-harness-adk "$ctx\"
Copy-Item -Recurse C:\Workspace\aiops-training\capstone\gen "$ctx\capstone\"
docker build -f "$ctx\day-34-agent-harness-adk\agent-harness-adk\Dockerfile" -t agent-harness:dev $ctx
```

| Piece | Meaning |
|---|---|
| `$ctx = "$env:TEMP\d34-ctx"` | a scratch folder for the build context |
| `Copy-Item -Recurse ... "$ctx\"` | copy the day folder and `capstone\gen` with the same relative layout the Dockerfile expects |
| `docker build -f <Dockerfile> -t agent-harness:dev $ctx` | build with that Dockerfile, name the image `agent-harness:dev`, send only `$ctx` to Docker |

The Dockerfile, line by line:

```dockerfile
FROM python:3.12-slim
RUN apt-get update && apt-get install -y --no-install-recommends git && rm -rf /var/lib/apt/lists/*   # the tools commit with git
WORKDIR /app
COPY day-34-agent-harness-adk/agent-harness-adk/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt      # google-adk==2.13.0, pytest, pytest-cov (pinned)
COPY capstone/gen /capstone/gen                         # the fake-repo generator
COPY day-34-agent-harness-adk/agent-harness-adk/ /app/  # the harness, tests included
ENV PYTHONPATH=/app PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1 GEN_SCRIPT=/capstone/gen/generate.py
USER 10001                                              # not root: the Job manifest also demands it
CMD ["python", "-m", "hand_rolled.agent_loop"]          # default: the hand-rolled worker
```

Requirements copied **before** the code = the slow `pip install` layer is cached; editing code
rebuilds only the last `COPY`. Expect a few minutes the first time (google-adk pulls many packages).

A shortcut for the rest of the day (paste it in each new window):

```powershell
function AH { docker run --rm -e PYTHONDONTWRITEBYTECODE=1 @args }
```

## Step 2. Naive loop

File: `hand_rolled/naive_loop.py`: the loop everyone writes first.

```python
def naive_run(repo_dir, llm, repo, target=80.0):
    tools = {"run_tests": ..., "write_test_file": ..., "git_commit": ..., "open_pr": ...}
    history = [{"role": "user", "text": f"Raise test coverage of repo={repo} to {target}%."}]
    while True:                                   # no step limit (C06), no budget (C09), no deadline (C10)
        reply = llm.complete(history, [])         # a 429 raises and kills the run (C01)
        history.append({...})                     # grows forever (C08), never saved (C12)
        if not reply.calls:
            return reply.text                     # a malformed reply has no calls -> looks like SUCCESS (C07)
        call = reply.calls[0]
        history.append({"role": "tool", "name": call.name,
                        "result": tools[call.name](**call.args)})   # unknown name -> KeyError; bad args -> TypeError (C07)
```

`tests/test_naive_loop.py` runs its "bad days": a good day works; `bad_tool`, `malformed_args`
and `rate_limit` crash it; `malformed_json` "succeeds" with nothing done; `stuck` never returns (the
test gives it a timeout). Run just those tests:

```powershell
AH agent-harness:dev python -m pytest tests/test_naive_loop.py -q -p no:cacheprovider
#  expected: all pass (they assert that the naive loop FAILS in those ways)
```

`-p no:cacheprovider`: pytest would like to write `.pytest_cache` in `/app`, which user 10001 may
not write to; this just switches that off.

## Step 3. Hand-rolled

File: `hand_rolled/agent_loop.py`. Read it as the catalogue. The main pieces:

| Concern | Code | What it does |
|---|---|---|
| C07 tools | `TOOLS = [...]` JSON schemas; `dispatch()` | unknown tool → an error **message to the model**, not a crash; `TypeError` → "bad arguments"; any tool exception → message; results capped at 8000 chars |
| C17 approval | inside `dispatch`, before `open_pr` | `approval(mode, repo)`: `auto`, `deny`, or `file:PATH` (a file listing approved repos) |
| C10 timeouts | `with_timeout(fn, step_timeout_s)` + `deadline` | a hung tool is abandoned after `STEP_TIMEOUT_S`; the whole run stops at `JOB_DEADLINE_S` |
| C12 resume | `save_state` (atomic: write `.tmp`, then `os.replace`) after every step; `load_state` at start | a restarted Job continues at the step it died on; a half-finished tool call is dropped from history |
| C08 compaction | `compact(history, CONTEXT_TOKENS)` | old tool results replaced with `{"elided": true}`, only the newest `run_tests` kept whole |
| C06 termination | `max_steps`; 3 identical non-test calls in a row → `stuck_loop`; coverage not rising for 3 test runs → `no_progress` | the model doesn't get to loop forever |
| C09 budget | `st.spent += reply.cost`; stop at `BUDGET_USD` | `budget_exhausted` |
| C01 backoff | `call_with_backoff` in `llm.py` | 429/network → exponential backoff with jitter, honours `Retry-After`; after 6 tries → exit 75 (retry the Job later) |
| C18 cancel | `signal.signal(SIGTERM, ...)` sets a flag | `kubectl delete job` → finishes the step, saves, exits 143 |
| C16 logging | `log(cfg, event, **kv)` | one JSON object per line on stderr with run, repo, attempt |

The loop body (abridged):

```python
while status is None:
    if cancelled: status = "cancelled"            # C18
    elif st.step >= cfg.max_steps: status = "max_steps"        # C06
    elif st.spent >= cfg.budget_usd: status = "budget_exhausted"  # C09
    elif time.monotonic() > deadline: status = "deadline"     # C10
    if status: break
    reply = call_with_backoff(llm, compact(st.history, cfg.context_tokens), TOOLS)   # C01, C08
    ...                                                       # C07: 3 malformed replies -> "malformed_output"
    result = dispatch(cfg, tools, call)                       # C07, C10, C17
    ...                                                       # C06: stuck_loop / no_progress
    save_state(cfg, st)                                       # C12
```

## Step 4. One worker

Run the hand-rolled worker for one repository, exactly as a Job would: environment in, `RESULT` out.
Each `-e NAME=value` is one environment variable inside the container:

```powershell
AH -e REPO_NAME=billing-py-001 -e WORK_DIR=/tmp/ah/work -e STATE_DIR=/tmp/ah/state -e FORGE_DIR=/tmp/ah/forge `
   agent-harness:dev python -m hand_rolled.agent_loop
#  stderr: {"ts": ..., "run": "local", "repo": "billing-py-001", "attempt": 1, "event": "start", "resumed": false, "step": 0}
#          {"ts": ..., "event": "step", "n": 1, "tool": "run_tests", "ok": true, "cost": 0.0003}
#          ...
#  stdout: RESULT {"repo": "billing-py-001", "status": "succeeded", "coverage_before": 2x.x, "coverage_after": 8x.x,
#                  "steps": ..., "cost_usd": ..., "pr": "...", "resumed": false, "attempt": 1}        (expected shape)
```

| Piece | Meaning |
|---|---|
| `` ` `` at the end of line 1 | PowerShell line continuation (Bash `\`) |
| `-e REPO_NAME=billing-py-001` | which repo to work on; the worker stamps it from a seed with `capstone/gen/generate.py` into `WORK_DIR` |
| `STATE_DIR` | where the checkpoint (`billing-py-001.json`) goes |
| `FORGE_DIR` | the fake forge: PRs are JSON files there (`FileForge`) |
| `python -m hand_rolled.agent_loop` | the worker; replace with `adk.run_repo` for the ADK engine |

Bash's `export A=... B=...` then `python ...` becomes `-e` flags here, because the variables must
exist *inside* the container. (In a plain PowerShell window it would be `$env:REPO_NAME = '...'`.)

Inject faults (the same `CHAOS` syntax the orchestrator uses):

```powershell
AH -e REPO_NAME=billing-py-001 -e CHAOS=billing-py-001:stuck -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f `
   agent-harness:dev python -m hand_rolled.agent_loop
#  expected: RESULT {... "status": "stuck_loop", ... "pr": null ...}
AH -e REPO_NAME=billing-py-001 -e CHAOS=billing-py-001:rate_limit:3+bad_tool -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f `
   agent-harness:dev python -m hand_rolled.agent_loop
#  expected: "status": "succeeded"  (backoff absorbed three 429s; the typo'd tool name became a message)
```

**Resume after a kill.** `die_at_test@2` kills the worker (exit 137) on its 2nd test run, once. To
see the resume, the state must survive between two containers, so mount a folder:

```powershell
New-Item -ItemType Directory -Force "$env:TEMP\ah" | Out-Null
$common = '-e','REPO_NAME=billing-py-001','-e','CHAOS=billing-py-001:die_at_test@2','-e','WORK_DIR=/data/work','-e','STATE_DIR=/data/state','-e','FORGE_DIR=/data/forge','-v',"$env:TEMP\ah:/data"
AH @common agent-harness:dev python -m hand_rolled.agent_loop; "exit code: $LASTEXITCODE"     # 137
AH @common agent-harness:dev python -m hand_rolled.agent_loop; "exit code: $LASTEXITCODE"     # 0, RESULT ... "resumed": true
```

`$common = '-e','...'` is an **array** of arguments; `@common` "splats" it, so each element becomes
one argument. `$LASTEXITCODE` is the exit code of the last program. (If the second run says
permission denied writing `/data`, add `--user root` to that `AH` call: the image runs as user 10001
and Docker Desktop mounts may not be writable for it.)

## Step 5. ADK

Files: `adk/pipeline.py` (the agent tree), `adk/tools.py` (plain functions, ADK builds the schemas
from signature + docstring), `adk/models.py` (stub model + a `Resilient` wrapper), `adk/run_repo.py`
(the worker: Runner, SQLite sessions, resume).

```
coverage_pipeline (SequentialAgent)
 ├─ analyzer  (LlmAgent, tools: run_tests)                        "measure the baseline"
 ├─ improve_loop (LoopAgent, max_iterations=8)
 │   ├─ improver (LlmAgent, tools: run_tests, read_file, write_test_file)
 │   └─ gate (CoverageGate: BaseAgent)  ← YOU decide done/stuck; it escalates to end the loop   (C06)
 └─ publisher (LlmAgent, tools: git_commit, open_pr)
       before_agent_callback = skip_if_not_ready   ← no PR unless status == succeeded
       before_tool_callback  = approval_gate       ← human approval before open_pr           (C17)
every LlmAgent: before_model_callback=budget_guard (C09), after_model_callback=count_cost, on_tool_error_callback=tool_errors (C07)
App(..., resumability_config=ResumabilityConfig(is_resumable=True), plugins=[ContextFilterPlugin(keep_newest_test_run)])   (C12, C08)
```

What ADK took over, and what it didn't (from the code):

| ADK gives you | Still yours |
|---|---|
| the model/tool loop, tool schemas from Python signatures | when to stop (`CoverageGate`) |
| sessions in SQLite (`SqliteSessionService`), resume by `invocation_id` | the budget arithmetic, the approval policy |
| a `max_llm_calls` cap (`RunConfig`) | retries on model errors: ADK does **not** retry a failing model call inside an agent tree; `Resilient` wraps it |
| a context filter hook | *what* to drop from context |
| an `abort_signal` | wiring SIGTERM and the deadline to it |

`tests/test_adk_units.py` pins those claims against `google-adk==2.13.0`: e.g.
`test_a_model_error_propagates_and_the_agent_does_not_retry_it`,
`test_tool_arguments_are_not_type_checked`, `test_templated_agents_warn_that_they_are_deprecated`.
That's the course's way of "testing the docs against the pinned version".

Run the ADK worker the same way (Step 4, other module):

```powershell
AH -e REPO_NAME=billing-py-001 -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f agent-harness:dev python -m adk.run_repo
#  expected: RESULT {... "status": "succeeded" ...}; with CHAOS=...:stuck -> "no_progress" (the gate decides, not stuck_loop)
```

`ParallelAgent` demo (several repos' coverage in one process; not how you'd do 100):

```powershell
AH agent-harness:dev python -m adk.parallel_batch 3
```

## Step 6. Orchestrator

File: `fanout/orchestrator.py`: needs only `kubectl` (or `$KUBECTL`, which the tests point at a fake).

| Concern | How |
|---|---|
| C02 idempotent creation | deterministic Job names per (run, repo, attempt); an existing Job is **adopted**, not duplicated |
| C05 retries with a budget | retry exit codes 75/137/143, at most `max_attempts=3` per repo and `retry_fraction=0.3` of the run overall |
| C11 partial failure | a repo that keeps crashing is recorded as failed; the run goes on. Exit code from `max_failed_fraction` |
| C13 fan-in | every result → one line in the ledger (`results-<run>.jsonl`); rerun with the same ledger starts nothing new |
| C03 TTL | `ttlSecondsAfterFinished` on each Job |
| C04 OOM | exit 137 read back as `OOMKilled` → retried once |
| C15 sandbox | the Job manifest: non-root, read-only root FS, drop ALL caps, no service-account token, CPU/memory limits, `activeDeadlineSeconds`, `backoffLimit: 0` (the orchestrator retries, not Kubernetes) |
| C09 global budget | `--budget-usd`: remaining repos are skipped, picked up by a rerun |

The summary it prints (course capture, 12 repos, hand-rolled, 5 repos with chaos):

```
{ "run_id": "h1", "repos": 12, "finished": 12, "by_status": { "succeeded": 11, "stuck_loop": 1 },
  "retries": 2, "failed": [], "prs_opened": 11, "duplicate_prs": 0,
  "avg_coverage_before": 27.6, "avg_coverage_after": 80.7, "cost_usd": 0.7237 }
```

## Step 7. Tests

```powershell
AH agent-harness:dev python -m pytest tests -q -p no:cacheprovider
#  course: "about 4 minutes; 75 tests, real worker processes, fake kubectl"
AH agent-harness:dev python tools/count_concerns.py
#  the per-concern line counts: hand_rolled / adk / shared, as in the Day 34 page
```

The image runs the tests from `/app` (copied in at build time). After you **change code** (the
homework), rebuild (Step 1's `docker build`), or mount your working copy over `/app`:

```powershell
$wc = "$HOME\day34-hw\agent-harness-adk"          # your copy (Homework)
AH --user root -v "${wc}:/app" agent-harness:dev python -m pytest tests -q -p no:cacheprovider
```

`--user root` because the mounted folder may not be writable for user 10001 (pytest's `tmp_path`
is under `/tmp`, so it's only needed if something writes into `/app`).

| Test file | What it proves |
|---|---|
| `test_naive_loop.py` | the naive loop's bad days |
| `test_tools.py` | baseline coverage measured; unsafe writes refused (`..`, non-test paths); branch names checked; `open_pr` idempotent |
| `test_engines.py` | both engines × every fault: clean run, recoverable faults, stuck, budget, step limit, hang, approval, resume after kill, OOM, compaction, unending 429 = exit 75 |
| `test_adk_units.py` | what ADK 2.13.0 actually does (and doesn't) |
| `test_orchestrator.py` | cap respected, locked-down manifest, rerun = no-op, adoption, OOM retry, partial failure, retry budget, API throttling, global budget, SIGTERM |
| `test_concerns.py` | all of C01–C18 present, markers balanced; the ParallelAgent demo |

## Step 8. kind

`run-on-kind.sh` refuses any context but `kind-ai-ops-training`, uses its own namespace
`agent-harness`, builds the image, `kind load`s it, creates `/var/ah-state` on the node (a hostPath
for checkpoints) and runs the orchestrator **on your laptop** against the cluster. PowerShell
version (not run by me: the cluster was shared that day):

```powershell
if ((kubectl config current-context) -ne 'kind-ai-ops-training') { throw 'wrong kubectl context' }
kind load docker-image agent-harness:dev --name ai-ops-training           # the image from Step 1
kubectl create namespace agent-harness
docker exec ai-ops-training-control-plane sh -c 'mkdir -p /var/ah-state && chmod 777 /var/ah-state'
cd C:\Workspace\aiops-training\day-34-agent-harness-adk\agent-harness-adk
$env:PYTHONPATH = '.'; $RUN_ID = Get-Date -Format HHmmss
python -m fanout.orchestrator --engine hand --count 12 --concurrency 6 --namespace agent-harness --run-id $RUN_ID `
  --ledger "$env:TEMP\results-$RUN_ID.jsonl" --state-hostpath /var/ah-state --poll 2 `
  --chaos 'billing-py-001:oom@1,booking-py-002:stuck,catalog-py-003:rate_limit:3,csv-importer-py-004:malformed_json+bad_test,inventory-py-005:crash@1'
kubectl -n agent-harness get jobs
```

| Piece | Meaning |
|---|---|
| `if (...) { throw ... }` | the script's safety check, in PowerShell |
| `kind load docker-image` | copy the local image into the kind node (no registry needed). If it fails with `content digest ... not found` (Day 10's multi-platform problem), `docker save agent-harness:dev -o $env:TEMP\ah.tar` then `kind load image-archive $env:TEMP\ah.tar --name ai-ops-training` |
| `docker exec ... mkdir /var/ah-state` | the hostPath directory on the node (single quotes: run by the node's `sh`) |
| `Get-Date -Format HHmmss` | Bash `$(date +%H%M%S)` |
| `--chaos '...'` | single quotes; no `"` inside, so nothing is stripped |
| ledger in `$env:TEMP` | don't write results into the course folder |

The orchestrator itself runs fine on Windows Python (stdlib + `kubectl`). With 12 repos ×
192–768 MiB per Job and concurrency 6, expect up to ~4.5 GB requested at peak: lower
`--concurrency` on an 8 GB Docker. Clean up: `kubectl delete namespace agent-harness` and
`docker exec ai-ops-training-control-plane rm -rf /var/ah-state`.

## Step 9. Real model

Not run. Not tested by the course either ("Not tested: a real model"). Two paths in the code:

- **Hand-rolled** → `HttpLLM` (any OpenAI-compatible `/chat/completions`): needs `LLM_BASE_URL`, `LLM_API_KEY`, `LLM_MODE` ≠ `mock`, `LLM_MODEL`.
- **ADK** → `build_model`: a `gemini*` model name uses Gemini (needs `GOOGLE_API_KEY`); anything else goes through LiteLLM with `LLM_BASE_URL`.

Set the key for **this window only**, never in a file, and pass it into the container by name:

```powershell
$env:LLM_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "LLM API key" -AsSecureString)).Password
AH -e LLM_API_KEY -e LLM_BASE_URL=https://api.example.com/v1 -e LLM_MODE=http -e LLM_MODEL=<model> `
   -e BUDGET_USD=0.25 -e MAX_STEPS=30 -e REPO_NAME=billing-py-001 -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f `
   agent-harness:dev python -m hand_rolled.agent_loop
Remove-Item Env:\LLM_API_KEY
```

`-e LLM_API_KEY` with no `=value` copies the variable from this window, so the key never appears in
the command line or history. **Cost:** the harness's `BUDGET_USD` uses the *mock's* made-up price
(`PRICE_PER_1K_TOKENS`), not your provider's, so it is **not** a real spending limit. Set a hard
limit in the provider's console, and start with one repository.

---

# Part D: Clean up

```powershell
docker image rm agent-harness:dev
Remove-Item -Recurse -Force "$env:TEMP\d34-ctx", "$env:TEMP\ah" -ErrorAction SilentlyContinue
Remove-Item Env:\PYTHONPATH -ErrorAction SilentlyContinue
# only if you did Step 8:
kubectl delete namespace agent-harness
docker exec ai-ops-training-control-plane rm -rf /var/ah-state
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `ModuleNotFoundError: No module named 'fcntl'` | running the tests natively on Windows | run them in the container (Step 7) |
| `NotImplementedError` from `add_signal_handler` | `adk.run_repo` natively on Windows | container |
| `FileNotFoundError ... capstone/gen/generate.py` | the build context lacks `capstone\gen`, or `GEN_SCRIPT` wrong | Step 1 copies it; in the image `GEN_SCRIPT=/capstone/gen/generate.py` |
| `PermissionError` writing `/app/...` or a mounted folder | the image runs as user 10001 | `-p no:cacheprovider`, or `--user root` for that run |
| `test_every_concern_in_the_catalogue...` fails after adding `C19` | the test expects exactly C01–C18 | extend the range in `tests/test_concerns.py` (Homework 1) |
| `RESULT` shows `"status": "retryable"`, exit 75 | the model kept answering 429 | expected for `rate_limit:99`; the orchestrator retries it later |
| `kubectl context is not kind-...; refusing` / the `throw` | wrong context | `kubectl config use-context kind-ai-ops-training` |
| Jobs `Pending` on kind | not enough memory for the concurrency | lower `--concurrency` |
| `kind load`: `content digest ... not found` | multi-platform image | `docker save` + `kind load image-archive` (Step 8) |
| `docker build` very slow | sending a huge context (repo root) | use the small `$ctx` from Step 1 |

---

# Part F: Cheat sheet

```powershell
function AH { docker run --rm -e PYTHONDONTWRITEBYTECODE=1 @args }
docker build -f "$ctx\day-34-agent-harness-adk\agent-harness-adk\Dockerfile" -t agent-harness:dev $ctx
AH agent-harness:dev python -m pytest tests -q -p no:cacheprovider
AH agent-harness:dev python -m pytest tests/test_engines.py -q -p no:cacheprovider -k stuck
AH agent-harness:dev python tools/count_concerns.py
AH -e REPO_NAME=billing-py-001 -e CHAOS=billing-py-001:FAULT -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f agent-harness:dev python -m hand_rolled.agent_loop
#                                                                                                     ... or python -m adk.run_repo
# faults: stuck bad_test bad_tool malformed_json malformed_args rate_limit:N oom@K crash@K hang die_at_test@K  (join with +)
# exit codes: 0 done (see status) | 75 retry later | 137 killed/OOM | 143 cancelled | 1 crash
# PowerShell: $arr = '-e','A=1'; AH @arr ...   (splatting)    $LASTEXITCODE   backtick = line continuation
```
