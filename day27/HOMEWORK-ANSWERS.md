# Day 27 homework: answers, in detail

Assignments: `day-27-durable-workflows-temporal/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day27/`. Commands are
Windows PowerShell 5.1, run from `day-27-durable-workflows-temporal\temporal\python` with the venv
active and a dev server on `localhost:7233` (tutorial Steps 2–5), unless a block says otherwise.

**Status on 2026-12-11:** really run: Exercise 1 (real outputs), the course tests, Exercise 5
(my workflow + 4 passing tests), Exercise 10a (real sandbox error, under the test server). Not run
(no Temporal server could be started: memory was short and the cluster shared): 2, 3, 4, 6, 7, 9,
10b. For those the commands are complete and the outputs are marked *expected (not run)*.

| # | Exercise | In this folder |
|---|---|---|
| 1 | Bad script, kill it | answer below (real run) |
| 2 | Kill a worker, export history | steps below; `history.json` is yours to export |
| 3 | Declarative retries | steps below |
| 4 | Signal approval / rejection | steps below |
| 5 | Convert a script | ✅ `ex5/` (activities, workflow, 4 tests, README), tests passed |
| 6 | Wire the dispatch job | ✅ `dispatch-lab.yaml` |
| 7 | A Schedule | commands below |
| 8 | Smell test | answer below |
| 9 | The detour | ✅ `probe.ps1` (PowerShell port of `probe.sh`) |
| 10 | Break it | 10a real; 10b steps below |

---

## Exercise 1: Run the bad script, kill it, document the loss

> Run `month_end.py`, kill it in step 2 and again in step 4, and write what is lost each time.

### Solution

```powershell
cd C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal\bad-script
$env:STEP_SECONDS = "1"; $env:IRS_FAIL_RATE = "0"
python month_end.py BATCH-2026-11      # Ctrl+C at "pdf 5/8"
Get-Content state.json
python month_end.py BATCH-2026-11      # Ctrl+C at "sent to customer-3"
Get-Content state.json; Get-Content outbox.log
python month_end.py BATCH-2026-11      # let it finish
Get-Content outbox.log | Group-Object | Where-Object Count -gt 1 | Select-Object Count, Name
```

(Ctrl+C raises `KeyboardInterrupt`, which is a kill for this script: no `finally` saves state.
For a hard kill from another window: `Stop-Process -Id <pid> -Force`.)

### Proof (my run, 2026-12-11, hard kills)

```
kill in step 2 at "pdf 5/8"      state.json: {"done": ["verify_records"]}
restart                          skipping verify_records (already done) / running generate_pdfs / pdf 1/8 ...
kill in step 4 after customer-3  state.json: {"done": ["verify_records", "generate_pdfs", "check_irs"]}
                                 outbox.log: customer-1, customer-2, customer-3
restart to the end               email_customers runs from customer-1 again ... batch complete
duplicates                       customer-1 ×2, customer-2 ×2, customer-3 ×2
```

### What is lost, each time

- **Step 2:** the 5 PDFs already made (minutes in real life, hours at scale). The state file is
  written only after a whole step, so partial progress inside a step doesn't exist.
- **Step 4:** worse than lost work: **repeated side effects**. Three customers got the email twice.
  An email can't be un-sent; with payments this is a double charge.
- Plus, in both cases: the progress lived on one machine's disk (a new pod has no `state.json`),
  and nobody was told it died. With the IRS always down (my third run) the script slept
  1+2+4+8+16 s, died with `RuntimeError: check_irs failed after 5 attempts` after 55 s, and told
  nobody either.

---

## Exercise 2: Kill a worker, prove nothing finished was redone

> Run the workflow with two workers (or two pods), kill the one running `generate_pdfs`, and export
> the event history.

### Solution

Windows 2 and 3:

```powershell
$env:WORKER_NAME = "w1"; $env:PDF_COUNT = "20"; $env:PDF_SECONDS_EACH = "1"; python worker.py
$env:WORKER_NAME = "w2"; $env:METRICS_ADDRESS = "0.0.0.0:9001"; $env:PDF_COUNT = "20"; $env:PDF_SECONDS_EACH = "1"; python worker.py
```

