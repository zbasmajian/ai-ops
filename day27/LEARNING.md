# LEARNING: durable workflows with Temporal (Day 27)

A reference for Day 27: why "resumable" scripts aren't, what durable execution is, the Temporal
pieces (workflow, activity, worker, task queue, history), retries/heartbeats/timers/signals/
compensation, time-skipping tests, determinism and replay, and CI that dispatches instead of
waiting. Written for future me, in PowerShell.

---

## 0. Tools

| Tool | How | Notes |
|---|---|---|
| Python 3.12 venv | `python -m venv .venv; .\.venv\Scripts\Activate.ps1; pip install -r requirements-dev.txt` | `temporalio==1.35.0`, `pytest`, `pytest-asyncio` |
| Temporal CLI 1.10.0 | zip from github.com/temporalio/cli releases → `$HOME\tools\temporal`, add to PATH | also is the dev server: `temporal server start-dev` |
| Dev server | `k8s/devserver.yaml` + port-forward, or `docker run temporalio/temporal:1.10.0 server start-dev --ip 0.0.0.0` | in-memory |
| Test server | downloaded by the SDK on the first `pytest` | `temporal-test-server-sdk-python-1.35.0.exe` |

---

## 1. Why the bad script fails (my real run)

| Kill point | state.json | Lost / repeated |
|---|---|---|
| step 2, `pdf 5/8` | `["verify_records"]` | 5 finished PDFs made again (state written only AFTER a step) |
| step 4, after `customer-3` | `[..., "check_irs"]` | restart emails customer-1..3 **again**: 3 duplicates in `outbox.log` |
| IRS always down | `[..., "generate_pdfs"]` | 5 tries, sleeps 1+2+4+8+16 s, `RuntimeError` after 55 s, nobody told |

Root causes: progress in a local file, written too late; side effects without idempotency keys;
retry loop that retries everything and blocks; no visibility.

---

## 2. Mental model

```
 starter / CLI / CI ──start (id = monthly-tax-<batch>)──▶ SERVER: event history per workflow
                                                              ▲ poll task queue (outbound gRPC)
                                                   worker w1, w2 (my code) ──▶ activities ──▶ world
 crash? another worker REPLAYS the history through the workflow code, then continues at the first unfinished step
```

- **Workflow** = deterministic orchestration. **Activity** = anything that touches the world.
- Workflow code: no `datetime.now()`, `random`, `uuid4`, I/O. Use `workflow.now()`,
  `workflow.random()`, `workflow.uuid4()`, or an activity.
- **Deterministic workflow ID** + `USE_EXISTING` = idempotent start.
- One **dataclass** input: add fields with defaults later without breaking running workflows.

---

## 3. The knobs

| Knob | Where | Meaning |
|---|---|---|
| `start_to_close_timeout` | per activity attempt | max time for ONE try |
| `schedule_to_close_timeout` | per activity, all tries | total budget incl. retries (IRS: 6 h) |
| `heartbeat_timeout` + `activity.heartbeat(n)` | long activities | dead worker detected in 30 s; `heartbeat_details` = resume point |
| `RetryPolicy(initial_interval, backoff_coefficient, maximum_interval, maximum_attempts, non_retryable_error_types)` | per activity | declarative retries; `ApplicationError(non_retryable=True)` for bad input |
| `workflow.sleep(td)` | workflow | durable timer on the server |
| `wait_condition(fn, timeout=)` | workflow | wait for a signal, with a deadline |
| `@workflow.signal` / `@workflow.query` | workflow | push data in / read state out |
| try/except + compensating activities + `raise` | workflow | saga: undo, notify, fail visibly |
| child workflow + `ParentClosePolicy.ABANDON` | kickoff | the batch outlives the parent |

---

## 4. Key commands (PowerShell 5.1)

```powershell
kubectl -n temporal-dev port-forward svc/temporal-dev 7233:7233 8233:8233     # second window
$env:WORKER_NAME = "w1"; python worker.py                                       # METRICS_ADDRESS for a 2nd local worker
python starter.py BATCH-2026-11 --cooling-off 20
temporal workflow start ... --input-file input\batch-2026-11.json               # NOT --input '{...}'
temporal workflow signal --workflow-id ID --name approve --input '\"alice\"'    # \" survives PowerShell
temporal workflow query --workflow-id ID --type stage
$h = temporal workflow show --workflow-id ID --output json; [IO.File]::WriteAllText("$PWD\history.json", ($h -join "`n"))
python replay.py ID history.json
pytest -v
```

---

## 5. Gotchas

1. PowerShell 5.1 strips `"` inside arguments to programs → JSON via file or `\"`.
2. `>` writes UTF-16 → Python can't read the history. `[IO.File]::WriteAllText`.
3. `$env:X = ...` persists in the window: remove (`Remove-Item Env:\X`) before the next experiment.
4. Interrupted `pip install` → no `pytest-asyncio` → every async test "errors". Reinstall.
5. A non-deterministic workflow doesn't FAIL: its workflow task fails and is retried forever
   (stuck "Running"). Look for `WorkflowTaskFailed` in the UI.
6. The dev server forgets everything on restart. Workers in kind need `TEMPORAL_ADDRESS` changed
   from the Helm name to `temporal-dev.temporal-dev.svc.cluster.local:7233`.
7. `numHistoryShards` is permanent after the first Helm install.
8. Killing a worker: Ctrl+C = graceful (20 s to finish); `Stop-Process -Force` = the real crash.

---

## 6. Where it fits

| Job | Tool |
|---|---|
| verify a commit, minutes | CI |
| one batch, rerunnable from scratch | Kubernetes Job |
| idempotent, on a schedule | CronJob |
| many steps, hours–months, humans, side effects | Temporal (CI only dispatches: fire and forget) |

---

## 7. My results

| What | Result |
|---|---|
| Bad script kills (agent run 2026-12-11) | see section 1 |
| Course tests (agent run) | 8 passed in 57 s |
| Exercise 5 tests (agent run) | 4 passed in 13 s |
| `datetime.now()` in workflow (agent run, test server) | `RestrictedWorkflowAccessError: Cannot access datetime.datetime.now.__call__ from inside a workflow` |
| Dev server up, UI seen | ... |
| Worker killed mid-PDF: resumed at pdf ... on w2 after ... s | ... |
| IRS_FAIL_TIMES=3: attempts / intervals seen in the UI | ... |
| Reject → compensation log lines | ... |
| Dispatch job green, workflow still running | ... |
| `docker stats` before/after stopping a cluster | ... MiB → ... MiB |
| What broke for me | ... |
