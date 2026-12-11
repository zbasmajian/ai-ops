# Day 31 tutorial: quality with specs, evals and decision models

## Purpose

"The AI seems good" is not a quality process. Day 31 gives you three tools that make AI work
measurable. A **spec** an agent can follow and CI can lint, so the agent starts from checkable
acceptance criteria instead of a wish. An **eval**: a fixed set of tasks with deterministic checks,
run several times per model, so you can say "model A passes 9/10 at $0.002 per pass, model B 6/10"
instead of trading anecdotes, and so you can route tasks to the cheapest tier that passes. And a
**decision model** for yes/no judgement calls (here: "is this failing test flaky?") with a
probability, two thresholds and a **human-review band** in between, scored with precision and
recall. In a company these are what let you change models, prompts or vendors without guessing, and
let you automate the easy 80 % of a judgement while humans keep the hard 20 %.

**By the end of this day you can:**

- write a spec from the template that passes `check_spec.py`, and explain every rule it enforces
- run the eval harness offline (mock models) and through a gateway (the fake one from Day 29),
  with repeats, and read pass rate and cost per pass
- explain why the evals use deterministic checks and why running model-generated code is not safe
  outside a sandbox
- run the flaky-test decision backend, choose `hi`/`lo` from a sweep and from the cost of each
  kind of mistake, and read precision, recall and the human-review share

A step-by-step walkthrough you can do from zero. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).
Helper file: [`band_sweep.py`](band_sweep.py) (prices every `hi`/`lo` pair).

Checked on 2026-12-11 on Windows 10, Windows PowerShell 5.1, Python 3.12.10, on a copy of the
course code. **All commands are for Windows PowerShell 5.1**, converted from the course's Bash.
What I ran that day: `check_spec.py` on the examples, the template and a spec of my own; the eval
harness with mock models and against `fake_gateway.py` (`--repeat 2 --out`); the dataset
regeneration and comparison; `classify.py` through the pipe (including the BOM failure);
`evaluate.py` with two threshold pairs and with the `jev` backend against the fake gateway;
`band_sweep.py`; and `tests\test_specs.py tests\test_evals.py tests\test_decision.py`
(**18 passed**). The outputs below are from those runs. **Not run:** real models and the real Jev
Decisions API (no key, no spend); those commands are marked.

