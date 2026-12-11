# Day 33 homework: answers, in detail

Assignments: `day-33-message-queues-in-devex/homework.md` ("pick one, time-box it to a couple of
hours"). The walkthrough they build on: [`TUTORIAL.md`](TUTORIAL.md). All three options are worked
below, so you can pick one and compare.

**Honesty note (2026-12-11):** none of these answers were run end to end. My test run of the
course suite in a container was stopped (shared machine, low memory) before it finished. The
route and test in Exercise 2 are written against the code as I read it. The expected outputs are
what the code prints for those inputs, and they're marked *expected*. Run them and paste your real
output into the "..." places.

| # | Option | Deliverable | Status |
|---|---|---|---|
| 1 | Your company's mess | two message contracts + Mermaid | model answer below (fill in your own handoffs) |
| 2 | Extend Lab 3 | new route + test + end-to-end run | route, test and commands below; **run them** |
| 3 | Extend the capstone | bus consumer → Temporal, gain/loss | design + code sketch below (not run: needs the capstone's Temporal) |

Where to keep your work: in **your** repo (`heyjobs-labs\day33\`), not in the course folder. For
Exercise 2 you edit a **copy** of `mq-devex` (see below).

---

## Exercise 1: Your company's mess

> Choose two handoffs between teams that go through tickets or chat today. For each, write the
> message contract: subject, envelope, payload schema, who publishes, who consumes, the failure
> paths. Draw it as a Mermaid diagram.

### Model answer (two typical handoffs; replace with yours)

**Handoff A: "rotate a TLS certificate before it expires".** Today: a calendar reminder and a
Slack message to the platform team.

| Field | Value |
|---|---|
| Subject | `infra.request.cert-rotation` (request), `infra.status.<request-id>` (states), `infra.result.<request-id>` (done) |
| Envelope | devbus/CloudEvents 1.0: `specversion, id, source, type, time, subject, datacontenttype, correlationid, causationid, data` |
| `source` | `scanner/cert-expiry` (an automated scanner publishes it, not a person) |
| `subject` (CloudEvents) | the certificate's common name, e.g. `api.example.com` |
| Publisher | the expiry scanner (cron, daily) |
| Consumers | `router.py` (route: automate via `cert-manager` for internal CAs; human `security-team` for EV/public certs), `audit_sink.py` |
| Idempotency key | event id = `derived_id(cert_serial, "rotation")`: the scanner re-running tomorrow publishes the *same* id, so the stream drops it inside 2 min and the router's `Seen` table drops it after that |

Payload schema, versioned (JSON Schema, draft 2020-12):

```json
{
  "$id": "https://schemas.example.internal/infra.request.cert-rotation/v1.json",
  "type": "object",
  "required": ["schema_version", "name", "owner", "common_name", "not_after"],
  "properties": {
    "schema_version": {"const": 1},
    "name": {"type": "string"},
    "owner": {"type": "string", "description": "team slug"},
    "common_name": {"type": "string"},
    "not_after": {"type": "string", "format": "date-time"},
    "issuer": {"enum": ["internal-ca", "public-ca"]}
  },
  "additionalProperties": true
}
```

**Compatibility rule:** inside v1 you may only *add optional* fields; consumers must ignore fields
they don't know (`additionalProperties: true`). Renaming or adding a *required* field = v2, published
on the same subject with `schema_version: 2`, and both versions accepted by consumers for one
release cycle before producers switch.

Failure paths:

| Failure | What happens | Where you see it |
|---|---|---|
| bad payload (missing `common_name`) | router: `require` fails → `rejected` status with the missing field named | `infra.status.<id>`, `platform request status` |
| unknown issuer | `PermanentError` → `dlq.infra.request.cert-rotation` | `dead_letters` query (should be 0) |
| cert-manager API down | `Retry(delay=…)` → nak, up to `max_deliver=4`, then DLQ | worker logs (`"delivered": 2..4`), DLQ |
| human never answers | status stays `waiting-on-human` past `sla_minutes` | alert below |
| duplicate publish | dropped by `Nats-Msg-Id` (2 min) or `Seen` | `duplicate delivery, already processed` log |

**Handoff B: "new test environment for a PR".** Today: a Jira ticket to QA ops.

| Field | Value |
|---|---|
| Subjects | `infra.request.test-environment` → `infra.work.terraform` → `infra.result.<id>`; teardown `infra.request.test-environment-delete` |
| Publisher | the CI pipeline when a PR gets the label `needs-env` (through the Lab 5 bridge: `scm.pull_request` → a small consumer → request) |
| Consumers | router (automate, runner terraform), notify (posts the URL to the PR), audit sink |
| Payload v1 | `schema_version, name (pr-<n>), owner, repo, pr_number, ttl_hours (default 48)` |
| Idempotency | request id = `f"{repo}#{pr}"` → `--id` semantics: the same PR asks once |
| Failure paths | quota exceeded → `failed` status, notify comments on the PR; TTL expiry → a scheduled `...-delete` request; teardown failure → DLQ + ticket |

```mermaid
flowchart LR
  scanner[cert-expiry scanner] -- infra.request.cert-rotation --> bus[(JetStream DEVEX)]
  ci[CI / Lab 5 bridge] -- infra.request.test-environment --> bus
  bus --> router[router.py + routes.yaml]
  router -- infra.work.terraform --> tf[terraform runner]
  router -- infra.human.security-team --> desk[human desk / ticket]
  desk -- infra.approval.&lt;id&gt; --> bus
  tf -- infra.result.&lt;id&gt; --> bus
  router -- infra.status.&lt;id&gt; --> bus
  bus --> notify[notify: Slack / PR comment]
  bus --> audit[audit sink -> ClickHouse bus.events]
  router -. PermanentError / 4 tries .-> dlq[(dlq.*)]
```

**Observability (for the "Excellent" column):** one query and one alert.

- Query: `trace_by_correlation` from `sql/queries.sql` with the request id.
- Alert on **time in state**: a request whose last status is `waiting-on-human` for longer than its
  `sla_minutes` (240 for prod namespaces). Threshold justified by the SLA itself; page at 100%, warn
  at 75%. Second alert: consumer **ack pending / oldest unacked age** > 10 min on `router`
  (`nats consumer info DEVEX router` → `Outstanding Acks`; or the `/jsz` monitoring endpoint).

**Honesty (when NOT to use a bus):** certificate rotation for 20 internal certs is a nightly cron
job calling cert-manager; it needs no bus. The bus earns its keep when **several** independent
consumers care (audit, notify, a dashboard) or when the producer must not wait for a slow human.

---

## Exercise 2: Extend Lab 3

> Add one new request kind (for example `dns-record` to a human, `test-environment` to automation)
> to `routes.yaml`, with a test, and show it end to end with `./platform request`.

Note: `dns-record` **already exists** in `routes.yaml` (to automation), so take `test-environment`.

### Solution

Work on a copy of `mq-devex` (the course folder is someone else's repo):

```powershell
$w = "$HOME\day33-hw\mq-devex"
New-Item -ItemType Directory -Force (Split-Path $w) | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-33-message-queues-in-devex\mq-devex $w
cd $w
```

1. **The route.** Add it to `lab3-infra-router\routes.yaml`, before `default:` (order matters only
   between routes with overlapping `match`; this kind is new):

   ```yaml
     - name: test-environment
       match: {kind: test-environment, env: [dev, staging]}
       require: [name, owner, repo]
       action: automate
       runner: terraform

     - name: test-environment-prod-like
       match: {kind: test-environment, env: [prod]}
       require: [name, owner, repo]
       action: human
       team: qa-ops
       then: terraform
       sla_minutes: 60
   ```

   `repo` isn't a top-level CLI flag: it arrives via `--set repo=orders-api`, which lands in
   `data.params`, not `data`. `router.decide` checks `data.get(k)` on the **top level**, so
   `require: [repo]` would always reject. Two honest options: require only `name, owner` (the CLI's
   top-level fields), or flatten `params` into the request data in the router. The smallest correct
   change is the first:

   ```yaml
       require: [name, owner]          # repo travels in params; checked by the runner, not the router
   ```

2. **The test.** Append to `tests\test_infra_router.py` (pure, no NATS, so it runs anywhere,
   Windows included):

   ```python
   @pytest.mark.parametrize("data,action,route", [
       ({"kind": "test-environment", "env": "dev", "name": "pr-42", "owner": "qa"}, "automate", "test-environment"),
       ({"kind": "test-environment", "env": "prod", "name": "pr-42", "owner": "qa"}, "human", "test-environment-prod-like"),
       ({"kind": "test-environment", "env": "qa", "name": "pr-42", "owner": "qa"}, "reject", "default"),
       ({"kind": "test-environment", "env": "dev", "name": "pr-42"}, "reject", "test-environment"),
   ])
   def test_test_environment_routes(data, action, route):
       d = router.decide(data, CFG)
       assert (d["action"], d["route"]) == (action, route)
   ```

   The third case is the "surprising fall-through" the Ask-AI section hints at: `env: qa` matches no
   route and lands in `default` with the generic message. Decide whether that's what you want.

   Run only the pure tests (they need no nats-server, so Windows is fine):

   ```powershell
   & $HOME\.venvs\day33\Scripts\Activate.ps1           # the venv from the tutorial, Step 3
   python -m pytest tests\test_infra_router.py -q -k "decide or test_environment or missing"
   #  expected: 11 passed, 6 deselected   (7 existing decide/missing cases + 4 new)
   ```

   (`-k` selects tests whose names match; the CLI tests are deselected because they need a server
   and the Bash `platform` script.)

3. **End to end** (server from TUTORIAL Step 1, workers from Step 7, but started from the copy so
   they read *your* `routes.yaml`):

   ```powershell
   $env:PYTHONPATH = "$w\lib;$w\lab3-infra-router"; $env:NATS_URL = 'nats://127.0.0.1:4222'
   $env:STATE_DIR = "$w\lab3-infra-router\.state"; $py = "$HOME\.venvs\day33\Scripts\python.exe"
   cd $w\lab3-infra-router
   foreach ($x in 'router','terraform_runner','human_desk') { Start-Process powershell -ArgumentList '-NoExit','-Command',"& '$py' $x.py" }
   function platform-request { & $py $w\lib\platform_request.py @args }

   platform-request kinds
   #  expected, among the others:
   #  test-environment
   #    env=['dev', 'staging'] -> automate (terraform)
   #    env=['prod'] -> human (qa-ops)
   platform-request test-environment --name pr-42 --owner qa --env dev --set repo=orders-api --id te-1 --wait
   #  expected: routed {"route": "test-environment", "via": "automation", "runner": "terraform"}
   #            done   {"by": "automation", "outputs": {"namespace": "pr-42-dev", ...}}
   platform-request test-environment --name pr-43 --owner qa --env prod --id te-2 --wait
   #  expected: waiting-on-human {"route": "test-environment-prod-like", "team": "qa-ops", "sla_minutes": 60}
   platform-request approve te-2 --by me ; platform-request status te-2
   ```

   Paste your real output here: ...

4. **A failure injected on purpose** (for the Evidence column):
   `platform-request test-environment --name pr-44 --owner qa --env dev --set fail=true --id te-3 --wait`
   → expected `failed {"reason": "terraform apply failed: quota exceeded (simulated)"}` and exit
   code 1 (`$LASTEXITCODE`).

### Things to notice

- The router is restarted to pick up the YAML (`load_routes()` is actually read on every message in
  this code, so even a restart isn't strictly needed; check `router.handle`).
- The **same `--id` twice** publishes one request: `derived_id(rid, "request")` + `Nats-Msg-Id`.
- `default` rejects with a message that tells the user what to do next: keep that for new kinds.

---

## Exercise 3: Extend the capstone

> Replace the capstone's webhook receiver with a bus consumer that starts the same Temporal
> workflows, with the workflow id derived from the event id. Explain what you gain and what you lose.

### Design

```
Forgejo ──webhook──▶ lab5 bridge.py ──scm.push──▶ [DEVEX stream] ──▶ capstone_trigger (durable consumer)
                     (HMAC check,                                       └─ client.start_workflow(MeasureRepoWorkflow,
                      event id = f(delivery id))                             id = "measure-" + event["id"],
                                                                             id_reuse_policy=REJECT_DUPLICATE)
```

### Code sketch (a devbus worker; not run, needs the capstone's Temporal and its workflow class)

```python
# capstone_trigger.py: start the capstone workflow for every scm.push, exactly once per event.
import os
from temporalio.client import Client
from temporalio.common import WorkflowIDReusePolicy
from temporalio.exceptions import WorkflowAlreadyStartedError
import devbus

NAME = "capstone-trigger"
_client = None

async def client():
    global _client
    if _client is None:
        _client = await Client.connect(os.environ.get("TEMPORAL_ADDRESS", "127.0.0.1:7233"))
    return _client

async def handle(ev, ctx):
    d = ev["data"]
    if not d.get("repo") or not d.get("sha"):
        raise devbus.PermanentError("scm.push needs repo and sha")
    try:
        await (await client()).start_workflow(
            "MeasureRepoWorkflow", {"repo": d["repo"], "sha": d["sha"]},
            id=f"measure-{ev['id']}",                       # derived from the event id
            task_queue=os.environ.get("TASK_QUEUE", "capstone"),
            id_reuse_policy=WorkflowIDReusePolicy.REJECT_DUPLICATE)
    except WorkflowAlreadyStartedError:
        pass                                                # a redelivery: already started, that's success
    except OSError as e:
        raise devbus.Retry(f"temporal unavailable: {e}", delay=5)
    return []

if __name__ == "__main__":
    devbus.main(NAME, "scm.push", handle)
```

### What you gain and what you lose

| Gain | Loss |
|---|---|
| Webhook delivery and workflow start are decoupled: Temporal down = messages wait in the stream, nothing lost (today the webhook would 5xx and depend on Forgejo's retry) | one more moving part (NATS) to run, monitor and back up |
| Exactly-once *start* from at-least-once delivery: event id → workflow id + `REJECT_DUPLICATE` | two dedupe windows to reason about (stream 2 min, Temporal id retention) |
| The bus keeps the history of *what triggered what* (`scm.push` → workflow id), queryable in ClickHouse | an extra hop of latency (milliseconds) and a second place to look when debugging |
| Other consumers (audit, notify, metrics) get pushes for free | schema coupling: the capstone now depends on the bridge's `scm.push` payload |
| Back-pressure: a slow Temporal doesn't make Forgejo time out | ordering is per stream, not per repo: two quick pushes may start in either order (use the sha, not arrival order) |

**When not to:** if the capstone is the *only* consumer of Forgejo pushes, the webhook receiver
calling `start_workflow` with the delivery id as workflow id already gives exactly-once start;
Temporal *is* the durable queue. Add the bus when a second and third consumer appear.
