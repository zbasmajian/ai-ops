# Day 15 tutorial: guard rails and policy as code with OPA

## Purpose

Today is about **deciding automatically whether a deploy may happen**. You start with the
obvious approach (a coverage check written into one pipeline), see why copying that into a
thousand repositories goes wrong, and then move the rules into **one central policy**, written in
**Rego**, tested like code, and answered by **OPA** (Open Policy Agent), a small decision service.
In a real company this is how "no deploy with a critical CVE", "no deploy below 80% coverage" or
"no deploys on Friday night" are enforced: once, the same way for every team, with an audit trail
and a clear way to grant exceptions. Afterwards you can read and write Rego rules, test them with
`opa test`, ask OPA for a decision from the command line or over HTTP, and gate a deploy script on
the answer.

What you'll be able to do:

- explain why a policy *service* beats a copied shell `if` (testing, audit, exceptions, ownership);
- read the four course policies line by line (`deny` sets, `allow`, a `decision` document);
- run `opa eval`, `opa fmt`, `opa check`, `opa test` and test coverage, in a container;
- pin the clock (`now_ns`) to test time-window rules, and compute those instants with Python;
- run OPA as an HTTP service and call it with `Invoke-RestMethod`;
- gate a deploy with [`deploy.ps1`](deploy.ps1), the PowerShell version of `tools/deploy.sh`.

Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in
[`LEARNING.md`](LEARNING.md). My homework policies are in [`policies/`](policies/).

Checked on 2026-12-11 on Windows 10 + Docker Desktop, with the **`openpolicyagent/opa:1.0.0`**
container (the version pinned in `tools/versions.env`; no `opa.exe` installed). **Run for real,
outputs below are real:** `opa fmt`, `opa check --strict`, `opa test -v`, `opa test --coverage`
and `opa eval` on both sample inputs (Steps 3–4); my homework policies' tests; `deploy.ps1`
against `opa eval` and against a local OPA **server** container (Steps 5 and 7);
`tools/coverage_percent.py` on an existing JaCoCo report (Step 1); Python's `zoneinfo` failing
without `tzdata` (Step 7). **Two course problems found and worked around:** the lesson's
`opa eval`/`opa test -d .../policies` fail with a *merge error* in OPA 1.0.0 (fix:
`--ignore 'sample-input-*'`, Step 3), and an integer coverage prints as `%!f(int=42)` (Step 5). **Not run:** Step 6 (OPA in the kind cluster: ConfigMap, `opa.yaml`,
port-forward), because other work was using the shared cluster that day; the commands are
converted and the HTTP part was tested against the same OPA version in Docker. The Maven build in
Step 1 wasn't re-run (Day 9 covers it).

**All commands are for Windows PowerShell 5.1** (the `PS C:\...>` prompt), converted from the
lesson's Bash. Run them from the repo root (`C:\Workspace\aiops-training`) unless a step says `cd`
somewhere else.

