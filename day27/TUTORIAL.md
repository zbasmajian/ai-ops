# Day 27 tutorial: durable workflows with Temporal

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Every company has a script that runs for hours or days (month-end billing, a data migration, an
onboarding sequence), and every company has restarted one from step 1 after it died in step 4,
emailing half the customers twice. Today you learn **durable execution**: a workflow engine
(Temporal) records every step's result on a server, so when your process dies the work continues
from exactly where it stopped, with retries, timeouts and waits of days handled by the platform
instead of hand-written loops and state files. You also learn where it fits next to CI: CI
*verifies and dispatches*, it never babysits a three-day job. Afterwards you can run a Temporal dev
server, write and test a Python workflow, kill workers on purpose and prove nothing finished was
redone, approve or reject a batch with a signal, and trigger it from a pipeline without blocking a
runner.

Learning objectives:

- see exactly what a "resumable" script loses when it dies (state written too late, duplicate side effects);
- explain workflow vs activity, task queue, worker, event history, determinism;
- run the Temporal dev server (in kind, or in Docker) and the Python worker on the laptop;
- use retries, heartbeats, durable timers, signals, queries and compensation (saga);
- test a 72-hour workflow in seconds with the time-skipping test server;
- catch a non-determinism bug with replay before it reaches production;
- dispatch a workflow from CI and schedule it monthly.

**Checked on 2026-12-11** on Windows 10, Python 3.12.10, `temporalio` 1.35.0 (from
`requirements.txt`). **Really run today, outputs below are real:** the bad script
(`month_end.py`) killed in step 2, killed in step 4, and with the IRS always down; the course's
8 workflow tests (**8 passed in 57 s**, with the time-skipping test server that the SDK downloads
on first use); my Exercise 5 workflow tests (4 passed); the `datetime.now()` pitfall under the
test server (the real sandbox error is quoted in Step 9). **Not run:** no Temporal dev server
(neither in kind nor in Docker: the image pull was stopped because the machine ran low on memory,
and the cluster was shared with other work), so the worker/starter/CLI/UI outputs are marked
*expected (not run)*; the Helm install; the dispatch job; the two-cluster detour.

**All commands are for Windows PowerShell 5.1.** Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd`.

**Time:** about 3 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The bad script](#step-1-the-bad-script)
  - [Step 2. The Python project, file by file](#step-2-the-python-project)
  - [Step 3. Tests first: 72 hours in a minute](#step-3-tests)
  - [Step 4. A Temporal server (dev server)](#step-4-a-temporal-server)
  - [Step 5. The CLI](#step-5-the-cli)
  - [Step 6. Workers and a first run](#step-6-workers-and-a-first-run)
  - [Step 7. Kill things on purpose](#step-7-kill-things)
  - [Step 8. Signals, queries, compensation](#step-8-signals)
  - [Step 9. Determinism and replay](#step-9-determinism)
  - [Step 10. Workers in kind](#step-10-workers-in-kind)
  - [Step 11. CI dispatches, Temporal runs](#step-11-ci-dispatch)
  - [Step 12. The production install (Helm), on paper](#step-12-helm)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Python 3.12 (`python --version`), Docker Desktop, the kind cluster from Day 7, `kubectl`.
- Day 10's Forgejo + runner only for Step 11.

## A1. Memory

Temporal's dev server is small: the course's `devserver.yaml` requests **256 Mi** (limit 768 Mi),
and each Python worker uses ~100–150 MB on the laptop. The heavy option is the **Helm install**
(Step 12: server + web + admin tools + a Postgres you must provide). Today:

1. If Appwrite from Day 26 is still installed, uninstall it first (`helm uninstall appwrite -n appwrite`): it's the big one.
2. The runner can stay at 0 until Step 11:
   `kubectl -n platform scale deploy/forgejo-runner --replicas=0`.
3. Nexus stays at 0.
4. Stopped kind clusters cost nothing; running ones do (Exercise 9 measures it).

## A2. The PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$env:STEP_SECONDS = "1"` before the command, not `STEP_SECONDS=1 python ...` | PowerShell has no "VAR=value command" prefix. `$env:` variables stay set in the window: remove with `Remove-Item Env:\STEP_SECONDS` |
| 2 | **Never** type JSON into a `temporal` argument (`--input '{"batch_id":"..."}'`) | Windows PowerShell 5.1 strips the inner `"` when it calls a program. Use `--input-file file.json`, or for a JSON string escape the quotes: `--input '\"alice\"'` (the `\"` survives as `"`) |
| 3 | `kubectl port-forward` blocks its window | run it in a **second PowerShell window** (or `Start-Process`), stop with Ctrl+C there |
| 4 | Save CLI JSON output with `[IO.File]::WriteAllText(...)`, not `>` | `>` in Windows PowerShell 5.1 writes **UTF-16**; Python's `json` then fails to read `history.json` |
| 5 | `python -m venv .venv; .\.venv\Scripts\Activate.ps1` | if blocked: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| 6 | Ctrl+C = graceful stop; `Stop-Process -Id N -Force` = `kill -9` | Exercise 1 and 2 need the hard kind |

