# Day 15 homework: answers, in detail

Assignments: `day-15-guard-rails-and-opa/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day15/`.

All commands are **Windows PowerShell 5.1**, from the repo root (`C:\Workspace\aiops-training`),
with the `opa` helper from tutorial Part A:

```powershell
function opa { docker run --rm -i -v "${PWD}:/w" -w /w openpolicyagent/opa:1.0.0 @args }
```

What I ran on 2026-12-11 (OPA 1.0.0 in Docker): Exercises 1, 3 and 4 for real (all 22 tests pass);
Exercise 2 through `deploy.ps1` with `opa eval` (and one run against a local OPA server container),
not through the OPA in the cluster. Exercise 5 is writing.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Three tested policies (+ a fourth) | `policies/` | ✅ [`policies/registry.rego`](policies/registry.rego) + [`registry_test.rego`](policies/registry_test.rego) |
| 2 | Prove each rule blocks | four transcripts | ❌ yours to save; my run below |
| 3 | Time travel | four runs | ❌ yours to save; my run below |
| 4 | Exceptions with an expiry | policy + tests | ✅ [`policies/coverage.rego`](policies/coverage.rego), [`exceptions/data.json`](policies/exceptions/data.json), [`exceptions_test.rego`](policies/exceptions_test.rego) |
| 5 | Why not just a script? | 6–8 sentences | model answer below; suggested file `why-opa.md` |

---

## Exercise 1: Three tested policies

> Copy `policies/` into your own folder. Add a **fourth** rule of your choice (only images from
> your registry, or deny `latest`) with at least two tests (one allow, one deny).

### Solution

```powershell
New-Item -ItemType Directory -Force heyjobs-labs\day15\policies | Out-Null
Copy-Item day-15-guard-rails-and-opa\policies\*.rego heyjobs-labs\day15\policies\
```

I copied only the `.rego` files. Copying the two `sample-input-*.json` files too would bring back
the *merge error* (tutorial Step 3), because OPA would load them as data.

The fourth rule, [`policies/registry.rego`](policies/registry.rego), does both suggestions:

```rego
allowed_registries := {"nexus.platform.svc.cluster.local:5000", "localhost:30500"}

image_parts := split(input.image, "/")

# Docker's rule: the first part is a registry host only if it has "." or ":" or is "localhost".
image_registry := image_parts[0] if {
	count(image_parts) > 1
	looks_like_a_host(image_parts[0])
} else := "docker.io"

deny contains msg if {                                   # 4a: our registry only
	input.image
	not image_registry in allowed_registries
	msg := sprintf("image %s does not come from an allowed registry (%s)", [...])
}

deny contains msg if {                                   # 4b: no moving tag
	input.image
	image_tag == "latest"
	msg := sprintf("image %s uses the moving tag latest; deploy an immutable tag or digest", [input.image])
}
# + a third deny for "no tag at all" (Docker reads that as latest); digests (@sha256:...) are allowed
```

Six tests in [`policies/registry_test.rego`](policies/registry_test.rego): allowed from Nexus by
tag, allowed by digest; denied from Docker Hub (`docker.io/library/nginx:1.27`), denied with no
registry (`nginx:1.27`), denied on `:latest` (and exactly one reason), denied with no tag.

### Proof (my run)

```powershell
opa fmt --diff heyjobs-labs/day15/policies     # no output
opa check --strict heyjobs-labs/day15/policies # no output, exit 0
opa test heyjobs-labs/day15/policies
#  PASS: 22/22          (11 course tests + 6 registry + 5 exception tests)
```

### Things to notice

- **My first version had a bug, and a test caught it.** I wrote
  `image_registry := image_parts[0] if count(image_parts) > 1`. For `nginx:1.27` there's no `/`, so
  `image_registry` was **undefined**, and `not image_registry in allowed_registries` didn't fire at
  all. Result: `test_denied_without_a_registry: FAIL`, `PASS: 21/22`. Undefined is not false in
  Rego. The fix is an `else := "docker.io"` so the value always exists. That's why every deny
  rule needs a test that proves it *can* deny.
