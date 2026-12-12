# Day 29 homework: answers, in detail

Assignments: `day-29-ai-tools-foundations/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day29/`.

All three exercises are **about your company**, so nobody but you can write the final answer: the
tools your team was actually asked about, the systems you actually have, today's prices. What
follows is a **model answer** with the structure the rubric rewards ("Excellent" column), filled
with a realistic example. Every place where you must put your own facts is marked `...`.

Nothing here was measured by me. The prices in Exercise 3 are **invented round numbers to show the
arithmetic**, not looked up; the cost function itself was run in PowerShell on 2026-12-11 and its
output is real.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Filter three tools | one page, try/park/ignore | ❌ none yet. Model answer below; suggested file `tool-filter.md` |
| 2 | Pick your metrics | five metrics with source + owner | ❌ none yet. Model answer below; suggested file `metrics-plan.md` |
| 3 | Cost a workload | monthly cost per tier, ± caching | ❌ none yet. Model answer + a cost function below; suggested file `cost-model.md` |

---

## Exercise 1: Filter three tools

> Pick three AI tools your team has been asked about. Run each through the filter above on one page.
> Recommend: try, park or ignore, with a metric for each "try".

### How to do it

1. List the tools people actually asked about (Slack, tickets, the last team meeting). Three.
2. For each, fill the nine questions of the filter (TUTORIAL Part B1) in **one** table, so they are
   comparable side by side. Mark every claim with its source: **[vendor]** (their site, a sales
   call), **[measured]** (you ran it, with the date), **[assumed]** (your estimate).
3. Get the baseline numbers **before** recommending a trial. For PR and CI questions your Day 10
   Forgejo already has them (Step 2 of Exercise 2 shows how to pull them).
4. One decision per tool: **try** (metric, target, baseline, owner, end date), **park** (what has to
   change, revisit date) or **ignore** (why, in one line).

### Model answer (example: replace the tools and numbers with yours)

The three tool **kinds** below are what most platform teams get asked about. Put the real product
names in the header.

| Question | A: AI PR-review bot (`...`) | B: AI coding agent in the terminal/IDE (`...`) | C: AI incident summariser in the alerting tool (`...`) |
|---|---|---|---|
| 1. Problem, with a number | PRs wait for a first review: median `...` h **[measured, Forgejo, date]** | small chores (dependency bumps, test gaps) never get done: `...` open tickets labelled "chore" **[measured]** | on-call writes incident summaries by hand, `...` min each **[assumed]** |
| 2. Baseline | `review_turnaround_hours_by_author` for the last 90 days | chore tickets closed per month: `...` | none: we don't record incident timelines yet |
| 3. Outcome metric, target, date | median first-review time −30 %, **and** escaped-defect rate not worse; by `...` (6 weeks) | chore tickets closed ×2 with change-failure rate not worse; by `...` | (can't set one without a baseline) |
| 4. Cost all-in | licence `...` /seat/month **[vendor]** + reading its comments (~2 min per PR **[assumed]**) | tokens via our gateway: ~$`...`/month (Exercise 3 method) + review time | licence add-on `...` **[vendor]** |
| 5. Data leaving | diffs of the repos it's installed on; vendor retention `...` **[vendor]**; no customer data in those repos | whole repo checkout goes to the model vendor through the gateway | **incident data can include customer identifiers** |
| 6. What it can touch | read code + post comments; no merge rights | write access to a branch; runs commands: **needs the Day 30 sandbox** | read alerts, post to chat |
| 7. Exit | uninstall the app; comments stay | model is behind our gateway: swap by model id | proprietary, inside the alerting tool |
| 8. Maturity | GA | GA, but changes monthly | beta **[vendor]** |
| 9. Owner / end date | `...` / `...` | `...` / `...` | — |
| **Decision** | **Try** on 2 repos for 6 weeks | **Try** in a sandbox, chores only, 1 team | **Park** until incidents are recorded (revisit `...`); then reconsider |

For each **try**, the success metric in one line (this is what gets judged on the end date):

- A: "Median first-review time on repos X and Y falls from `...` h to ≤ `...` h, while
  `escaped_defect_pct` and `rework_pct` for those repos don't rise, measured with the
  `review_turnaround_hours_by_author` and `quality_by_author` queries over the 6 weeks vs the 6
  weeks before."
- B: "Chore tickets closed per month ×2, with `change_failure_pct` of AI-authored changes ≤ the
  human rate, and `usd_per_clean_change` ≤ $`...`."

### Things to notice

- The question that kills most trials is **2 (baseline)**. If you can't measure today, you can't
  say later that the tool helped. Tool C is parked for exactly that reason, not because it's bad.
- **Review time is a cost.** A bot that posts 15 comments per PR, 12 of them noise, makes reviews
  slower. That's why A's target pairs turnaround with quality.
- "Vendor says 55 % faster" goes in the table as **[vendor]**, and never in the decision line.
- A trial with no **end date** never ends; it just becomes a licence.

---

## Exercise 2: Pick your metrics

> From the table, choose the five outcome measures you could actually collect in your company next
> quarter. For each, name the system that has the data and the person who owns it.

### How to do it

Start from the columns of `metrics/001_ai_tables.sql` (TUTORIAL Step 6) and ask, for each: **which
system already records the raw event**, who can give me access, and how could someone game it?
Pick five you can really collect, not the five that sound best.

### Model answer

The "Excellent" column wants a data source, an owner, a gaming risk and a counter-measure for each.
Owners are roles here; write the person's name in yours.

| # | Metric (query) | System with the data | Owner | Gaming risk | Counter-measure |
|---|---|---|---|---|---|
| 1 | **Lead time for changes**, median + p90 (`lead_time_hours_by_author`) | Forgejo/GitHub: first commit time, PR merged time (API or webhooks) | platform team lead `...` | split work into tiny PRs; force-push to reset the first-commit time | report p90 too; track changes per week alongside; first commit from the branch's merge base |
| 2 | **Review turnaround** (`review_turnaround_hours_by_author`) | Forgejo: PR opened, first review event | engineering manager `...` | rubber-stamp "LGTM" reviews to look fast | pair with metric 4 (escaped defects); sample review depth (comments per review) quarterly |
| 3 | **CI first-pass rate** (`ci_first_pass_pct` in `quality_by_author`) | CI: the first workflow run on each PR (Forgejo Actions API) | CI/platform owner `...` | run CI locally and push only when green (fine), or mark flaky tests as skipped (not fine) | track skipped-test count and the flaky rate (`flaky_rate`) next to it |
| 4 | **Escaped defects / change failure rate** (`escaped_defect_pct`, `change_failure_pct`) | incident tool (Keep, Day 20) + revert commits in git + deploy tool rollbacks | SRE/on-call lead `...` | not linking incidents to changes; calling a hotfix "a feature" | incident template requires the causing change; a weekly check of reverts |
| 5 | **Cost per clean change** by tier (`cost_per_accepted_change`) | AI gateway usage log (spend per request, tagged with the PR/branch) + metric 4's flags | FinOps / platform `...` | not tagging AI spend to a change (cost disappears); using personal keys | gateway-only access (no personal keys), required `change_id` tag, untagged spend reported as its own line |

Kept on purpose but **not** a goal: `tokens` (Goodhart check only, `tokens_vs_outcomes`).
Left out because I couldn't collect it next quarter: `mutation_delta` (no mutation testing in CI
yet), `time_to_resolve` split by `ai-assisted` (no field for it in our incident tool yet).