---

# Part B: The ideas

## B1. Durable execution

A normal program keeps its progress **in memory**: kill the process, progress is gone. The bad
script tries to fix that with a state file, and Step 1 shows why that isn't enough. Temporal keeps
progress **on a server**, as an **event history**: "activity `generate_pdfs` scheduled", "...
completed with result 20", "timer started for 86400 s", "signal `approve` received". When a worker
dies, another worker **replays** the history through the workflow code to rebuild its state, and
carries on from the first thing that didn't complete.

## B2. The pieces

```
 starter / CLI / CI ──start──▶ Temporal server (frontend :7233, history, matching, + a database)
                                    │  task queue "enterprise-batch-queue"
                                    ▼  (workers POLL: outbound gRPC only)
                          worker 1, worker 2 ... (YOUR process: runs workflow + activity code)
                                    │
                                    └── activities call the outside world (DB, PDFs, IRS API, email)
```

| Word | Meaning |
|---|---|
| **Workflow** | the orchestration: which step, in which order, what to wait for. Must be **deterministic** (same history in → same decisions out) |
| **Activity** | one step that touches the world: may fail, be slow, use the clock/network. Retried by policy |
| **Worker** | your process; polls a **task queue**, runs workflow and activity code. Run 2+ |
| **Event history** | the server's record of everything that happened to one workflow run |
| **Signal / Query** | send data into a running workflow (approve) / read its state (stage) |
| **Timer** | `workflow.sleep(...)`: stored on the server; survives every restart |
| **Namespace** | isolation unit on the server (`default`, `enterprise`) with its own retention |

## B3. Temporal vs CI vs Job vs CronJob

| Use | When |
|---|---|
| **CI** (Forgejo Actions) | verify a commit: minutes, gate a merge, then stop |
| **Kubernetes Job** | one batch task, restartable from scratch, minutes to hours |
| **CronJob** | a Job on a schedule, idempotent |
| **Temporal** | many steps, hours to months, waits for humans/events, side effects that must not repeat, needs visibility |

CI's runner must never wait three days for a workflow: Step 11 **fires and forgets**.

---

# Part C: The walkthrough

## Step 1. The bad script

```powershell
cd C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal\bad-script
$env:STEP_SECONDS = "1"; $env:IRS_FAIL_RATE = "0"
python month_end.py BATCH-2026-11          # press Ctrl+C when you see "sent to customer-3"
```

| Piece | Meaning |
|---|---|
| `$env:STEP_SECONDS = "1"` | each step "works" for 1 s instead of 3 (environment variable read by the script) |
| `$env:IRS_FAIL_RATE = "0"` | the fake IRS call never fails (default 0.5: half the time) |
| `python month_end.py BATCH-2026-11` | run the five steps for this batch |

File `month_end.py`, the parts that matter:

```python
STATE = HERE / "state.json"            # progress lives in a local file next to the script
def main(batch):
    state = load_state()
    for step in STEPS:                  # verify_records, generate_pdfs, check_irs, email_customers, archive
        if step.__name__ in state["done"]:
            print(f"skipping {step.__name__} (already done)"); continue
        with_retry(step, batch)         # bare retry loop: 2**attempt seconds, retries EVERYTHING
        state["done"].append(step.__name__)
        save_state(state)               # written AFTER the step: a crash mid-step redoes the whole step
def email_customers(batch):
    for i in range(CUSTOMERS):
        with OUTBOX.open("a") as f: f.write(f"{batch} customer-{i + 1}\n")   # a side effect, no idempotency key
```

