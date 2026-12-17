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
- run OPA as an HTTP service and call it with `curl.exe`;
- gate a deploy with [`cmd\deploy.cmd`](cmd/deploy.cmd), the Command Prompt version of `tools/deploy.sh`.

Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in
[`LEARNING.md`](LEARNING.md). My homework policies are in [`policies/`](policies/).

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else.

Checked on 2026-12-17 on Windows 10 + Docker Desktop, in `cmd.exe`, with the
**`openpolicyagent/opa:1.0.0`** container (the version pinned in `tools/versions.env`; no
`opa.exe` installed) and **jq 1.8** for reading JSON. **Run for real, outputs below are real:**
`opa eval` on both sample inputs, the merge error, `opa check --strict`, `opa test -v`, coverage
through `jq` (Steps 3–4); `deploy.cmd` allowed, denied, with pinned and real clock, with the
service name taken from an image, and reading real report files (Steps 5 and 7); **OPA in the kind
cluster** with the ConfigMap, a port-forward and `curl.exe` (Step 6); the Python instant
calculation with `tzdata` (Step 7). **Not re-run:** the Maven build in Step 1 (Day 9 covers it).

**Three course problems found and worked around:**

- the lesson's `opa eval`/`opa test -d .../policies` fail with a *merge error* in OPA 1.0.0 (fix:
  `--ignore sample-input-*`, Step 3);
- an integer coverage prints as `%!f(int=42)` (Step 5);
- the course's `opa.yaml` **crashes in the cluster** with `multiple default rules`, because OPA
  also loads the ConfigMap's hidden `..data` copies of every file (fix: my
  [`opa.yaml`](opa.yaml) with `--ignore=..*`, Step 6).