How the rows would arrive: a small job reads Forgejo webhooks (PR events), the CI API and the
gateway's usage log, and inserts into `ai.changes` (one row per PR, updated on merge/deploy, with
`reworked`/`escaped_defect` filled 7 days later). Same pattern as the Day 13 and capstone tables.

### Things to notice

- If a metric needs a human to fill a field, it will be incomplete. Prefer events systems already
  emit (webhooks, CI runs, gateway logs).
- Every speed metric needs a quality metric next to it; otherwise you reward speed at any price.
- Decide the **owner** before collecting: a metric nobody owns is never fixed when it breaks.

---

## Exercise 3: Cost a workload

> Take a real task (for example "review every PR in one repo") and estimate the monthly cost at each
> tier with current prices, with and without caching. State assumptions. Mark which numbers you
> looked up and when.

### How to do it

1. **Size the workload from data**, not guesses: PRs per month in that repo (Forgejo API), average
   diff size, how many times a PR is re-reviewed (pushes per PR).
2. **Turn it into tokens**: input = system prompt + repo guidelines + diff + surrounding files;
   output = the review. ~4 characters per token for English and code is the usual rough rule.
3. **Look up prices today**, per tier, input and output separately, plus the vendor's caching
   prices. Write the date and the URL next to each.
4. **Compute** with and without caching, and a **sensitivity** line (usage ×2).
5. **Add the human cost**: someone reads every review.

### The cost function (run on 2026-12-11)