My run on 2026-12-11, killed hard (`Stop-Process -Force`, like `kill -9`) during step 2:

```
running generate_pdfs
  step 2: generating PDFs (8 x 1.0s)
    pdf 1/8 ... pdf 5/8                     ← killed here
state: {"done": ["verify_records"]}
restart:
skipping verify_records (already done)
running generate_pdfs
    pdf 1/8                                 ← five finished PDFs are made AGAIN
```

Killed during step 4, then restarted to the end:

```
state.json : {"done": ["verify_records", "generate_pdfs", "check_irs"]}
outbox.log : 3 lines (customers 1 to 3 were emailed)
restart    : skipping ×3, running email_customers, sent to customer-1 ... customer-8, archive, batch complete
duplicates :
  Count Name
      2 BATCH-2026-11 customer-1
      2 BATCH-2026-11 customer-2
      2 BATCH-2026-11 customer-3
```

The duplicate check, PowerShell style (Bash: `sort outbox.log | uniq -d`):

```powershell
Get-Content outbox.log | Group-Object | Where-Object Count -gt 1 | Select-Object Count, Name
```

`Group-Object` counts identical lines; `Where-Object Count -gt 1` keeps the ones seen twice.

And with the IRS always down (`$env:IRS_FAIL_RATE = "1"`, `STEP_SECONDS = "0.1"`), real output:

```
  check_irs failed (IRS API timed out); sleeping 1s then retrying
  ... 2s ... 4s ... 8s ...
  check_irs failed (IRS API timed out); sleeping 16s then retrying
RuntimeError: check_irs failed after 5 attempts         ← after 55 s; the process exits 1, nobody is told
state.json: {"done": ["verify_records", "generate_pdfs"]}
```

Reset: `Remove-Item state.json, outbox.log; Remove-Item Env:\STEP_SECONDS, Env:\IRS_FAIL_RATE`.

## Step 2. The Python project

```powershell
cd C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal\python
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r requirements-dev.txt      # temporalio==1.35.0, pytest==9.2.0, pytest-asyncio==1.4.1.post1
```

(`.venv` is in `.gitignore`. If `pip` dies half-way, run it again: a missing `pytest-asyncio`
makes every test error with `async def functions are not natively supported`.)

**`models.py`**: one dataclass as the workflow input:

```python
@dataclass
class BatchInput:
    batch_id: str
    cooling_off_seconds: int = 86400      # a field with a default can be ADDED later without breaking running workflows
    approval_timeout_hours: int = 72
```

**`activities.py`**: every step that touches the world. Highlights:

```python
@activity.defn
async def verify_records(batch_id: str) -> int:
    if not BATCH_ID.match(batch_id):                       # ^BATCH-\d{4}-\d{2}$
        raise ApplicationError(..., type="InvalidTaxData", non_retryable=True)   # bad input: don't retry

@activity.defn
async def generate_pdfs(batch_id: str) -> int:
    details = activity.info().heartbeat_details           # progress saved by a PREVIOUS attempt
    start = int(details[0]) if details else 0
    for i in range(start, count):
        await asyncio.sleep(each)
        activity.heartbeat(i + 1)                         # "alive, and I got this far" → stored on the server

@activity.defn
async def check_irs(batch_id: str) -> str:
    attempt = activity.info().attempt                     # Temporal counts attempts: no retry state in our code
    if attempt <= int(os.environ.get("IRS_FAIL_TIMES", "0")):
        raise ConnectionError("IRS API unavailable ...")
```

Plus `notify_reviewers`, `finalize_batch`, and the two **compensations** `delete_generated_pdfs`,
`notify_failure`.

**`workflow.py`**: `MonthlyTaxProcessingWorkflow.run`, step by step:

| Step | Call | Timeouts / retry | Why |
|---|---|---|---|
| 1 | `verify_records` | start_to_close 30 s, default retry | quick DB check |
| 2 | `generate_pdfs` | start_to_close **2 h**, heartbeat **30 s**, retry 10 s ×2 up to 5 min, max 5 attempts | long: a dead worker is noticed after 30 s without a heartbeat, not after 2 h |
| 3 | `check_irs` | start_to_close 1 min per try, **schedule_to_close 6 h** in total, retry 5 s ×2 capped at 2 min | an outage of hours is retried, not a failure |
| 4a | `workflow.sleep(cooling_off_seconds)` | durable timer | the worker may restart ten times meanwhile |
| 4b | `notify_reviewers`, then `wait_condition(approved or rejected, timeout=72 h)` | | a human decides; a signal wakes it at once |
| 5 | `finalize_batch(batch, approver)` | 30 s | |
| on error | `delete_generated_pdfs` (only if PDFs were made), `notify_failure`, then re-raise | | **saga**: undo, tell people, fail visibly |

