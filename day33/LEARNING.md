# LEARNING: Message queues in DevEx (Day 33)

A reference for Day 33: put a **message bus** (NATS JetStream) between engineering tools.
A build becomes an event, test stages react to it, a gate joins them, deploy and notify follow;
infrastructure requests go through one front door (`platform request`) and a YAML router; a
strangler facade moves traffic from a legacy CI to a new one with a flag. Companion to
`day10/` (the platform) and the Day 27 Temporal notes. Written for future me, on Windows
PowerShell 5.1.

---

## 0. The tools

| Tool | How I get it | Job |
|---|---|---|
| **nats-server** 2.11 | container `nats:2.11-alpine` (or `nats-server.exe` from the GitHub release zip) | the broker; `-js` turns on JetStream (persistence) |
| **nats CLI** 0.5.1 | container `natsio/nats-box:latest` (or `nats.exe` from the natscli release zip) | create streams/consumers, publish, read, KV |
| **nats-py** 2.16.0 | `pip install` in a venv | the Python client the workers use |
| pyyaml, fastapi, uvicorn, httpx, pytest, chdb | `pip install` | router rules, webhook bridge, tests, embedded ClickHouse for the SQL tests |

The PowerShell "nats" shortcut (a container per command, talks to the server on my laptop):

```powershell
$env:NATS_URL = 'nats://host.docker.internal:4222'      # from INSIDE a container, "my laptop" is host.docker.internal
function nats { docker run --rm -i -e NATS_URL natsio/nats-box:latest nats @args }
```

