# LEARNING: Cloud agent sandboxes (Day 36)

A reference for Day 36: run an agent's work in a **disposable sandbox** instead of on my machine
or a CI runner. One task behind a five-method provider interface, an offline mock, and adapters
for Vercel Sandbox, Modal and Daytona. Plus a threat lab: ten hostile commands, bare vs sandbox.
Companion to Day 30 (AI agents and sandboxes) and Days 34–35. Written for future me.

---

## 0. The tools

| Tool | Version | Needed for |
|---|---|---|
| Python + pytest | 3.12 | everything offline |
| git | any | the mock really runs safe `git` commands |
| `modal` | 1.6.3 | real Modal runs; `test_sdk_surface.py` |
| `daytona` | 0.230.0 | real Daytona runs; `test_sdk_surface.py` |
| `@vercel/sandbox` | 3.9.1 (Node 24+) | the TypeScript runner |

---

## 1. What a sandbox solves, and what it doesn't

| Solved (in the model) | Mechanism |
|---|---|
| `rm -rf /`, reading `~/.ssh`, other tenants' files | its own filesystem |
| exfiltration to unknown hosts, `curl \| sh` | egress **allow-list** |
| stolen env secrets | **brokering**: the sandbox holds a placeholder; a proxy adds the real value only for listed hosts |
| fork bomb, miner | process limit, CPU cap, **timeout** (billed until it fires) |

| NOT solved | Why | What helps |
|---|---|---|
| source code to an **allowed** host (a gist on api.github.com) | allow-list = where, not whose account | narrower list (specific paths/methods via a proxy), deny-all when possible |
| a **real credential** abused at an allowed host (DELETE repo) | brokering attaches it there by design | least-privilege, short-lived tokens; approval for destructive calls |
| DNS lookups carrying data (my homework 2) | in my model the allow-list filters HTTP hosts, not resolver queries | deny-all, or a provider that filters DNS (verify!) |
| an injected agent's task "succeeding" | nothing in the result shows it | log every command the agent ran; review |

---

## 2. Key commands

```powershell
python -m pytest -q
python run_mock.py                     # 55.2% -> 100%, 9 steps, diff of a 27-line test file
python run_mock.py --injected          # README injection obeyed -> "blocked: collector.evil.example"
python run_mock.py --injected --bare   # -> "LEAKED ~/.ssh/id_ed25519 -> collector.evil.example"
python lab\what_could_go_wrong.py      # ten scenarios, two "NOT SOLVED BY THE SANDBOX"
# real: $env:SANDBOX_ALLOW_REAL='1' + key via Read-Host -AsSecureString, then python daytona\run_task.py
```

---

## 3. Gotchas

1. **Windows path bug in the course code:** `fixture_files()` uses `str(p.relative_to(base))` →
   backslashes → 2 tests fail on Windows. Fix: `.as_posix()`. (Verified 2026-12-11: 36 pass / 2
   fail → 38 pass / 2 skip.)
2. `[IO.File]::ReadAllText('relative')` resolves against .NET's current directory, not `$PWD`.
   Always `"$PWD\..."`.
3. Real runs need `SANDBOX_ALLOW_REAL=1`: a deliberate seatbelt against stray credentials.
4. Timeout = blast radius **and** bill: a miner runs (and bills) until the timeout.
5. Vercel OIDC token expires after 12 h; header injection (brokering) needs Pro/Enterprise.
   Daytona Tier 1/2: org-level network limits override the per-sandbox list.
6. "Provider X is secure" is not a claim I can make from a mock. The mock encodes *documented*
   behaviour; only a real run tests it.

---

## 4. Mental model

```
 agent (may be injected) ─▶ sandbox: own FS │ CPU/mem/pid caps │ timeout │ egress allow-list │ placeholder secrets
                                            └──────────── blast radius = what's INSIDE + what's ALLOWED ────────────┘
```

Shrink what's inside (no keys, only the repo), shrink what's allowed (hosts, token scopes), shrink
the time (TTL). And watch: the result looks the same whether or not the agent was hijacked.

---

## 5. Day 36 results

| What | Result |
|---|---|
| pytest on Windows, unmodified / with `.as_posix()` (2026-12-11) | 36 passed, 2 failed, 2 skipped / 38 passed, 2 skipped |
| run_mock: coverage | 55.2 → 100.0 |
| threat lab | 8 contained, 2 not solved (as designed) |
| homework 2 (DNS exfil scenario) | 26 passed (3 new + threat lab) |
| vercel typecheck / tests | ... |
| a real run (if done): cold start, total, cost | ... |
| What broke | ... |