Signals `approve(approver)` and `reject(reason)` set fields; the query `stage()` returns
`self._stage` ("generating PDFs", "waiting for approval", ...).
`MonthlyKickoffWorkflow` (for the Schedule) derives `BATCH-YYYY-MM` from `workflow.now()` and
starts the real workflow as a **child** with `ParentClosePolicy.ABANDON`.

The rules at the top of `workflow.py`: no `datetime.now()`, `random`, `uuid4`, network, files or DB
in workflow code; use `workflow.now()`, `workflow.random()`, `workflow.uuid4()` or an activity.

**`worker.py`**: connects (`TEMPORAL_ADDRESS`, default `localhost:7233`), registers both workflows
and all activities on `TASK_QUEUE` (default `enterprise-batch-queue`), exposes Prometheus metrics
on `:9000`, and on SIGTERM gives running activities 20 s (`graceful_shutdown_timeout`). On Windows
`add_signal_handler` isn't supported, so Ctrl+C goes through `KeyboardInterrupt` (the code handles
it).

**`starter.py`**: starts the workflow with ID `monthly-tax-<batch>` and
`WorkflowIDConflictPolicy.USE_EXISTING`: starting the same batch twice attaches to the running one.
**That's the idempotency key for "start".**

## Step 3. Tests

```powershell
pytest -v
```

My run (2026-12-11):

```
tests/test_workflow.py::test_happy_path_with_approval PASSED
tests/test_workflow.py::test_irs_outage_is_retried_without_any_retry_code PASSED
tests/test_workflow.py::test_no_approval_times_out_and_compensates PASSED
tests/test_workflow.py::test_rejection_compensates PASSED
tests/test_workflow.py::test_bad_input_fails_fast_without_retries_or_pdf_cleanup PASSED
tests/test_workflow.py::test_stage_query PASSED
tests/test_workflow.py::test_kickoff_derives_the_batch_id_from_workflow_time_and_starts_a_child PASSED
tests/test_workflow.py::test_irs_down_for_six_hours_fails_the_workflow_and_compensates PASSED
============================= 8 passed in 57.05s ==============================
```

How: `WorkflowEnvironment.start_time_skipping()` starts a **test server** (downloaded once by the
SDK: `temporal-test-server-sdk-python-1.35.0.exe`) that jumps the clock whenever every workflow is
waiting. The default `cooling_off_seconds` is a day and the approval timeout 72 hours; the
"IRS down for six hours" test runs >100 retry attempts with backoff; all in under a minute.
Activities are replaced with **fakes that have the same names** (`@activity.defn(name="check_irs")`),
so the tests check the orchestration, not the PDFs.

`pytest.ini`: `pythonpath = .` (import `workflow` from tests), `asyncio_mode = auto` (async tests
without decorators).

## Step 4. A Temporal server

**Option 1 (the course): the dev server in kind.** File `k8s/devserver.yaml`:

```yaml
kind: Deployment
metadata: {name: temporal-dev, namespace: temporal-dev}
spec:
  strategy: {type: Recreate}
  template:
    spec:
      containers:
        - name: temporal
          image: temporalio/temporal:1.10.0          # the Temporal CLI image; "server start-dev" = all-in-one dev server
          args: ["server", "start-dev", "--ip", "0.0.0.0", "--port", "7233", "--ui-port", "8233", "--namespace", "enterprise"]
          #       ↑ listen on all interfaces (else only inside the pod)   ↑ gRPC  ↑ web UI      ↑ create this namespace too ("default" always exists)
          readinessProbe: {tcpSocket: {port: grpc}}  # ready when 7233 accepts connections
          resources: {requests: {cpu: 100m, memory: 256Mi}, limits: {memory: 768Mi}}
---
kind: Service    # temporal-dev.temporal-dev:7233 (gRPC) and :8233 (UI)
```

In-memory: **a pod restart loses every workflow**. Fine for learning, wrong for anything else.