```powershell
function Get-MonthlyCost {
  param([double]$Calls, [double]$InTok, [double]$OutTok, [double]$PriceIn, [double]$PriceOut,
        [double]$CachedShare = 0, [double]$CallsPerPrefix = 1, [double]$ReadMult = 0.1, [double]$WriteMult = 1.25)
  $writeFrac = 1 / $CallsPerPrefix                       # share of calls that WRITE the cache (the first one per prefix)
  $inFactor  = (1 - $CachedShare) + $CachedShare * ($writeFrac * $WriteMult + (1 - $writeFrac) * $ReadMult)
  $in  = $Calls * $InTok  / 1e6 * $PriceIn * $inFactor   # prices are USD per million tokens
  $out = $Calls * $OutTok / 1e6 * $PriceOut              # output is never cached
  [math]::Round($in + $out, 2)
}

# EXAMPLE PRICES, INVENTED FOR THE ARITHMETIC. Replace with today's prices and write the date.
$tiers = @(
  @{ Tier = 'frontier'; In = 5.00; Out = 25.00 },
  @{ Tier = 'mid';      In = 1.00; Out = 5.00 },
  @{ Tier = 'small';    In = 0.10; Out = 0.40 }
)
$rows = foreach ($t in $tiers) {
  [pscustomobject]@{
    tier            = $t.Tier
    no_cache        = Get-MonthlyCost -Calls 1000 -InTok 30000 -OutTok 1500 -PriceIn $t.In -PriceOut $t.Out
    with_cache      = Get-MonthlyCost -Calls 1000 -InTok 30000 -OutTok 1500 -PriceIn $t.In -PriceOut $t.Out -CachedShare 0.6 -CallsPerPrefix 2.5
    usage_x2_cached = Get-MonthlyCost -Calls 2000 -InTok 30000 -OutTok 1500 -PriceIn $t.In -PriceOut $t.Out -CachedShare 0.6 -CallsPerPrefix 2.5
  }
}
$rows | Format-Table -AutoSize
#  tier     no_cache with_cache usage_x2_cached
#  ----     -------- ---------- ---------------
#  frontier    187.5      147.9           295.8
#  mid          37.5      29.58           59.16
#  small         3.6       2.81            5.62
```

| Piece | Meaning |
|---|---|
| `function Get-MonthlyCost { param(...) ... }` | a reusable calculator; `[double]` = a number with decimals; parameters with `= value` are optional |
| `$inFactor` | what one input token costs on average, as a multiple of the normal price: the uncached share at 1×, the cached share at the write price on the first call of a prefix and the read price after |
| `[math]::Round(x, 2)` | round to cents |
| `$rows = foreach (...) { ... }` then `$rows \| Format-Table` | collect one object per tier, then print a table. (A `foreach (...) { }` **statement** can't be piped directly: `} \| Format-Table` gives *"An empty pipe element is not allowed"*) |
| `[pscustomobject]@{ ... }` | one table row with named columns |

### Model answer: "review every PR in repo X" (example numbers)

**Assumptions** (each marked):

| # | Assumption | Value | Source |
|---|---|---|---|
| A1 | PRs per month | 400 | **[measured]** `...` (Forgejo API, last 3 months, date `...`) |
| A2 | Reviews per PR (first push + re-reviews) | 2.5 → **1000 calls/month** | **[measured]** pushes per PR `...` |
| A3 | Input tokens per call | 30,000 (6k system prompt + guidelines, 24k diff + context) | **[assumed]**, check with the gateway's usage after 20 real calls |
| A4 | Output tokens per call | 1,500 | **[assumed]**, cap with `max_tokens` |
| A5 | Prices per million tokens, in / out | frontier 5 / 25, mid 1 / 5, small 0.10 / 0.40 | **INVENTED for the example.** Yours: **[looked up `...` on `<date>`]** |
| A6 | Caching: share of input that is a reused prefix | 60 % (the same PR's diff + context on re-reviews, the system prompt always) | **[assumed]** |
| A7 | Cache prices | read 0.1× input, write 1.25× input | **[assumed: one vendor's documented ratio; others differ (some charge 0.25–0.5× for reads, some nothing extra for writes)]**. Look up yours |

**Result** (from the function above, example prices):

| Tier | No caching | With caching | Usage ×2 (cached) |
|---|---:|---:|---:|
| frontier | $187.50 | $147.90 | $295.80 |
| mid | $37.50 | $29.58 | $59.16 |
| small | $3.60 | $2.81 | $5.62 |

**Reading it:**

- Caching saves ~21 % here, not 90 %: only the input is cached, only 60 % of it, and the first
  call per PR **pays extra** to write the cache. Output (12–20 % of the bill here) never caches.
- Doubling usage doubles cost (linear), but a 30k → 60k context change also doubles it: **context
  size is the biggest lever**. Sending the diff plus only the touched files, not the whole repo,
  matters more than the tier.
- **The human cost dwarfs all of it.** 1000 reviews × 2 min of a developer reading the bot's
  comments ≈ 33 hours/month. At any developer cost that's far more than $187. So the metric that
  decides is not the token bill but whether review turnaround and escaped defects improve
  (Exercise 2), and how many comments are noise.
- Which tier? Run an eval (Day 31) on 20 real PRs with known problems; pick the **cheapest tier
  whose pass rate is acceptable**, then watch `usd_per_clean_change`. Small models are often fine
  for "does this PR touch the migration folder" and not for "is this concurrency change safe".

### Things to notice

- "Current prices" means **today, with a date**. A cost model without dates is wrong next month.
- Batch APIs (results within hours, often about half price at some vendors **[check]**) fit
  non-urgent work like nightly reviews of merged code.
- Count failed and retried calls: the pipeline on Day 32 caps them with a budget
  (`Budget(max_usd=0.50, max_calls=6)`).
- Sensitivity is part of the rubric: also try `-InTok 60000` and `-CachedShare 0.3` and say which
  assumption moves the total most.