Main window:

```powershell
python starter.py BATCH-2026-11 --cooling-off 20
# watch which window prints "pdf N/20 ... on wX"; close THAT window (or Stop-Process -Force its python.exe)
# after ~30-40 s the other window prints: "resuming at pdf N after a retry"
temporal workflow signal --workflow-id monthly-tax-BATCH-2026-11 --name approve --input '\"me\"'
$h = temporal workflow show --workflow-id monthly-tax-BATCH-2026-11 --output json
[IO.File]::WriteAllText("C:\Workspace\aiops-training\heyjobs-labs\day27\history.json", ($h -join "`n"))
```

### The proof to look for in the history (expected, not run)

```powershell
$hist = Get-Content C:\Workspace\aiops-training\heyjobs-labs\day27\history.json -Raw | ConvertFrom-Json
$hist.events | Where-Object eventType -like '*ActivityTask*' |
  ForEach-Object { '{0,-4} {1,-36} {2} {3}' -f $_.eventId, $_.eventType, $_.activityTaskScheduledEventAttributes.activityType.name, $_.activityTaskStartedEventAttributes.attempt }
```

- `verify_records`: one Scheduled, one Started, one **Completed**: never run again.
- `generate_pdfs`: one Scheduled, one Started with **attempt 2** (the first attempt's start is
  only written when the attempt ends: Temporal records the last attempt), then Completed.
- The `ActivityTaskStartedEventAttributes.lastFailure` shows `activity Heartbeat timeout`.
- w2's log: `resuming at pdf N`: work done before the crash (up to the last heartbeat) was kept.

(Event field names vary slightly by CLI version: if the one-liner prints blanks, open
`history.json` and look at one event.)

### Things to notice

- Detection takes `heartbeat_timeout` (30 s), retry waits `initial_interval` (10 s). Without the
  heartbeat it would be the 2-hour `start_to_close_timeout`.
- Nothing in our code knows there were two workers.

---

## Exercise 3: Declarative retries

> Make an activity fail three times (`IRS_FAIL_TIMES=3`) and read the retry policy in the UI.

### Solution

Restart both workers with `$env:IRS_FAIL_TIMES = "3"` (in kind:
`kubectl -n temporal-apps set env deploy/tax-worker IRS_FAIL_TIMES=3`), then:

```powershell
python starter.py BATCH-2026-12 --cooling-off 20
temporal workflow describe --workflow-id monthly-tax-BATCH-2026-12
```

### What to read (expected, not run)

UI → the workflow → **Pending Activities** while it retries: `check_irs`, attempt 2/3/4,
`Last Failure: IRS API unavailable (simulated, attempt N of 3 failures)`, `Next Retry` growing
**5 s → 10 s → 20 s** (`initial_interval` 5 s × `backoff_coefficient` 2, capped by
`maximum_interval` 2 min), **Maximum attempts: unlimited** (bounded by `schedule_to_close_timeout`
6 h). Attempt 4 succeeds. In the history: one `ActivityTaskScheduled` for `check_irs` with the
`retryPolicy` attributes, one `Started (attempt 4)`, one `Completed`.

The test `test_irs_outage_is_retried_without_any_retry_code` proves the same: 3 failures + 1
success, `generate_pdfs` called once (passed on 2026-12-11).

### Things to notice

- Zero retry code in `check_irs`: it reads `activity.info().attempt` only for the demo.
- Retrying is a policy decision you can read in the UI and change in one place, not a loop
  buried in a script.

---

## Exercise 4: A signal-based approval

> Approve a batch from the CLI. Then reject another and read the compensation.

### Solution

```powershell
temporal workflow query  --workflow-id monthly-tax-BATCH-2026-11 --type stage       # "waiting for approval"
temporal workflow signal --workflow-id monthly-tax-BATCH-2026-11 --name approve --input '\"alice\"'
temporal workflow result --workflow-id monthly-tax-BATCH-2026-11
#  {"batch_id": "BATCH-2026-11", "pdfs": 20, "irs_reference": "IRS-BATCH-2026-11-OK", "approved_by": "alice", "status": "finalized"}   ← expected (not run)