**Time:** about 2 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The gate you'd write first](#step-1-the-gate-youd-write-first)
  - [Step 2. The four policy files, line by line](#step-2-the-policy-files)
  - [Step 3. Ask for a decision: `opa eval`](#step-3-opa-eval)
  - [Step 4. Format, check and test the policies](#step-4-fmt-check-test)
  - [Step 5. Gate a deploy: `deploy.ps1`](#step-5-deployps1)
  - [Step 6. OPA as a service in the cluster](#step-6-opa-in-the-cluster)
  - [Step 7. Time travel with `NOW_NS`](#step-7-time-travel)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop (Day 1). OPA runs from its official image; nothing to install.
- Python 3.12 on the laptop (Day 9) plus the **`tzdata`** package for Step 7 (explained there):

  ```powershell
  python -m pip install --user tzdata
  ```

- For Step 6 only: the Day 7 cluster and the Day 10 `platform` namespace.

## A1. The `opa` helper

Define this once per PowerShell window. After that, the lesson's `opa ...` commands work as
written, with the repo mounted in the container:

```powershell
cd C:\Workspace\aiops-training
function opa { docker run --rm -i -v "${PWD}:/w" -w /w openpolicyagent/opa:1.0.0 @args }
opa version
#  Version: 1.0.0
#  Build Commit: 00cc7ae2757b456f60e211ea55319175ae669556
```

| Piece | Meaning |
|---|---|
| `function opa { ... }` | a shortcut: typing `opa test ...` runs the whole `docker run` line. It lasts until you close the window |
| `--rm` | delete the container when it's done |
| `-i` | keep stdin open, so you can **pipe** an input document into `opa` (`--stdin-input`, Step 5) |
| `-v "${PWD}:/w" -w /w` | mount the current folder at `/w` and work there. The braces in `${PWD}` are required (`"$PWD:/w"` is a parse error) |
| `@args` | everything you typed after `opa`, passed on |

Because the container sees the repo at `/w`, **paths you give `opa` are Linux paths relative to
where you are**: write `day-15-guard-rails-and-opa/policies` with forward slashes. Run the
commands from the repo root, or the folder you want to use won't be inside the mount.

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value`, and environment variables as `$env:NAME = 'value'` | Bash's `NAME=value cmd` doesn't exist in PowerShell |
| 2 | No `&&`: use `A; if ($?) { B }` | Windows PowerShell 5.1 has no `&&` |
| 3 | Send JSON with `Invoke-RestMethod -Body`, never `curl.exe -d '{"input": ...}'` | Windows PowerShell 5.1 **strips the inner double quotes** from arguments to programs, so the JSON arrives broken |
| 4 | Background a command with `Start-Process`, not `&` | the lesson's `kubectl port-forward ... &` means "run in the background" in Bash; in PowerShell `&` is the *call* operator |
| 5 | Bash scripts (`tools/deploy.sh`) become a `.ps1` ([`deploy.ps1`](deploy.ps1)) | `bash` in PowerShell starts WSL's Bash, not Git Bash, and the script needs `jq`, `python3`, `opa` on *that* system |

---

# Part B: The ideas

## B1. Guard rails, not gates you have to remember

A **guard rail** is a check the platform applies to every deploy, so nobody has to remember it.
Three classic ones, and today's three rules:

| Rule | Input | Why a company wants it |
|---|---|---|
| **Coverage** ≥ 80% | the coverage report (Day 9) | untested code is a guess |
| **No HIGH/CRITICAL vulnerabilities** | the Trivy report (Day 8) | known holes don't ship |
| **Deploy window**: Wednesday 20:00–22:00 in a named timezone | the clock | changes happen when people are watching and users are few |

## B2. Why not a shell `if` in every pipeline?

The first version is always a line in a workflow: `if coverage < 80: exit 1`. It works for one repo.
At 1,000 repos:

```
 repo 1 workflow:  if [ $cov -lt 80 ]  ...           repo 1 ─┐
 repo 2 workflow:  if [ $cov -lt 70 ]  ← drifted      repo 2 ─┤   input (JSON)    ┌──────────────┐
 repo 3 workflow:  (deleted by someone in a hurry)   repo 3 ─┼──────────────────▶│ OPA + policy │──▶ {allow, reasons}
 ...                                                 ...    ─┘                   │ (one place)  │
   copies drift, no tests, no audit trail                                        └──────────────┘
                                                        one policy, tested, versioned, logged
```

| | Copied shell `if` | Central policy (OPA) |
|---|---|---|
| Change the threshold | edit 1,000 repos | edit one file |
| Tests | none, usually | `opa test` in the policy repo's own CI |
| Audit "why was this deploy allowed?" | read old logs, if any | OPA's decision log: input + result + policy version |
| Exceptions | someone edits their workflow | a reviewed data file with an expiry (homework 4) |
| Who owns it | everyone, so nobody | the platform/security team, via code review |

## B3. Policy as code: input → policy → decision

OPA knows nothing about deploys. It evaluates **Rego** rules against two things:

- **`input`**: the JSON document the caller sends ("service X, image Y, coverage 85, 0 critical,
  it's now `now_ns`, in timezone Z"),
- **`data`**: everything OPA has loaded: your policies, plus any JSON data files.

…and returns whatever document you ask for, here `data.deploy.decision`:
`{"allow": false, "reasons": ["coverage 6.4% is below the required 80%", ...]}`.

The caller (a pipeline, `deploy.ps1`, a Kubernetes admission webhook) decides what to do with it.
**Policy decision** and **policy enforcement** are separate: OPA decides, the caller enforces.

## B4. The pattern the course uses: a set of denials

Every rule *adds a message* to a set called `deny` when something is wrong. `allow` is true only
when that set is empty. Two good properties: adding a rule is just adding one more `deny contains
msg if {...}`, and the caller gets **every** reason at once, not just the first.

---

# Part C: The walkthrough

## Step 1. The gate you'd write first

The lesson starts with a coverage figure from the Java app's JaCoCo report. `tools/build.sh` and
`tools/coverage_percent.py` come from Day 13; `build.sh` is Bash, so build with the Day 9 Maven
container instead, on a copy:

```powershell
cd C:\Workspace\aiops-training
Copy-Item -Recurse day-04-data-services-and-appwrite\java-app $env:TEMP\java-app-d15
cd $env:TEMP\java-app-d15
docker run --rm -v "${PWD}:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B -q test
python C:\Workspace\aiops-training\tools\coverage_percent.py target\site\jacoco\jacoco.xml
#  6.4                 ← the lesson's figure (your number depends on your tests: see below)
```

| Piece | Meaning |
|---|---|
| `mvn -B -q test` | compile and run the tests; the POM binds JaCoCo's report to `test`, so `target\site\jacoco\jacoco.xml` appears (Day 9) |
| `coverage_percent.py FILE` | read a JaCoCo or Cobertura (pytest-cov) XML report and print **one number**: the overall percentage (JaCoCo: instructions covered ÷ all instructions) |

> **My numbers differ, and that's fine.** The lesson shows 6.4. My Day 9 run of the unmodified
> code gave 9.5% total. And the JaCoCo report currently sitting in my course folder (I changed
> `Api.java` and its test since) gives `38.8`: I ran
> `python tools\coverage_percent.py day-04-data-services-and-appwrite\java-app\target\site\jacoco\jacoco.xml`
> on 2026-12-11. Whatever it prints, it's below 80, which is all Step 3 needs.

The "first gate" is then a line in the Forgejo workflow (Day 10/11), for example:

```yaml
      - name: Coverage gate
        run: |
          cov=$(python3 tools/coverage_percent.py target/site/jacoco/jacoco.xml)
          python3 -c "import sys; sys.exit(0 if float('$cov') >= 80 else 1)" || { echo "coverage $cov% < 80%"; exit 1; }
```

(This runs in the Linux job container, so it stays Bash.) It works, for this one repository. Part
B2 is why you don't stop here.

## Step 2. The policy files

```powershell
cd C:\Workspace\aiops-training\day-15-guard-rails-and-opa\policies
Get-ChildItem -Name
#  coverage.rego  deploy_test.rego  main.rego  opa.yaml  sample-input-allowed.json  sample-input-denied.json  vulnerabilities.rego  window.rego
Get-Content main.rego, coverage.rego          # Bash: cat main.rego coverage.rego
cd C:\Workspace\aiops-training
```

All `.rego` files with the same `package deploy` line are **one policy**, split into files by topic.

### `main.rego`: the verdict

```rego
package deploy                      # everything in this file lives under data.deploy

import rego.v1                      # Rego v1 syntax ("contains", "if", "in"); the default in OPA 1.0

# A deploy is allowed only when no rule produced a denial message.
default allow := false              # if nothing below makes allow true, it is false (never "undefined")

allow if count(deny) == 0           # true when the deny SET is empty

# The single document callers ask for: the verdict and every reason, so a pipeline can print them.
decision := {
	"allow": allow,
	"reasons": [reason | some reason in deny],     # an array comprehension: every element of deny
}
```

| Rego | Meaning |
|---|---|
| `package deploy` | the namespace; callers ask for `data.deploy.<rule>` |
| `default allow := false` | a fallback value. Without it, `allow` would be **undefined** (not false) when its body fails, and an undefined answer is easy to misread |
| `allow if count(deny) == 0` | a rule: `allow` is true **if** the body is true |
| `[x \| some x in deny]` | "a list of every x in deny": turns the set into an array for JSON |

### `coverage.rego`: rule 1

```rego
package deploy
import rego.v1

min_coverage := 80                                  # one constant, used by every service

deny contains msg if {                              # add msg to the deny set if...
	not input.coverage                              # ...the caller sent no coverage at all
	msg := "no coverage figure was supplied; refusing to deploy untested code"
}

deny contains msg if {                              # a second, independent rule into the SAME set
	input.coverage < min_coverage
	msg := sprintf("coverage %.1f%% is below the required %d%%", [input.coverage, min_coverage])
}
```

- `deny contains msg if { ... }`: a **partial set rule**. Each rule that matches adds one element.
  Several rules (in several files) can add to the same `deny`.
- The lines in a body are **AND**ed. Two rules with the same head are **OR**: either can add.
- `not input.coverage`: true when `input.coverage` is missing (undefined). This is how Rego says
  "fail closed": no data means deny, not allow.
- `sprintf` with `%.1f%%`: one decimal, then a literal `%`.

### `vulnerabilities.rego`: rule 2

```rego
deny contains msg if {
	count_of("critical") + count_of("high") > 0
	msg := sprintf("%d CRITICAL and %d HIGH vulnerabilities found; fix or accept them first",
		[count_of("critical"), count_of("high")])
}

deny contains msg if {
	not input.vulnerabilities
	msg := "no vulnerability report was supplied"
}

count_of(severity) := n if {                        # a FUNCTION: count_of("high") -> a number
	n := object.get(object.get(input, "vulnerabilities", {}), severity, 0)
}
```

`object.get(obj, key, default)` returns `obj[key]`, or the default when the key is missing. So a
report without a `high` field counts as 0 instead of making the rule undefined.

### `window.rego`: rule 3

```rego
window_weekday := "Wednesday"
window_start_hour := 20
window_end_hour := 22

now_ns := object.get(input, "now_ns", time.now_ns())     # the caller may PIN the clock (tests, dry runs)
zone := object.get(input, "timezone", "UTC")

local_weekday := time.weekday([now_ns, zone])            # the weekday in THAT timezone
local_hour := time.clock([now_ns, zone])[0]              # [hour, minute, second] → the hour

in_window if {
	local_weekday == window_weekday
	local_hour >= window_start_hour
	local_hour < window_end_hour                           # 22:00 itself is already outside
}

deny contains msg if {
	not in_window
	msg := sprintf("outside the deploy window (%s %02d:00-%02d:00 %s); it is %s %02d:00 there",
		[window_weekday, window_start_hour, window_end_hour, zone, local_weekday, local_hour])
}
```

- **Time is an input.** `now_ns` (nanoseconds since 1970 UTC) can come from the caller. Without
  that, a test of "Wednesday 21:00" could only pass on Wednesdays.
- `time.weekday([ns, "America/Los_Angeles"])`: OPA converts the instant to that zone first. The
  same instant can be Wednesday in Los Angeles and Thursday in UTC (`test_timezone_matters`).

### The inputs

`sample-input-denied.json`:

```json
{
  "service": "hello-java",
  "image": "nexus.platform.svc.cluster.local:5000/hello-java-app:abc1234",
  "coverage": 6.4,
  "vulnerabilities": {"critical": 1, "high": 3},
  "timezone": "America/Los_Angeles",
  "now_ns": 1793941200000000000
}
```

`1793941200000000000` is Thursday 2026-11-05 21:00 PST. The allowed sample has coverage 85, zero
vulnerabilities and `1793854800000000000` = Wednesday 2026-11-04 21:00 PST.

## Step 3. OPA eval

```powershell
cd C:\Workspace\aiops-training
Get-Content day-15-guard-rails-and-opa\policies\sample-input-denied.json
opa eval --format pretty --ignore 'sample-input-*' -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-allowed.json 'data.deploy.decision'
opa eval --format pretty --ignore 'sample-input-*' -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-denied.json 'data.deploy.decision'
```

My output (2026-12-11, OPA 1.0.0):

```
{
  "allow": true,
  "reasons": []
}
{
  "allow": false,
  "reasons": [
    "1 CRITICAL and 3 HIGH vulnerabilities found; fix or accept them first",
    "coverage 6.4% is below the required 80%",
    "outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Thursday 21:00 there"
  ]
}
```

> **The lesson's command fails as written; hence `--ignore 'sample-input-*'`.** `-d DIR` loads
> **every** `.rego`, `.json` and `.yaml` file in the folder as data, and the course keeps the two
> sample inputs in the same folder as the policies. Both files have `service`, `coverage`, ... at
> their top level with *different* values, so OPA can't merge them into one `data` document:
>
> ```
> 1 error occurred: day-15-guard-rails-and-opa/policies/sample-input-denied.json: merge error
> ```
>
> `--ignore 'sample-input-*'` skips those two files while loading (the name pattern is in single
> quotes so it reaches OPA unchanged). The same error hits `opa test`, `opa run --server` on the
> folder, and `tools/deploy.sh` when it falls back to `opa eval -d`. The in-cluster OPA (Step 6)
> is fine: its ConfigMap holds only the `.rego` files.

| Piece | Meaning |
|---|---|
| `opa eval` | evaluate one query and print the result |
| `--format pretty` | human-readable JSON (the default is a verbose JSON envelope, see Step 5) |
| `-d DIR` | load **data**: every `.rego` and `.json`/`.yaml` under DIR (tests included, they're harmless) |
| `-i FILE` | the **input** document |
| `'data.deploy.decision'` | the query: the `decision` rule in package `deploy`. Single quotes: plain text to PowerShell |

All three reasons come back at once, sorted (a set has no order; OPA sorts it).

## Step 4. Format, check, test

```powershell
opa fmt --diff day-15-guard-rails-and-opa/policies
opa check --strict day-15-guard-rails-and-opa/policies
opa test -v --ignore 'sample-input-*' day-15-guard-rails-and-opa/policies
opa test --coverage --ignore 'sample-input-*' day-15-guard-rails-and-opa/policies | Select-Object -First 20      # Bash: | head -20
```

My output:

```
opa fmt --diff ...        → a diff for deploy_test.rego only: fmt wants a blank line between
                            the wed_21 / wed_19 / wed_22 / thu_21 constants. Cosmetic.
opa check --strict ...    → no output, exit 0
opa test -v ...
day-15-guard-rails-and-opa/policies/deploy_test.rego:
data.deploy_test.test_allowed_when_everything_is_fine: PASS (2.096401ms)
data.deploy_test.test_denied_when_coverage_is_low: PASS (5.305003ms)
data.deploy_test.test_coverage_reason_mentions_the_threshold: PASS (3.190502ms)
data.deploy_test.test_denied_when_coverage_is_missing: PASS (1.824501ms)
data.deploy_test.test_denied_on_critical_vulnerability: PASS (3.496902ms)
data.deploy_test.test_denied_on_high_vulnerability: PASS (2.523902ms)
data.deploy_test.test_denied_on_wrong_weekday: PASS (5.520803ms)
data.deploy_test.test_denied_before_the_window: PASS (1.988402ms)
data.deploy_test.test_denied_when_the_window_has_closed: PASS (1.2565ms)
data.deploy_test.test_timezone_matters: PASS (1.212201ms)
data.deploy_test.test_all_reasons_are_reported_together: PASS (4.614103ms)
--------------------------------------------------------------------------------
PASS: 11/11
opa test --coverage ...   → JSON: {"files": {"...coverage.rego": {"covered": [{"start": {"row": 6}, ...
                            overall "coverage": 97.01492537313433
```

To see only the overall coverage figure (Bash would use `jq .coverage`):

```powershell
(opa test --coverage --ignore 'sample-input-*' day-15-guard-rails-and-opa/policies | Out-String | ConvertFrom-Json).coverage
#  97.01492537313433
```

`Out-String` joins the lines the container printed into one text, `ConvertFrom-Json` turns it into
an object, `.coverage` picks the field.

| Command | What it does | Clean result |
|---|---|---|
| `opa fmt --diff DIR` | show what the canonical formatter would change (like `gofmt`/`black`). `opa fmt -w DIR` rewrites the files | no output |
| `opa check --strict DIR` | parse and type-check; `--strict` also rejects unused variables, unused imports, shadowed names, deprecated built-ins | no output, exit 0 |
| `opa test -v DIR` | run every rule whose name starts with `test_`; `-v` lists each one | `PASS: 11/11` |
| `opa test --coverage DIR` | which policy lines the tests executed, as JSON | high `coverage` per file |

### How the tests work

`deploy_test.rego` is in its own package (`deploy_test`) and imports the policy:

```rego
package deploy_test
import rego.v1
import data.deploy

wed_21 := 1793854800000000000 # Wednesday 21:00 PST (it is already Thursday in UTC)
...
good := {"coverage": 85.0, "vulnerabilities": {"critical": 0, "high": 0},
         "timezone": "America/Los_Angeles", "now_ns": wed_21}

test_allowed_when_everything_is_fine if {
	deploy.allow with input as good                       # replace input for this one expression
}

test_denied_when_coverage_is_low if {
	not deploy.allow with input as object.union(good, {"coverage": 42.0})   # good, with ONE field changed
}

test_denied_when_coverage_is_missing if {
	not deploy.allow with input as object.remove(good, ["coverage"])        # good, with a field removed
}

test_all_reasons_are_reported_together if {
	bad := {"coverage": 10.0, "vulnerabilities": {"critical": 3, "high": 0}, "timezone": "UTC", "now_ns": thu_21}
	count(deploy.decision.reasons) == 3 with input as bad
}
```

- `with input as X`: run that expression as if the caller had sent X. That's how Rego tests mock
  the input (and `with data.something as Y` mocks data, used in homework 4).
- `object.union(good, {...})`: the good input with one field overridden. Each test breaks **one**
  thing, so a failure points at one rule.

## Step 5. deploy.ps1

`tools/deploy.sh` gathers the facts, asks the policy, and only then runs `kubectl set image`. It's
Bash and needs `jq`, `python3` and `opa` on the system that runs it, so here is the same logic in
PowerShell: [`deploy.ps1`](deploy.ps1). Usage is the same:

```powershell
.\heyjobs-labs\day15\deploy.ps1 IMAGE [-Service NAME] [-Namespace NS] [-DryRun]
```

What it does, in order (the script is commented; this is the map):

| Step | Where the value comes from | Override (for tests) |
|---|---|---|
| service name | the image name without registry and tag (`.../hello-py-app:abc` → `hello-py-app`) | `-Service` |
| coverage | `reports\coverage.xml` or `reports\jacoco.xml`, through `tools\coverage_percent.py` | `$env:COVERAGE` |
| vulnerabilities | `reports\trivy-image.json` or `reports\trivy-fs.json`, counting `Severity` = CRITICAL / HIGH with `Where-Object` | `$env:VULN_CRITICAL`, `$env:VULN_HIGH` |
| clock and zone | now, in UTC | `$env:NOW_NS`, `$env:TIMEZONE` |
| the decision | `$env:OPA_URL` set → HTTP POST to OPA; else `opa eval` (`opa.exe` if installed, else the container) on the course policies | `$env:POLICY_DIR` |
| allowed | `kubectl -n NS set image deploy/SERVICE SERVICE=IMAGE`, then `rollout status` | `-DryRun` stops before kubectl |

Exit codes as in the Bash version: **0** allowed/deployed, **1** denied or deploy failed, **2**
usage or missing input.

Try it with pinned inputs, a dry run, and the policy evaluated locally:

```powershell
cd C:\Workspace\aiops-training
$env:COVERAGE = '85'; $env:VULN_CRITICAL = '0'; $env:VULN_HIGH = '0'
$env:TIMEZONE = 'America/Los_Angeles'; $env:NOW_NS = '1793854800000000000'     # Wednesday 21:00 PST
.\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun
"exit code: $LASTEXITCODE"
```

```
deploy.ps1: asking the policy about: {"service":"hello-py","image":"localhost:30500/hello-py-app:abc1234","coverage":85.0,"vulnerabilities":{"critical":0,"high":0},"timezone":"America/Los_Angeles","now_ns":1793854800000000000}
deploy.ps1: ALLOWED
+ kubectl -n apps set image deploy/hello-py hello-py=localhost:30500/hello-py-app:abc1234
deploy.ps1: dry run, not deploying
exit code: 0
```

Now break one thing (coverage) and run it again:

```powershell
$env:COVERAGE = '42'
.\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun
"exit code: $LASTEXITCODE"
```

```
deploy.ps1: asking the policy about: {"service":"hello-py",...,"coverage":42.0,...}
deploy.ps1: DENIED
  - coverage 42.0% is below the required 80%
exit code: 1
```

> **Why `42.0` and not `42`:** my first version sent `"coverage":42` (`ConvertTo-Json` drops the
> `.0`), and the policy answered `coverage %!f(int=42)% is below the required 80%`. Rego's
> `sprintf("%.1f")` needs a floating-point number and an integer doesn't qualify. `deploy.ps1` now
> always sends a decimal point. The Bash `deploy.sh` has the same quirk if you set `COVERAGE=42`
> (`coverage_percent.py` always prints one decimal, so the normal path is fine).

| Piece | Meaning |
|---|---|
| `$env:COVERAGE = '85'` | an **environment variable**, visible to the script (a plain `$COVERAGE` would not be). Bash: `COVERAGE=85 tools/deploy.sh ...` sets it for one command only; in PowerShell it stays set in this window until you remove it (Part D) |
| `.\heyjobs-labs\day15\deploy.ps1` | run a script by path. If PowerShell says *"running scripts is disabled"*: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once |
| `"exit code: $LASTEXITCODE"` | the number the script passed to `exit`. Bash: `echo $?` |

How the script avoids the quoting traps (rule 3): it builds the input as a PowerShell object and
turns it into JSON with `ConvertTo-Json`; for `opa eval` it **pipes** that JSON in
(`--stdin-input`), and for the HTTP path it posts it with `Invoke-RestMethod -Body`. No JSON ever
goes through a command-line argument.

> **A small bug in the Bash original.** `deploy.sh` derives the service name with
> `basename "${IMAGE%%:*}"`, which cuts at the **first** colon. With a registry port
> (`nexus.platform.svc.cluster.local:5000/hello-py-app:abc`) that gives
> `nexus.platform.svc.cluster.local`. Always pass `--service` with the Bash version.
> `deploy.ps1` takes the last path segment first, then strips the tag.

## Step 6. OPA in the cluster

> Not run by me (the cluster was shared with other work that day). The HTTP calls were tested
> against the same OPA 1.0.0 image running in Docker on my laptop (see the end of this step).

**The policies become a ConfigMap**, one key per file, and OPA mounts it at `/policies`:

```powershell
cd C:\Workspace\aiops-training
kubectl create configmap opa-policies -n platform `
  --from-file=main.rego=day-15-guard-rails-and-opa\policies\main.rego `
  --from-file=coverage.rego=day-15-guard-rails-and-opa\policies\coverage.rego `
  --from-file=window.rego=day-15-guard-rails-and-opa\policies\window.rego `
  --from-file=vulnerabilities.rego=day-15-guard-rails-and-opa\policies\vulnerabilities.rego
kubectl apply -f day-15-guard-rails-and-opa\policies\opa.yaml
kubectl -n platform rollout status deploy/opa --timeout=120s
```

| Piece | Meaning |
|---|---|
| `--from-file=KEY=PATH` | one ConfigMap entry per policy file; the key becomes the file name inside the pod |
| `` ` `` at line ends | the command continues on the next line (Bash: `\`) |
| why not the tests? | they'd load fine, but a server has no use for them; keep the deployed set minimal |

To **update** the policies later: `kubectl create configmap ... --dry-run=client -o yaml | kubectl apply -f -`,
then `kubectl -n platform rollout restart deploy/opa`.

File: `day-15-guard-rails-and-opa/policies/opa.yaml`

```yaml
apiVersion: apps/v1
kind: Deployment
metadata: {name: opa, namespace: platform, labels: {app: opa}}
spec:
  replicas: 1
  selector: {matchLabels: {app: opa}}
  template:
    metadata: {labels: {app: opa}}
    spec:
      containers:
        - name: opa
          image: openpolicyagent/opa:1.0.0
          args: ["run", "--server", "--addr=:8181", "--log-level=info", "/policies"]
                                         # run as an HTTP server on 8181, loading every file in /policies
          ports: [{containerPort: 8181}]
          readinessProbe: {httpGet: {path: /health, port: 8181}, periodSeconds: 5}   # OPA's own health endpoint
          resources: {limits: {memory: 256Mi}}
          volumeMounts:
            - {name: policies, mountPath: /policies, readOnly: true}
      volumes:
        - name: policies
          configMap: {name: opa-policies}          # the ConfigMap above: one file per key
---
apiVersion: v1
kind: Service                                      # in-cluster name: opa.platform.svc:8181
metadata: {name: opa, namespace: platform}
spec:
  selector: {app: opa}
  ports: [{name: http, port: 8181, targetPort: 8181}]
```

**Reach it from the laptop** with a port-forward, in the background:

```powershell
$pf = Start-Process kubectl -ArgumentList '-n platform port-forward svc/opa 8181:8181' -PassThru -WindowStyle Hidden
Start-Sleep 2
Invoke-RestMethod http://localhost:8181/health          # {} = healthy (an empty object)
$body = '{"input": ' + (Get-Content -Raw day-15-guard-rails-and-opa\policies\sample-input-denied.json) + '}'
(Invoke-RestMethod -Method Post http://localhost:8181/v1/data/deploy/decision -ContentType application/json -Body $body).result |
  ConvertTo-Json
```

| Piece | Meaning |
|---|---|
| `Start-Process kubectl -ArgumentList '...' -PassThru -WindowStyle Hidden` | start the port-forward as a separate, hidden process (Bash: `kubectl ... &`). `-PassThru` returns the process, kept in `$pf` so you can stop it: `Stop-Process $pf` |
| `http://localhost:8181` | plain `localhost` works for `Invoke-RestMethod`; only `*.localhost` names (like `forgejo.localhost`) don't |
| `'{"input": ' + (Get-Content -Raw FILE) + '}'` | wrap the sample in `{"input": ...}`: OPA's Data API expects the input under that key. `-Raw` reads the file as one string (Bash used `$(cat FILE)`) |
| `POST /v1/data/deploy/decision` | the **Data API**: the URL path is the rule's path (`data.deploy.decision`) |
| `.result` | the answer is `{"result": {...}}`; take the inside |
| `ConvertTo-Json` | print it as JSON again (Bash used `jq .`) |

Expected (the same decision as Step 3):

```
{
    "allow":  false,
    "reasons":  [
                    "1 CRITICAL and 3 HIGH vulnerabilities found; fix or accept them first",
                    "coverage 6.4% is below the required 80%",
                    "outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Thursday 21:00 there"
                ]
}
```

(PowerShell 5.1's `ConvertTo-Json` indents oddly; the content is what matters.)

**`deploy.ps1` through the service:**

```powershell
$env:OPA_URL = 'http://localhost:8181'
.\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun
Stop-Process $pf                                   # end the port-forward when you're done
```

**What I actually ran:** the same server, in Docker instead of the cluster, on port 18181:

```powershell
docker run -d --name opa-d15 -p 18181:8181 -v "${PWD}\day-15-guard-rails-and-opa\policies:/policies:ro" `
  openpolicyagent/opa:1.0.0 run --server --addr=:8181 --ignore 'sample-input-*' /policies
$env:OPA_URL = 'http://localhost:18181'
.\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun
docker rm -f opa-d15
```

```
deploy.ps1: asking the policy about: {"service":"hello-py",...,"coverage":85.0,...,"now_ns":1793854800000000000}
deploy.ps1: ALLOWED
+ kubectl -n apps set image deploy/hello-py hello-py=localhost:30500/hello-py-app:abc1234
deploy.ps1: dry run, not deploying
exit code: 0
```

`Invoke-RestMethod http://localhost:18181/health` returned `{}`, and the POST of the denied sample
returned exactly the three reasons shown above. Without `--ignore 'sample-input-*'` the local
server refuses to start: `error: load error: ... sample-input-denied.json: merge error` (Step 3).

> Inside the cluster a pipeline job would use the Service name instead:
> `OPA_URL=http://opa.platform.svc.cluster.local:8181`. The Forgejo runner from Day 10 runs jobs
> with `network: host` in the runner pod, so it resolves that name.

## Step 7. Time travel

`NOW_NS` lets you ask "would this deploy be allowed at *that* moment?". To compute an instant in a
timezone, the homework asks for Python's `zoneinfo`. On Windows that fails out of the box:

```powershell
python -c "from zoneinfo import ZoneInfo; ZoneInfo('America/Los_Angeles')"
#  zoneinfo._common.ZoneInfoNotFoundError: 'No time zone found with key America/Los_Angeles'
```

Linux and macOS have a timezone database in the OS (`/usr/share/zoneinfo`); **Windows doesn't**, and
Python falls back to the `tzdata` package, which isn't installed by default. Install it once
(Part A): `python -m pip install --user tzdata`. Then:

```powershell
python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"
#  1793854800000000000       ← the test file's wed_21
```

| Piece | Meaning |
|---|---|
| `datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo(...))` | 2026-11-04 21:00 **in Los Angeles** (PST, UTC−8 in November; `zoneinfo` knows the DST rules) |
| `.timestamp()` | seconds since 1970-01-01 UTC |
| `* 10**9` | nanoseconds, the unit `time.now_ns()` uses |
| `int(...)` first | multiply an integer, not a float: a float would lose the last digits |

(No `"` inside the Python code, so the outer double quotes are safe in PowerShell.)

Then pin it and run the gate:

```powershell
$env:NOW_NS = python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 22, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"
$env:COVERAGE = '85'; $env:VULN_CRITICAL = '0'; $env:VULN_HIGH = '0'; $env:TIMEZONE = 'America/Los_Angeles'
Remove-Item Env:\OPA_URL -ErrorAction SilentlyContinue        # back to opa eval
.\heyjobs-labs\day15\deploy.ps1 localhost:30500/hello-py-app:abc1234 -Service hello-py -DryRun
```

```
deploy.ps1: DENIED
  - outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Wednesday 22:00 there
```

22:00 is already outside (`local_hour < 22`). Homework 3 does the four boundary times. (I
checked that the `tzdata` route gives `1793854800000000000` for Wednesday 21:00 in a
`python:3.12-slim` container, so I didn't install anything on my laptop. On Windows, run the
`pip install` from Part A once.)

---

# Part D: Clean up

```powershell
# environment variables set in Steps 5-7 (they live until the window closes anyway)
Remove-Item Env:\COVERAGE, Env:\VULN_CRITICAL, Env:\VULN_HIGH, Env:\NOW_NS, Env:\TIMEZONE, Env:\OPA_URL -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $env:TEMP\java-app-d15 -ErrorAction SilentlyContinue
docker rm -f opa-d15 2>$null

# Step 6, if you did it: stop the port-forward, remove OPA from the cluster
Stop-Process $pf -ErrorAction SilentlyContinue
kubectl -n platform delete deploy/opa svc/opa configmap/opa-policies
```

Keep the cluster otherwise as it is: Day 16 uses it.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `The term 'opa' is not recognized` | the helper function isn't defined in this window | paste the `function opa { ... }` line from Part A again |
| `opa`: `stat day-15-.../policies: no such file or directory` | you're not in the repo root, so the folder isn't inside the `/w` mount; or you used `\` | `cd C:\Workspace\aiops-training`; write the path with `/` |
| `sample-input-denied.json: merge error` (eval, test or `opa run --server`) | `-d` loads the sample JSON files as data and they collide | add `--ignore 'sample-input-*'` (Step 3) |
| A reason reads `coverage %!f(int=42)% is below...` | coverage sent as an integer; `%.1f` needs a float | send `42.0` (`deploy.ps1` does it for you) |
| At 19:59 the reason says "it is Wednesday 19:00 there" | the policy prints only the hour (`%02d:00`) | cosmetic; the decision is right |
| `Variable reference is not valid. ':' was not followed by...` | `"$PWD:/w"` | `"${PWD}:/w"` |
| `opa check --strict`: `unused variable` / `import is redundant` | strict mode | fix the policy; strict exists to catch exactly that |
| A rule is `undefined` instead of `false` | no `default` and the body failed | `default allow := false`; test with `not deploy.allow` |
| `rego_parse_error: ... expected 'if'` | Rego v0 syntax in OPA 1.0 | write `deny contains msg if { ... }`, add `import rego.v1` |
| OPA server: `{"code":"invalid_parameter",...}` or a null result | broken JSON body, or not wrapped in `{"input": ...}` | build the body as in Step 6; never pass JSON through `curl.exe -d` in PowerShell 5.1 |
| `curl.exe -d "{\"input\": ...}"` gives a parse error | PowerShell 5.1 strips the inner `"` | `Invoke-RestMethod -Body` |
| `kubectl port-forward ... &` → `The ampersand (&) character is not allowed` | `&` isn't "background" in PowerShell | `Start-Process kubectl -ArgumentList '...' -PassThru -WindowStyle Hidden` |
| `ZoneInfoNotFoundError: 'No time zone found with key America/Los_Angeles'` | Windows has no tz database; `tzdata` not installed | `python -m pip install --user tzdata` |
| `deploy.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `deploy.ps1: no coverage report in reports and COVERAGE is not set` | run from a folder without `reports\` | run from the app folder, or set `$env:COVERAGE` |
| Every run is denied "outside the deploy window" | you're not pinning `NOW_NS` and it isn't Wednesday 20–22 UTC | set `$env:NOW_NS` and `$env:TIMEZONE` for practice |
| A different decision than yesterday, same input | `$env:...` variables left over from an earlier step | `Get-ChildItem Env:\ \| Where-Object Name -in 'COVERAGE','NOW_NS','OPA_URL','TIMEZONE','VULN_HIGH','VULN_CRITICAL'` |
| `deploy.sh` (Bash) picks a service name like `nexus.platform.svc.cluster.local` | `${IMAGE%%:*}` cuts at the registry's port colon | pass `--service`; `deploy.ps1` handles it |

---

# Part F: Cheat sheet

```powershell
# OPA in a container (from the repo root)
function opa { docker run --rm -i -v "${PWD}:/w" -w /w openpolicyagent/opa:1.0.0 @args }
opa eval --format pretty --ignore 'sample-input-*' -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-denied.json 'data.deploy.decision'
opa fmt --diff DIR            # opa fmt -w DIR to rewrite
opa check --strict DIR
opa test -v --ignore 'sample-input-*' DIR
opa test --coverage DIR | Select-Object -First 20
Get-Content -Raw input.json | opa eval --format pretty -d DIR --stdin-input 'data.deploy.decision'

# OPA as a server
docker run -d --name opa -p 18181:8181 -v "${PWD}\day-15-guard-rails-and-opa\policies:/policies:ro" openpolicyagent/opa:1.0.0 run --server --addr=:8181 --ignore 'sample-input-*' /policies
$body = '{"input": ' + (Get-Content -Raw input.json) + '}'
(Invoke-RestMethod -Method Post http://localhost:18181/v1/data/deploy/decision -ContentType application/json -Body $body).result

# the gate
$env:COVERAGE='85'; $env:VULN_CRITICAL='0'; $env:VULN_HIGH='0'; $env:TIMEZONE='America/Los_Angeles'; $env:NOW_NS='1793854800000000000'
.\heyjobs-labs\day15\deploy.ps1 IMAGE -Service NAME -DryRun; "exit code: $LASTEXITCODE"

# an instant in a timezone, in ns (needs: python -m pip install --user tzdata)
python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"

# Rego patterns
#   deny contains msg if { cond; msg := sprintf("...", [x]) }    add a reason
#   default allow := false ; allow if count(deny) == 0           the verdict
#   object.get(input, "key", default)                            missing → default
#   test_x if { deploy.allow with input as object.union(good, {"coverage": 42.0}) }
```