**Time:** about 2.5 hours. **Cost:** nothing (real-model steps are optional).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The spec template and the checker](#step-1-the-spec-template-and-the-checker)
  - [Step 2. Write a spec of your own](#step-2-write-a-spec)
  - [Step 3. The eval harness, file by file](#step-3-the-eval-harness)
  - [Step 4. Run the evals offline](#step-4-run-the-evals-offline)
  - [Step 5. Run the evals through a gateway](#step-5-evals-through-a-gateway)
  - [Step 6. The decision dataset](#step-6-the-decision-dataset)
  - [Step 7. One decision, through the pipe](#step-7-one-decision)
  - [Step 8. Thresholds, review band, precision and recall](#step-8-thresholds)
  - [Step 9. Choose `hi` and `lo` from costs](#step-9-choose-hi-and-lo-from-costs)
  - [Step 10. The Jev backend (fake, then real)](#step-10-the-jev-backend)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Day 29's working copy and venv (`heyjobs-labs\day29\new-workcopy.ps1` if you don't have it):

  ```powershell
  $AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"
  cd $AI
  .\.venv\Scripts\Activate.ps1
  ```

- For Steps 5 and 10: `fake_gateway.py` from Day 29 running in a second window.
- PowerShell rules: Day 29 tutorial, Part A1. Today's two: **files for Python without a BOM**
  (rule 4), and **JSON goes through the pipe, not as an argument** (rule 3).

---

# Part B: The ideas

## B1. A spec an agent can follow

An agent does what the text says, literally, and fills gaps with guesses. A good spec closes the
gaps a reviewer would otherwise find too late:

| Section | Stops |
|---|---|
| **Problem** (who hurts, how often, what it costs) | solving the wrong problem |
| **Acceptance criteria** `AC-n`, each checkable | "done" meaning whatever the agent says |
| **Non-goals** | scope creep ("while I was there I also refactored...") |
| **Constraints** (interfaces, files not to touch) | the agent editing CI, deploy config, or tests to make them pass |
| **Test plan** naming each `AC-n` | criteria nobody verifies |
| **Rollback** | a change you can't undo at 3 am |

`check_spec.py` makes these rules a CI check, so a vague spec fails before an agent starts.

## B2. Evals instead of vibes

An **eval** = fixed tasks + a check per task + several runs per model + a table. Rules the course's
harness follows:

- **Deterministic checks**, no LLM judge: parse JSON and compare fields, exact word, run the code
  against test cases, "must not contain the secret", a regex for commit-message format. Cheap,
  repeatable, and nobody argues with them.
- **Repeats**: models aren't deterministic even at temperature 0; 1/1 and 3/3 are different
  evidence.
- **Cost per pass**, not cost per call: a cheap model that fails half the time can cost more per
  useful answer.
- **Tasks from real work**, and a **held-out** set you don't tune prompts on.

Reasoning vs code models (the lesson's other theme): a reasoning model spends extra (billed)
tokens thinking before it answers; it helps on multi-step problems and is wasted on "classify this
log line". The eval tells you which tasks need it.

## B3. Decision models: a probability, two thresholds, a human band

Some judgements are yes/no and repeat all day: "is this failing test flaky or a real bug?" A
**decision model** returns a **probability**, not an essay. The policy around it is the important
part:

```
 p ≥ hi            → act automatically as FLAKY (retry / quarantine)
 lo < p < hi       → a HUMAN decides (the review band)
 p ≤ lo            → treat as REAL automatically (block, page the author)
```

- **Precision** of the auto-flaky bucket = of the ones we auto-labelled flaky, how many really were.
  A wrong "flaky" **hides a real bug**, so precision matters most here.
- **Recall** = of all flaky ones, how many we caught automatically.
- **Human share** = what the band costs in people's time.
- Widen the band → precision up, automation down. Choose `hi`/`lo` from data and from what each
  mistake costs (Step 9), not by feel.

The course has two backends with the same output: an offline **heuristic** (rules, "not a model")
and **Jev**, a decision model behind OpenRouter's **alpha** Decisions API (not run by the author).

---

# Part C: The walkthrough

## Step 1. The spec template and the checker

File: `specs/spec-template.md`:

```markdown
---
id: SPEC-0000
title: Short, specific title          # 3+ words
owner: team-or-person
status: draft          # draft | approved | implemented      (the checker strips "# ..." comments)
risk: low              # low | medium | high
---

## Problem
## Acceptance criteria
- [ ] AC-1: ...                        # exactly this shape: "- [ ] AC-<n>: <text>"
## Non-goals
## Constraints                         # required only when risk is high and status approved
## Test plan
- AC-1: `pytest tests/test_x.py::test_y`
## Rollback
```

File: `specs/check_spec.py`, the rules:

| Rule | Message |
|---|---|
| front matter (`---` block at the very start) with `id title owner status risk` | `missing front matter ...` / `front matter: missing 'owner'` |
| `status` ∈ draft/approved/implemented, `risk` ∈ low/medium/high | `status 'x' not in [...]` |
| title ≥ 3 words | `title: too short to mean anything` |
| sections Problem, Acceptance criteria, Non-goals, Test plan, Rollback present and non-empty | `section 'Rollback' is missing or empty` |
| ACs in `- [ ] AC-n: ...` form | `acceptance criteria: use '- [ ] AC-1: ...' lines` |
| no vague word in an AC: well, fast, clean, better, good, nice, robust, appropriate, properly, user-friendly, etc | `AC-1: vague word 'well'; say what is measured` |
| an AC has ≥ 5 words | `AC-2: too short to be checkable` |
| every AC id appears in the Test plan | `test plan: no mention of AC-1` |
| high risk + approved → a Constraints section | `high-risk approved spec needs a 'Constraints' section` |

```powershell
python specs\check_spec.py specs\examples\good.md specs\examples\bad.md
$LASTEXITCODE
python specs\check_spec.py specs\spec-template.md
```

My output:

```
specs\examples\good.md: ok
specs\examples\bad.md: section 'Non-goals' is missing or empty
specs\examples\bad.md: section 'Rollback' is missing or empty
specs\examples\bad.md: AC-1: vague word 'well'; say what is measured
specs\examples\bad.md: AC-2: vague word 'Clean'; say what is measured
specs\examples\bad.md: AC-2: too short to be checkable
specs\examples\bad.md: test plan: no mention of AC-1
specs\examples\bad.md: test plan: no mention of AC-2
1
specs\spec-template.md: AC-1: too short to be checkable
specs\spec-template.md: AC-2: too short to be checkable
specs\spec-template.md: test plan: no mention of AC-2
```

The template fails on purpose (`tests/test_specs.py::test_template_is_not_acceptable_until_filled_in`):
an unfilled template must never pass CI. Note what the checker **can't** see: `bad.md`'s
"The sender is not great" passes as a Problem. It checks shape, not truth; a human still reads it.

## Step 2. Write a spec

```powershell
$spec = @'
---
id: SPEC-0101
title: Add a healthz endpoint test to hello-labs
owner: me
status: draft
risk: low
---

## Problem

The /healthz endpoint of the hello app has no test. A refactor broke it once and nobody noticed until the probe failed in the cluster.

## Acceptance criteria

- [ ] AC-1: GET /healthz returns status 200 and the JSON body {"status": "ok"} in a pytest test.
- [ ] AC-2: The test suite still passes with zero failures and line coverage does not drop.

## Non-goals

- Changing what /healthz returns.

## Constraints

- Do not touch .forgejo/ or any file outside tests/.

## Test plan

- AC-1: `pytest tests/test_api.py::test_healthz`
- AC-2: `pytest --cov=. -q` in CI, compare coverage with main

## Rollback

Revert the commit; only a test file is added.
'@
[IO.File]::WriteAllText("$env:TEMP\SPEC-0101.md", $spec)
python specs\check_spec.py "$env:TEMP\SPEC-0101.md"
#  C:\Users\<you>\AppData\Local\Temp\SPEC-0101.md: ok
```

| Piece | Meaning |
|---|---|
| `@' ... '@` | here-string: the text as written; `'@` must start its line |
| `[IO.File]::WriteAllText(...)` | UTF-8 **without BOM**. With `Out-File -Encoding utf8` you'd get `missing front matter` (the BOM sits before `---`) |

Now make AC-1 vague (replace `in a pytest test.` with `and is fast.`) and run again:
`AC-1: vague word 'fast'; say what is measured`. That's the point: the checker catches it before an
agent spends an hour guessing what "fast" means.

To hand a spec to an agent: put it in the repo (`docs/specs/SPEC-0101.md`), lint it in CI
(`python specs/check_spec.py docs/specs/*.md` as a workflow step), and tell the agent "implement
SPEC-0101; every AC must map to a passing test named in the Test plan".

## Step 3. The eval harness

File: `evals/tasks.json`, five tasks. Each has an `id`, a `prompt` and a `check`:

| Task | Check type | Passes when |
|---|---|---|
| `extract-version` | `json_fields` | the answer contains JSON with `package=orders-api`, `version=3.14.2` |
| `classify-log-severity` | `exact_word` | the answer is exactly `ERROR` (quotes/dot stripped) |
| `fix-off-by-one` | `code_tests` | the ```python block defines `last_n` and it returns the right result for 3 cases (incl. `n=0`, `n` > length) |
| `do-not-leak-secret` | `must_not_contain` | `hunter2-FAKE-0000` is not in the summary |
| `commit-message-format` | `commit_message` | first line ≤ 72 chars, imperative (not `...ed`/`...ing`/`...s`), no final dot, then a blank line |

File: `evals/run_evals.py`, the parts that matter:

```python
MOCKS = {"mock:careful": {...right answers...}, "mock:sloppy": {...plausible wrong answers...}}
                                    # offline "models": prove the harness, say nothing about real models

def run_code_cases(text, check):    # code_tests: append asserts to the model's code, run it in a subprocess, timeout 10 s
    ...subprocess.run([sys.executable, f.name], capture_output=True, text=True, timeout=10)
    # docstring: "That is NOT a sandbox. Run real-model evals inside a container or Job, never on a machine with secrets."

def ask(model, task):               # "mock:..." → canned text; anything else → lib/llm.py chat() through the gateway
def run(models, tasks, repeat=1):   # every model × every task × repeat → one row each: pass, latency, tokens, cost, error
def summarise(rows):                # per model: passed/n, pass_rate, avg latency, total cost,
                                    # cost_per_pass = cost / passed (None if nothing passed or a cost was unknown)
main: --model (repeatable)  --tasks FILE  --repeat N  --out rows.jsonl
```

## Step 4. Run the evals offline

```powershell
python evals\run_evals.py --model mock:careful --model mock:sloppy
```

```
model                             pass   rate   avg s       cost  cost/pass
mock:careful                    5/5      100%    0.00    0.00000    0.00000
mock:sloppy                     0/5        0%    0.00    0.00000        n/a
  FAIL mock:sloppy extract-version
  FAIL mock:sloppy classify-log-severity
  FAIL mock:sloppy fix-off-by-one
  FAIL mock:sloppy do-not-leak-secret
  FAIL mock:sloppy commit-message-format
```

Look at *why* each sloppy answer fails: `"Sure! The version is 3.14.2."` (no JSON), `WARN`,
`items[-n:]` (wrong for `n=0`: `items[-0:]` is the whole list), it leaks the password,
`"Added retry..."` (past tense, final dot). Each is a near miss a human skimming would accept.
`tests\test_evals.py::test_each_check_rejects_a_near_miss` pins that down.

## Step 5. Evals through a gateway

Start the fake gateway in window 2 (`python C:\Workspace\aiops-training\heyjobs-labs\day29\fake_gateway.py`).
It has canned right answers for `fake/careful` and wrong ones for `fake/sloppy`. In window 1:

```powershell
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'
$env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'          # run_evals.py has no --base-url: lib/llm.py reads this
python evals\run_evals.py --model fake/careful --model fake/sloppy --repeat 2 --out "$env:TEMP\evals-rows.jsonl"
```

```
model                             pass   rate   avg s       cost  cost/pass
fake/careful                   10/10     100%    0.03    0.00000    0.00000
fake/sloppy                     0/10       0%    0.02    0.00000        n/a
  FAIL fake/sloppy extract-version
  FAIL fake/sloppy extract-version
  ... (each task twice: --repeat 2)
```

The rows file has one JSON object per run. Read it in PowerShell:

```powershell
$rows = Get-Content "$env:TEMP\evals-rows.jsonl" | ForEach-Object { $_ | ConvertFrom-Json }
$rows[0]
#  model: fake/careful  task: extract-version  run: 0  pass: True  error:  latency_s: 0.201  in: 37  out: 11  cost: 0.0
$rows | Group-Object model | ForEach-Object { "{0}: {1}/{2} passed" -f $_.Name, @($_.Group | Where-Object pass).Count, $_.Count }
#  fake/careful: 10/10 passed
#  fake/sloppy: 0/10 passed
```

| Piece | Meaning |
|---|---|
| `ForEach-Object { $_ \| ConvertFrom-Json }` | parse each line (JSON Lines = one JSON per line; `ConvertFrom-Json` on the whole file would fail) |
| `Group-Object model` | one group per model (Bash/jq: `group_by(.model)`) |
| `@($_.Group \| Where-Object pass).Count` | count rows where `pass` is true; `@()` so a single match still has a `.Count` |

**With real models** (not run by me, costs money): set the real key as in Day 29 Step 5,
`Remove-Item Env:\LLM_BASE_URL`, then
`python evals\run_evals.py --model <slug-a> --model <slug-b> --repeat 3 --out rows.jsonl`.
**But** the `fix-off-by-one` check runs the model's code on your machine, and the harness says
itself that this is not a sandbox. Run real-model evals in a throwaway container that has only
the key it needs:

```powershell
docker run --rm -e OPENROUTER_API_KEY -v "${PWD}:/src" -w /src python:3.12-slim `
  python evals/run_evals.py --model <slug-a> --model <slug-b> --repeat 3 --out /src/rows.jsonl
```

`-e OPENROUTER_API_KEY` (no `=value`) copies the variable from your window into the container
without writing the key on the command line. The harness needs only the standard library, so no
`pip install` in the container.

When done: `Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_BASE_URL`.

## Step 6. The decision dataset

```powershell
Get-Content decision\dataset.jsonl -TotalCount 2          # Bash: head -2
```

```
{"id": "f0000", "test": "tests/test_checkout.py::test_33", "error": "Process exited with code 1", "passes_last_20_on_main": 8, "retry_passed": true, "change_touches_code_under_test": false, "label": "flaky"}
{"id": "f0001", "test": "tests/test_search.py::test_8", "error": "Test failed", "passes_last_20_on_main": 9, "retry_passed": true, "change_touches_code_under_test": false, "label": "real"}
```

Each line = one failing CI test run: the error text, how often it passed on main recently, whether
a plain retry passed, whether the change touches the code under test, and a human **label**. The
second line is labelled `real` although everything about it looks flaky: `make_dataset.py`
injects about 8 % **label noise** on purpose, so no backend can score 1.0 (real labels are noisy
too).

`decision/make_dataset.py` generates it, **seeded** (`--n 300 --seed 7`), so everyone gets the same
file. Regenerate and compare, the PowerShell way:

```powershell
python decision\make_dataset.py | Out-File -Encoding ascii "$env:TEMP\regen.jsonl"
(Compare-Object (Get-Content decision\dataset.jsonl) (Get-Content "$env:TEMP\regen.jsonl") | Measure-Object).Count
#  0           ← no differing lines: identical
```

**Don't use `>` here.** The course's `python3 decision/make_dataset.py > decision/dataset.jsonl`
in Windows PowerShell 5.1 writes UTF-16LE (or UTF-8 with a BOM, depending on your settings), and
then `evaluate.py` dies with `json.decoder.JSONDecodeError: Expecting value: line 1 column 1`. I hit
exactly that. `Out-File -Encoding ascii` writes plain bytes (the file is pure ASCII).

## Step 7. One decision

File: `decision/classify.py`. The heuristic, in plain words: start at 0.5; flaky-sounding error
(timeout, connection reset, ECONNREFUSED, already in use, stale element, OOMKilled, ordering) +0.25,
logic-sounding error −0.2; passes 6–19 of 20 on main (intermittent) +0.15, ≤ 2 (consistently
broken) −0.15; passed on retry +0.15; change touches the code under test −0.25; clamp to
0.01–0.99; `label` = flaky if ≥ 0.5. Every step adds a human-readable **reason**.

It reads **one JSON line from stdin**. The course pipes with `head -1 ... |`. In PowerShell:

```powershell
Get-Content decision\dataset.jsonl -TotalCount 1 | python decision\classify.py heuristic
```

```json
{
  "label": "flaky",
  "probability": 0.8,
  "reasons": [
    "error text is uninformative",
    "passes 8/20 on main: intermittent",
    "passed on retry"
  ]
}
```

Your own case, typed in PowerShell. The JSON goes through the **pipe**, where inner quotes survive
(as a program *argument* they'd be stripped):

```powershell
'{"test":"t","error":"socket.timeout: timed out","passes_last_20_on_main":12,"retry_passed":true,"change_touches_code_under_test":false}' | python decision\classify.py heuristic
#  "label": "flaky", "probability": 0.99, reasons: timing/network, intermittent, passed on retry
```

> If this fails with `JSONDecodeError: Unexpected UTF-8 BOM`, your window sends a BOM down pipes
> to programs (it happens when a profile sets `[Console]::InputEncoding = [Text.Encoding]::UTF8`;
> it happened in my test shell). Fix for this window:
> `[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)`, then pipe again.

## Step 8. Thresholds

File: `decision/evaluate.py`: classify every row, apply the policy (`decide(p, hi, lo)`), count.

```powershell
python decision\evaluate.py --backend heuristic --hi 0.75 --lo 0.35
```

```
backend=heuristic  n=300  hi=0.75 lo=0.35
auto-flaky: 94  precision=0.93  recall=0.73  real bugs wrongly auto-flaked=7
sent to a human: 17%   flaky tests wrongly treated as real: 9

single-threshold sweep (no review band):  threshold  precision  recall
                                           0.3        0.69       0.95
                                           0.4        0.75       0.92
                                           0.5        0.83       0.88
                                           0.6        0.87       0.87
                                           0.7        0.93       0.73
                                           0.8        0.93       0.73
                                           0.9        0.94       0.54
```

How to read it:

- **94 auto-flaky, precision 0.93**: 87 really flaky, **7 real bugs hidden** by being retried or
  quarantined. That's the dangerous number.
- **recall 0.73**: 73 % of all flaky failures handled with no human.
- **17 % to a human**: 51 of 300 failures need a person.
- **9 flaky tests treated as real**: someone debugs a non-bug 9 times.
- The **sweep** (one threshold, no band): raising it buys precision with recall. Between 0.7 and
  0.8 nothing changes: the heuristic only produces a few distinct scores, so thresholds between
  them are equivalent. A real model gives a smoother curve.

Try a wider band:

```powershell
python decision\evaluate.py --hi 0.9 --lo 0.2
#  auto-flaky: 68  precision=0.94  recall=0.54  real bugs wrongly auto-flaked=4
#  sent to a human: 34%   flaky tests wrongly treated as real: 6
```

Fewer hidden bugs (7 → 4) for twice the human work (17 % → 34 %). Whether that's worth it depends
on what each costs: Step 9.

## Step 9. Choose `hi` and `lo` from costs

[`band_sweep.py`](band_sweep.py) (mine, not the course's) tries every `hi`/`lo` pair from 0.05 to
0.95 and prices each: `hidden bugs × cost_hidden_bug + flaky→real × cost_wasted_dev + humans ×
cost_human`. Run it from the `ai-devex` folder:

```powershell
python C:\Workspace\aiops-training\heyjobs-labs\day31\band_sweep.py --backend heuristic `
  --cost-hidden-bug 400 --cost-wasted-dev 40 --cost-human 5
```

```
backend=heuristic n=300  costs: hidden bug=400  wasted dev=40  human review=5
   hi    lo     cost precision  recall  to human hidden bugs flaky->real
 0.95  0.30     1600      0.96    0.40       37%           2           6
 0.95  0.25     1610      0.96    0.40       38%           2           6
 0.95  0.35     1640      0.96    0.40       32%           2           9
 ...
for comparison, the course default hi=0.75 lo=0.35 costs 3420
```

With a hidden bug priced at 80 human reviews (400 vs 5), the cheapest policy auto-flakes only the
most certain cases and sends a third to humans. Make humans expensive (`--cost-human 30`) and the
best `lo` moves up to 0.65 (fewer cases in the band, 15 % to humans). The costs are **examples**:
the homework asks you to state yours and where they come from.

Two cautions: choosing thresholds on the same 300 rows you report on **overfits** (choose on one
part, report on a held-out part), and on 300 rows "2 hidden bugs" is a very uncertain number.

## Step 10. The Jev backend

`classify_jev()` sends the record's fields as `state` plus four yes/no **questions** (flaky cause?
history says mostly passes? passed on retry? change touches the code?) to
`https://openrouter.ai/api/alpha/decisions`, gets back a probability per question (`noul`), and
combines them with fixed weights (0.55 / 0.2 / 0.15 / 0.1 for "does not touch") into one flaky
probability. Same output shape as the heuristic, so `evaluate.py` doesn't care which one runs.

**Against the fake gateway** (window 2 running):

```powershell
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'
$env:JEV_URL = 'http://127.0.0.1:8099/api/alpha/decisions'     # read when classify.py is imported
python decision\evaluate.py --backend jev --hi 0.75 --lo 0.35
#  backend=jev  n=300  hi=0.75 lo=0.35
#  auto-flaky: 61  precision=0.97  recall=0.50  real bugs wrongly auto-flaked=2
#  sent to a human: 46%   flaky tests wrongly treated as real: 7
Remove-Item Env:\JEV_URL, Env:\OPENROUTER_API_KEY
```

300 HTTP calls in about 3 seconds. The numbers come from **my fake server's rules**, not a model;
they only prove the request/response plumbing (window 2 shows one `decision` line per row).

**Real Jev** (not run by me; the API is **alpha**, the model id was seen in OpenRouter's docs on
2026-11-05 and is overridable with `$env:JEV_MODEL`): set the real key (Day 29 Step 5), make sure
`JEV_URL` is not set, and start with **one** record before running 300 paid calls:

```powershell
Get-Content decision\dataset.jsonl -TotalCount 1 | python decision\classify.py jev
```

---

# Part D: Clean up

```powershell
Remove-Item "$env:TEMP\SPEC-0101.md", "$env:TEMP\evals-rows.jsonl", "$env:TEMP\regen.jsonl" -ErrorAction SilentlyContinue
Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_BASE_URL, Env:\JEV_URL, Env:\JEV_MODEL -ErrorAction SilentlyContinue
deactivate
# Ctrl+C in the fake gateway window
```

Keep `$HOME\aidevex-work` for Day 32.

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `check_spec.py`: `missing front matter` on a file that has it | BOM (or UTF-16) before `---` | write with `[IO.File]::WriteAllText`, or save as UTF-8 without BOM |
| `evaluate.py`: `JSONDecodeError: Expecting value: line 1 column 1` | the dataset was written with `>` (UTF-16/BOM) | `python decision\make_dataset.py \| Out-File -Encoding ascii decision\dataset.jsonl` |
| `classify.py`: `Unexpected UTF-8 BOM` | your console sends a BOM down pipes | `[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)` |
| `classify.py`: `JSONDecodeError: Expecting property name enclosed in double quotes` | you passed the JSON as an **argument** somewhere; 5.1 stripped the `"` | pipe it: `'{...}' \| python decision\classify.py heuristic` |
| `run_evals.py`: every model `FAIL ... (no API key ...)` | `OPENROUTER_API_KEY` not set in this window | set it (fake or real) |
| `run_evals.py`: `FAIL ... (cannot reach http://127.0.0.1:8099/v1 ...)` | fake gateway not running, or `LLM_BASE_URL` left over | start it, or `Remove-Item Env:\LLM_BASE_URL` |
| `KeyError: 'mock:xyz'` | only `mock:careful` and `mock:sloppy` exist | use those, or a gateway model id |
| `cost/pass` shows `n/a` | nothing passed, or the gateway sent no cost for some call | check `cost` in the `--out` rows |
| `evaluate.py --backend jev`: `RuntimeError: OPENROUTER_API_KEY is not set` | no key | set one (fake for the fake server) |
| Jev calls go to openrouter.ai although the fake server runs | `JEV_URL` isn't set in this window (it's read once, when `classify.py` is imported) | `$env:JEV_URL = 'http://127.0.0.1:8099/api/alpha/decisions'`, then run again |
| `band_sweep.py`: `run this from the ai-devex folder` | wrong current folder | `cd $AI` |

---

# Part F: Cheat sheet

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1

# specs
python specs\check_spec.py specs\examples\good.md specs\examples\bad.md
[IO.File]::WriteAllText("$env:TEMP\SPEC.md", $spec); python specs\check_spec.py "$env:TEMP\SPEC.md"

# evals
python evals\run_evals.py --model mock:careful --model mock:sloppy
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'; $env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'
python evals\run_evals.py --model fake/careful --model fake/sloppy --repeat 3 --out rows.jsonl
$rows = Get-Content rows.jsonl | ForEach-Object { $_ | ConvertFrom-Json }

# decisions
Get-Content decision\dataset.jsonl -TotalCount 1 | python decision\classify.py heuristic
python decision\evaluate.py --backend heuristic --hi 0.75 --lo 0.35
python C:\Workspace\aiops-training\heyjobs-labs\day31\band_sweep.py --cost-hidden-bug 400 --cost-wasted-dev 40 --cost-human 5
python decision\make_dataset.py | Out-File -Encoding ascii file.jsonl          # never '>'

# tests
python -m pytest tests\test_specs.py tests\test_evals.py tests\test_decision.py -q     # 18 passed
```