```powershell
cd C:\Workspace\aiops-training
kubectl apply -f day-27-durable-workflows-temporal\temporal\k8s\devserver.yaml
kubectl -n temporal-dev rollout status deploy/temporal-dev
#  deployment "temporal-dev" successfully rolled out          ← the lesson's output
```

In a **second PowerShell window** (it blocks):

```powershell
kubectl -n temporal-dev port-forward svc/temporal-dev 7233:7233 8233:8233
#  Forwarding from 127.0.0.1:7233 -> 7233
#  Forwarding from 127.0.0.1:8233 -> 8233
```

Leave it open; Ctrl+C there stops it. Or start it hidden from your main window and stop it later:

```powershell
$pf = Start-Process kubectl -ArgumentList '-n','temporal-dev','port-forward','svc/temporal-dev','7233:7233','8233:8233' -WindowStyle Hidden -PassThru
# ... later:
Stop-Process -Id $pf.Id
```

UI: <http://localhost:8233>.

**Option 2: the same image in plain Docker** (no cluster, if memory is short):

```powershell
docker run -d --name temporal-dev -p 7233:7233 -p 8233:8233 temporalio/temporal:1.10.0 `
  server start-dev --ip 0.0.0.0 --namespace enterprise
docker logs temporal-dev --tail 5
```

Both give you `localhost:7233` + `localhost:8233`. Everything below works with either.

## Step 5. The CLI

Get `temporal.exe` (version 1.10.0, pinned in `tools/versions.env`). The release file name follows
the same pattern as the Linux ones in `dispatch.yaml`; if the URL 404s, pick the Windows zip on the
release page:

```powershell
New-Item -ItemType Directory -Force $HOME\tools\temporal | Out-Null
Invoke-WebRequest -UseBasicParsing -OutFile $env:TEMP\temporal.zip `
  https://github.com/temporalio/cli/releases/download/v1.10.0/temporal_cli_1.10.0_windows_amd64.zip
Expand-Archive $env:TEMP\temporal.zip -DestinationPath $HOME\tools\temporal -Force
$env:Path += ";$HOME\tools\temporal"         # this window only; add it in System settings to keep it
temporal --version
temporal operator namespace list | Select-String NamespaceInfo.Name
#  NamespaceInfo.Name   default / enterprise ...       ← expected (not run)
```

| Piece | Meaning |
|---|---|
| `Invoke-WebRequest -OutFile` | download (`curl -o`). `-UseBasicParsing` avoids an old IE dependency |
| `Expand-Archive` | unzip |
| `$env:Path += ";..."` | add the folder to PATH for this window |
| `temporal operator namespace list` | talks to `localhost:7233` by default (`--address` to change) |

With the Docker option you can skip the download: the image *is* the CLI:
`docker exec temporal-dev temporal workflow list` (not tried: check `docker exec temporal-dev ls /usr/local/bin` if it says "not found").

## Step 6. Workers and a first run

Window 2 and window 3 (venv activated in each, from `...\temporal\python`):

```powershell
$env:WORKER_NAME = "w1"; $env:PDF_COUNT = "20"; $env:PDF_SECONDS_EACH = "1"
python worker.py
#  ... INFO root: worker polling task queue 'enterprise-batch-queue' in namespace 'default'    ← expected (not run)
```

and the same with `w2`. (A second worker on the same laptop needs a different metrics port:
`$env:METRICS_ADDRESS = "0.0.0.0:9001"`, or the second one fails to bind 9000.)

Main window: start a batch with a short cooling-off:

```powershell
python starter.py BATCH-2026-11 --cooling-off 20
#  workflow_id=monthly-tax-BATCH-2026-11 run_id=...                 ← expected (not run)
python starter.py BATCH-2026-11 --cooling-off 20
#  workflow_id=monthly-tax-BATCH-2026-11 run_id=<the SAME run id>   ← USE_EXISTING: no second batch
```

Or with the CLI and the course's input file (rule 2: a file, not typed JSON):

```powershell
temporal workflow start --task-queue enterprise-batch-queue --type MonthlyTaxProcessingWorkflow `
  --workflow-id monthly-tax-BATCH-2026-11 --id-conflict-policy UseExisting `
  --input-file day-27-durable-workflows-temporal\temporal\input\batch-2026-11.json
```

