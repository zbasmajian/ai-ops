# Day 33 tutorial: message queues, and why they matter in DevEx

## Purpose

Today you put a **message bus** (NATS with JetStream) between engineering tools that normally call
each other directly or hand work over through tickets and chat. A finished build becomes an
*event*. Test stages, a gate, a deploy step and a notifier react to that event without knowing
about each other. Infrastructure requests go through one front door and a YAML router. A legacy CI
gets replaced behind a facade, switched over by a flag. Real companies do this so teams can add a
consumer without touching anyone else's code, and so that a crashed worker means *redelivery*
rather than a lost request. You also get an audit trail for free: one correlation id tells the
whole story of a build. Afterwards you'll be able to run a JetStream server, reason about acks,
redelivery, replay and dedupe, write an idempotent worker, and tell when a bus is the wrong tool.

Learning objectives:

- explain stream, subject, durable consumer, ack/nak, redelivery, replay and dedupe, and show each one with the `nats` CLI
- run a choreographed pipeline (build → tests → gate → deploy → notify) and trace it by correlation id
- kill a consumer mid-message and watch JetStream redeliver it; name the three idempotency layers
- route infrastructure requests to automation or a human team with `routes.yaml`, and add a route
- describe the strangler-fig pattern: facade, flag, shadow mode, comparison
- run the course tests in a Linux container from PowerShell

