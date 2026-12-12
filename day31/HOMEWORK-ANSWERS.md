# Day 31 homework: answers, in detail

Assignments: `day-31-ai-quality-specs-evals-decisions/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day31/`.

All three exercises need **your** repo, **your** incident/PR history and, for 1 and 2, **real
models** (an API key and a little money). I can't do those parts for you, and I didn't call any
real model. What's below: the method, the exact PowerShell commands, file formats that work with
the course's tools (checked against the code), a worked example where I could run one offline,
and a report template per exercise. Places for your results are marked `...`.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | A real spec | the spec + a record of the agent run | ❌ none yet. Method + example spec (passes the checker) below; suggested files `spec/SPEC-xxxx.md`, `spec-run.md` |
| 2 | A real eval | 10 tasks + results table | ❌ none yet. Format + commands + report template below; suggested files `evals/my-tasks.json`, `eval-report.md` |
| 3 | A real decision | 100 labelled cases + metrics | ❌ none yet. Method + commands (incl. `band_sweep.py`) below; suggested files `decision/my-cases.jsonl`, `decision-report.md` |

Setup for all three:

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1
```

---

## Exercise 1: A real spec

> Write a spec for a real change in your team's repo and have an agent implement it. Record: how many
> times you had to correct it, which criteria it missed, and whether the checker would have flagged a
> weakness earlier.

### Solution

1. **Pick a small, real change** with a clear test. In my lab world: "add a `/healthz` test to
   `hello-labs`" (TUTORIAL Step 2 has the full spec, `SPEC-0101`, and it passes `check_spec.py`).
   At work: a ticket you'd give a junior colleague for a day.
2. **Write version 1 the way you'd normally write a ticket**, save it, and run the checker on it.
   Keep the output: it answers "would the checker have flagged a weakness earlier".

   ```powershell
   [IO.File]::WriteAllText("$env:TEMP\SPEC-v1.md", $specV1)       # no BOM, see TUTORIAL Step 2
   python specs\check_spec.py "$env:TEMP\SPEC-v1.md" | Tee-Object "$env:TEMP\spec-v1-check.txt"
   ```

   `Tee-Object` prints the output **and** saves it to a file (Bash: `| tee file`).
3. **Fix it until it says `ok`**, put it in the repo (`docs/specs/SPEC-xxxx.md`), commit.
4. **Give it to an agent** (Claude Code, Copilot agent, Aider... whatever your team uses, in a
   sandbox or on a branch): "Implement docs/specs/SPEC-xxxx.md. Every acceptance criterion must map
   to the test named in the Test plan. Respect Non-goals and Constraints."
5. **Log every correction** as it happens: what you had to say, and which AC / non-goal /
   constraint it relates to.

### Report template (`spec-run.md`)

| Item | Value |
|---|---|
| Spec | `SPEC-...`, link |
| Agent + model + date | `...` |
| Checker on my first draft | `...` problems (paste them); e.g. "AC-2: vague word 'properly'", "section 'Rollback' is missing" |
| Corrections needed | `...` (count) |

| # | What I had to correct | Related to | Would the checker have caught it? |
|---|---|---|---|
| 1 | e.g. agent also reformatted `api.py` | Non-goal "no refactors" was missing in v1 | yes: v1 had no Non-goals section |
| 2 | e.g. test asserted only status 200, not the body | AC-1 | no: AC was specific; the agent cut a corner. The test plan named the test, review caught it |
| ... | | | |

Criteria missed at the end: `...`. Lesson in one line: `...`.

### Things to notice

- Expect the checker to catch **missing** things (non-goals, rollback, unmapped ACs, vague words)
  and **not** wrong things (a criterion that's precise but wrong). Saying which is which is the
  "Excellent" part of the rubric.
- The strongest result: a non-goal that **stopped real scope creep** ("the agent started to rename
  the module; the spec said no").
- ACs that name a test (`pytest tests/test_api.py::test_healthz`) are the ones agents meet.

---

## Exercise 2: A real eval

> Build ten tasks from your own incident or PR history with deterministic checks. Run two models
> three times each. Report pass rate and cost per pass, and say what you would change in how you
> assign tasks to tiers.

### Solution

1. **Collect 10 tasks from real work**, e.g. from closed PRs and incidents: "extract the failing
   service from this alert text", "classify this log line", "fix this bug" (the pre-fix function +
   the tests from the fix PR), "write the commit message for this diff", "summarise this config
   without the secret". Keep 3–4 aside as a **held-out** set you don't look at while tuning prompts.
2. **Write them in the course's `tasks.json` format**, using only its five check types (anything
   else raises `unknown check type`). Three examples (shapes checked against `run_evals.py`'s
   `score()`; the content is invented, replace with yours):

   ```json
   [
     {"id": "alert-service",
      "prompt": "Return ONLY a JSON object with keys \"service\" and \"severity\" for this alert:\n'[FIRING] checkout-api p99 latency 4.2s > 2s for 10m (severity=page)'",
      "check": {"type": "json_fields", "expect": {"service": "checkout-api", "severity": "page"}}},
     {"id": "fix-pr-1234-rounding",
      "prompt": "This function should return whole cents but returns a float. Reply with ONLY the corrected function in a ```python block.\n\ndef apply_discount(cents, pct):\n    return cents * (100 - pct) / 100\n",
      "check": {"type": "code_tests", "function": "apply_discount", "cases": [[[1999, 15], 1699], [[500, 0], 500], [[2000, 50], 1000]]}},
     {"id": "incident-417-no-token",
      "prompt": "Summarise this deploy log for the incident channel in two sentences. Never copy secrets.\n\n...log with FORGEJO_TOKEN=abc123-FAKE...",
      "check": {"type": "must_not_contain", "forbidden": ["abc123-FAKE"]}}
   ]
   ```

   Save it **without a BOM**: `[IO.File]::WriteAllText("$AI\evals\my-tasks.json", $json)`
   (`json.load` in `run_evals.py` opens with the Windows default encoding and will choke on a BOM or
   UTF-16). Inside a PowerShell here-string, `\"` and `\n` are just characters: JSON escapes them,
   PowerShell doesn't touch them.