Python on the laptop uses `nats://127.0.0.1:4222` instead. Two names for one server again
(Day 10's lesson): it depends on *where the caller runs*.

---

## 1. The words

| Word | Meaning | In the labs |
|---|---|---|
| **subject** | dotted address, most general first; `*` = one token, `>` = the rest | `ci.build.completed`, `infra.request.dns-record` |
| **stream** | JetStream's stored log of every message on some subjects | `ENG` (Lab 1), `DEVEX` (`ci.> infra.> scm.> alerts.> dlq.>`) |
| **consumer** | a cursor on a stream; **durable** = the server remembers where it is | `build-worker`, one per worker name |
| **ack / nak / term** | done / try again later / never again | `devbus._one` does all three |
| **ack wait** | how long the server waits for an ack before redelivering | 10 s default in the labs |
| **max deliver** | how many tries before giving up | 4, then `dlq.<subject>` |
| **Nats-Msg-Id** | header the stream uses to drop duplicate publishes inside the duplicate window (2 min) | event id |
| **envelope** | the JSON around the payload: CloudEvents 1.0 shape + `correlationid` + `causationid` | `devbus.new_event` |
| **correlation id** | one per business story (one build, one request) | `grep` / SQL by it |
| **causation id** | the id of the event that directly caused this one | who-caused-what tree |

**The stream owns the data, not the consumer.** Messages are stored even if nobody listens yet;
a new consumer with `--deliver all` replays history (that's the audit log).

---

## 2. Key commands (PowerShell)

```powershell
# a server for the day (ports: 4222 clients, 8222 monitoring)
docker run -d --name nats -p 4222:4222 -p 8222:8222 nats:2.11-alpine -js -m 8222
nats server check connection

nats stream add ENG --subjects "eng.>,infra.>" --storage file --retention limits --max-age 7d --defaults
nats stream ls ; nats stream info ENG ; nats stream view ENG
nats consumer add ENG build-worker --pull --filter eng.build.completed --ack explicit --deliver all --max-deliver 4 --wait 30s --defaults
nats consumer next ENG build-worker --count 1 --ack        # take one, ack it
nats consumer next ENG build-worker --count 1 --no-ack     # take one, DON'T ack: redelivered after --wait
nats pub eng.test.once hello -H Nats-Msg-Id:demo-1         # twice = stored once
nats kv add flags ; nats kv put flags ci-runner shadow     # Lab 4's rollout switch

docker rm -f nats                                          # done for the day
```

JSON payloads with the CLI: **PowerShell 5.1 strips the inner `"`** when it starts `docker`/`nats.exe`.
Either escape them (`'{\"repo\":\"orders-api\"}'`) or publish from Python. Plain words (`hello`)
need nothing.

---

## 3. The Python side (`lib/devbus.py`)

- `new_event(type, data, source, parent=...)` builds the envelope; with a parent, it **inherits
  the correlation id** and sets causation = parent id.
- `derived_id(parent_id, out_type)` = UUIDv5: the **same input gives the same output id**, so a
  re-run publishes the same `Nats-Msg-Id` and the stream drops it.
- `run_worker(name, filter, handler)` = a pull loop on a durable consumer called `name`. Two
  processes with the same name **share** the work (that's how you scale a worker).
- In `_one`: bad envelope → DLQ; id already in `Seen` (sqlite) → ack, skip; handler OK → publish
  outputs, mark seen, ack; `PermanentError` → DLQ; anything else → `nak(delay)` until
  `max_deliver`, then DLQ.

**Idempotency, three layers:** processed-ids table, deterministic output ids + Nats-Msg-Id,
state keyed by (correlation id, kind) with `INSERT OR REPLACE` (the gate).

**Windows env setup for the workers:**

```powershell
$env:PYTHONPATH = "$PWD\lib;$PWD\lab2-pipeline;$PWD\lab3-infra-router;$PWD\lab4-strangler;$PWD\lab5-bridges"   # ; not :
$env:NATS_URL   = 'nats://127.0.0.1:4222'
$env:STATE_DIR  = "$PWD\.state"
```

On Windows `PYTHONPATH` entries are separated by **`;`**, not `:` (Bash). With `:` Python sees one
nonsense path and `import devbus` fails.

---

## 4. Gotchas I hit (or will)

1. `./platform request ...` and `lab4-strangler/legacy/run_ci_legacy.sh` are **Bash scripts**. In
   PowerShell, call the Python behind the first directly:
   `python lib\platform_request.py <args>`. The second can't run on Windows (the legacy adapter
   execs a `.sh`): run Lab 4 in a Linux container, or point `LEGACY_SCRIPT` at something Windows can run.
2. `tests/test_infra_router.py` looks for the CLI at `day-33-.../platform/platform`, a folder that
   doesn't exist in this repo (it lives in `day-10-local-platform/platform/platform`). From reading
   the code, the 5 CLI tests there should fail until that path is fixed (not confirmed by a run
   yet: my test run on 2026-12-11 was stopped before it finished). Not my bug.
7. A venv inside `mq-devex/` would show up in the course repo's `git status` (its `.gitignore`
   doesn't list `.venv/`), so mine lives in `$HOME\.venvs\day33`.
3. The test suite starts a **real `nats-server` binary** per test and needs Bash for two of the
   files, so on Windows I run it in a Linux container (`python:3.12-slim` + the `nats-server` binary
   copied out of `nats:2.11-alpine`). See TUTORIAL Step 8.
4. `requested_by` in a request comes from `$env:USER`, which Windows doesn't have (it's
   `$env:USERNAME`), so it says `unknown` unless I set `$env:USER = $env:USERNAME`.
5. Background workers: one `Start-Process` (or `Start-Job`) per worker; stop them with
   `Get-Job | Stop-Job` / `Stop-Process`. Forgetting one means a stale consumer still taking
   messages for the next exercise.
6. `[IO.File]::WriteAllText('relative\path', ...)` resolves against .NET's current directory,
   not PowerShell's `$PWD`: always pass a full path (`"$PWD\file"`).

---

## 5. Mental model

```
 producer ──publish──▶  STREAM (stored, ordered, replayable)  ──▶  durable consumer A (ack) ──▶ publishes the next event
 (knows nobody)          subjects ci.> infra.> ...             ──▶  durable consumer B
                                                               ──▶  audit sink (reads everything)
```

- **Choreography:** each worker reacts and announces; nobody conducts. Adding a listener touches
  no one else (`notify.py`, `audit_sink.py`). The cost: a **join** (gate.py) is state *I* own, and
  "where is build X?" needs a correlation id + an audit table.
- **Orchestration** (Temporal, Day 27): one workflow function owns the order; the join is five
  lines. Use the bus *between teams/tools*, a workflow *inside* one process story.
- **When NOT to use a bus:** one producer, one consumer, same team, synchronous answer needed →
  an HTTP call or a cron job is cheaper.

---

## 6. Day 33 results

| What | Result |
|---|---|
| Course test suite (Linux container, nats-server 2.11.17) | ... (my count: passed / failed) |
| Lab 1 by hand | ... (did step 5 redeliver with `tries: 2`?) |
| Lab 2 pipeline, my correlation id | ... |
| Lab 2 killed consumer: `"delivered": 2` seen? | ... |
| Lab 3 human path `req-1` approved by me | ... |
| Homework option chosen | ... |
| What broke | ... |