A step-by-step walkthrough from zero. Homework answers: [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My notes: [`LEARNING.md`](LEARNING.md). PowerShell version of the lab script: [`lab1.ps1`](lab1.ps1).

**Checked on 2026-12-11, and what that means.** Windows 10, Docker Desktop, Windows PowerShell 5.1,
Python 3.12.10. What I actually ran: the `nats:2.11-alpine` image (`nats-server --version` →
`v2.11.17`); a JetStream server in a container on a spare host port, and
`nats server check connection` from the `natsio/nats-box` container (natscli 0.5.1) against it,
which connected (`connected to nats://host.docker.internal:...`); `lab1.ps1` parsed without errors
and its `From-State` filter was tested. I started the course test suite in a `python:3.12-slim`
container, but it **did not finish**: the machine was shared with other jobs, Docker was very slow
to start containers, and the run was stopped for low memory. So I have **no test count of my own**.
Everything marked *"course capture"* below is the course's own captured output
(`captured-output.txt`, `captured-trace.txt`, the course page), not mine. The Windows problems I
list (PYTHONPATH separator, Bash-only scripts, the wrong CLI path in a test) come from reading the
code, and the PYTHONPATH one is plain Windows behaviour. Nothing was applied to the cluster: Step 9
is for you to run.

**Time:** about 3 hours. **Cost:** nothing (all local).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A NATS server and the CLI](#step-1-a-nats-server-and-the-cli)
  - [Step 2. Lab 1: stream, consumer, ack, replay, dedupe](#step-2-lab-1)
  - [Step 3. The Python setup](#step-3-the-python-setup)
  - [Step 4. `lib/devbus.py`, the shared library](#step-4-devbus)
  - [Step 5. Lab 2: the pipeline as events](#step-5-lab-2)
  - [Step 6. Kill a consumer mid-message](#step-6-kill-a-consumer)
  - [Step 7. Lab 3: the infra request router](#step-7-lab-3)
  - [Step 8. Lab 4 and the tests, in a Linux container](#step-8-lab-4-and-the-tests)
  - [Step 9. Optional: workers on kind, Lab 5 webhooks, ClickHouse](#step-9-optional)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop running. Python 3.12 (`python --version`).
- The course folder: `C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex`.
- Two images (about 150 MB together):

  ```powershell
  docker pull nats:2.11-alpine
  docker pull natsio/nats-box:latest
  ```

## A1. PowerShell rules for today

| # | Rule | Why |
|---|---|---|
| 1 | `$env:NAME = 'x'` sets an environment variable for this window; `Remove-Item Env:\NAME` removes it | Bash's one-shot `NAME=x cmd` doesn't exist in PowerShell |
| 2 | `PYTHONPATH` entries are separated by **`;`** on Windows | Bash uses `:`; with `:` Python finds nothing and `import devbus` fails |
| 3 | JSON as an argument to a program (`nats pub subj '{"a":1}'`) loses its inner `"` in Windows PowerShell 5.1 | write it as `'{\"a\":1}'` (the `\"` survives as `"`), or publish from Python |
| 4 | Background workers: `Start-Process` (own window) or `Start-Job` | Bash's `cmd &` doesn't exist in 5.1 |
| 5 | `bash x.sh` in PowerShell starts **WSL's** Bash, not Git Bash | translate the script (I did for `lab1.sh`) or run it in a Linux container |
| 6 | `python3` usually doesn't exist on Windows | use `python` |

---

# Part B: The ideas

## B1. Why a bus between engineering tools

Today's typical company: the build server calls the test service, which calls the deploy script;
someone asks for a database in a Slack channel; a ticket waits three days. Each handoff is a
point-to-point integration, or a person.

```
 point to point                               with a bus
 build ──▶ uitest ──▶ deploy                  build ──publish──▶ [ stream ] ──▶ uitest
       └─▶ loadtest ─┘   (who calls whom?)                                  ──▶ loadtest
                                                                            ──▶ notify, audit, ... (add freely)
```

- The **producer knows nobody**. `emit_build.py` publishes `ci.build.completed` and exits.
- **Adding a listener changes no one else.** `notify.py` and `audit_sink.py` just subscribe.
- **A crash is not a loss.** The message stays in the stream until someone acks it.
- **The audit trail is a consumer**: read everything from the start, write it to a table.

## B2. NATS words

| Word | Meaning |
|---|---|
| subject | dotted address, general → specific: `ci.build.completed`. Wildcards: `*` one token, `>` the rest |
| stream | JetStream's stored log for some subjects. **It owns the data**: messages are kept with no consumer |
| consumer | a cursor on a stream. **Durable** = has a name; the server remembers its position across restarts |
| pull consumer | the worker asks for messages (`fetch`) when it's ready. Good for work queues |
| ack / nak / term | done / redeliver later / never redeliver |
| ack wait | how long the server waits for an ack before redelivering (`tries: 2`) |
| max deliver | after this many tries, give up (the labs then dead-letter it: `dlq.<subject>`) |
| `Nats-Msg-Id` | header; the stream drops a second message with the same id inside its duplicate window (2 min) |

Delivery is **at least once**: you may get a message twice (after a crash, a slow ack), never zero
times once stored. So every worker must be **idempotent**: handling it twice = handling it once.

## B3. Choreography versus orchestration

Choreography (today): each worker reacts and announces. No conductor. The price: "wait for both
UI and load tests" needs state you own (`gate.py`'s little table), and "where is build X?" needs a
correlation id. Orchestration (Temporal, Day 27): one workflow function owns the order; the join is
a couple of lines. Rule of thumb: **bus between teams and tools, workflow inside one story.**

---

# Part C: The walkthrough

## Step 1. A NATS server and the CLI

```powershell
docker run -d --name nats -p 4222:4222 -p 8222:8222 nats:2.11-alpine -js -m 8222
docker logs nats
#  [1] ... [INF] Starting nats-server
#  [1] ... [INF]   Version:  2.11.17
#  [1] ... [INF] Starting JetStream
#  [1] ... [INF] Listening for client connections on 0.0.0.0:4222
#  [1] ... [INF] Server is ready
```

| Piece | Meaning |
|---|---|
| `-d --name nats` | run in the background, call the container `nats` (so you can stop it by name) |
| `-p 4222:4222` | client port: Python and the CLI connect here |
| `-p 8222:8222` + `-m 8222` | the HTTP monitoring port (`http://localhost:8222/jsz` shows JetStream stats) |
| `nats:2.11-alpine` | the version the course pins |
| `-js` | turn on **JetStream** (persistence). Without it you get plain fire-and-forget NATS |

No `-sd` (storage dir) here, so the data lives inside the container and disappears with it: fine for
a lab. (If port 4222 is taken, use `-p 14222:4222` and change the URLs below to `:14222`.)

The CLI runs in a container too. Define a shortcut **in each new PowerShell window**:

```powershell
$env:NATS_URL = 'nats://host.docker.internal:4222'
function nats { docker run --rm -i -e NATS_URL natsio/nats-box:latest nats @args }
nats server check connection
#  OK Connection OK:connected to nats://host.docker.internal:4222 in 1.3ms OK:rtt time 143µs ...
```

| Piece | Meaning |
|---|---|
| `host.docker.internal` | "my laptop" as seen from inside a Docker Desktop container. `127.0.0.1` inside the nats-box container would be the nats-box container itself |
| `function nats { ... @args }` | typing `nats stream ls` runs `docker run ... nats stream ls`; `@args` passes on what you typed |
| `--rm -i` | delete the container afterwards; `-i` keeps stdin open so piped input reaches `nats` |
| `-e NATS_URL` | copy this window's `NATS_URL` into the container |

> **What happened to me:** with Docker busy (other jobs running), each `nats` call took long to
> start, and the check said `CRITICAL Connection Crit:connected to ... connect time exceeded 1`:
> it *did* connect, just slowly. On a quiet machine each call takes 1–2 s. If that's too slow for
> you, use native binaries instead: download the `windows-amd64` zips of `nats-server` (v2.11.x)
> and `natscli` (v0.5.1) from their GitHub release pages, unzip into `$HOME\mq-tools`,
> `$env:Path += ";$HOME\mq-tools"`, and then `nats` is the real `nats.exe` talking to
> `nats://127.0.0.1:4222`.

## Step 2. Lab 1

File: `mq-devex/lab1-bus-basics/lab1.sh` (Bash). The PowerShell translation is
[`lab1.ps1`](lab1.ps1): same eight steps, same commands. Run it (with the server from Step 1):

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day33
.\lab1.ps1
```

(If it says *"running scripts is disabled"*: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once.)

What each step does, and what the course capture shows (yours will have other times):

**0–1. Create the stream.**

```powershell
nats stream add ENG --subjects "eng.>,infra.>" --storage file --retention limits --max-age 7d --defaults
```

| Flag | Meaning |
|---|---|
| `ENG` | the stream's name |
| `--subjects "eng.>,infra.>"` | store every message published to any subject under `eng.` or `infra.` |
| `--storage file` | on disk (vs `memory`) |
| `--retention limits` | keep messages until a limit (age/size/count) removes them, *not* when consumed. (`workqueue` retention would delete on ack) |
| `--max-age 7d` | the limit: one week |
| `--defaults` | don't ask about every other option |

**2. Publish three messages.** In `lab1.ps1` the JSON is written `'{\"repo\":\"orders-api\",...}'`.
That's rule 3: without the backslashes Windows PowerShell 5.1 hands `{repo:orders-api,...}` to
Docker. The `\"` is the escape that the C runtime of the called program turns back into `"`.

```
Messages: 3          ← stored, although nobody is listening   (course capture)
Number of Subjects: 2
```

**3. A durable pull consumer.**

```powershell
nats consumer add ENG build-worker --pull --filter "eng.build.completed" --ack explicit --deliver all --replay instant --max-deliver 4 --wait 30s --defaults
```

| Flag | Meaning |
|---|---|
| `build-worker` | durable name: the server remembers its position |
| `--pull` | the worker asks for messages |
| `--filter eng.build.completed` | only build events; the `infra.request.k8s` message is not for it |
| `--ack explicit` | each message must be acked one by one |
| `--deliver all` | start at the first stored message |
| `--max-deliver 4` | at most 4 tries per message |
| `--wait 30s` | the **ack wait**: unacked after 30 s → redeliver |

`Unprocessed Messages: 2`, not 3: the filter.

**4–5. Ack one, leave one unacked.**

```
[04:13:37] subj: eng.build.completed / tries: 1 / cons seq: 1 / str seq: 1 / pending: 1
{"repo":"orders-api","sha":"4f2a9c1"}
Acknowledged message
...
Outstanding Acks: 1 out of maximum 1,000          ← the --no-ack one   (course capture)
```

Wait 30 s and run `nats consumer next ENG build-worker --count 1 --ack`: you get the billing-api
message again with `tries: 2`. That's redelivery.

**6. Replay.** A brand-new consumer `auditor` with `--deliver all` reads all three messages, including
the one `build-worker` already acked. Consumers don't take messages away from each other unless
they *share a durable name*.

**7.** Stream: 3 messages, 2 consumers; `build-worker` has 1 ack pending.

**8. Dedupe.** Two publishes with header `Nats-Msg-Id:demo-1` → `Messages: 4`, not 5.

Try it by hand afterwards (the README's "no script" part, PowerShell-quoted):

```powershell
nats pub infra.request.k8s '{\"name\":\"orders\",\"env\":\"dev\"}'
nats consumer add ENG infra-bot --pull --filter "infra.request.>" --ack explicit --deliver all --defaults
nats consumer next ENG infra-bot --count 1 --ack
nats stream view ENG
```

## Step 3. The Python setup

Work in the course folder (the `.state\` folders the workers write are git-ignored there), or on a
copy if you prefer:

```powershell
cd C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex
python -m venv $HOME\.venvs\day33
& $HOME\.venvs\day33\Scripts\Activate.ps1
pip install nats-py==2.16.0 pyyaml fastapi uvicorn httpx pytest
$py = "$HOME\.venvs\day33\Scripts\python.exe"
$env:PYTHONPATH = "$PWD\lib;$PWD\lab2-pipeline;$PWD\lab3-infra-router;$PWD\lab4-strangler;$PWD\lab5-bridges"
$env:NATS_URL   = 'nats://127.0.0.1:4222'
```

| Line | What it does |
|---|---|
| `python -m venv $HOME\.venvs\day33` / `Activate.ps1` | a private Python for today (Day 9). It lives **outside** the course folder on purpose: `mq-devex/.gitignore` doesn't list `.venv/`, so a venv inside it would show up in `git status` of someone else's repo. `&` runs a script whose path is in a string |
| `$py = "...python.exe"` | remember the venv's Python, so new windows (Step 5) can use it without activating anything |
| `pip install ...` | the NATS client (pinned), YAML for the router, FastAPI/uvicorn/httpx for Lab 5, pytest. (The course also lists `chdb`, an embedded ClickHouse for the SQL tests; it's a very large download, skip it unless you want those 5 tests) |
| `$env:PYTHONPATH = "...;..."` | where `import devbus`, `import router`... are found. **`;`** between entries (rule 2) |
| `$env:NATS_URL = 'nats://127.0.0.1:4222'` | Python runs on the laptop, so it reaches the container through the published port, at `127.0.0.1`. (The CLI container used `host.docker.internal`. Same server, two names, depending on *where you stand*: the Day 10 lesson again) |

Check:

```powershell
python -c "import devbus, nats; print(devbus.STREAM, devbus.STREAM_SUBJECTS)"
#  DEVEX ['ci.>', 'infra.>', 'scm.>', 'alerts.>', 'dlq.>']
```

## Step 4. devbus

File: `mq-devex/lib/devbus.py`, the one library every lab uses. The parts that matter:

```python
STREAM = os.environ.get("DEVBUS_STREAM", "DEVEX")
STREAM_SUBJECTS = ["ci.>", "infra.>", "scm.>", "alerts.>", "dlq.>"]      # one stream for all labs
class PermanentError(Exception): ...    # bad input: never retry, dead-letter it
class Retry(Exception): ...             # transient: nak with a delay

def new_event(type_, data, source, parent=None, subject="", event_id=None):
    cid = (parent or {}).get("correlationid") or uuid.uuid4().hex   # inherit the story id, or start a new one
    return {"specversion": "1.0", "id": event_id or uuid.uuid4().hex, "source": source, "type": type_,
            "time": now(), "subject": subject, "datacontenttype": "application/json",
            "correlationid": cid,                                  # the whole business story
            "causationid": (parent or {}).get("id", ""),           # the event that directly caused this one
            "data": data}                                          # = a CloudEvents 1.0 envelope + 2 extensions

def derived_id(parent_id, out_type, key=""):
    return uuid.uuid5(NS, f"{parent_id}|{out_type}|{key}").hex    # same input -> same output id, every time

async def publish(js, subject, ev):
    await js.publish(subject, json.dumps(ev).encode(), headers={"Nats-Msg-Id": ev["id"]})   # server-side dedupe
```

The worker loop, `run_worker(name, filter_subject, handler)`: create (or reuse) a durable pull
consumer called `name`, `fetch` up to 5 messages with a 1 s timeout, and hand each to `_one`:

```python
async def _one(name, m, handler, js, seen, state_dir, max_deliver, backoff):
    delivered = m.metadata.num_delivered            # 1 the first time, 2 after a redelivery...
    try: ev = json.loads(m.data); validate(ev)      # bad JSON / missing fields
    except (ValueError, PermanentError) as e:
        await _dead_letter(...); return              #   -> dlq.<subject>, term()
    if seen.has(ev["id"]):                          # processed before (sqlite table per worker)
        await m.ack(); return                       #   -> ack and skip: idempotency layer 1
    try:
        outputs = await handler(ev, ctx) or []      # your code; returns [(subject, event), ...]
        for subject, out in outputs: await publish(js, subject, out)
        seen.add(ev["id"]); await m.ack()           # publish FIRST, then remember, then ack
    except PermanentError as e: await _dead_letter(...)
    except Exception as e:                          # Retry or a bug
        if delivered >= max_deliver: await _dead_letter(...)    # give up after 4 tries
        else: await m.nak(delay=...)                             # try again later
```

Why "publish, then mark seen, then ack" is safe: if the process dies after publishing but before
acking, the message is redelivered, the handler runs again, and publishes outputs **with the same
derived ids**, which the stream drops (idempotency layer 2).

## Step 5. Lab 2

```
emit_build ─ci.build.completed─▶ uitest   ─ci.test.uitest.completed──▶ gate ─ci.gate.passed─▶ deploy ─ci.deploy.completed─▶ notify
                               ▶ loadtest ─ci.test.loadtest.completed─▶      └ci.gate.failed──────────────────────────────▶ notify
                                                         audit_sink reads everything (">")
```

| File | Listens on | Publishes | Notes |
|---|---|---|---|
| `emit_build.py` | – | `ci.build.completed` | pretends to be CI; prints the correlation id. `--fail-ui`, `--slow-load` plant failures |
| `uitest.py` | `ci.build.completed` | `ci.test.uitest.completed` | sleeps `UITEST_SECONDS` (0.2); fails if `fail_ui` |
| `loadtest.py` | `ci.build.completed` | `ci.test.loadtest.completed` | p95 480 ms if `slow_load`, else 180; limit 300 |
| `gate.py` | `ci.test.*.completed` | `ci.gate.passed` / `failed` | **the join**: a table keyed by (correlation id, kind); decides once both are in |
| `deploy.py` | `ci.gate.passed` | `ci.deploy.completed` | stand-in for Argo CD |
| `notify.py` | `ci.>` | – | writes BLOCKED / DEPLOYED lines to `.state\notifications.jsonl` |
| `audit_sink.py` | `>` | – | one row per event to `.state\events.jsonl` (and ClickHouse if `CLICKHOUSE_URL` is set) |

Start the six workers, each in its own window so you can watch the logs (each new window inherits
the environment variables of the window that starts it):

```powershell
cd C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex\lab2-pipeline
$env:STATE_DIR = "$PWD\.state"
foreach ($w in 'uitest','loadtest','gate','deploy','notify','audit_sink') {
  Start-Process powershell -ArgumentList '-NoExit', '-Command', "& '$py' $w.py"
}
```

| Piece | Meaning |
|---|---|
| `foreach ($w in ...) { ... }` | once per worker (Bash: `for w in ...; do ...; done`) |
| `Start-Process powershell -ArgumentList '-NoExit','-Command', "..."` | open a new PowerShell window that runs the worker and stays open (Bash: `python $w.py &`) |
| `"& '...\python.exe' $w.py"` | run the venv's Python explicitly, so the new window doesn't need the venv activated |

Each window prints a JSON line like `{"ts": ..., "level": "info", "worker": "uitest", "msg": "started", "filter": "ci.build.completed"}`.

(Prefer one window? `Start-Job { Set-Location $using:PWD; & $using:py uitest.py }`
per worker, `Receive-Job -Id N` to read a log, `Get-Job | Stop-Job; Get-Job | Remove-Job` to stop all.)

Now, in your original window:

```powershell
python emit_build.py --repo orders-api --sha 4f2a9c1
#  published ci.build.completed  correlationid=3b0d...      ← yours will differ
python emit_build.py --repo orders-api --sha bad0001 --fail-ui
Get-Content .state\notifications.jsonl
#  {"label": "DEPLOYED", "repo": "orders-api", "sha": "4f2a9c1", "correlationid": "3b0d...", ...}
#  {"label": "BLOCKED",  "repo": "orders-api", "sha": "bad0001", ...}
```

The order things happened in, for one healthy build (course capture, `captured-trace.txt`):

```
12:42:00.262 uitest     ci.build.completed           ['ci.test.uitest.completed']
12:42:00.265 gate       ci.test.uitest.completed     []                      ← only one of two results: wait
12:42:00.356 loadtest   ci.build.completed           ['ci.test.loadtest.completed']
12:42:01.037 gate       ci.test.loadtest.completed   ['ci.gate.passed']      ← both in: decide
12:42:01.047 deploy     ci.gate.passed               ['ci.deploy.completed']
12:42:01.048 notify     ci.deploy.completed          []
```

Trace one story by correlation id (the PowerShell version of `grep <id>`):

```powershell
$cid = '3b0d...'          # paste YOUR id from emit_build's output
Get-Content .state\events.jsonl | ConvertFrom-Json | Where-Object correlation_id -eq $cid |
  Format-Table event_time, type, source, causation_id
```

`ConvertFrom-Json` on each line turns it into an object; `Where-Object` keeps one story. You
should see 6 rows: build → uitest/loadtest results → gate.passed → deploy.completed, each
`causation_id` pointing at the event before it.

## Step 6. Kill a consumer

Close the `uitest` window (or press Ctrl+C in it). Start a slow one with a short ack wait. The env
vars are set, used, and removed again (rule 1):

```powershell
$env:UITEST_SECONDS = '20'; $env:ACK_WAIT = '10'
Start-Process powershell -ArgumentList '-NoExit', '-Command', "& '$py' uitest.py"
Remove-Item Env:\UITEST_SECONDS, Env:\ACK_WAIT
python emit_build.py --repo orders-api --sha kill001
```

While uitest is "testing" (20 s), press **Ctrl+C** in its window, then start it again with the same
`python ...uitest.py` command in that window. Within ~10 s (the ack wait) its log shows the same
event with `"delivered": 2`. Nobody lost the message, because uitest never acked it.

## Step 7. Lab 3

```
platform request <kind> ──infra.request.<kind>──▶ router.py (routes.yaml)
     ├─ automate ─▶ infra.work.terraform ─▶ terraform_runner.py (STAND-IN) ─▶ infra.result.<id>
     ├─ human    ─▶ infra.human.<team>   ─▶ human_desk.py (ticket file) ◀─ platform request approve|complete
     └─ every state change: infra.status.<id>   ← `platform request status <id>` reads these
```

File: `lab3-infra-router/routes.yaml` (first match wins):

```yaml
routes:
  - name: namespace-with-database-nonprod
    match: {kind: k8s-namespace-rds, env: [dev, staging]}   # every key must match; a list = any of
    require: [name, owner]                                  # missing -> rejected with a clear reason
    action: automate                                        # -> infra.work.<runner>
    runner: terraform
  - name: namespace-with-database-prod
    match: {kind: k8s-namespace-rds, env: [prod]}
    require: [name, owner]
    action: human                                           # -> infra.human.<team>, then wait
    team: platform-oncall
    then: terraform                                         # after approval, start this runner
    sla_minutes: 240
  - name: dns-record        ... action: automate, runner: terraform
  - name: new-cloud-account ... kind: aws-account, action: human, team: cloud-governance (no `then`: a human does it)
default:
  action: reject
  reason: "no route for this kind; run `platform request kinds` to see what exists"
```

`router.decide(data, cfg)` is a **pure function** (no NATS): request in, decision out. That's what
the table tests check. Start the three workers:

```powershell
cd ..\lab3-infra-router
$env:STATE_DIR = "$PWD\.state"
foreach ($w in 'router','terraform_runner','human_desk') {
  Start-Process powershell -ArgumentList '-NoExit', '-Command', "& '$py' $w.py"
}
```

The front door is `day-10-local-platform/platform/platform request ...`, a **Bash** script whose
only job is `exec python3 .../mq-devex/lib/platform_request.py "$@"`. In PowerShell call the Python
directly, through a small function:

```powershell
$env:USER = $env:USERNAME          # the CLI records requested_by from $USER, which Windows doesn't set
function platform-request { python C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex\lib\platform_request.py @args }

platform-request kinds
#  k8s-namespace-rds
#    env=['dev', 'staging'] -> automate (terraform)
#    env=['prod'] -> human (platform-oncall)
#  dns-record
#    env=any -> automate (terraform)
#  aws-account
#    env=any -> human (cloud-governance)

platform-request k8s-namespace-rds --name orders --owner alice --env dev --wait
#  request 1a2b3c... submitted (k8s-namespace-rds). Check it: platform request status 1a2b3c...
#  ...  routed     {"route": "namespace-with-database-nonprod", "via": "automation", "runner": "terraform"}
#  ...  done       {"by": "automation", "outputs": {"namespace": "orders-dev", "database": "orders-dev.<hash>.eu-west-1.rds.example.internal", "secret": "orders-db"}}

platform-request k8s-namespace-rds --name orders --owner alice --env prod --id req-1 --wait
#  2026-11-05T12:50:01.114Z  waiting-on-human   {"route": "namespace-with-database-prod", "team": "platform-oncall", "sla_minutes": 240}
#  waiting on a human; this command stops waiting. Re-check with: platform request status req-1     (course capture)
platform-request approve req-1 --by bob
platform-request status req-1
#  ...  approved   {"by": "bob"}
#  ...  done       {"by": "automation", "outputs": {"namespace": "orders-prod", ...}}             (course capture)

platform-request aws-account --name sandbox-7 --owner carol --id req-2
platform-request complete req-2 --by dana        # a human did it by hand: done, by "human:dana"
platform-request teleporter --name x --owner a --wait
#  ...  rejected   {"reason": "no route for this kind; run `platform request kinds` to see what exists", "route": "default"}
```

| Piece | Meaning |
|---|---|
| `function platform-request { python ...\platform_request.py @args }` | a stand-in for `./platform request` (Bash). A dash in a function name is fine in PowerShell |
| `--id req-1` | choose the request id yourself: it's also the correlation id, and re-running the command publishes the same event id, which the stream drops (safe to retry) |
| `--wait` | keep reading `infra.status.<id>` / `infra.result.<id>` until done, rejected, failed, or waiting-on-human |
| `--set key=value` | extra parameters, e.g. `--set fail=true` makes the fake Terraform fail ("quota exceeded") |
| exit code | 0 done, 1 rejected/failed, 2 timed out: check with `$LASTEXITCODE` |

Tickets for the human path land in `.state\tickets.jsonl` (`Get-Content .state\tickets.jsonl`).
With `FORGEJO_URL`, `FORGEJO_TOKEN`, `FORGEJO_REPO` set, `human_desk.py` would *also* open a Forgejo
issue. Not run by me, and **don't** do it against the shared Day 10 Forgejo unless it's yours.

## Step 8. Lab 4 and the tests

**Lab 4, the strangler facade.** `facade.py` reads a flag from a JetStream **key-value bucket**
(`flags/ci-runner`) on *every* request:

| Flag | Who runs |
|---|---|
| `legacy` (or missing) | the old CI only |
| `shadow` | old = answer of record, new also runs (marked `shadow`); `compare.py` publishes `ci.compare.result {agree}` |
| `canary:20` | 20% of repos (stable per repo name, a hash) to the new one |
| `new` | the new one only |

Both adapters end with the **same** event, `ci.completed`, so consumers can't tell which
implementation ran. The legacy adapter runs `legacy/run_ci_legacy.sh`, a **Bash** script:
`asyncio.create_subprocess_exec(SCRIPT, ...)` cannot start a `.sh` on Windows. So Lab 4, and the
course's test suite (which also starts a real `nats-server` binary for each test and calls the Bash
`platform` script), are run in a **Linux container**:

```powershell
$t = "$env:TEMP\d33-tests"
Remove-Item -Recurse -Force $t -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $t | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-33-message-queues-in-devex $t\
docker run --rm -v "${t}:/out" nats:2.11-alpine sh -c 'cp $(which nats-server) /out/'
docker run --rm -v "${t}:/w" -w /w/day-33-message-queues-in-devex/mq-devex python:3.12-slim sh -c `
  "pip install -q nats-py==2.16.0 pyyaml fastapi uvicorn httpx pytest && NATS_SERVER_BIN=/w/nats-server python -m pytest tests -q -rfEs"
```

| Piece | Meaning |
|---|---|
| copy to `$env:TEMP\d33-tests` | the tests write state; keep the course folder clean |
| `cp $(which nats-server) /out/` | copy the server binary out of the NATS image into the shared folder (single quotes: PowerShell leaves `$(...)` alone, the container's `sh` runs it) |
| `"${t}:/w"` | mount the copy at `/w` (braces required in PowerShell) |
| `NATS_SERVER_BIN=/w/nats-server` | the test fixture starts that binary on a free port, fresh for every test (~0.3 s) |
| `&&` | fine: it's inside `sh -c "..."`, so Linux's shell runs it |
| `-rfEs` | at the end, list failures, errors and skips with their reason |

What to expect. The course page says "40 tests" (that's 35 plus 5 SQL tests that **skip** without
`chdb`). Not verified by me (my run was stopped, see the top). One thing I'd expect from reading
`tests/test_infra_router.py`: it looks for the CLI at `ROOT.parent / "platform" / "platform"`, i.e.
`day-33-message-queues-in-devex/platform/platform`, which doesn't exist. The real script is
`day-10-local-platform/platform/platform`. If the 5 CLI tests there (`test_kinds_lists_routes`,
`test_automated_path_end_to_end`, ...) fail with `FileNotFoundError` or `PermissionError`, that's
why. To check the code rather than the path, in your temp copy change that line to
`PLATFORM = ROOT.parent.parent / "day-10-local-platform" / "platform" / "platform"` and also copy
`day-10-local-platform\platform` into `$t\` so the path exists.

Lab 4 by hand, in the same kind of container (you'll get a shell; everything typed there is Linux):

```powershell
docker run --rm -it -v "${t}:/w" -w /w/day-33-message-queues-in-devex/mq-devex python:3.12-slim bash
```

Inside: `pip install -q nats-py==2.16.0 pyyaml`, start `/w/nats-server -js &`, set
`export PYTHONPATH=lib:lab4-strangler NATS_URL=nats://127.0.0.1:4222`, start
`python lab4-strangler/facade.py & python lab4-strangler/compare.py & python lab4-strangler/adapters.py legacy & python lab4-strangler/adapters.py new &`,
then publish a `ci.requested` with the README's `python3 -c` snippet. To flip flags without the
CLI, from Python: `kv = await js.key_value("flags"); await kv.put("ci-runner", b"shadow")`. The
test `test_flag_flip_moves_traffic_and_shadow_catches_a_bug` does exactly this story in code:
legacy → new → shadow with `NEW_BUG=1` → `compare` says `agree: false`.

## Step 9. Optional

**Workers on kind.** `k8s/deploy-worker.sh` (Bash) packs the Python files into a ConfigMap
`mq-devex-code` and applies one Deployment per worker from `worker.yaml.tpl` (image
`python:3.12-slim`, `pip install` at start, `NATS_URL=nats://nats.data.svc.cluster.local:4222`,
state in an `emptyDir`, Pod Security `restricted`). It assumes NATS from Day 4 in namespace
`data`. Your cluster runs NATS from `day-10-local-platform/platform/shared-services/nats.yaml` in
namespace **`platform-data`** instead, so you'd change the URL to
`nats://nats.platform-data.svc.cluster.local:4222`. The PowerShell equivalent of the script, for
one worker:

```powershell
cd C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex
kubectl apply -f k8s\00-namespace.yaml
$files = Get-ChildItem lib\devbus.py, lab*\*.py, lab*\*.yaml | ForEach-Object { "--from-file=$($_.Name)=$($_.FullName)" }
kubectl -n mq-devex create configmap mq-devex-code @files --dry-run=client -o yaml | kubectl apply -f -
$yaml = (Get-Content k8s\worker.yaml.tpl -Raw).Replace('${NAME}','uitest').Replace('${SCRIPT}','uitest.py').Replace('${ARGS}','').Replace('${EXTRA_ENV}','').Replace('${PIP}','nats-py==2.16.0 pyyaml').Replace('nats.data.svc','nats.platform-data.svc')
$yaml | kubectl apply -f -
kubectl -n mq-devex logs -f deploy/uitest          # Ctrl+C to stop following
```

Not run by me (other people share the cluster today). `.Replace(...)` is plain text replacement:
single quotes keep PowerShell from reading `${NAME}` as a variable. Remove it all with
`kubectl delete ns mq-devex`.

**Lab 5, webhooks onto the bus.** `bridge.py` (FastAPI) turns Forgejo, Keep and Gatus webhooks into
`scm.*` / `alerts.*` events; the event id comes from the delivery id, so a retried webhook is a
duplicate the stream drops. Secrets come from the environment:

```powershell
$env:BRIDGE_FORGEJO_SECRET = -join ((1..32) | ForEach-Object { '{0:x}' -f (Get-Random -Max 16) })   # = openssl rand -hex 16
$env:BRIDGE_TOKEN          = -join ((1..32) | ForEach-Object { '{0:x}' -f (Get-Random -Max 16) })
$env:PORT = '8090'                     # Traefik already uses 8080 on this machine
python lab5-bridges\serve.py
# other window:
Invoke-RestMethod -Method Post http://127.0.0.1:8090/gatus -Headers @{ Authorization = "Bearer $env:BRIDGE_TOKEN" } `
  -ContentType application/json -Body '{"state":"TRIGGERED","group":"core","name":"api","description":"down","errors":"timeout"}'
#  published               id
#  ---------               --
#  alerts.gatus.triggered  9f0c...
```

`Invoke-RestMethod -Body` is a PowerShell command, so the JSON's quotes are safe (rule 3 is only
about *programs*). The second window needs the same `$env:BRIDGE_TOKEN`: set it there too.

**ClickHouse.** `sql/001_bus_events.sql` is one immutable row per event (`ORDER BY (correlation_id, event_time)`, 90-day TTL);
`sql/queries.sql` has `trace_by_correlation`, `pipeline_lead_time`, `events_per_type`, `dead_letters`,
`stuck_runs`, `shadow_agreement`, `impl_mix`. With a ClickHouse from an earlier day, set
`CLICKHOUSE_URL`, `CLICKHOUSE_USER`, `CLICKHOUSE_PASSWORD` for `audit_sink.py` (password read with
`Read-Host -AsSecureString`, as in Day 10). Not run here.

---

# Part D: Clean up

```powershell
Get-Process python -ErrorAction SilentlyContinue | Stop-Process     # every worker window's Python (careful if you run other Python!)
Get-Job | Stop-Job; Get-Job | Remove-Job                             # if you used Start-Job
docker rm -f nats                                                    # the server and its data
Remove-Item -Recurse -Force "$env:TEMP\d33-tests" -ErrorAction SilentlyContinue
cd C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex
Remove-Item -Recurse -Force $HOME\.venvs\day33, lab2-pipeline\.state, lab3-infra-router\.state, lab4-strangler\.state -ErrorAction SilentlyContinue
Remove-Item Env:\NATS_URL, Env:\PYTHONPATH, Env:\STATE_DIR, Env:\BRIDGE_TOKEN, Env:\BRIDGE_FORGEJO_SECRET, Env:\PORT -ErrorAction SilentlyContinue
```

`git status` in the course repo should then show nothing new from today (`.state/` and
`__pycache__/` are git-ignored anyway).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `ModuleNotFoundError: No module named 'devbus'` | `PYTHONPATH` not set in this window, or set with `:` | set it with `;` (Step 3); new windows started with `Start-Process` inherit it |
| `nats: error: ... connection refused` from the CLI | `NATS_URL` says `127.0.0.1`: that's the nats-box container itself | `nats://host.docker.internal:4222` for the CLI container; `127.0.0.1` for Python on the laptop |
| `nats: CRITICAL ... connect time exceeded 1` | slow container start / busy machine; it did connect | ignore, or use native `nats.exe` |
| `nats pub` stores `{repo:orders-api,...}` (no quotes) | PowerShell 5.1 stripped the inner `"` | `'{\"repo\":\"orders-api\"}'` |
| `Bind for 0.0.0.0:4222 failed: port is already allocated` | another NATS (yours or someone's) on 4222 | `-p 14222:4222` and use port 14222 |
| `nats-py` `TimeoutError` at connect | server not running, or JetStream off | `docker ps`; start it with `-js` |
| a worker logs nothing after `emit_build` | it's filtering another subject, or a stale twin with the same durable name took the message | check the `filter` in its "started" line; stop old processes |
| `test_*` in `test_infra_router.py`: `FileNotFoundError ... platform/platform` | the test's path to the CLI points at a folder that doesn't exist | fix the path in a copy (Step 8) |
| Lab 4 legacy adapter: `OSError: [WinError 193] %1 is not a valid Win32 application` (or similar) | it tries to execute a `.sh` on Windows | run Lab 4 in a Linux container (Step 8) |
| `bash: ./lab1.sh: No such file` / WSL prompt | `bash` in PowerShell is WSL | use `.\lab1.ps1` |
| `requested_by: "unknown"` | no `$env:USER` on Windows | `$env:USER = $env:USERNAME` |
| `[IO.File]::WriteAllText('x.txt', ...)` writes somewhere else | .NET's current directory isn't PowerShell's `$PWD` | always pass a full path, e.g. `"$PWD\x.txt"` |
| Activate.ps1: "running scripts is disabled" | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |

---

# Part F: Cheat sheet

```powershell
# server + CLI
docker run -d --name nats -p 4222:4222 -p 8222:8222 nats:2.11-alpine -js -m 8222
$env:NATS_URL = 'nats://host.docker.internal:4222'
function nats { docker run --rm -i -e NATS_URL natsio/nats-box:latest nats @args }
nats stream ls ; nats stream info DEVEX ; nats consumer ls DEVEX
nats stream view DEVEX                                   # every stored event
nats consumer next DEVEX <durable> --count 1 --no-ack    # peek without acking (it comes back later)
nats pub eng.x '{\"a\":1}' -H Nats-Msg-Id:once-1         # JSON: escape inner quotes in PS 5.1
nats kv put flags ci-runner shadow

# Python labs (from mq-devex, venv active; $py = "$HOME\.venvs\day33\Scripts\python.exe")
$env:PYTHONPATH = "$PWD\lib;$PWD\lab2-pipeline;$PWD\lab3-infra-router;$PWD\lab4-strangler;$PWD\lab5-bridges"
$env:NATS_URL = 'nats://127.0.0.1:4222'
Start-Process powershell -ArgumentList '-NoExit','-Command',"& '$py' lab2-pipeline\uitest.py"
python lab2-pipeline\emit_build.py --repo orders-api --sha 4f2a9c1 [--fail-ui] [--slow-load]
function platform-request { python $PWD\lib\platform_request.py @args }
platform-request kinds | status <id> | approve <id> --by me | complete <id> --by me
platform-request <kind> --name N --owner O [--env prod] [--id ID] [--set k=v] [--wait]

# trace one story
Get-Content lab2-pipeline\.state\events.jsonl | ConvertFrom-Json | Where-Object correlation_id -eq $cid

# Bash -> PowerShell
#   A=x cmd           -> $env:A='x'; cmd; Remove-Item Env:\A
#   cmd &             -> Start-Process / Start-Job
#   grep ID file      -> Select-String ID file
#   PYTHONPATH=a:b    -> $env:PYTHONPATH = "a;b"
```
