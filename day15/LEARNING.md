# LEARNING: Guard rails and policy as code with OPA (Day 15)

A reference for Day 15: why a deploy rule belongs in **one central, tested policy** instead of a
shell `if` copied into every pipeline; how to write that policy in **Rego**; how to test it; and how
a deploy script asks **OPA** for a decision (CLI or HTTP) and obeys it. Companion to
`day08–10/LEARNING.md`. Written for future me. Walkthrough: [`TUTORIAL.md`](TUTORIAL.md).

---

## 0. The tool

| Tool | How I run it | Job |
|---|---|---|
| **OPA 1.0.0** | container `openpolicyagent/opa:1.0.0`, through a PowerShell function | evaluate Rego policies: CLI (`eval`, `test`, `fmt`, `check`) or HTTP server (`run --server`) |
| `tzdata` (Python package) | `python -m pip install --user tzdata` | gives Windows Python a timezone database for `zoneinfo` |

```powershell
function opa { docker run --rm -i -v "${PWD}:/w" -w /w openpolicyagent/opa:1.0.0 @args }
```

Run it from the repo root and give paths with `/`: the container only sees the mounted folder.
`-i` matters when I pipe input in (`--stdin-input`).

---

## 1. The mental model

```
 caller (pipeline / deploy.ps1)          OPA                         caller again
 gathers facts as JSON  ──input──▶  policy (Rego) + data  ──▶  {"allow": false, "reasons": [...]}  ──▶ enforce: exit 1
 coverage, CVE counts, time, image        "decide"                                                    "enforce"
```

- OPA **decides**; the caller **enforces**. OPA has no idea what a deploy is.
- `input` = what the caller sends. `data` = policies + loaded JSON files (e.g. exceptions).
- The course pattern: every rule adds a message to the set `deny`; `allow if count(deny) == 0`;
  `decision := {"allow": allow, "reasons": [...]}`. Adding a rule = adding one `deny` rule. All
  reasons come back at once.
- **Fail closed**: missing coverage or missing CVE report → a deny message, not silence.
- **Time is an input** (`now_ns`), with `time.now_ns()` only as the default. That's what makes a
  "Wednesday 20–22" rule testable on a Tuesday.

---

## 2. Rego I need to remember

```rego
package deploy
import rego.v1                                    # v1 syntax; default in OPA 1.0

default allow := false                            # never undefined
allow if count(deny) == 0

deny contains msg if {                            # partial set rule; lines in a body are AND
	input.coverage < min_coverage
	msg := sprintf("coverage %.1f%% is below the required %d%%", [input.coverage, min_coverage])
}
deny contains msg if { not input.coverage; msg := "..." }   # same head again = OR

x := object.get(input, "key", default)            # missing → default
t := v if { cond } else := fallback               # a value even when cond fails
time.weekday([ns, "America/Los_Angeles"])         # weekday in that zone
time.clock([ns, zone])[0]                         # hour
time.parse_ns("2006-01-02", "2027-01-01")         # Go layout notation
```

Tests: package `deploy_test`, `import data.deploy`, rules named `test_*`:

```rego
test_low_coverage if { not deploy.allow with input as object.union(good, {"coverage": 42.0}) }
test_x if { deploy.allow with input as y with data.exceptions as exc }      # mock data too
```

**Undefined is not false.** A rule whose body fails has *no value*; `not undefined_thing in set` can
silently never fire. Defaults/`else` everywhere, and a test that proves each deny rule *can* deny
(my registry rule had exactly this bug, and its test caught it: 21/22 → fixed → 22/22).

---

## 3. Commands

```powershell
opa eval --format pretty --ignore 'sample-input-*' -d day-15-guard-rails-and-opa/policies -i FILE.json 'data.deploy.decision'
opa fmt --diff DIR            # -w to rewrite
opa check --strict DIR        # unused vars/imports, shadowing
opa test -v --ignore 'sample-input-*' DIR
(opa test --coverage --ignore 'sample-input-*' DIR | Out-String | ConvertFrom-Json).coverage    # 97.0 for the course set

# server
docker run -d --name opa -p 18181:8181 -v "${PWD}\day-15-guard-rails-and-opa\policies:/policies:ro" openpolicyagent/opa:1.0.0 run --server --addr=:8181 --ignore 'sample-input-*' /policies
$body = '{"input": ' + (Get-Content -Raw FILE.json) + '}'
(Invoke-RestMethod -Method Post http://localhost:18181/v1/data/deploy/decision -ContentType application/json -Body $body).result

# the gate (PowerShell deploy.sh)
$env:COVERAGE='85'; $env:VULN_CRITICAL='0'; $env:VULN_HIGH='0'; $env:TIMEZONE='America/Los_Angeles'; $env:NOW_NS='1793854800000000000'
.\heyjobs-labs\day15\deploy.ps1 IMAGE -Service NAME -DryRun; "exit code: $LASTEXITCODE"     # 0 allowed, 1 denied, 2 input problem
```