- The rule only fires when `input.image` is present, so the course's `good` test input (which has
  no image) stays allowed. In a stricter policy a missing image would itself be a denial.
- Both registry names are allowed because the same Nexus has two names (Day 10): the cluster pulls
  from the inside one, the laptop pushes to the outside one.

---

## Exercise 2: Prove each rule blocks

> With `deploy.sh` and the OPA service (or `opa eval`), produce three denied runs, one per original
> rule (only one input wrong each time), plus one allowed run. Save the four transcripts.

### Solution

Start from the "good" values (all inside the rules), and change **one** variable per run.
`deploy.ps1` is the PowerShell `deploy.sh` (tutorial Step 5):

```powershell
$img = 'localhost:30500/hello-py-app:abc1234'
function Set-Good {
  $env:COVERAGE = '85'; $env:VULN_CRITICAL = '0'; $env:VULN_HIGH = '0'
  $env:TIMEZONE = 'America/Los_Angeles'; $env:NOW_NS = '1793854800000000000'   # Wed 21:00 PST
}
New-Item -ItemType Directory -Force heyjobs-labs\day15\transcripts | Out-Null

Set-Good;                              .\heyjobs-labs\day15\deploy.ps1 $img -Service hello-py -DryRun *> heyjobs-labs\day15\transcripts\0-allowed.txt
Set-Good; $env:COVERAGE = '42';        .\heyjobs-labs\day15\deploy.ps1 $img -Service hello-py -DryRun *> heyjobs-labs\day15\transcripts\1-coverage.txt
Set-Good; $env:VULN_CRITICAL = '1';    .\heyjobs-labs\day15\deploy.ps1 $img -Service hello-py -DryRun *> heyjobs-labs\day15\transcripts\2-vulns.txt
Set-Good; $env:NOW_NS = '1793941200000000000'; .\heyjobs-labs\day15\deploy.ps1 $img -Service hello-py -DryRun *> heyjobs-labs\day15\transcripts\3-window.txt
Get-Content heyjobs-labs\day15\transcripts\*.txt
```

| Piece | Meaning |
|---|---|
| `function Set-Good { ... }` | reset all inputs to good values, so each run differs from "good" in exactly one thing |
| `*> FILE` | send **all** output streams (normal and errors) to the file: the transcript. Bash: `> FILE 2>&1` |
| `1793941200000000000` | Thursday 21:00 PST: right hour, wrong day |

For the service version instead of `opa eval`: start the port-forward (tutorial Step 6) and set
`$env:OPA_URL = 'http://localhost:8181'` before the four runs.

### Proof (my run, `opa eval` in the container)

```
##### allowed
deploy.ps1: asking the policy about: {"service":"hello-py","image":"localhost:30500/hello-py-app:abc1234","coverage":85.0,"vulnerabilities":{"critical":0,"high":0},"timezone":"America/Los_Angeles","now_ns":1793854800000000000}
deploy.ps1: ALLOWED
+ kubectl -n apps set image deploy/hello-py hello-py=localhost:30500/hello-py-app:abc1234
deploy.ps1: dry run, not deploying
exit code: 0
##### coverage
deploy.ps1: DENIED
  - coverage 42.0% is below the required 80%
exit code: 1
##### vulns
deploy.ps1: DENIED
  - 1 CRITICAL and 0 HIGH vulnerabilities found; fix or accept them first
exit code: 1
##### window
deploy.ps1: DENIED
  - outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Thursday 21:00 there
exit code: 1
```

And the allowed run once more through an OPA **server** (the same image in Docker on port 18181,
`$env:OPA_URL = 'http://localhost:18181'`): `ALLOWED`, exit code 0.

### Things to notice

- Each denied run shows **exactly one** reason. That's the proof that each rule blocks on its own,
  and not only in combination.