**Time:** about 2 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The gate you'd write first](#step-1-the-gate-youd-write-first)
  - [Step 2. The four policy files, line by line](#step-2-the-policy-files)
  - [Step 3. Ask for a decision: `opa eval`](#step-3-opa-eval)
  - [Step 4. Format, check and test the policies](#step-4-format-check-test)
  - [Step 5. Gate a deploy: `deploy.cmd`](#step-5-deploycmd)
  - [Step 6. OPA as a service in the cluster](#step-6-opa-in-the-cluster)
  - [Step 7. Time travel with `NOW_NS`](#step-7-time-travel)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop (Day 1). OPA runs from its official image; nothing to install.
- **jq**, a small program for reading JSON (cmd can't do it by itself). Install it once, then open
  a **new** Command Prompt so it's on `PATH`:

  ```bat
  winget install jqlang.jq
  jq --version
  ```

- Python 3.12 on the laptop (Day 9) plus the **`tzdata`** package for Step 7 (explained there):

  ```bat
  python -m pip install --user tzdata
  ```

- For Step 6 only: the Day 7 cluster and the Day 10 `platform` namespace.

## A1. The `opa` and `deploy` helpers

The lesson types `opa ...` as if OPA were installed, and runs the Bash script `tools/deploy.sh`.
This day has Command Prompt versions in [`heyjobs-labs\day15\cmd`](cmd):

| File | Replaces | What it does |
|---|---|---|
| [`opa.cmd`](cmd/opa.cmd) | an installed `opa` | runs OPA in its container, with the folder you're in mounted |
| [`deploy.cmd`](cmd/deploy.cmd) | `tools/deploy.sh` | gathers coverage, vulnerabilities and the clock, asks the policy, deploys if allowed |

Put that folder on `PATH` **in every new Command Prompt window** you use today:

```bat
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day15\cmd
opa version
```

```
Version: 1.0.0
Build Commit: 00cc7ae2757b456f60e211ea55319175ae669556
...
```

(If you saw `'function' is not recognized` earlier: that was the PowerShell way,
`function opa { ... }`. cmd has no functions, so the shortcut is a small `.cmd` file instead.)

The line inside `opa.cmd` that matters:

```bat
docker run --rm -i -v "%CD%:/w" -w /w openpolicyagent/opa:1.0.0 %*
```

| Piece | Meaning |
|---|---|
| `--rm` | delete the container when it's done |
| `-i` | keep stdin open, so you can **pipe** an input document into `opa` (`--stdin-input`, Step 5) |
| `-v "%CD%:/w" -w /w` | mount the current folder (`%CD%`) at `/w` and work there |
| `%*` | everything you typed after `opa`, passed on |

Because the container sees the repo at `/w`, **paths you give `opa` are Linux paths relative to
where you are**: write `day-15-guard-rails-and-opa/policies` with forward slashes. Run the
commands from the repo root, or the folder you want to use won't be inside the mount.

## A2. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `set NAME=value` (no spaces around `=`), read with `%NAME%`; `set NAME=` removes it | Bash's `NAME=value cmd` doesn't exist in cmd |
| 2 | Check the exit code on the **next line**: `echo exit code: %ERRORLEVEL%` | on the same line, cmd fills `%ERRORLEVEL%` in before the command runs |
| 3 | **No single quotes.** Write `--ignore sample-input-*` and `data.deploy.decision` bare, or in double quotes | cmd passes `'...'` through *with* the quotes, so OPA would look for a file literally named `'sample-input-*'`. And cmd doesn't expand `*` itself, so it reaches OPA unchanged |
| 4 | Never type JSON on a command line; keep it in a **file** and use `curl.exe --data-binary @FILE` | quotes inside arguments get mangled; a file is sent byte for byte |
| 5 | Read JSON with `jq` | cmd has no JSON support |
| 6 | Background a command with `start "TITLE" /min COMMAND` | the lesson's `kubectl port-forward ... &` means "run in the background" in Bash; in cmd `&` means "then run the next command" |
| 7 | Continue a long command on the next line with `^` at the end | Bash uses `\` |
| 8 | `cat` → `type`, `ls` → `dir /b`, `head -20` → (just scroll, or redirect to a file) | no Unix tools in cmd |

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

The caller (a pipeline, `deploy.cmd`, a Kubernetes admission webhook) decides what to do with it.
**Policy decision** and **policy enforcement** are separate: OPA decides, the caller enforces.

## B4. The pattern the course uses: a set of denials

Every rule *adds a message* to a set called `deny` when something is wrong. `allow` is true only
when that set is empty. Two good properties: adding a rule is just adding one more `deny contains
msg if {...}`, and the caller gets **every** reason at once, not just the first.

---

# Part C: The walkthrough

## Step 1. The gate you'd write first

The lesson starts with a coverage figure from the Java app's JaCoCo report. `tools/build.sh` is
Bash, so build with the Day 9 Maven container instead, on a copy:

```bat
cd /d C:\Workspace\aiops-training
xcopy /e /i /q day-04-data-services-and-appwrite\java-app %TEMP%\java-app-d15
cd /d %TEMP%\java-app-d15
docker run --rm -v "%CD%:/src" -v maven-repo:/root/.m2 -w /src maven:3.9-eclipse-temurin-21 mvn -B -q test
python C:\Workspace\aiops-training\tools\coverage_percent.py target\site\jacoco\jacoco.xml
cd /d C:\Workspace\aiops-training
```

The last `python` line prints one number, for example `6.4` (the lesson's figure; yours depends on
your tests, see below).

| Piece | Meaning |
|---|---|
| `xcopy /e /i /q SRC DEST` | copy a folder with all subfolders (`/e`), treat DEST as a folder (`/i`), quietly (`/q`). Bash: `cp -r` |
| `%TEMP%` | your temp folder (`C:\Users\...\AppData\Local\Temp`) |
| `mvn -B -q test` | compile and run the tests; the POM binds JaCoCo's report to `test`, so `target\site\jacoco\jacoco.xml` appears (Day 9) |
| `coverage_percent.py FILE` | read a JaCoCo or Cobertura (pytest-cov) XML report and print **one number**: the overall percentage (JaCoCo: instructions covered ÷ all instructions) |

> **My numbers differ, and that's fine.** The lesson shows 6.4. My Day 9 run of the unmodified
> code gave 9.5% total. The JaCoCo report currently in my course folder (I changed `Api.java` and
> its test since) gives `38.8`; `deploy.cmd` read exactly that in Step 5's report test. Whatever
> it prints, it's below 80, which is all Step 3 needs.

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

```bat
cd /d C:\Workspace\aiops-training\day-15-guard-rails-and-opa\policies
dir /b
type main.rego coverage.rego
cd /d C:\Workspace\aiops-training
```

`dir /b` lists the names only (`coverage.rego deploy_test.rego main.rego opa.yaml
sample-input-allowed.json sample-input-denied.json vulnerabilities.rego window.rego`). `type`
with two files prints both, each after a line with its name.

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

```bat
cd /d C:\Workspace\aiops-training
type day-15-guard-rails-and-opa\policies\sample-input-denied.json
opa eval --format pretty --ignore sample-input-* -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-allowed.json data.deploy.decision
opa eval --format pretty --ignore sample-input-* -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-denied.json data.deploy.decision
```

My output (2026-12-17, OPA 1.0.0, in cmd):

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

> **The lesson's command fails as written; hence `--ignore sample-input-*`.** `-d DIR` loads
> **every** `.rego`, `.json` and `.yaml` file in the folder as data, and the course keeps the two
> sample inputs in the same folder as the policies. Both files have `service`, `coverage`, ... at
> their top level with *different* values, so OPA can't merge them into one `data` document.
> Without `--ignore`, I got:
>
> ```
> 1 error occurred: day-15-guard-rails-and-opa/policies/sample-input-denied.json: merge error
> ```
>
> `--ignore sample-input-*` skips those two files while loading. The `*` reaches OPA unchanged,
> because cmd doesn't expand wildcards for other programs. The same error hits `opa test`,
> `opa run --server` on the folder, and `tools/deploy.sh` when it falls back to `opa eval -d`.

| Piece | Meaning |
|---|---|
| `opa eval` | evaluate one query and print the result |
| `--format pretty` | human-readable JSON (the default is a verbose JSON envelope, see Step 5) |
| `-d DIR` | load **data**: every `.rego` and `.json`/`.yaml` under DIR (tests included, they're harmless) |
| `-i FILE` | the **input** document |
| `data.deploy.decision` | the query: the `decision` rule in package `deploy`. No quotes needed in cmd (rule 3) |

All three reasons come back at once, sorted (a set has no order; OPA sorts it).

## Step 4. Format, check, test

```bat
opa fmt --diff day-15-guard-rails-and-opa/policies
opa check --strict day-15-guard-rails-and-opa/policies
echo exit code: %ERRORLEVEL%
opa test -v --ignore sample-input-* day-15-guard-rails-and-opa/policies
```

My output:

```
opa fmt --diff ...        → a diff for deploy_test.rego only: fmt wants a blank line between
                            the wed_21 / wed_19 / wed_22 / thu_21 constants. Cosmetic.
opa check --strict ...    → no output
exit code: 0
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
```

**Test coverage** comes out as a long JSON document (every covered and uncovered line). To see only
the overall figure, pipe it into `jq`:

```bat
opa test --coverage --ignore sample-input-* day-15-guard-rails-and-opa/policies | jq .coverage
```

```
97.01492537313433
```

`jq .coverage` reads the JSON on its input and prints the `coverage` field. (Without `jq`, redirect
it to a file and open that: `... > coverage.json`, then `notepad coverage.json`.)

| Command | What it does | Clean result |
|---|---|---|
| `opa fmt --diff DIR` | show what the canonical formatter would change (like `gofmt`/`black`). `opa fmt -w DIR` rewrites the files | no output |
| `opa check --strict DIR` | parse and type-check; `--strict` also rejects unused variables, unused imports, shadowed names, deprecated built-ins | no output, exit 0 |
| `opa test -v DIR` | run every rule whose name starts with `test_`; `-v` lists each one | `PASS: 11/11` |
| `opa test --coverage DIR` | which policy lines the tests executed, as JSON | high `coverage` per file |
| `\| findstr PASS:` | keep only the summary line of `opa test -v` | `PASS: 11/11` |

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

**Piping an input in** instead of `-i FILE` (what `deploy.cmd` does):

```bat
type day-15-guard-rails-and-opa\policies\sample-input-denied.json | opa eval --format pretty --ignore sample-input-* -d day-15-guard-rails-and-opa/policies --stdin-input data.deploy.decision.allow
```

prints `false`. `type FILE |` sends the file to the next command's input; `--stdin-input` tells OPA
to read the input document from there (this is what `-i` in `opa.cmd`'s `docker run -i` is for).

## Step 5. deploy.cmd

`tools/deploy.sh` gathers the facts, asks the policy, and only then runs `kubectl set image`. It's
Bash and needs `jq`, `python3` and `opa` on the system that runs it, so here is the same logic for
cmd: [`cmd\deploy.cmd`](cmd/deploy.cmd). Usage is the same:

```bat
deploy.cmd IMAGE [--service NAME] [--namespace NS] [--dry-run]
```

What it does, in order (the script is commented; this is the map):

| Step | Where the value comes from | Override (for tests) |
|---|---|---|
| service name | the image name without registry and tag (`.../hello-py-app:abc` → `hello-py-app`) | `--service` |
| coverage | `reports\coverage.xml` or `reports\jacoco.xml`, through `tools\coverage_percent.py` | `COVERAGE` |
| vulnerabilities | `reports\trivy-image.json` or `reports\trivy-fs.json`, counting `Severity` = CRITICAL / HIGH with `jq` | `VULN_CRITICAL`, `VULN_HIGH` |
| clock and zone | `NOW_NS` if set, else the policy's own clock; zone `UTC` | `NOW_NS`, `TIMEZONE` |
| the decision | `OPA_URL` set → HTTP POST to OPA with `curl.exe`; else `opa eval` in the OPA container on the course policies | `POLICY_DIR` |
| allowed | `kubectl -n NS set image deploy/SERVICE SERVICE=IMAGE`, then `rollout status` | `--dry-run` stops before kubectl |

Exit codes as in the Bash version: **0** allowed/deployed, **1** denied or deploy failed, **2**
usage or missing input.

Try it with pinned inputs, a dry run, and the policy evaluated locally:

```bat
cd /d C:\Workspace\aiops-training
set COVERAGE=85
set VULN_CRITICAL=0
set VULN_HIGH=0
set TIMEZONE=America/Los_Angeles
set NOW_NS=1793854800000000000
deploy.cmd localhost:30500/hello-py-app:abc1234 --service hello-py --dry-run
echo exit code: %ERRORLEVEL%
```

`1793854800000000000` is Wednesday 21:00 PST. My output:

```
deploy.cmd: asking the policy about: {"service":"hello-py","image":"localhost:30500/hello-py-app:abc1234","coverage":85.0,"vulnerabilities":{"critical":0,"high":0},"timezone":"America/Los_Angeles","now_ns":1793854800000000000}
deploy.cmd: ALLOWED
+ kubectl -n apps set image deploy/hello-py hello-py=localhost:30500/hello-py-app:abc1234
deploy.cmd: dry run, not deploying
exit code: 0
```

Now break one thing (coverage) and run it again:

```bat
set COVERAGE=42
deploy.cmd localhost:30500/hello-py-app:abc1234 --service hello-py --dry-run
echo exit code: %ERRORLEVEL%
```

```
deploy.cmd: asking the policy about: {"service":"hello-py",...,"coverage":42.0,...}
deploy.cmd: DENIED
  - coverage 42.0% is below the required 80%
exit code: 1
```

> **Why `42.0` and not `42`:** with `"coverage":42`, the policy answers
> `coverage %!f(int=42)% is below the required 80%`. Rego's `sprintf("%.1f")` needs a
> floating-point number and an integer doesn't qualify. `deploy.cmd` adds `.0` when the value has
> no decimal point. The Bash `deploy.sh` has the same quirk if you set `COVERAGE=42`
> (`coverage_percent.py` always prints one decimal, so the normal path is fine).

**Without the overrides**, it reads the report files of the folder you run it from. I tested that
with a `reports\` folder holding a real JaCoCo report and a Trivy report with 1 CRITICAL and 2 HIGH:

```bat
set COVERAGE=
set VULN_CRITICAL=
set VULN_HIGH=
cd /d C:\path\to\app-with-reports
deploy.cmd localhost:30500/hello-java-app:abc1234 --dry-run
```

```
deploy.cmd: asking the policy about: {"service":"hello-java-app",...,"coverage":38.8,"vulnerabilities":{"critical":1,"high":2},...}
deploy.cmd: DENIED
  - 1 CRITICAL and 2 HIGH vulnerabilities found; fix or accept them first
  - coverage 38.8% is below the required 80%
```

Note the service name `hello-java-app`, taken from the image because `--service` wasn't given.

| Piece | Meaning |
|---|---|
| `set COVERAGE=85` | an **environment variable**, visible to the script. Bash: `COVERAGE=85 tools/deploy.sh ...` sets it for one command only; in cmd it stays set in this window until you clear it (`set COVERAGE=`) or close the window |
| `deploy.cmd ...` | found through `PATH` (Part A1). From a `.cmd` file of your own you'd write `call deploy.cmd ...`, or your script stops after it |
| `echo exit code: %ERRORLEVEL%` | the number the script passed to `exit /b`. Bash: `echo $?` |

How the script avoids the quoting traps (rule 4): it **writes the input JSON to a temp file**, then
either feeds that file to `opa eval --stdin-input` with `<`, or posts it with
`curl.exe --data-binary @FILE`. It reads the answer with `jq` (`.allow`, `.reasons[]`). No JSON
ever goes through a command-line argument.

> **A small bug in the Bash original.** `deploy.sh` derives the service name with
> `basename "${IMAGE%%:*}"`, which cuts at the **first** colon. With a registry port
> (`nexus.platform.svc.cluster.local:5000/hello-py-app:abc`) that gives
> `nexus.platform.svc.cluster.local`. Always pass `--service` with the Bash version.
> `deploy.cmd` takes the last path segment first, then strips the tag: I got `hello-py-app` for
> exactly that image.

## Step 6. OPA in the cluster

**The policies become a ConfigMap**, one key per file, and OPA mounts it at `/policies`:

```bat
cd /d C:\Workspace\aiops-training
kubectl create configmap opa-policies -n platform ^
  --from-file=main.rego=day-15-guard-rails-and-opa\policies\main.rego ^
  --from-file=coverage.rego=day-15-guard-rails-and-opa\policies\coverage.rego ^
  --from-file=window.rego=day-15-guard-rails-and-opa\policies\window.rego ^
  --from-file=vulnerabilities.rego=day-15-guard-rails-and-opa\policies\vulnerabilities.rego
kubectl apply -f heyjobs-labs\day15\opa.yaml
kubectl -n platform rollout status deploy/opa --timeout=180s
```

My output:

```
configmap/opa-policies created
deployment.apps/opa created
service/opa created
Waiting for deployment "opa" rollout to finish: 0 of 1 updated replicas are available...
deployment "opa" successfully rolled out
```

| Piece | Meaning |
|---|---|
| `--from-file=KEY=PATH` | one ConfigMap entry per policy file; the key becomes the file name inside the pod |
| `^` at line ends | the command continues on the next line (Bash: `\`). Nothing may follow the `^`, not even a space |
| why not the tests? | they'd load fine, but a server has no use for them; keep the deployed set minimal |
| `heyjobs-labs\day15\opa.yaml` | **my fixed copy** of the course's `opa.yaml`, see below |

> **The course's `opa.yaml` crashes.** With `kubectl apply -f day-15-guard-rails-and-opa\policies\opa.yaml`,
> the pod went into `Error` / `CrashLoopBackOff` and the rollout timed out. Its log:
>
> ```
> error: initialization error: 1 error occurred: /policies/..2026_12_17_19_40_10.3122267512/main.rego:1:
> rego_type_error: multiple default rules data.deploy.allow found at
> /policies/..2026_12_17_19_40_10.3122267512/main.rego:6, /policies/..data/main.rego:6, /policies/main.rego:6
> ```
>
> A mounted ConfigMap isn't just the files: Kubernetes puts them in a hidden, timestamped folder,
> plus a `..data` link to it, plus a link per file (that's how it swaps in updates atomically).
> OPA loads every `.rego` it finds, so it sees each policy **three times**, and three
> `default allow` rules are an error. My copy adds one argument, `--ignore=..*`, which skips
> every name that starts with `..`:
>
> ```yaml
> args: ["run", "--server", "--addr=:8181", "--log-level=info", "--ignore=..*", "/policies"]
> ```
>
> To see a crash like this yourself: `kubectl -n platform get pods -l app=opa`, then
> `kubectl -n platform logs deploy/opa`.

To **update** the policies later:
`kubectl create configmap ... --dry-run=client -o yaml | kubectl apply -f -`, then
`kubectl -n platform rollout restart deploy/opa`.

The rest of `opa.yaml` (unchanged from the course):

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
          args: ["run", "--server", "--addr=:8181", "--log-level=info", "--ignore=..*", "/policies"]
                                         # an HTTP server on 8181, loading the files in /policies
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

```bat
start "opa port-forward" /min kubectl -n platform port-forward svc/opa 8181:8181
curl.exe -s http://localhost:8181/health
jq "{input: .}" day-15-guard-rails-and-opa\policies\sample-input-denied.json | curl.exe -s -X POST -H "Content-Type: application/json" --data-binary @- http://localhost:8181/v1/data/deploy/decision | jq .result
```

My output:

```
{}
{
  "allow": false,
  "reasons": [
    "1 CRITICAL and 3 HIGH vulnerabilities found; fix or accept them first",
    "coverage 6.4% is below the required 80%",
    "outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Thursday 21:00 there"
  ]
}
```

The same decision as Step 3. `{}` (an empty object) from `/health` means healthy.

| Piece | Meaning |
|---|---|
| `start "TITLE" /min COMMAND` | run the port-forward in its **own minimized window** (Bash: `kubectl ... &`). The first quoted text is the window title; `start` needs it whenever anything else on the line is quoted |
| `jq "{input: .}" FILE` | wrap the sample in `{"input": ...}`: OPA's Data API expects the input under that key. `.` is "the whole document" |
| `\| curl.exe ... --data-binary @-` | POST what comes through the pipe (`@-` = "the body is stdin"), byte for byte |
| `-H "Content-Type: application/json"` | tell OPA the body is JSON |
| `POST /v1/data/deploy/decision` | the **Data API**: the URL path is the rule's path (`data.deploy.decision`) |
| `\| jq .result` | the answer is `{"result": {...}}`; print the inside, nicely indented |

**`deploy.cmd` through the service** (the variables from Step 5 still set):

```bat
set COVERAGE=85
set OPA_URL=http://localhost:8181
deploy.cmd localhost:30500/hello-py-app:abc1234 --service hello-py --dry-run
echo exit code: %ERRORLEVEL%
```

```
deploy.cmd: asking the policy about: {"service":"hello-py",...,"coverage":85.0,...,"now_ns":1793854800000000000}
deploy.cmd: ALLOWED
+ kubectl -n apps set image deploy/hello-py hello-py=localhost:30500/hello-py-app:abc1234
deploy.cmd: dry run, not deploying
exit code: 0
```

**Stop the port-forward** when you're done: close its window (on the taskbar, titled
"opa port-forward"), or:

```bat
taskkill /fi "WINDOWTITLE eq opa port-forward*" /t /f
```

`taskkill /fi "WINDOWTITLE eq ..."` ends the process whose window has that title; `/t` also ends
what it started, `/f` forces it.

> **Without the cluster**, the same server runs in plain Docker:
>
> ```bat
> docker run -d --name opa-d15 -p 18181:8181 -v "%CD%\day-15-guard-rails-and-opa\policies:/policies:ro" openpolicyagent/opa:1.0.0 run --server --addr=:8181 --ignore sample-input-* /policies
> set OPA_URL=http://localhost:18181
> deploy.cmd localhost:30500/hello-py-app:abc1234 --service hello-py --dry-run
> docker rm -f opa-d15
> ```
>
> I ran that too: `/health` returned `{}` and the results matched. (A Docker bind mount has no
> `..data` links, so here only the sample files need ignoring.)

> Inside the cluster a pipeline job would use the Service name instead:
> `OPA_URL=http://opa.platform.svc.cluster.local:8181`. The Forgejo runner from Day 10 runs jobs
> with `network: host` in the runner pod, so it resolves that name.

## Step 7. Time travel

`NOW_NS` lets you ask "would this deploy be allowed at *that* moment?". To compute an instant in a
timezone, the homework asks for Python's `zoneinfo`. On Windows that fails out of the box:

```bat
python -c "from zoneinfo import ZoneInfo; ZoneInfo('America/Los_Angeles')"
```

```
zoneinfo._common.ZoneInfoNotFoundError: 'No time zone found with key America/Los_Angeles'
```

Linux and macOS have a timezone database in the OS (`/usr/share/zoneinfo`); **Windows doesn't**, and
Python falls back to the `tzdata` package, which isn't installed by default. Install it once
(Part A): `python -m pip install --user tzdata`. Then:

```bat
python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"
```

prints `1793854800000000000`, the test file's `wed_21`.

| Piece | Meaning |
|---|---|
| `datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo(...))` | 2026-11-04 21:00 **in Los Angeles** (PST, UTC−8 in November; `zoneinfo` knows the DST rules) |
| `.timestamp()` | seconds since 1970-01-01 UTC |
| `* 10**9` | nanoseconds, the unit `time.now_ns()` uses |
| `int(...)` first | multiply an integer, not a float: a float would lose the last digits |

(The single quotes are *inside* Python's code, which is wrapped in double quotes, so cmd passes them
to Python unchanged. That's fine: rule 3 is about quotes that cmd itself would need to understand.)

Then **pin it** and run the gate. cmd can't put a command's output straight into a variable; the
way is a `for /f` loop over that output:

```bat
for /f %n in ('python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 22, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"') do set NOW_NS=%n
echo NOW_NS=%NOW_NS%
set COVERAGE=85
set VULN_CRITICAL=0
set VULN_HIGH=0
set TIMEZONE=America/Los_Angeles
set OPA_URL=
deploy.cmd localhost:30500/hello-py-app:abc1234 --service hello-py --dry-run
```

```
NOW_NS=1793858400000000000
deploy.cmd: asking the policy about: {...,"now_ns":1793858400000000000}
deploy.cmd: DENIED
  - outside the deploy window (Wednesday 20:00-22:00 America/Los_Angeles); it is Wednesday 22:00 there
```

| Piece | Meaning |
|---|---|
| `for /f %n in ('COMMAND') do set NOW_NS=%n` | run COMMAND, and for its output line run `set NOW_NS=<that line>`: cmd's `NOW_NS=$(COMMAND)`. In a `.cmd` file write `%%n` |
| `set OPA_URL=` | clear it, so `deploy.cmd` uses `opa eval` again |

22:00 is already outside (`local_hour < 22`). Homework 3 does the four boundary times.

**With `NOW_NS` cleared** (`set NOW_NS=`), `deploy.cmd` leaves `now_ns` out of the input and the
policy uses the real clock (`time.now_ns()`). On a Thursday morning I got
`it is Thursday 11:00 there`, denied, as it should be.

---

# Part D: Clean up

```bat
rem the variables from Steps 5-7 (they also disappear when you close the window)
set COVERAGE=
set VULN_CRITICAL=
set VULN_HIGH=
set NOW_NS=
set TIMEZONE=
set OPA_URL=
rmdir /s /q %TEMP%\java-app-d15
docker rm -f opa-d15

rem Step 6: stop the port-forward, remove OPA from the cluster
taskkill /fi "WINDOWTITLE eq opa port-forward*" /t /f
kubectl -n platform delete deploy/opa svc/opa configmap/opa-policies
```

Errors like "cannot find" or "No such container" just mean that part was never created. Keep the
cluster otherwise as it is: Day 16 uses it.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `'function' is not recognized as an internal or external command` | a PowerShell line (`function opa { ... }`) typed into cmd | use `opa.cmd`: `set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day15\cmd` (Part A1) |
| `'opa' is not recognized ...` (or `'deploy.cmd' ...`) | the `cmd` folder isn't on `PATH` in this window | the same `set PATH=...` line, once per window |
| `'jq' is not recognized ...` | jq not installed, or installed after this window was opened | `winget install jqlang.jq`, then open a new Command Prompt |
| `opa`: `stat day-15-.../policies: no such file or directory` | you're not in the repo root, so the folder isn't inside the `/w` mount; or you used `\` | `cd /d C:\Workspace\aiops-training`; write the path with `/` |
| `sample-input-denied.json: merge error` (eval, test or `opa run --server`) | `-d` loads the sample JSON files as data and they collide | add `--ignore sample-input-*` (Step 3) |
| `--ignore 'sample-input-*'` has no effect, still the merge error | single quotes are passed through by cmd, so the pattern includes the `'` | no quotes: `--ignore sample-input-*` (rule 3) |
| OPA pod `Error` / `CrashLoopBackOff`, log says `multiple default rules data.deploy.allow found at /policies/..data/...` | the course's `opa.yaml` loads the ConfigMap's hidden `..data` copies too | `kubectl apply -f heyjobs-labs\day15\opa.yaml` (adds `--ignore=..*`), Step 6 |
| `rollout status ... timed out waiting for the condition` | the pod isn't becoming ready; the first time, the image download also takes a while | `kubectl -n platform get pods -l app=opa`, then `kubectl -n platform logs deploy/opa` |
| A reason reads `coverage %!f(int=42)% is below...` | coverage sent as an integer; `%.1f` needs a float | send `42.0` (`deploy.cmd` does it for you) |
| At 19:59 the reason says "it is Wednesday 19:00 there" | the policy prints only the hour (`%02d:00`) | cosmetic; the decision is right |
| `echo exit code: %ERRORLEVEL%` shows the wrong number | written on the same line as the command | own line (rule 2) |
| `opa check --strict`: `unused variable` / `import is redundant` | strict mode | fix the policy; strict exists to catch exactly that |
| A rule is `undefined` instead of `false` | no `default` and the body failed | `default allow := false`; test with `not deploy.allow` |
| `rego_parse_error: ... expected 'if'` | Rego v0 syntax in OPA 1.0 | write `deny contains msg if { ... }`, add `import rego.v1` |
| OPA server: `{"code":"invalid_parameter",...}` or a null result | broken JSON body, or not wrapped in `{"input": ...}` | build the body with `jq "{input: .}" FILE` (Step 6); never type JSON on the command line |
| `deploy.cmd: could not reach the policy server at http://localhost:8181` | the port-forward isn't running (or OPA isn't ready) | start it again (Step 6); or `set OPA_URL=` to use `opa eval` |
| `kubectl port-forward ... &` starts and then the window is blocked, or `&` runs something else | `&` means "and then" in cmd, not "in the background" | `start "opa port-forward" /min kubectl ...` |
| `ZoneInfoNotFoundError: 'No time zone found with key America/Los_Angeles'` | Windows has no tz database; `tzdata` not installed | `python -m pip install --user tzdata` |
| `%n was unexpected at this time.` | the `for /f` line is inside a `.cmd` file | use `%%n` in batch files |
| `deploy.cmd: no coverage report in reports and COVERAGE is not set` | run from a folder without `reports\` | run from the app folder, or `set COVERAGE=...` |
| Every run is denied "outside the deploy window" | you're not pinning `NOW_NS` and it isn't Wednesday 20–22 in `TIMEZONE` | `set NOW_NS=...` and `set TIMEZONE=...` for practice |
| A different decision than yesterday, same input | variables left over from an earlier step | `set` with no arguments lists them all; clear with `set NAME=` |
| `deploy.sh` (Bash) picks a service name like `nexus.platform.svc.cluster.local` | `${IMAGE%%:*}` cuts at the registry's port colon | pass `--service`; `deploy.cmd` handles it |

---

# Part F: Cheat sheet

```bat
rem once per Command Prompt window, from the repo root
cd /d C:\Workspace\aiops-training
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day15\cmd

rem OPA in a container
opa eval --format pretty --ignore sample-input-* -d day-15-guard-rails-and-opa/policies -i day-15-guard-rails-and-opa/policies/sample-input-denied.json data.deploy.decision
opa fmt --diff DIR
opa check --strict DIR
opa test -v --ignore sample-input-* DIR
opa test --coverage --ignore sample-input-* DIR | jq .coverage
type input.json | opa eval --format pretty --ignore sample-input-* -d DIR --stdin-input data.deploy.decision

rem OPA as a server (cluster: heyjobs-labs\day15\opa.yaml + a port-forward; or plain Docker)
docker run -d --name opa -p 18181:8181 -v "%CD%\day-15-guard-rails-and-opa\policies:/policies:ro" openpolicyagent/opa:1.0.0 run --server --addr=:8181 --ignore sample-input-* /policies
start "opa port-forward" /min kubectl -n platform port-forward svc/opa 8181:8181
jq "{input: .}" input.json | curl.exe -s -X POST -H "Content-Type: application/json" --data-binary @- http://localhost:8181/v1/data/deploy/decision | jq .result

rem the gate
set COVERAGE=85
set VULN_CRITICAL=0
set VULN_HIGH=0
set TIMEZONE=America/Los_Angeles
set NOW_NS=1793854800000000000
deploy.cmd IMAGE --service NAME --dry-run
echo exit code: %ERRORLEVEL%

rem an instant in a timezone, in ns (needs: python -m pip install --user tzdata)
for /f %n in ('python -c "from datetime import datetime; from zoneinfo import ZoneInfo; print(int(datetime(2026, 11, 4, 21, 0, tzinfo=ZoneInfo('America/Los_Angeles')).timestamp()) * 10**9)"') do set NOW_NS=%n

rem Rego patterns
rem   deny contains msg if { cond; msg := sprintf("...", [x]) }    add a reason
rem   default allow := false ; allow if count(deny) == 0           the verdict
rem   object.get(input, "key", default)                            missing -> default
rem   test_x if { deploy.allow with input as object.union(good, {"coverage": 42.0}) }
```

| Bash / PowerShell | cmd |
|---|---|
| `function opa { docker run ... }` | `opa.cmd` on `PATH` |
| `COVERAGE=85 cmd` / `$env:COVERAGE = '85'` | `set COVERAGE=85` (stays until `set COVERAGE=`) |
| `echo $?` / `$LASTEXITCODE` | `echo exit code: %ERRORLEVEL%` (own line) |
| `X=$(cmd)` | `for /f %n in ('cmd') do set X=%n` |
| `cmd &` / `Start-Process` | `start "TITLE" /min cmd` |
| `cat FILE` / `Get-Content` | `type FILE` |
| `jq .` / `ConvertFrom-Json` | `jq .` |
| `curl -d '{"input": ...}'` / `Invoke-RestMethod -Body` | `jq "{input: .}" FILE \| curl.exe --data-binary @- ...` |
| `cp -r` / `Copy-Item -Recurse` | `xcopy /e /i /q` |
| `\` / `` ` `` at line end | `^` |

The PowerShell version from before, [`deploy.ps1`](deploy.ps1), is still in this folder;
`deploy.cmd` does the same job.