python starter.py BATCH-2027-01 --cooling-off 5
temporal workflow signal --workflow-id monthly-tax-BATCH-2027-01 --name reject --input '\"numbers do not add up\"'
temporal workflow describe --workflow-id monthly-tax-BATCH-2027-01
```

`'\"alice\"'`: the signal argument is JSON, so the string needs quotes; `\"` keeps them through
Windows PowerShell 5.1 (plain `'"alice"'` arrives as `alice`, which isn't valid JSON).

### The compensation to read (expected, not run)

Worker log:

```
compensation: deleting generated PDFs for BATCH-2027-01
compensation: telling the team BATCH-2027-01 failed: rejected: numbers do not add up
```

Status **Failed**, failure `ApplicationError: rejected: numbers do not add up`, type `Rejected`,
non-retryable. History: `WorkflowExecutionSignaled (reject)` → two activities → `WorkflowExecutionFailed`.
Matches `test_rejection_compensates` (passed): last two calls `delete_generated_pdfs`, `notify_failure`.

Why fail instead of completing: the batch did **not** happen; dashboards and alerts must see that.
Compensation undoes what can be undone and tells people; it doesn't pretend success.

---

## Exercise 5: Convert one of your own scripts

> Split a script into at least three activities, write a workflow with timeouts and a retry policy,
> and add time-skipping tests, including one where an activity fails twice.

### Solution

[`ex5/`](ex5/): a nightly sales report (fetch orders → render CSV → publish), described in
[`ex5/README.md`](ex5/README.md).

- `activities.py`: `fetch_orders` (fails `SHOP_FAIL_TIMES` attempts; bad day → non-retryable
  `BadInput`), `render_report`, `publish_report` (key = day, so a retry overwrites, never duplicates).
- `workflow.py`: every activity has `start_to_close_timeout`; `fetch_orders` has
  `RetryPolicy(initial 5 s, ×2, max 1 min, 10 attempts, non_retryable BadInput)`; publish max 3.
- `tests/test_report.py`: happy path; **shop fails twice then works** (3 attempts, publish once);
  bad input not retried; shop down for good gives up after exactly 10 attempts.

### Proof (2026-12-11, on a temp copy, the Day 27 venv)

```
tests/test_report.py::test_happy_path PASSED
tests/test_report.py::test_shop_fails_twice_then_works PASSED
tests/test_report.py::test_bad_input_is_not_retried PASSED
tests/test_report.py::test_shop_down_for_good_gives_up_after_ten_attempts PASSED
============================= 4 passed in 12.87s ==============================
```

Run it yourself:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day27\ex5
pytest -v          # with the Day 27 venv active
```

---

## Exercise 6: Wire the dispatch job

> Put `dispatch.yaml` in a repo on your Forgejo, fix the runner label and addresses, and make CI
> exit green while the workflow keeps running.

### What had to change

| Course `dispatch.yaml` | My lab | Why |
|---|---|---|
| `container: nexus...:5000/builder:1`, `BUILDKIT_HOST`, `build.sh build test secure` | `py_compile` stand-in, no container | my Nexus is at 0 with the EULA not accepted; no builder image or BuildKit yet |
| `runs-on: docker` | same | my runner's labels are `docker`, `ubuntu-latest` (Day 10) ✅ |
| `TEMPORAL_ADDRESS: temporal-frontend.temporal...` | `temporal-dev.temporal-dev.svc.cluster.local:7233` | I run the dev server, not Helm |
| `TEMPORAL_NAMESPACE: enterprise` | `default` | the workers poll `default` |
| `--input "{\"batch_id\": ...}"` | `--input-file input.json` written with `printf` | no JSON-in-quotes; same result |

File: [`dispatch-lab.yaml`](dispatch-lab.yaml).

### Steps (not run)

1. Forgejo: create repo `tax-batch` (UI, "Initialize" unchecked).
2. Local folder, outside any other repo:

```powershell
New-Item -ItemType Directory -Force $HOME\tax-batch\.forgejo\workflows | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal\python $HOME\tax-batch\python
Remove-Item -Recurse -Force $HOME\tax-batch\python\.venv -ErrorAction SilentlyContinue
Copy-Item C:\Workspace\aiops-training\heyjobs-labs\day27\dispatch-lab.yaml $HOME\tax-batch\.forgejo\workflows\dispatch.yaml
cd $HOME\tax-batch
git init -b main; git add .; git commit -m "Batch code + dispatch"
git remote add forgejo http://forgejo.localhost:8080/labadmin/tax-batch.git
git push forgejo main
```

3. Runner up: `kubectl -n platform scale deploy/forgejo-runner --replicas=1`; dev server and at
   least one worker running.

### Self-check

- Actions: `verify` ✅ then `dispatch` ✅ within a few minutes; the dispatch log ends with
  `dispatched monthly-tax-BATCH-2026-12; this job ends here and does not wait`.
- `temporal workflow describe --workflow-id monthly-tax-BATCH-2026-12` → **Running** (cooling off
  60 s, then waiting for approval) **after** CI is green.
- Re-run the job: green again, and still one workflow (`UseExisting`).

---

## Exercise 7: A Schedule

> Create a Temporal Schedule for the monthly kickoff, trigger it manually, then pause it and delete it.

### Solution (not run; flags from the CLI's `schedule` commands, check `temporal schedule create --help`)

```powershell
temporal schedule create --schedule-id monthly-kickoff --cron "0 6 1 * *" `
  --workflow-type MonthlyKickoffWorkflow --task-queue enterprise-batch-queue --workflow-id monthly-kickoff --input 60
temporal schedule trigger --schedule-id monthly-kickoff
temporal workflow list --query "WorkflowType='MonthlyTaxProcessingWorkflow'"
temporal schedule toggle --schedule-id monthly-kickoff --pause --reason "lab: paused after manual trigger"
temporal schedule describe --schedule-id monthly-kickoff        # State: Paused, Notes: lab: ...
temporal schedule delete --schedule-id monthly-kickoff
```

| Piece | Meaning |
|---|---|
| `--cron "0 6 1 * *"` | 06:00 UTC on the 1st of every month |
| `--input 60` | JSON number 60 → `cooling_off_seconds` of the kickoff (no quotes needed, so PowerShell-safe) |
| `--query "WorkflowType='...'"` | a visibility query: single quotes inside double quotes survive PowerShell |
| `toggle --pause --reason` | stops future runs; the reason is recorded for the next person |

Expected: the trigger starts a kickoff whose child is `monthly-tax-BATCH-2026-12` (from
`workflow.now()`, tested by `test_kickoff_derives_the_batch_id...`, which passed). Why a kickoff
parent: a Schedule passes the **same** input every time, but the batch ID must change monthly.

---

## Exercise 8: Smell test

> For each, say "Temporal", "CI", "Job" or "CronJob", and why.

| Scenario | Answer | Why |
|---|---|---|
| (a) nightly cache warm-up, safe to run twice | **CronJob** | one step, idempotent, a missed or doubled run is harmless; Temporal would be a server to run for nothing |
| (b) onboarding: emails on day 0, 3 and 7, waits for a profile to be completed | **Temporal** | lives a week, durable timers, waits for an event (signal "profile completed"), side effects (emails) that must not repeat, per-user state you want to query |
| (c) a 25-minute integration test suite | **CI** | it verifies a commit and gates a merge; its result belongs on the pull request; 25 min is long for CI but it's still "run, report, stop" (split/parallelise it, don't move it) |