- The exit code is the contract with the pipeline: 0 continue, 1 stop. Nothing else needs parsing.
- Integer coverage: an early run printed `coverage %!f(int=42)%`. Rego's `%.1f` wants a float;
  `deploy.ps1` now always sends `42.0` (tutorial Step 5).

---

## Exercise 3: Time travel

> With `NOW_NS`, show the deploy allowed at Wednesday 20:00 PST and 21:59 PST, and denied at 22:00
> and 19:59 PST. Compute the nanoseconds with `python3` and `zoneinfo`.

### Solution

On Windows, `zoneinfo` needs the `tzdata` package first (tutorial Step 7):
`python -m pip install --user tzdata`. Then a small function that prints nanoseconds for a local
time in Los Angeles:

```powershell
function Get-LaNs([int]$h, [int]$m) {
  python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, $h, $m, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"
}
$env:COVERAGE = '85'; $env:VULN_CRITICAL = '0'; $env:VULN_HIGH = '0'; $env:TIMEZONE = 'America/Los_Angeles'
foreach ($t in @(@(20, 0), @(21, 59), @(22, 0), @(19, 59))) {
  $env:NOW_NS = Get-LaNs $t[0] $t[1]
  "##### Wednesday {0:00}:{1:00} PST = {2}" -f $t[0], $t[1], $env:NOW_NS
  .\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun | Select-Object -Skip 1
  "exit code: $LASTEXITCODE"
}
```

`$h` and `$m` are filled in by PowerShell **before** Python runs (the string is in double quotes),
so Python sees `datetime(2026, 11, 4, 20, 0, ...)`. 2026-11-04 is the Wednesday the course's tests
use; PST is UTC−8 then.

### Proof (my run)

| Wednesday (PST) | `NOW_NS` | Decision |
|---|---|---|
| 20:00 | `1793851200000000000` | ALLOWED, exit 0 |
| 21:59 | `1793858340000000000` | ALLOWED, exit 0 |
| 22:00 | `1793858400000000000` | DENIED: `... it is Wednesday 22:00 there`, exit 1 |
| 19:59 | `1793851140000000000` | DENIED: `... it is Wednesday 19:00 there`, exit 1 |

