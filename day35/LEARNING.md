# LEARNING: Durable AI agents with Eve (Day 35)

A reference for Day 35: what happens to an agent when its process is `kill -9`ed, in four
implementations: a plain loop, **Eve** (`eve@1.0.0-rc.5`, Vercel, release candidate),
**Temporal** (Python SDK 1.35.0) and **Google ADK** 2.13.0 with SQLite sessions. Same scripted
model, same tools, a ledger file that counts every side effect. Companion to Day 27 (Temporal) and
Day 34 (the harness). Written for future me.

---

## 0. The tools

| Tool | Version | How |
|---|---|---|
| Node | ≥ 24 (I have 26.13.0) | runs `.ts` directly (type stripping) |
| eve, ai, zod | 1.0.0-rc.5, ^7, ^4 | `npm run install:eve` (into `eve-app/node_modules`) |
| Temporal CLI | 1.10.0 | only for `temporal/crash_lab.py` (`temporal server start-dev`) |
| temporalio | 1.35.0 | venv; tests use the time-skipping test server (auto-download) |
| google-adk | 2.13.0 | venv |
| Docker `node:24-bookworm-slim` | | for the Eve crash lab (needs POSIX process groups) |

PowerShell: `npm.cmd` dodges the execution-policy block on `npm.ps1`.

---

## 1. The one idea

**Durable ≠ exactly-once.** A durable runtime records each finished step and replays it instead of
re-running it. The step that was *in flight* when the process died has no recorded result, so it
**runs again**. If it already did its side effect, the effect happens twice, unless the tool is
idempotent (a **stable key** checked before acting: `coverage-pr:<repo>`).

> Approval is consent, not deduplication. (comment in `open_pr.ts`)

| | plain | Eve | Temporal | ADK |
|---|---|---|---|---|
| who restarts | me, from step 1 | restarted server | server → any worker after activity timeout | my supervisor |
| record | memory | `.eve/.workflow-data` | Temporal DB | SQLite session |
| approval after kill | lost, ask again | same interaction still open | signal still awaited | confirmation in session |
| interrupted tool | redone (with everything) | `abandoned` → model repeats | re-run (at-least-once) | re-run |
| durable timer | no | `sleep` in a workflow tool | yes | no |

---

## 2. Key commands

```powershell
$t="$env:TEMP\d35"; Copy-Item -Recurse C:\Workspace\aiops-training\day-35-durable-agents-eve\durable-agents-eve $t; cd $t
npm.cmd test                    # 10 tests
npm.cmd run lab:plain           # plain-loop scenarios
docker run --rm -v "${PWD}:/lab" -w /lab node:24-bookworm-slim sh -c "npm run install:eve && npm run build && npm run lab"
cd temporal; python -m pytest -q          # venv with temporal/requirements.txt
cd ..\adk;   python -m pytest -q; python crash_lab.py
```

Knobs: `LAB_DIR`, `LAB_STEP_MS`, `LAB_DIE_AT=tool:before|after`, `LAB_NO_IDEMPOTENCY=1`,
`LAB_FAIL_REPO=<repo>`, `LAB_SLEEP=12s`.

Eve's HTTP protocol (what the lab drives): `POST /eve/v1/session` → id;
`GET /eve/v1/session/<id>/stream?follow=false` → facts; `POST /eve/v1/session/<id>` with
`{answers:[{interactionId, optionId:"approve"}]}`. Facts to know: `interaction.opened/settled`,
`call.settled {outcome: "abandoned", reason: "step-interrupted"}`, `turn.settled`.

---

## 3. Gotchas

1. On Windows a "SIGKILL" is just termination with **exit code 1**: one unit test fails
   (`status 1 !== null`), the plain lab prints `exit 1`. Behaviour is the same.
2. The Eve lab kills a **process group** (`process.kill(-pid)`), and the Temporal lab uses
   `os.killpg`: POSIX only → Linux container.
3. `node_modules` installed in a Linux container is for Linux: don't reuse that folder natively.
4. The scripted model **always repeats** an interrupted call. A real model might check first, or
   might not. Don't conclude "Eve repeats tools"; *the model* chose to.
5. Eve is an RC: check claims against the pinned version with a test, not memory or docs alone.
6. The Eve channel uses `none()` auth: anonymous. Lab only.

---

## 4. Mental model

```
 step done ──record──▶ (survives)        step in flight ──kill──▶ no record ──▶ runs again
                                                                   └─ safe only if idempotent (stable key)
 wait for human / timer ──durable──▶ survives the kill, costs nothing while parked
```

Pick the runtime by **who restarts** and **where the record lives**; make every external side
effect idempotent whatever you pick.

---

## 5. Day 35 results

| What | Result |
|---|---|
| `npm test` on Windows (2026-12-11, Node 26.13.0) | 9 pass, 1 fail (SIGKILL → exit 1 on Windows) |
| `npm run lab:plain` on Windows | all scenarios held |
| Eve lab in the container | ... |
| Temporal tests / crash lab | ... / ... |
| ADK tests / crash lab | ... / ... |
| Homework option | ... |
| What broke | ... |