The question each time: how long, how many steps, is a rerun harmless, does it wait for something
outside, who needs to see the result.

---

## Exercise 9: The detour

> Record `docker stats` memory before and after stopping a cluster you are not using. Optionally
> build the two-cluster lab.

### Solution

```powershell
docker ps -a --filter "label=io.x-k8s.kind.cluster" --format "table {{.Names}}\t{{.Status}}"
docker stats --no-stream --format "table {{.Name}}\t{{.MemUsage}}"
# stop a cluster you are not using (all its node containers):
docker stop argocd-course-control-plane argocd-course-worker
docker stats --no-stream --format "table {{.Name}}\t{{.MemUsage}}"
# start it again later: docker start argocd-course-control-plane argocd-course-worker
```

(The `--filter "label=..."` and `--format "table ..."` arguments contain no inner double quotes,
so PowerShell passes them intact. `\t` is Docker's tab, not PowerShell's.)

What I saw on 2026-12-11 (read-only): `ai-ops-training-control-plane` used **1.76 GiB** of
7.76 GiB; the two `argocd-course-*` nodes were already **Exited**, so they cost nothing now. Record
your own before/after: ...

**Optional two-cluster lab:** [`probe.ps1`](probe.ps1) is the PowerShell version of `probe.sh`
(`up`, `check`, `cleanup`). Two fixes beyond syntax: the node IP is read with
`docker inspect -f '{{json .NetworkSettings.Networks}}' ... | ConvertFrom-Json` (a template with
`"kind"` inside would lose its quotes), and the `psql -c` query uses single quotes inside the
`sh -c` script for the same reason. Expected `check` output (not run): an IP for
`shared-postgres.platform-link...`, `accepting connections`, and `postgres|172.18.0.x`. Each extra
cluster is a whole control plane: `.\probe.ps1 cleanup` right after.