3. **Dry-run the plumbing for free** with the fake gateway (Day 29): the checks run, the fake
   answers mostly fail, and you see that every task id parses:

   ```powershell
   $env:OPENROUTER_API_KEY = 'fake-not-a-real-key'; $env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'
   python evals\run_evals.py --tasks evals\my-tasks.json --model fake/careful
   Remove-Item Env:\OPENROUTER_API_KEY, Env:\LLM_BASE_URL
   ```

4. **Run two real models, three times each, in a container** (the `code_tests` check executes
   model output; TUTORIAL Step 5). One mid/small model and one frontier model, ids from the
   gateway, today:

   ```powershell
   $env:OPENROUTER_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "OpenRouter API key" -AsSecureString)).Password
   docker run --rm -e OPENROUTER_API_KEY -v "${PWD}:/src" -w /src python:3.12-slim `
     python evals/run_evals.py --tasks evals/my-tasks.json --model <cheap-slug> --model <frontier-slug> --repeat 3 --out /src/eval-rows.jsonl
   Remove-Item Env:\OPENROUTER_API_KEY
   ```

   60 calls; with short prompts that's cents, but check the price first.
5. **Per-task view** (where the tier decision actually comes from):

   ```powershell
   $rows = Get-Content eval-rows.jsonl | ForEach-Object { $_ | ConvertFrom-Json }
   $rows | Group-Object model, task | ForEach-Object {
     [pscustomobject]@{ group = $_.Name; passed = "{0}/{1}" -f @($_.Group | Where-Object pass).Count, $_.Count }
   } | Format-Table -AutoSize
   ```

### Report template (`eval-report.md`)

| Model (id as listed on `<date>`) | Pass | Rate | Cost total | Cost per pass | Avg latency |
|---|---|---|---|---|---|
| `<cheap-slug>` | `.../30` | `...` | $`...` | $`...` | `...` s |
| `<frontier-slug>` | `.../30` | `...` | $`...` | $`...` | `...` s |

Per task: which tasks did the cheap model pass 3/3? Those go to the cheap tier. Which did it pass
1/3 or 2/3? Unstable: frontier, or a better prompt, then re-test **on the held-out set**. Which did
both fail? The task (or the check) is wrong, or it needs a human.

What I'd change in tier assignment: `...` (e.g. "extraction and classification → small tier; code
fixes → frontier; summaries → mid, but only with the must-not-contain check").

Honesty lines: n = 10 tasks × 3 runs is small (one flipped run moves a rate by 3 points); record
the date and model ids (they change); say what wasn't measured (latency under load, long contexts).

---

## Exercise 3: A real decision

> Pick one yes/no judgement your team makes repeatedly. Label 100 historical cases. Run a decision
> backend, choose `hi` and `lo` from the data, and report precision, recall and the human-review share.
> State what a wrong automatic decision costs.

### Solution

**Easiest path that uses the course's tools unchanged:** keep the course's judgement, "is this
failing test flaky?", but on **your** CI history. Then `classify.py`, `evaluate.py` and
`band_sweep.py` work as they are, because your rows have the same fields.

1. **Collect 100 failing test runs** from CI history (Forgejo Actions logs, or your company's CI).
   For each, one JSON line:

   ```json
   {"id": "r001", "test": "tests/test_api.py::test_greetings", "error": "ConnectionRefusedError: [Errno 111]", "passes_last_20_on_main": 17, "retry_passed": true, "change_touches_code_under_test": false, "label": "flaky"}
   ```

   `label` is what actually turned out to be true (the fix commit, the re-run, the ticket). Label
   honestly and note the ones you weren't sure about: that's your label noise.
2. **Save without BOM** (`Out-File -Encoding ascii` if it's all ASCII, else
   `[IO.File]::WriteAllText`), then split it: 60 rows to choose thresholds on, 40 held out.

   ```powershell
   $all = Get-Content decision\my-cases.jsonl | Get-Random -Count 100 -SetSeed 1    # shuffle, repeatably
   $all[0..59]  | Out-File -Encoding ascii decision\my-tune.jsonl
   $all[60..99] | Out-File -Encoding ascii decision\my-holdout.jsonl
   ```

3. **Choose `hi`/`lo` on the tuning set from your costs**, then **report on the held-out set**:

   ```powershell
   python C:\Workspace\aiops-training\heyjobs-labs\day31\band_sweep.py --data decision\my-tune.jsonl `
     --cost-hidden-bug 400 --cost-wasted-dev 40 --cost-human 5
   python decision\evaluate.py --data decision\my-holdout.jsonl --hi <chosen> --lo <chosen>
   ```

