# LEARNING — Specs, evals and decision models (Day 31)

A reference for Day 31: **spec (checkable intent) → eval (measured behaviour per model) →
decision model (probability + thresholds + human band)**. Code in the Day 29 working copy.
Written for future me.

---

## 0. Mental model

```
 SPEC ── what "done" means, linted in CI ──▶ agent ──▶ PR
 EVAL ── which model/tier passes which tasks, at what cost per pass (repeat! deterministic checks!)
 DECISION ── p ≥ hi auto-act │ lo < p < hi human │ p ≤ lo auto-other ── priced by the cost of each mistake
```

---

## 1. Specs (`specs/check_spec.py`)

- Front matter `id title owner status risk` (status draft/approved/implemented, risk low/medium/high,
  title ≥ 3 words).
- Sections: Problem, Acceptance criteria, Non-goals, Test plan, Rollback (+ Constraints if high risk
  & approved).
- ACs exactly `- [ ] AC-n: ...`, ≥ 5 words, no vague words (well, fast, clean, better, good, nice,
  robust, appropriate, properly, user-friendly, etc), each named in the Test plan.
- The template fails on purpose. The checker checks shape, not truth.
- **Write spec files without BOM** (`[IO.File]::WriteAllText`), else `missing front matter`.

---

## 2. Evals (`evals/run_evals.py`)

```powershell
python evals\run_evals.py --model mock:careful --model mock:sloppy                     # offline: 5/5 vs 0/5
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'; $env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'
python evals\run_evals.py --model fake/careful --model fake/sloppy --repeat 2 --out rows.jsonl   # 10/10 vs 0/10
$rows = Get-Content rows.jsonl | ForEach-Object { $_ | ConvertFrom-Json }
```

- Checks: `json_fields`, `exact_word`, `code_tests` (runs model code!), `must_not_contain`,
  `commit_message`. No LLM judge.
- No `--base-url` flag: use `$env:LLM_BASE_URL`.
- `code_tests` runs generated code in a subprocess = **not a sandbox**. Real-model evals in a
  container: `docker run --rm -e OPENROUTER_API_KEY -v "${PWD}:/src" -w /src python:3.12-slim python evals/run_evals.py ...`
  (`-e NAME` without a value copies it from my window).
- Report pass rate **and** cost per pass, repeats, model id + date; tune on one set, report on a
  held-out set.

---

## 3. Decisions (`decision/`)

```powershell
Get-Content decision\dataset.jsonl -TotalCount 1 | python decision\classify.py heuristic   # JSON via the PIPE
python decision\evaluate.py --backend heuristic --hi 0.75 --lo 0.35
python C:\Workspace\aiops-training\heyjobs-labs\day31\band_sweep.py --cost-hidden-bug 400 --cost-wasted-dev 40 --cost-human 5
$env:JEV_URL = 'http://127.0.0.1:8099/api/alpha/decisions'; python decision\evaluate.py --backend jev   # fake Jev
```

- Precision of auto-flaky matters most: a false "flaky" **hides a real bug**.
- Default 0.75/0.35 on the heuristic: 94 auto-flaky, precision 0.93, recall 0.73, 7 hidden bugs,
  17 % to humans. 0.9/0.2: 4 hidden bugs, 34 % to humans.
- With my example costs (400 / 40 / 5) the cheapest pair was hi 0.95, lo 0.30 (2 hidden bugs, 37 %
  human) vs 3420 for the default. Costs drive the band, not taste.
- Dataset is synthetic, seeded, ~8 % label noise on purpose.
- Jev = OpenRouter **alpha** Decisions API; four yes/no questions, weights 0.55/0.2/0.15/0.1 are
  the course's guess, to be tuned on labelled data.

---

## 4. Gotchas

- `make_dataset.py > file` in PS 5.1 → UTF-16/BOM → `evaluate.py` `JSONDecodeError`. Use
  `| Out-File -Encoding ascii`. (Hit it 2026-12-11.)
- Piping into Python can carry a BOM if the console input encoding is UTF-8-with-BOM →
  `Unexpected UTF-8 BOM`. Fix: `[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)`.
- JSON as a **program argument** loses its quotes in PS 5.1; through the pipe it's fine.
- `JEV_URL` / `JEV_MODEL` are read at import: set them before running.

---

## 5. Day 31 results

| What | Result |
|---|---|
| tests specs+evals+decision | 18 passed (Windows, 2026-12-11) |
| my spec `SPEC-0101` | ok; with "fast" → vague word |
| evals mock / fake gateway | 5/5 vs 0/5; 10/10 vs 0/10 with `--repeat 2` |
| evals, two real models × 3 | ... model ids, date, pass rate, cost/pass |
| decision on my own 100 labelled cases | ... judgement, hi/lo, precision, recall, human share |
| homework spec: corrections needed, criteria missed | ... |