`input/batch-2026-11.json` is `{"batch_id": "BATCH-2026-11", "cooling_off_seconds": 20}`: the
dataclass fields by name.

Watch it: the worker windows log `pdf 1/20 ... on w1`, then `calling IRS`, then the timer; the UI
(<http://localhost:8233> → namespace `default` → the workflow) shows the **event history** growing,
and the query:

```powershell
temporal workflow query --workflow-id monthly-tax-BATCH-2026-11 --type stage
#  "waiting for approval"            ← expected (not run), after ~20 s of PDFs + 20 s cooling off
```

## Step 7. Kill things

**Kill the worker that's generating PDFs** (Exercise 2). When a window shows `pdf 7/20 ... on w1`,
close **that** window (the X), or from the main window:

```powershell
Get-CimInstance Win32_Process -Filter "Name='python.exe'" | Where-Object CommandLine -like '*worker.py*' |
  Select-Object ProcessId, CommandLine
Stop-Process -Id <the w1 id> -Force
```

What should happen (not run): nothing for up to **30 s** (heartbeat timeout), then the server
declares the attempt lost and schedules attempt 2 after the 10 s initial interval; **w2** logs
`resuming at pdf 7 after a retry` and continues at 8. `verify_records` is **not** run again. The
history shows `ActivityTaskScheduled`, `ActivityTaskStarted (attempt 2)`, one
`ActivityTaskCompleted`.

**Make the IRS fail three times** (Exercise 3): restart workers with `$env:IRS_FAIL_TIMES = "3"`,
start `BATCH-2026-12`. The UI's **pending activity** shows attempt 1, 2, 3 with
`IRS API unavailable (simulated, attempt N of 3 failures)`, the next retry time growing 5 s, 10 s,
20 s, then success at attempt 4. No retry code anywhere in our activity.

**Kill the server** (dev server only): `kubectl -n temporal-dev delete pod -l app=temporal-dev`
→ everything is gone (in-memory). That's the difference to the Helm install with Postgres.

## Step 8. Signals

Approve (rule 2: a JSON string needs its quotes escaped):

```powershell
temporal workflow signal --workflow-id monthly-tax-BATCH-2026-11 --name approve --input '\"alice\"'
temporal workflow describe --workflow-id monthly-tax-BATCH-2026-11 | Select-String Status
#  Status  COMPLETED                     ← expected (not run)
temporal workflow result --workflow-id monthly-tax-BATCH-2026-11
```

| Piece | Meaning |
|---|---|
| `--name approve` | the `@workflow.signal def approve(...)` |
| `--input '\"alice\"'` | the signal's argument as JSON: the string `"alice"`. PowerShell would strip plain inner quotes; `\"` reaches the program as `"` |
| `describe` | status, pending activities, task queue |

**Reject** another batch (Exercise 4):

```powershell
python starter.py BATCH-2027-01 --cooling-off 5
temporal workflow signal --workflow-id monthly-tax-BATCH-2027-01 --name reject --input '\"numbers do not add up\"'
```

Expected: workers log `compensation: deleting generated PDFs for BATCH-2027-01` and
`compensation: telling the team ... failed: rejected: numbers do not add up`; the workflow ends
**Failed** with `ApplicationError: rejected: numbers do not add up` (type `Rejected`). It fails on
purpose: a compensated batch must be visible as failed, not quietly "completed".

## Step 9. Determinism

Temporal re-runs workflow code against the history. Code that gives a different answer on replay
breaks it. The SDK's **sandbox** catches the obvious cases. Real output from my run of
`pitfalls/pitfalls.py` with `PITFALL=now` under the test server:

```
WARNING temporalio.worker.workflow_sandbox._restrictions: __call__ on datetime.datetime.now restricted
WARNING temporalio.worker._workflow_instance: Failed activation on workflow PitfallWorkflow with ID pitfall-...
    return f"started at {datetime.now()}"  # NOT deterministic: replay would see a different time. Use workflow.now()
temporalio.worker.workflow_sandbox._restrictions.RestrictedWorkflowAccessError: Cannot access datetime.datetime.now.__call__
from inside a workflow. If this is code from a module not used in a workflow or known to only be used deterministically
from a workflow, mark the import as pass through.
```

Note what did **not** happen: the workflow didn't fail. A failed **workflow task** is retried
forever (after a fix is deployed, it continues). In the UI it shows as a workflow that is
"Running" with a pending `WorkflowTaskFailed`. Fix: `workflow.now()`.

The subtler case is a code change that reorders work. `PITFALL=v2` adds a 1-second sleep *before*
step "a". Record a history with v1, then replay with v2:

```powershell
cd ...\temporal\python\pitfalls
$env:PITFALL = "v1"; python pitfalls.py worker            # window 2; leave running
temporal workflow start --task-queue pitfalls --type PitfallWorkflow --workflow-id pitfall-3
$h = temporal workflow show --workflow-id pitfall-3 --output json
[IO.File]::WriteAllText("$PWD\pitfall-history.json", ($h -join "`n"))      # rule 4: UTF-8, no BOM
$env:PITFALL = "v1"; python replay_pitfall.py pitfall-3 pitfall-history.json    # replay OK with PITFALL=v1
$env:PITFALL = "v2"; python replay_pitfall.py pitfall-3 pitfall-history.json    # non-determinism error (expected, not run)
```

`replay.py` does the same for the real workflow: put it in CI with a few recorded histories, and a
breaking change fails the build instead of every running batch.

## Step 10. Workers in kind

`k8s/worker-deployment.yaml` runs **two** workers in namespace `temporal-apps` (Pod Security
`restricted`): non-root UID 10001, read-only root filesystem, all capabilities dropped, TCP probes
on the metrics port 9000, `terminationGracePeriodSeconds: 30` > the worker's 20 s graceful
shutdown. The image is built from `python/Dockerfile` (python:3.12-slim pinned by digest; the
digest may be stale, Day 24).

```powershell
cd C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal
docker build -t tax-worker:1.0 python
kind load docker-image tax-worker:1.0 --name ai-ops-training
kubectl apply -f k8s\namespace.yaml
kubectl apply -f k8s\worker-deployment.yaml
kubectl -n temporal-apps set env deploy/tax-worker TEMPORAL_ADDRESS=temporal-dev.temporal-dev.svc.cluster.local:7233
kubectl -n temporal-apps get pods -o wide
```

The `set env` line points the workers at the **dev server** (the file says
`temporal-frontend.temporal...`, the Helm install's name). Stop your laptop workers first, or both
compete for the same task queue (that works too: any worker can take any task). Kill a pod while it
runs `generate_pdfs`: `kubectl -n temporal-apps delete pod <name>`: same story as Step 7, with
the pod name in the log (`on tax-worker-...`).

## Step 11. CI dispatch

The course's `.forgejo/workflows/dispatch.yaml`: job 1 verifies and builds (the only thing that
gates the build); job 2 downloads the pinned Temporal CLI (checksum verified), runs `temporal
workflow start --id-conflict-policy UseExisting ...` and **exits**. A re-run attaches to the same
batch instead of starting a second one.

On my platform it can't run as written: it uses a `builder:1` image from Nexus and a BuildKit
service that I don't have (later days). My version for this lab is
[`dispatch-lab.yaml`](dispatch-lab.yaml): `runs-on: docker` (my runner's label, `node:20-bookworm`),
a `py_compile` stand-in for the build, the dev server's address, and the input written to a file.
Exercise 6 walks through it.

## Step 12. Helm (on paper)

The real install: `temporal/temporal` chart 1.8.0 (server 1.32.2), `helm/values-kind.yaml`:
one replica, `numHistoryShards: 4` (**can never be changed after the first install**; the chart's
default is 512), Postgres for persistence **and** visibility at
`postgres.platform-data.svc.cluster.local` (Day 25's shared Postgres) with passwords from Secrets
`temporal-db` / `temporal-visibility-db`, namespaces `default` (1 day retention) and `enterprise`
(3 days), the web UI and admin tools.

My cluster has **no `platform-data` Postgres** (Day 25 isn't done), and the course's way to create
the two databases is the Bash `./platform db` script. So I didn't install it. When Day 25 exists:

```powershell
helm repo add temporal https://go.temporal.io/helm-charts
helm repo update
helm show values temporal/temporal --version 1.8.0 | Out-File $env:TEMP\temporal-values.yaml   # read it (less → a file)
helm install temporal temporal/temporal --version 1.8.0 -n temporal --create-namespace `
  -f day-27-durable-workflows-temporal\temporal\helm\values-kind.yaml --wait --timeout 10m
kubectl apply -f day-27-durable-workflows-temporal\temporal\k8s\ingressroute-ui.yaml       # UI at http://temporal.localhost:8080
```

The IngressRoute exposes a UI that can **terminate** workflows: put Day 7's forward-auth in front
of it anywhere but a laptop.

---

# Part D: Clean up

```powershell
# stop the workers (Ctrl+C in their windows) and the port-forward (Ctrl+C, or Stop-Process -Id $pf.Id)
kubectl delete namespace temporal-apps temporal-dev --ignore-not-found
docker rm -f temporal-dev 2>$null                       # if you used the Docker option
Remove-Item Env:\WORKER_NAME, Env:\PDF_COUNT, Env:\PDF_SECONDS_EACH, Env:\IRS_FAIL_TIMES, Env:\PITFALL -ErrorAction SilentlyContinue
cd C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal
Remove-Item bad-script\state.json, bad-script\outbox.log, python\history.json, python\pitfalls\pitfall-history.json -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force python\.venv, python\.pytest_cache -ErrorAction SilentlyContinue
kubectl -n platform scale deploy/forgejo-runner --replicas=1     # if you stopped it
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'STEP_SECONDS=1' is not recognized` | Bash prefix syntax | `$env:STEP_SECONDS = "1"; python ...` |
| every test errors: `async def functions are not natively supported` / `Unknown config option: asyncio_mode` | `pytest-asyncio` missing (interrupted pip) | `pip install -r requirements-dev.txt` again |
| first `pytest` run is slow / needs internet | the SDK downloads the test server once | wait; it's cached afterwards |
| `failed to connect ... localhost:7233` | no server / port-forward stopped | Step 4; check the port-forward window |
| `--input`: `invalid character` / `cannot unmarshal` | PowerShell stripped the JSON quotes | `--input-file`, or `'\"text\"'` |
| `replay.py`: `JSONDecodeError` / `Unexpected UTF-8 BOM` | history saved with `>` (UTF-16) or `Out-File` (BOM) | `[IO.File]::WriteAllText(path, ($out -join "`n"))` |
| second laptop worker: address already in use | both bind metrics port 9000 | `$env:METRICS_ADDRESS = "0.0.0.0:9001"` |
| workflow stays Running, `WorkflowTaskFailed` in the UI | non-deterministic code (e.g. `datetime.now()`) | fix the code, restart workers; it continues |
| worker killed, nothing happens for 30 s | heartbeat timeout | expected: that's the detection time |
| activity fails with `StartToClose` timeout every attempt | timeout shorter than the work | Exercise 10b; raise it or heartbeat |
| workers in kind can't connect | the file points at `temporal-frontend.temporal` (Helm) | `kubectl set env ... TEMPORAL_ADDRESS=temporal-dev.temporal-dev.svc.cluster.local:7233` |
| all workflows vanished | the dev server pod restarted (in-memory) | expected for the dev server; Helm + Postgres for persistence |
| dispatch job waits forever | no runner online / label mismatch | scale the runner up; `runs-on: docker` |

---

# Part F: Cheat sheet

```powershell
# server
kubectl -n temporal-dev port-forward svc/temporal-dev 7233:7233 8233:8233          # second window; UI http://localhost:8233
docker run -d --name temporal-dev -p 7233:7233 -p 8233:8233 temporalio/temporal:1.10.0 server start-dev --ip 0.0.0.0

# worker / starter (venv active)
$env:WORKER_NAME = "w1"; python worker.py
python starter.py BATCH-2026-11 --cooling-off 20 [--wait]
pytest -v

# CLI (no inline JSON in PowerShell 5.1)
temporal workflow start --task-queue Q --type T --workflow-id ID --id-conflict-policy UseExisting --input-file in.json
temporal workflow list
temporal workflow describe --workflow-id ID
temporal workflow query  --workflow-id ID --type stage
temporal workflow signal --workflow-id ID --name approve --input '\"alice\"'
temporal workflow show   --workflow-id ID --output json      # save with [IO.File]::WriteAllText
temporal workflow terminate --workflow-id ID --reason "lab"
temporal schedule create --schedule-id S --cron "0 6 1 * *" --workflow-type MonthlyKickoffWorkflow --task-queue enterprise-batch-queue
temporal schedule trigger --schedule-id S
temporal schedule toggle  --schedule-id S --pause --reason "why"
temporal schedule delete  --schedule-id S
```