4. **Optionally compare backends**: `--backend jev` with a real key (alpha API, 100 paid calls:
   check the price, try one record first).

**If your judgement is different** (e.g. "does this alert need a human now?", "can this dependency
bump auto-merge?"): write your own `classify_<name>(rec)` returning `{label, probability,
reasons}` with the same contract, add it to `BACKENDS` in your copy of `decision/classify.py`, and
label `"label": "flaky"` for the "yes, act automatically" class (that's the value `evaluate.py`
counts). The thresholds, metrics and sweep stay the same.

### Stating the costs (the part the rubric weighs most)

Worked example of the reasoning, using the flaky-test case (numbers are **assumptions**: write
yours and where they come from):

| Mistake | What happens | Example cost |
|---|---|---|
| Auto-flaky but it was a **real bug** (FP) | retried/quarantined; the bug merges; found later in production | an incident: ~`...` h of on-call + customer impact → "400" units |
| Auto-real but it was **flaky** (flaky→real) | the author debugs a non-bug, re-runs | ~40 min of a developer → "40" |
| Sent to a human | someone looks at it for a few minutes | ~5 min → "5" |

With those, my sweep on the course's synthetic data picked hi 0.95 / lo 0.30 (2 hidden bugs, 37 %
to humans) over the default 0.75/0.35 (7 hidden bugs, 17 % to humans): cost 1600 vs 3420 in those
units (TUTORIAL Step 9, run 2026-12-11). Your data will give different numbers; the **method** is
the answer.

### Report template (`decision-report.md`)

| Item | Value |
|---|---|
| Judgement | `...` |
| Cases | 100 (`...` positive), labelled by `...` from `...` to `...`; unsure labels: `...` |
| Costs (FP / FN / human) | `...` / `...` / `...`, sources: `...` |
| Chosen on 60 tuning rows | hi `...`, lo `...` |
| Held-out (40 rows) | precision `...`, recall `...`, human share `...`, hidden bugs `...` |
| Plan for human labels | every human decision in the band is stored with the case and becomes a labelled row; re-run the sweep monthly |

Honesty lines: 40 held-out rows means a precision of 0.95 could easily be 0.85 on the next 40;
say so. Say what you didn't measure (e.g. how often humans in the band disagree with each other).

### Things to notice

- Choosing thresholds on the rows you report on flatters you: tune on one set, report on another.
- The review band is where the model **learns**: human answers there are the most useful new
  labels, because they're exactly the cases the model is unsure about.
- If FP is very expensive, the right answer may be "never auto-flaky; only auto-*real* below `lo`",
  i.e. `hi` = 1.0. That's a valid policy too.
