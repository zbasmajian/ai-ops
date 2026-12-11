# LEARNING: Agent harness, hand-rolled vs Google ADK (Day 34)

A reference for Day 34: the **harness** around a model (loop, tools, limits, resume, approval,
fan-out) matters more than the model. The same coverage-raising agent was written twice: a loop
I write myself, and Google ADK 2.13.0. Both are driven by a scripted mock model, so everything is
offline and free. Companion to Day 27 (Temporal) and Day 35 (durable agents). Written for future me.

---

## 0. The tools

| Tool | How | Notes |
|---|---|---|
| `google-adk==2.13.0` | in the `agent-harness:dev` image (`requirements.txt`) | pinned; the tests check its behaviour, not its docs |
| pytest 9.2 / pytest-cov 7.1 | same image | |
| Docker image `agent-harness:dev` | `docker build` from a small context (`$env:TEMP\d34-ctx` = day folder + `capstone\gen`) | also what goes into kind |
| `kubectl` + kind | only for the fan-out on the cluster | namespace `agent-harness` |

**Windows:** the tests can't run natively (`fcntl` in the fake kubectl, `add_signal_handler` in
`adk/run_repo.py`). Container it is: `function AH { docker run --rm -e PYTHONDONTWRITEBYTECODE=1 @args }`.

---

## 1. The 18 concerns (the real content of the day)

C01 rate limits/backoff · C02 idempotent job creation · C03 TTL/cleanup · C04 OOM/eviction ·
C05 retry with a budget · C06 loop termination · C07 tool dispatch/errors/malformed output ·
C08 context compaction · C09 token/cost budgets · C10 timeouts (step + job) · C11 partial failure ·
C12 checkpoint/resume · C13 fan-in · C14 PR/branch dedup · C15 sandbox & secrets · C16 structured
logs · C17 human approval · C18 graceful cancellation.

Each is fenced by `# >> Cnn ...` / `# << Cnn` in the code; `python tools/count_concerns.py` counts
lines per concern per owner (hand_rolled / adk / shared).

**What a framework takes over:** the model↔tool loop, schemas from function signatures,
sessions + resume, a call cap, a context-filter hook. **What stays mine in both:** when to stop,
budgets, approval policy, retries of model errors (ADK doesn't retry inside an agent tree), the
whole orchestrator (C02–C05, C11, C13, C15), idempotent tools (C14).

---

## 2. Key commands

```powershell
AH agent-harness:dev python -m pytest tests -q -p no:cacheprovider        # ~4 min, 75 cases (course)
AH agent-harness:dev python tools/count_concerns.py
AH -e REPO_NAME=billing-py-001 -e CHAOS=billing-py-001:stuck -e WORK_DIR=/tmp/w -e STATE_DIR=/tmp/s -e FORGE_DIR=/tmp/f `
   agent-harness:dev python -m hand_rolled.agent_loop          # or adk.run_repo
```

- Worker contract: env in, `RESULT {json}` on stdout, JSON logs on stderr. Exit `0` done,
  `75` retry later, `137` OOM/killed, `143` cancelled, `1` crash.
- `CHAOS=repo:fault+fault,repo2:fault`. Faults: `stuck bad_test bad_tool malformed_json
  malformed_args rate_limit:N oom@K crash@K hang die_at_test@K`.
- Same stuck model, different verdicts: hand-rolled says `stuck_loop` (3 identical calls), ADK says
  `no_progress` (the `CoverageGate` sees coverage not rising).

---

## 3. Gotchas

1. The naive loop treats a **malformed reply as success** (no tool calls = "done"). Scariest failure:
   it reports success having done nothing.
2. `BUDGET_USD` uses the mock's invented price. With a real model it is **not** a spending limit;
   set one at the provider.
3. Resume needs the state to survive the pod: the lab uses a node-local `hostPath`, so a retry on
   **another node** starts from zero (that's Homework 3).
4. Adding a `C19` marker breaks `test_every_concern_in_the_catalogue...` until the expected range
   in `tests/test_concerns.py` is extended.
5. The image runs as user 10001: mounted folders may not be writable → `--user root` for that run.
6. `docker build` from the repo root sends the whole repo (and `cosign.key`) as context: use a
   small context folder.
7. PowerShell: `-e NAME` (no value) passes a variable into the container without writing it on
   the command line. Good for keys.

---

## 4. Mental model

```
 orchestrator (yours, any engine) ──kubectl──▶ Job per repo ──▶ worker = harness + model + tools
   cap, retries+budget, ledger, adopt existing Jobs           limits, resume, approval, idempotent PR
```

A framework replaces the **middle of the worker**, not the edges. Decide with the line counts:
if most of your lines are in C02–C05/C11–C15, a framework saves little; a durable runtime
(Temporal, Day 35's Eve) may save more.

---

## 5. Day 34 results

| What | Result |
|---|---|
| Test suite in the container | ... passed / ... failed, time ... |
| `count_concerns.py`: hand vs adk vs shared totals | ... |
| My `die_at_test@2` resume run: second run `resumed: true`? | ... |
| kind run (if done): by_status, retries, PRs, duplicates | ... |
| Homework option | ... |
| What broke | ... |
