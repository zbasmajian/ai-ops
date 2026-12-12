# LEARNING — AI tools for DevEx, foundations (Day 29)

A reference for Day 29: **filter the tool → measure outcomes → pick a tier → go through a gateway**.
Plus the setup for Days 30–32 (the `ai-devex` folder). Companion to the tutorial in this folder.
Written for future me.

---

## 0. Setup (Windows)

| Thing | How | Gotcha |
|---|---|---|
| Working copy | `heyjobs-labs\day29\new-workcopy.ps1` → `$HOME\aidevex-work` | copies `ai-devex` **and** `capstone\measure` (the Day 32 pipeline needs `..\..\..\capstone\measure\measure.py`) |
| venv | `.\.venv\Scripts\Activate.ps1` | execution policy: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| deps | `pip install pytest pytest-cov pyyaml` | **not** `-r requirements.txt`: `chdb` has no Windows wheel → `ResolutionImpossible` and pip installs *nothing* |
| ClickHouse tests | Linux container `python:3.12-slim` | mount the parent of both folders; give Docker memory (my run got killed) |

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1
python -m pytest tests -q        # Windows: 39 passed, 1 failed, 1 skipped (~5 min)
```

- **1 skipped** = `test_metrics_sql.py` (`importorskip("chdb")`, 6 tests as one skip).
- **1 failed** = `test_guardrail_stops_an_agent_that_edits_tests`: expects `tests/test_pricing.py`,
  Windows says `tests\test_pricing.py`. Test bug, the guardrail works.
- **Slow** because `measure.py` runs `trivy fs` when Trivy is on PATH (mine is, from Day 8).
  Hide it for one window: `$env:PATH = ($env:PATH -split ';' | Where-Object { $_ -notlike '*WinGet\Links*' }) -join ';'`.

---

## 1. The filter (before any trial)

Problem with a number → baseline → outcome metric + target + date → all-in cost (incl. **review
time**) → data leaving → what it can touch → exit → maturity → owner + end date →
**try / park / ignore**. Tag every claim **[vendor] / [measured] / [assumed]**.
No baseline = no trial (park it).

---

## 2. Outcome metrics (`metrics/*.sql`)

- `ai.changes` one row per PR: lead time, review turnaround, `ci_first_pass`, `reworked`,
  `escaped_defect`, `caused_failure`, `cost_usd`, `tokens`, coverage/mutation deltas,
  `author_kind`, `model_tier`. `ai.incidents` (TTR human vs ai-assisted), `ai.test_runs` (flaky %).
- Medians + p90, not averages (long tails).
- **`usd_per_clean_change`** divides by changes with no rework and no escaped defect;
  `nullIf(x,0)` → NULL when a tier never produced a clean change. That one column is the argument.
- `tokens` = cost, never an achievement. `tokens_vs_outcomes` is the Goodhart check.
- Every speed metric needs a quality metric next to it.

---

## 3. Tiers and cost

frontier / mid / small. Route each task to the **cheapest tier that passes the eval**.
Cost = calls × (in_tokens × price_in × cache_factor + out_tokens × price_out). Output is pricier and
never cached; caching only helps the repeated **input prefix** (and the first call pays a write
premium). Context size is the biggest lever. Prices change: **date every number**, list model ids
from the gateway (`GET /models`). The human reading the output usually costs more than the tokens.
Cost function: `HOMEWORK-ANSWERS.md` Exercise 3.

---

## 4. Gateway and the client

```powershell
# fake gateway (window 2): no key, no cost, prints every request
python C:\Workspace\aiops-training\heyjobs-labs\day29\fake_gateway.py          # http://127.0.0.1:8099/v1
$env:OPENROUTER_API_KEY = 'fake-not-a-real-key'
python gateway\ask.py "question" --model fake/careful --model fake/sloppy --base-url http://127.0.0.1:8099/v1
# or for everything at once: $env:LLM_BASE_URL = 'http://127.0.0.1:8099/v1'

# real (costs money): key for this window only
$env:OPENROUTER_API_KEY = [Net.NetworkCredential]::new('', (Read-Host "OpenRouter API key" -AsSecureString)).Password
Remove-Item Env:\LLM_BASE_URL -ErrorAction SilentlyContinue
python gateway\ask.py "question" --model <slug-a> --model <slug-b>
Remove-Item Env:\OPENROUTER_API_KEY
```

- `lib/llm.py`: key only from env (`OPENROUTER_API_KEY` or `LLM_API_KEY`), URL from
  `base_url` → `$env:LLM_BASE_URL` → OpenRouter. No model ids in the library. Errors are clear
  (`no API key`, `HTTP 401 from ...`, `cannot reach ...`).
- A leftover `$env:LLM_BASE_URL` silently sends everything to the fake server. Check it first.
- `$LASTEXITCODE` = exit code of the last program (`$?` is only true/false in PowerShell).

---

## 5. PowerShell gotchas hit today

- `foreach ($x in ...) { ... } | Format-Table` → *"An empty pipe element is not allowed"*.
  Collect first: `$rows = foreach (...) { ... }; $rows | Format-Table`.
- `>` = UTF-16LE (and `Out-File/Set-Content -Encoding utf8` add a BOM). For files Python reads:
  `Out-File -Encoding ascii` or `[IO.File]::WriteAllText(path, text)`.
- Python's `urllib` can't resolve `forgejo.localhost` either (Windows resolver): matters on Day 32.

---

## 6. Day 29 results

| What | Result |
|---|---|
| `pip install -r requirements.txt` on Windows | fails: chdb (seen 2026-12-11) |
| Test suite, Windows | 39 passed, 1 failed (path separator), 1 skipped (chdb) — 2026-12-11 |
| Test suite, Linux container | ... (my run was killed for low memory; README says 46 passed) |
| `show_metrics.py` output | ... (paste yours) |
| Fake gateway + ask.py | works: two answers, `cost=0.0` |
| Real gateway, two models | ... model ids, date, latency, cost per answer |
| Homework: tools filtered / metrics chosen / cost model | ... |