The URL path **is** the rule path: `data.deploy.decision` ↔ `POST /v1/data/deploy/decision`, body
`{"input": {...}}`, answer `{"result": {...}}`.

---

## 4. Gotchas (all hit on Day 15)

1. **`merge error` on the course folder.** `-d DIR` loads every `.json`/`.yaml` in DIR as data;
   the two `sample-input-*.json` files both define `service`, `coverage`... at the root and
   collide. The lesson's `opa eval`, `opa test`, a local `opa run --server`, and `deploy.sh`'s
   `opa eval` fallback all fail with OPA 1.0.0. Fix: `--ignore 'sample-input-*'`, or keep sample
   inputs out of the policy folder. (The cluster OPA is fine: its ConfigMap has only `.rego`.)
2. **Integer coverage → `%!f(int=42)`.** `sprintf("%.1f")` needs a float. Send `42.0`.
   `ConvertTo-Json` drops the `.0`; `deploy.ps1` puts it back.
3. **Data files are named by folder.** `policies/exceptions/data.json` → `data.exceptions`;
   `policies/exceptions.json` → merged into the root of `data`.
4. **Windows Python has no timezone database.** `ZoneInfo('America/Los_Angeles')` →
   `ZoneInfoNotFoundError` until `pip install tzdata`. Don't "fix" it with a fixed −8 offset:
   DST makes that wrong half the year.
5. **PowerShell:** JSON only through `Invoke-RestMethod -Body` (5.1 strips inner quotes from
   program arguments); `&` isn't "background" (use `Start-Process ... -PassThru`); `$env:X` stays
   set until removed, so a leftover `NOW_NS` changes later results.
6. `opa fmt --diff` complains about the course's own `deploy_test.rego` (wants blank lines between
   the constants). Cosmetic, but a CI that runs `opa fmt --fail` would reject it.
7. `deploy.sh` derives the service with `${IMAGE%%:*}`, which cuts at a registry **port** colon
   (`nexus...:5000/app:tag` → `nexus.platform.svc.cluster.local`). Always pass `--service`.
8. The window message prints only the hour: 19:59 shows as "it is Wednesday 19:00 there".

---

## 5. Why a policy service (the argument in five lines)

| Concern | Shell function in 1,000 repos | Central OPA policy |
|---|---|---|
| Testing | rarely | `opa test`, 97% policy coverage here |
| Audit | old CI logs | decision logs: input + result + policy version |
| Exceptions | someone edits their workflow | reviewed data with an expiry |
| Ownership | everyone = nobody | platform/security team via code review |
| Outage risk | none (but drift instead) | real: replicate it, run it near callers (sidecar/bundles), fail closed + break-glass |

---

## 6. Day 15 results

| Exercise | Result |
|---|---|
| Ex1 fourth rule | `registry.rego`: our registry only, no `latest`, no untagged; 6 tests. All 22 tests pass (OPA 1.0.0, 2026-12-11). |
| Ex2 each rule blocks | coverage 42 / 1 CRITICAL / Thursday → one reason each, exit 1; good input → ALLOWED, exit 0 (`opa eval` and a local OPA server). My own transcripts: ... |
| Ex3 time travel | Wed 20:00 and 21:59 PST allowed; 22:00 and 19:59 denied (window is `[20, 22)`). |
| Ex4 exceptions | hello-java at 5% until 2027-01-01; 5 tests incl. after-expiry and "real file loaded". |
| Ex5 | `why-opa.md`: ... |
| OPA in my cluster | ... (not done yet: ConfigMap + `opa.yaml` + port-forward, tutorial Step 6) |
| What broke for me | ... |
