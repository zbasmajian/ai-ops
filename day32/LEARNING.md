# LEARNING — From incident to reviewed PR (Day 32)

A reference for Day 32: **alert → context → triage → fix in a copy → allow-list → measure → PR →
other-vendor reviewer → human gate**, with a budget and a run record. Code:
`incident-to-pr\pipeline.py` in the Day 29 working copy. Written for future me.

---

## 0. Mental model

Each stage = (stand-in today, real system tomorrow) + a guard rail + a row in `run.jsonl`.
The pipeline may *prepare* a PR; only a human merges.

| Stage | Stand-in | Real | Guard rail |
|---|---|---|---|
| alert | `fixtures/alert.json` | Keep webhook | — |
| context | `fixtures/context.json` | read-only ClickHouse | read-only |
| triage | rules → 0.95 | decision model (Day 31) | p < 0.5 → stop |
| fix | `MOCK_FIX` / `FIX_MODEL` | agent in sandbox Job | allow-list `{pricing.py}`, budget |
| measure | `capstone\measure\measure.py` | CI on the branch | before/after numbers |
| PR | `out\pr.json` | Forgejo API | branch protection |
| review | rule-based / `REVIEW_MODEL` | other-vendor model | same vendor → ValueError |
| human | `--approve-as` | PR review/merge | the actual gate |

---

## 1. Commands

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI\incident-to-pr; ..\.venv\Scripts\Activate.ps1
python pipeline.py --approve-as dana                   # ~17 s (31 s with Trivy on PATH)
Get-Content out\run.jsonl | ForEach-Object { $_ | ConvertFrom-Json } | Format-Table t, stage
# fake real-model path
$env:OPENROUTER_API_KEY='fake-not-a-real-key'; $env:LLM_BASE_URL='http://127.0.0.1:8099/v1'
$env:FIX_MODEL='fake/careful'; $env:REVIEW_MODEL='other/reviewer'; python pipeline.py --real-models --out "$env:TEMP\run-real"
# Forgejo
kubectl -n platform port-forward svc/forgejo 3000:3000         # Python can't resolve forgejo.localhost
$env:FORGEJO_URL='http://127.0.0.1:3000'; $env:FORGEJO_REPO='labadmin/pricing-demo'; $env:FORGEJO_TOKEN=<Read-Host ...>
```

---

## 2. What I learned by running it (2026-12-11)

- Sample app: `1 failed, 2 passed` (`/` vs `//`). Pipeline: baseline 1 failed / 93.33 % → after 0
  failed / 100 %, `first_pass_ci=1`, reviewer approve.
- **Needs `diff.exe`** on PATH (`subprocess.run(["diff", "-u", ...])`); Git's is in
  `C:\Program Files\Git\usr\bin`. Mine came from RubyDevKit by luck.
- **Needs `capstone\measure`** next to `ai-devex` (relative path).
- Diff shows all 7 lines changed on Windows: fixed file written with CRLF, original LF.
- **Sloppy fix still gets a PR** (`first_pass_ci=0`) and a yes-man reviewer approves it: no gate on
  test results between measure and PR. Only the human catches it.
- **Same-vendor check runs after the PR stage**: with Forgejo set, the PR is open before the crash.
- `--max-usd 0` doesn't stop anything when costs are 0 (`usd > max_usd`).
- Early stops leave `%TEMP%\i2pr-*` folders behind.
- PR URL comes back with Forgejo's inside name (ROOT_URL); swap to `forgejo.localhost:8080`.
- The pipeline never pushes: the branch must exist before `POST /pulls`.
- Windows test run: 9/10 pipeline tests pass; the guardrail test fails only on `\` vs `/`.

---

## 3. Metrics per run (`metrics.json`)

`time_to_pr_s`, `cost_usd`, `calls`, `first_pass_ci`, `reviewer_decision`, `human_decision`,
`reviewer_human_agree`. Over many runs: agreement rate tells whether the reviewer is worth
anything for this incident class; feed into `ai.changes` / `ai.incidents` (Day 29).

---

## 4. Day 32 results

| What | Result |
|---|---|
| offline run | `time_to_pr_s=16.597`, `calls=1`, agree=True (2026-12-11) |
| fake real-model run | `calls=2`, approve; sloppy fix → `first_pass_ci=0` but approved |
| real PR in my Forgejo | ... PR URL, did I merge it? |
| real models (two vendors) | ... ids, cost_usd, did the fix pass? |
| homework incident class | ... stand-ins replaced, run.jsonl/metrics.json location |
