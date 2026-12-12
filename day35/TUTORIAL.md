# Day 35 tutorial: durable AI agents (Eve, Temporal, ADK) and `kill -9`

## Purpose

An agent that works for an hour (tests, commits, waiting a day for a human to approve a PR) will
be killed mid-run sooner or later: a deploy, a node drain, an OOM. Today you take Day 34's
coverage agent and kill its process at the worst moments. You do it with four implementations: a
plain in-memory loop, **Eve** (Vercel's durable agent framework, release candidate), **Temporal**
(Day 27) and **Google ADK** with a SQLite session. You'll see what each one remembers, who
restarts the work, where the record lives, and the uncomfortable part: *durable does not mean
exactly-once*. A tool that ran but whose result wasn't saved will run again. Only an idempotent
tool, one with a stable key, makes that harmless. In a company this decides whether a crashed
agent costs nothing, costs a repeated approval, or opens two pull requests. Afterwards you'll be
able to read a crash transcript, name the guarantee each runtime gives, and make a side effect
safe to repeat.

Learning objectives:

- explain "durable execution": recorded steps, replay, durable waits and timers
- show, with a ledger, which steps re-ran after a `kill -9` in each implementation
- tell "the tool is at-least-once" apart from "the tool is idempotent", and fix a naive tool with a stable key
- compare who starts recovery (a server, a supervisor, you) and where the record lives (files, Temporal's DB, SQLite)
- run the Node and Python labs from PowerShell, and know which parts need Linux

A step-by-step walkthrough from zero. Homework answers: [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My notes: [`LEARNING.md`](LEARNING.md).

**Checked on 2026-12-11, and what that means.** Windows 10, Windows PowerShell 5.1, **Node
v26.13.0**, on a copy of the folder in `$env:TEMP`. Run for real: `npm test` (**10 tests: 9
passed, 1 failed**; the failure is a Windows difference, explained in Step 2) and
`npm run lab:plain` (**"all scenarios held"**, with one Windows difference in the wording). **Not
run:** `npm run install:eve`/`build` and the five Eve scenarios (they `kill -9` a process group,
which Windows can't do, so they belong in a Linux container, Step 4), and the Temporal and ADK labs
(Python installs; the machine was shared and short of memory). Outputs for those are the
**course's own captures** (`lab/captured-output*.txt`), marked *course capture*.

**Time:** about 2.5 hours. **Cost:** nothing; no model, no Vercel account, no forge.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The shared pieces: steps, ledger, scripted model](#step-1-shared-pieces)
  - [Step 2. The plain loop and the unit tests (Windows, native)](#step-2-plain)
  - [Step 3. The Eve app, file by file](#step-3-eve-app)
  - [Step 4. The Eve crash lab, in a Linux container](#step-4-eve-lab)
  - [Step 5. Temporal](#step-5-temporal)
  - [Step 6. ADK](#step-6-adk)
  - [Step 7. Compare](#step-7-compare)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- **Node 24 or newer** (`node --version`; Eve's `engines` says `>=24`; Node 22 is too old). Node
  runs `.ts` files directly since v23.6 (type stripping), which is how `plain-loop.ts` and the tests run.
- In PowerShell, `npm` may be blocked by the execution policy (it's `npm.ps1`). Either
  `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, or type **`npm.cmd`** (I did).
- Docker Desktop for Step 4 (image `node:24-bookworm-slim`, ~80 MB) and optionally Step 5.
- Python 3.12 for Steps 5–6.
- Work on a copy (the labs write `.eve/` and `node_modules/` into the app folder):

  ```powershell
  $t = "$env:TEMP\d35"
  Remove-Item -Recurse -Force $t -ErrorAction SilentlyContinue
  Copy-Item -Recurse C:\Workspace\aiops-training\day-35-durable-agents-eve\durable-agents-eve $t
  cd $t
  ```

## A1. What Windows can't do today

| Lab code | Why it fails on Windows |
|---|---|
| `process.kill(process.pid, "SIGKILL")` (the "die" switch in `lab.ts`) | Windows has no signals: Node ends the process with **exit code 1**, not "killed by SIGKILL" (`status: null`). Works, but reads differently |
| `process.kill(-pid, "SIGKILL")` in `lab/lib.mjs` (kill the `eve start` **process group**) | negative pids = process groups: POSIX only. The kill silently does nothing, `waitForDeath` times out, the Eve scenarios fail |
| `os.killpg(...)`, `start_new_session=True` in `temporal/crash_lab.py` | POSIX only |

So: Steps 1–2 native, Step 4 in a Linux container, Steps 5–6 tests native or in a container, crash labs in a container.

---

# Part B: The ideas

## B1. Durable execution in one picture

```
 plain loop:     [ step1 step2 step3 | kill ]  → restart → step1 step2 step3 ...   (state was in memory)
 durable:        step1 ✓ recorded, step2 ✓ recorded, step3 … kill
                 restart → replay: step1, step2 read from the record (not re-run) → step3 runs again
                                                                                     ^^^^^^^^^^^^^^^^^^
                 the step that was IN FLIGHT has no recorded result: it runs again ("at least once")
```

- A **recorded step** isn't re-executed after a crash; its saved result is used.
- A **durable wait** (for a human, or a timer) costs nothing while parked and survives a restart.
  The approval and the "sleep 12 s" in the lab are both durable waits.
- The step in flight at the crash **runs again**. If it had already done its side effect (created
  the PR) you get it twice, unless the tool is **idempotent**: it uses a stable key
  (`coverage-pr:<repo>`) and checks before acting.

## B2. The four implementations

| | Who notices the crash and restarts | Where the record lives |
|---|---|---|
| plain loop | nobody; you rerun it, from step 1 | memory (gone) |
| Eve (`eve start`, local world) | the restarted server resumes sessions | `eve-app/.eve/.workflow-data/` (files) |
| Temporal | the server times out the activity and gives it to any worker | Temporal's database (dev server: SQLite / in memory) |
| ADK | you (a supervisor) start a process that resumes the invocation | SQLite session file |

## B3. The lab's "world"

No git, no forge, no model. Every tool appends to `$LAB_DIR/ledger.jsonl`
(`{"pid":..., "event":"start"|"done", "tool":..., "repo":...}`); the "forge" is `$LAB_DIR/forge.json`.
Counting ledger lines tells you how often each step ran and in which process.

| Knob | Effect |
|---|---|
| `LAB_DIR` | where ledger, forge and state go (each lab uses a fresh temp dir) |
| `LAB_STEP_MS` | how long each fake step takes |
| `LAB_DIE_AT=tool:before` / `tool:after` | the process kills itself before/after that tool's side effect (once) |
| `LAB_NO_IDEMPOTENCY=1` | `open_pr` without its dedupe check |
| `LAB_FAIL_REPO=repo-005` | `run_tests` throws for that repo (permanent failure) |

---

# Part C: The walkthrough

## Step 1. Shared pieces

`eve-app/agent/lib/steps.ts`: the real work of each tool, framework-free:

```ts
export async function openPr(repo: string) {
  ledger({ event: "start", tool: "open_pr", repo });
  maybeDie("open_pr", "before");                          // LAB_DIE_AT=open_pr:before
  await pause(stepMs());
  const key = `coverage-pr:${repo}`;                      // the STABLE KEY
  const prs = pullRequests();
  const existing = process.env.LAB_NO_IDEMPOTENCY ? undefined : prs.find((p) => p.key === key);
  if (!existing) savePullRequests([...prs, { repo, key }]);   // the side effect
  maybeDie("open_pr", "after");                           // LAB_DIE_AT=open_pr:after: effect done, result not recorded
  ledger({ event: "done", tool: "open_pr", repo, created: !existing });
  return { repo, key, created: !existing };
}
```

`writeTestFile` is idempotent the same way (the file name comes from the repo). `gitCommit` sets a
flag. `runTests` reports coverage `40 + 25 × tests written`.

`eve-app/agent/lib/scripted-model.ts`: `decide(prompt)` is a pure function of the conversation:
follow the plan `run_tests → write_test_file → run_tests → git_commit → open_pr`, then say
`finished <repo>: 5 steps done`. A tool result containing *"may or may not have taken effect"*
(what Eve writes for an interrupted call) doesn't count as done, so the "model" **repeats** that
call. A real model might check first; this one is deliberately naive. The Python labs use the same
logic from `py/lab_common.py`.

## Step 2. Plain

File: `plain/plain-loop.ts`: model decides, run the tool, append the result, repeat. All state in
memory. The approval is a file `$LAB_DIR/approvals/<repo>` that the loop **deletes** after reading
it (a click is consumed).

```powershell
npm.cmd test
#  ✖ a plain loop that dies after its approval was consumed starts over from step 1 and needs a second approval (741ms)
#  ✔ a plain loop with a non-idempotent tool opens a second pull request after a crash (1219ms)
#  ✔ the scripted model follows the plan, one tool per turn, then stops
#  ✔ the scripted model repeats a call whose result says it may not have taken effect
#  ✔ the scripted model reports a failed tool and stops
#  ✔ coverage rises after the test file is written
#  ✔ writing the test file twice leaves one file
#  ✔ open_pr with a stable key creates one pull request however often it runs
#  ✔ without the dedupe check a repeated open_pr opens two pull requests
#  ✔ an injected permanent failure makes run_tests throw
#  ℹ tests 10
#  ℹ pass 9
#  ℹ fail 1                                   ← my run, 2026-12-11, Windows, Node 26.13.0
```

| Piece | Meaning |
|---|---|
| `npm.cmd test` | runs the `test` script in `package.json`: `node --test tests/*.test.ts` (Node expands the glob itself, so it works in Windows' cmd too) |
| `npm.cmd` instead of `npm` | avoids the execution-policy block on `npm.ps1` |

**Why the one failure.** The test asserts that the first run was *killed by a signal*:
`assert.equal(run(...).status, null, "first run is killed by SIGKILL")`. On Linux a SIGKILLed child
has `status: null`, `signal: 'SIGKILL'`. On Windows, `process.kill(pid, "SIGKILL")` terminates the
process with **exit code 1**, so `status` is `1`:

```
AssertionError: first run is killed by SIGKILL
  1 !== null
```

The behaviour the test is really about (the loop restarts from step 1 and asks for approval again)
is the same; only the way death is reported differs. On Linux (or in the container of Step 4) all
10 pass, per the course.

```powershell
npm.cmd run lab:plain
#  === PLAIN LOOP: a person approved the pull request, then the process died before it ran ===
#    run 1: exit 1; the approval was consumed: approval_consumed x1        ← Linux prints "exit killed by SIGKILL"
#    run 2 (restart): exit 1; it redid the work and is asking again: approval_requested x2
#    run 3 (second click): exit 0: plain loop: finished billing-001: 5 steps done
#    ok: run_tests finished 6 times for 2 needed: every restart began at step 1
#    ok: the test file was written 3 times
#    ok: the human was asked three times for one pull request
#    ok: (one pull request, only because this tool is idempotent)
#  === PLAIN LOOP: crash after the pull request was created, with a non-idempotent tool ===
#    pull requests in the forge: 2
#    ok: two pull requests for one repository
#  all scenarios held                                                       ← my run, 2026-12-11
```

Read it: one approval click was **lost** with the process; the human had to click again; `run_tests`
ran 6 times for 2 needed. And with a naive `open_pr`, a crash right after creating the PR gives **two
PRs**. That's the "before" picture.

## Step 3. Eve app

Eve (`eve@1.0.0-rc.5`) is file-based: an `agent/` folder with an agent definition, instructions,
channels and tools. `eve build` compiles it; `eve start` serves it with an HTTP protocol on
`/eve/v1/...`, and runs each session as a **workflow** in a "world" (local = files under `.eve/`).

| File | What it is |
|---|---|
| `package.json` | deps `eve@1.0.0-rc.5`, `ai@^7` (Vercel AI SDK), `zod@^4`; scripts `build`/`start`/`dev`/`info` |
| `agent/agent.ts` | `defineAgent({ model: scriptedModel, modelContextWindowTokens: 100_000 })`. For a real model you'd put a model id here |
| `agent/instructions.md` | the system prompt: the 5 steps, "never open a second pull request" |
| `agent/channels/eve.ts` | the HTTP channel; auth `[localDev(), none()]` = **anonymous**, lab only (listens on 127.0.0.1) |
| `agent/tools/run_tests.ts`, `write_test_file.ts`, `git_commit.ts` | `defineTool({ description, inputSchema: z.object({repo}), execute: ({repo}) => step(repo) })` |
| `agent/tools/open_pr.ts` | same plus `approval: { request: always(), prompt: ... }`: every call **parks** the session until a person answers. Comment: *"Approval is consent, not deduplication"* |
| `agent/tools/ci_gate.ts` | a **workflow tool**: body marked `"use workflow"`, side effects in `"use step"` functions (`queryCi` throws `RetryableError` twice, `maxRetries = 5`), and a durable `sleep(LAB_SLEEP)` between steps |
| `agent/lib/*` | Step 1 |

The test harness talks to the server like a client would (`lab/lib.mjs`):
`POST /eve/v1/session {message}` → sessionId; `GET /eve/v1/session/<id>/stream?follow=false` →
"facts" (`interaction.opened` = waiting for approval, `call.settled` with `outcome`,
`turn.settled` = done); `POST /eve/v1/session/<id> {answers:[{interactionId, optionId:"approve"}]}`.

## Step 4. Eve lab

The five Eve scenarios start a real `eve start` and kill its whole process group: run them in Linux.
One container with your copy mounted:

```powershell
cd $env:TEMP\d35
docker run --rm -v "${PWD}:/lab" -w /lab node:24-bookworm-slim sh -c "npm run install:eve && npm run build && npm test && npm run lab"
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/lab" -w /lab` | mount the copy and work there (braces: `"$PWD:/lab"` breaks in PowerShell) |
| `node:24-bookworm-slim` | Node 24, the version the course verified (24.19.0) |
| `npm run install:eve` | `npm install --prefix eve-app`: downloads eve, ai, zod (needs the npm registry; free) |
| `npm run build` | `eve build` in `eve-app` |
| `npm run lab` | all scenarios: plain + the five Eve ones. `npm run lab:eve` = only Eve |
| `&&` | inside `sh -c "..."`: the container's shell runs it, not PowerShell |

`node_modules` installed by Linux lands in your copy; don't reuse that copy natively on Windows
(native modules, if any, would be Linux builds): delete it afterwards.

What you should see (course capture, abridged; yours has other ids and times):

```
=== EVE, killed while parked at the approval gate ===
  session wrun_01M6PKKSJV8KK... is parked on approval CHNd4MYHoQQ45pnc
  ledger before the kill: run_tests, write_test_file, run_tests, git_commit
  kill -9 on the whole server process group
  server restarted (new process)
  ok: the same approval request is still open after the restart
  ok: no finished step ran again
  ok: one pull request
  ok: the steps ran in two different processes (before and after the kill)

=== EVE, process dies in the middle of a tool call (after its effect, before the step was saved) ===
  the interrupted call was recorded as: [{"callId":"call-4","outcome":"abandoned","reason":"step-interrupted"}]
  write_test_file started 2x, finished 1x
  ok: the tool call ran again: eve told the model the call may not have taken effect, and the model repeated it

=== EVE, process dies right after the pull request was created (NAIVE tool, no dedupe) ===
  eve asks for approval again (IxS4GI0EUtEIbutv); the model wants to repeat the call. Approving.
  ok: TWO pull requests: durability did not make the naive tool exactly-once

=== EVE workflow tool: retries with a delay, then a durable sleep that spans a kill -9 ===
  ok: the step failed twice with RetryableError and succeeded on attempt 3
  kill -9 at +2.3s, during the 12 s sleep; waiting 14 s with the server dead
  restarted; the run finished 0.3s after the restart
  ok: the timer had already elapsed while the process was dead, so the run continued at once

=== EVE fan-out: 8 repositories, concurrency 4, kill -9 mid-run, one repository fails for good ===
  ok: partial failure: exactly the injected repository failed
  ok: 7 pull requests, one per healthy repository, none duplicated
all scenarios held
```

Four lessons in those lines: a **parked approval survives** the kill (same interaction id); an
interrupted call is recorded as **`abandoned`** and the model is told *"may or may not have taken
effect"*, so it re-runs it; **durability is not exactly-once** (naive tool → 2 PRs; stable key → 1);
a **durable timer** keeps running while the process is dead.

## Step 5. Temporal

Files: `temporal/agent_workflow.py`: the loop is the workflow; the model call (`decide_activity`)
and each tool (`tool_activity`) are **activities**; approval is a **signal** plus
`workflow.wait_condition(..., timeout=4h)`; tool activities have `start_to_close_timeout=5s` and
`RetryPolicy(initial_interval=1s, maximum_attempts=5)`. `worker.py` runs a worker on task queue
`coverage-agent`. Nothing AI-specific: it's the Day 27 pattern.

Tests use Temporal's **time-skipping** test server (downloaded by the SDK on first use), so the
4-hour approval timeout passes instantly. Native Windows should work for the tests (not verified):

```powershell
python -m venv $HOME\.venvs\day35-temporal
& $HOME\.venvs\day35-temporal\Scripts\Activate.ps1
pip install -r $env:TEMP\d35\temporal\requirements.txt          # temporalio==1.35.0, pytest, pytest-asyncio
cd $env:TEMP\d35\temporal
python -m pytest -q
#  expected (course): 5 passed: approved run opens one PR, denied opens none, 4 h approval timeout, interrupted call repeated, open_pr idempotent
deactivate
```

The **crash lab** (`crash_lab.py`) needs the Temporal CLI 1.10.0 (`temporal server start-dev`) and
kills the worker's process group (`os.killpg`): Linux. In a container:

```powershell
docker run --rm -v "$env:TEMP\d35:/lab" -w /lab/temporal python:3.12-slim sh -c `
  "apt-get update -qq && apt-get install -y -qq curl >/dev/null && curl -sSL https://github.com/temporalio/cli/releases/download/v1.10.0/temporal_cli_1.10.0_linux_amd64.tar.gz | tar xz -C /usr/local/bin temporal && pip install -q -r requirements.txt && python crash_lab.py"
```

(The release URL follows the CLI's usual naming; check the releases page if it 404s.) Course capture:

```
=== TEMPORAL, worker killed while the workflow waits for approval ===
  ok: no finished activity ran again
  ok: the first four steps ran in the first worker; the second worker replayed them from history and only ran open_pr
=== TEMPORAL, worker dies in the middle of an activity (after its effect, before the result was recorded) ===
  worker died inside write_test_file; the server is waiting for the activity timeout (5 s) before it retries
  ok: the interrupted activity ran again: activities are at-least-once
all scenarios held
```

## Step 6. ADK

`adk/coverage_agent.py`: an ADK `LlmAgent` with a stub model, tools as `FunctionTool`s, `open_pr`
with **`require_confirmation=True`**, `SqliteSessionService`, and the experimental
`ResumabilityConfig`. ADK has no server: each step is a short-lived OS process
(`worker_process.py`), and **you** are the supervisor that starts the next one.

```powershell
python -m venv $HOME\.venvs\day35-adk
& $HOME\.venvs\day35-adk\Scripts\Activate.ps1
pip install -r $env:TEMP\d35\adk\requirements.txt                # google-adk==2.13.0, pytest
cd $env:TEMP\d35\adk
python -m pytest -q        # expected (course): 3 passed: pause+approve in a new process, crash+resume, denied = no PR
python crash_lab.py        # the "die" switch is exit 137 by the process itself, so this may work natively (not verified)
deactivate
```

Course capture:

```
=== ADK, pause for confirmation, answered by a different process ===
  ok: the run stopped at the confirmation request and the process is gone (nothing waits in memory)
  ok: a new process answered the confirmation from the SQLite session and the run finished
=== ADK, a process dies inside a tool call; a supervisor resumes the invocation ===
  ok: the interrupted tool ran again: tools are at-least-once
all scenarios held
```

## Step 7. Compare

| Question | plain | Eve | Temporal | ADK |
|---|---|---|---|---|
| After a kill, who restarts the work? | you, from step 1 | the restarted `eve start` | the server, after the activity timeout, on any worker | your supervisor, by invocation id |
| Where's the record? | nowhere | `.eve/.workflow-data/` (local world; Postgres world in production) | Temporal DB | SQLite session |
| Approval survives the kill? | no (click lost) | yes (same interaction) | yes (signal + durable wait) | yes (confirmation in the session) |
| Interrupted tool | redone with everything else | re-run (model told "abandoned") | re-run (at-least-once) | re-run |
| Exactly-once side effects? | no | **no** | **no** | **no**: only a stable key does that |
| Durable timers | no | yes (`sleep` in a workflow tool) | yes | no (you'd schedule it) |

---

# Part D: Clean up

```powershell
cd $HOME
Remove-Item -Recurse -Force "$env:TEMP\d35", "$HOME\.venvs\day35-temporal", "$HOME\.venvs\day35-adk" -ErrorAction SilentlyContinue
Get-ChildItem $env:TEMP -Directory -Filter 'eve-lab-*' | Remove-Item -Recurse -Force        # lab dirs from native runs
Get-ChildItem $env:TEMP -Directory -Filter '*plain-loop-test-*' | Remove-Item -Recurse -Force
Get-ChildItem $env:TEMP -Directory -Filter 'durable-agents-eve-test-*' | Remove-Item -Recurse -Force
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `npm : File ...npm.ps1 cannot be loaded because running scripts is disabled` | execution policy | `npm.cmd ...`, or `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `SyntaxError` / "Unknown file extension .ts" | Node older than 23.6 | Node 24+ (`node --version`) |
| `npm test`: `first run is killed by SIGKILL  1 !== null` | Windows reports a kill as exit code 1 | expected on Windows; Linux passes |
| `lab:plain` says `run 1: exit 1` instead of `killed by SIGKILL` | same | fine |
| Eve scenario: `eve start did not become healthy` / `timeout waiting on ...` on Windows | process-group kill not possible; or port 3121 taken | run in the container (Step 4); check `Get-NetTCPConnection -LocalPort 3121` |
| `npm run install:eve` fails: engine "node" incompatible | Node < 24 | Node 24 |
| Temporal crash lab: `FileNotFoundError: temporal` | no Temporal CLI | the container command in Step 5, or `$env:TEMPORAL_CLI` = path to `temporal.exe` |
| `AttributeError: module 'os' has no attribute 'killpg'` | Temporal crash lab on Windows | container |
| ADK pytest: `ModuleNotFoundError: lab_common` | not run from `adk\` (pytest.ini sets `pythonpath = . ../py`) | `cd` into `adk` first |

---

# Part F: Cheat sheet

```powershell
$t = "$env:TEMP\d35"; Copy-Item -Recurse C:\Workspace\aiops-training\day-35-durable-agents-eve\durable-agents-eve $t; cd $t
npm.cmd test                        # 10 node:test tests (9/10 on Windows)
npm.cmd run lab:plain               # the "before" picture
docker run --rm -v "${PWD}:/lab" -w /lab node:24-bookworm-slim sh -c "npm run install:eve && npm run build && npm run lab"
# one scenario: ... sh -c "npm run install:eve && npm run build && node lab/crash-lab.mjs eve-pr-crash"
# knobs: $env:LAB_DIR  $env:LAB_STEP_MS  $env:LAB_DIE_AT='open_pr:after'  $env:LAB_NO_IDEMPOTENCY='1'   (Remove-Item Env:\NAME after)
# ledger: Get-Content $env:LAB_DIR\ledger.jsonl | ConvertFrom-Json | Group-Object event, tool | Select-Object Count, Name
```