(My laptop's Python has no `tzdata`, so I computed these four with a fixed UTC−8 offset, and
cross-checked the `zoneinfo` command in a `python:3.12-slim` container: it prints
`1793854800000000000` for 21:00, the test file's `wed_21`. Same numbers.)

### Things to notice

- The window is **half-open**: `[20:00, 22:00)`. 20:00 is in, 22:00 is out, because the policy
  says `local_hour >= 20` and `local_hour < 22`.
- At 19:59 the message says "Wednesday **19:00**": the policy only formats the hour. The decision
  is correct; the message is less precise than it could be. Adding minutes (`time.clock(...)[1]`)
  would fix it.
- Why `zoneinfo` and not "subtract 8 hours"? Because the offset changes with daylight saving (PDT,
  UTC−7, from March to November). A fixed offset is right for these dates and wrong in summer.

---

## Exercise 4: Exceptions with an expiry

> Extend the coverage rule so a service named in `data.exceptions`
> (`{"hello-java": {"min_coverage": 5, "expires": "2027-01-01"}}`) uses its own lower threshold
> until the expiry. Add tests for before and after the expiry.

### Solution

The data file goes in **`policies/exceptions/data.json`**, not `policies/exceptions.json`. OPA
names data by its *folder*: a JSON file directly in the policy folder is merged into the root of
`data` (you'd get `data["hello-java"]`), while `exceptions/data.json` becomes `data.exceptions`.

[`policies/coverage.rego`](policies/coverage.rego), the changed part:

```rego
exception_active if {
	ex := data.exceptions[input.service]                        # this service has an exception...
	now_ns < time.parse_ns("2006-01-02", ex.expires)            # ...and it hasn't expired yet
}

required_coverage := data.exceptions[input.service].min_coverage if {
	exception_active
} else := min_coverage                                          # everyone else: 80

deny contains msg if {
	input.coverage < required_coverage                          # was: < min_coverage
	msg := sprintf("coverage %.1f%% is below the required %d%%", [input.coverage, required_coverage])
}
```

| Rego | Meaning |
|---|---|
| `time.parse_ns("2006-01-02", "2027-01-01")` | parse a date with Go's layout notation (the reference date 2006-01-02 *is* the format) → nanoseconds at midnight UTC |
| `now_ns` | the same pinned-or-real clock the window rule uses (same package, so it's shared) |
| `... if { ... } else := min_coverage` | an `else` gives the rule a value when the first body fails: no undefined threshold |

Tests, in [`policies/exceptions_test.rego`](policies/exceptions_test.rego) (they reuse `good` from
`deploy_test.rego`; same package):

| Test | Input | Expect |
|---|---|---|
| `test_exception_applies_before_expiry` | hello-java, 6.4%, Wed 2026-11-04 | allowed |
| `test_exception_still_needs_its_own_minimum` | hello-java, 4.0% | denied (below 5) |
| `test_exception_ignored_after_expiry` | hello-java, 6.4%, Wed 2027-01-06 21:00 PST (`1799298000000000000`) | denied, reason "below the required 80%" |
| `test_exception_is_only_for_the_named_service` | hello-py, 6.4% | denied |
| `test_the_real_exceptions_file_is_loaded` | no `with data.exceptions` | allowed: proves the file is read from `exceptions/data.json` |

The first four use `with data.exceptions as exc`, so they don't depend on the file's contents.

### Proof (my run)

```
opa check --strict heyjobs-labs/day15/policies   → exit 0
opa test heyjobs-labs/day15/policies             → PASS: 22/22
```

### Things to notice

- The "after expiry" test needs a date that is **also a Wednesday 20–22h**, otherwise it would be
  denied by the window rule and pass for the wrong reason. Asserting the exact reason list
  (`reasons == ["coverage 6.4% is below the required 80%"]`) guards against that.
- Exceptions live in **data**, not in code: granting one is a reviewed one-line change to a JSON
  file, and expiry makes it go away without anyone remembering.
- In the cluster, a ConfigMap key can't contain `/`, so `exceptions/data.json` can't be a key.
  Either wrap the file as `{"exceptions": {...}}` and mount it at the root, or mount it with
  `items: [{key: exceptions.json, path: exceptions/data.json}]`. A real setup serves policy and
  data as an OPA **bundle** from a registry or HTTP server.

---

## Exercise 5: Why not just a script?

> 6–8 sentences: for 1,000 repos, why is a central policy service better than a shared shell
> function? Cover testing, audit, exceptions, ownership, and the risk of an outage.

### Model answer

A shared shell function gets copied, pinned to old versions, or edited locally. After a year, 1,000
repos run dozens of variants of "the" rule, and nobody can say which one a given deploy passed. A
central policy is one versioned artifact with its own unit tests (`opa test` in its own pipeline),
so a change to "coverage ≥ 80%" is reviewed and tested once and takes effect everywhere at once.
Every decision OPA makes can be logged with its input, result and policy version, which answers
the auditor's question "why was this deploy allowed on that date?" without digging through 1,000
CI logs. Exceptions become data with an owner and an expiry date (Exercise 4), instead of someone
quietly commenting out a check in their workflow. Ownership is clear: the platform/security team
owns the policy repo and its review rules, and the service teams own only their inputs. The cost
is a new runtime dependency: if the policy service is down, every deploy stops. So it must run
replicated, close to the callers (or as a sidecar, or with bundles cached locally), and the team
must decide deliberately whether a failure means **fail closed** (block deploys: safe, the default
for production) or a documented break-glass path for emergencies.

### Things to notice

- `deploy.ps1` already fails closed: if `OPA_URL` doesn't answer, it exits 2 and nothing deploys.
- "Close to the callers" is concrete: OPA can run as a sidecar or in each CI runner and download a
  signed **bundle** of policies, so a central outage only delays policy *updates*, not decisions.