---

## Exercise 10: Break it

### (a) `datetime.now()` in workflow code

Run on 2026-12-11 with `pitfalls.py`, `PITFALL=now`, under the time-skipping test server. The real
error:

```
WARNING temporalio.worker.workflow_sandbox._restrictions: __call__ on datetime.datetime.now restricted
WARNING temporalio.worker._workflow_instance: Failed activation on workflow PitfallWorkflow with ID pitfall-...
temporalio.worker.workflow_sandbox._restrictions.RestrictedWorkflowAccessError: Cannot access datetime.datetime.now.__call__
from inside a workflow. If this is code from a module not used in a workflow or known to only be used deterministically
from a workflow, mark the import as pass through.
```

And the workflow did **not** finish within 8 s: the failed workflow task is retried, so it hangs
"Running" (UI: `WorkflowTaskFailed`, cause `WorkflowWorkerUnhandledFailure`). Against a dev server:

```powershell
cd ...\temporal\python\pitfalls
$env:PITFALL = "now"; python pitfalls.py worker                       # window 2
temporal workflow start --task-queue pitfalls --type PitfallWorkflow --workflow-id pitfall-now
```

Fix: `workflow.now()`. Why: on replay `datetime.now()` returns a different value than the first
run, so the same history could lead to different decisions; the sandbox refuses it up front.

### (b) `start_to_close_timeout` of 1 second on `generate_pdfs`

Edit a **copy** of `workflow.py` (or the original, and undo after): `start_to_close_timeout=timedelta(seconds=1)`.
Restart the workers, start `BATCH-2027-02`.

Diagnose from the UI (expected, not run):

1. Workflow → **Pending Activities**: `generate_pdfs`, attempt 2, 3 ..., `Last Failure:
   activity StartToClose timeout`, `Retry` with 10 s, 20 s, 40 s ...
2. Worker logs show `pdf 1/20` (0.5 s each by default) then nothing: the attempt is cancelled after
   1 s, and each retry resumes from the last heartbeat, making **one or two PDFs per attempt**.
3. After 5 attempts: `ActivityTaskTimedOut` → the workflow runs the compensation
   (`notify_failure` only: `pdfs_made` was never true) and ends **Failed**.
4. The diagnosis sentence: *the timeout (1 s) is shorter than one attempt needs (20 × 0.5 s =
   10 s); the history shows `TimeoutType: StartToClose` on every attempt.* Fix: a realistic
   `start_to_close_timeout` (the course's 2 h) plus the 30 s heartbeat for fast detection.
