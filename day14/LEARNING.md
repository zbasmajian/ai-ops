# LEARNING: Secrets detection (Day 14)

A reference for Day 14: why a committed or baked-in secret is a **permanent** leak, the three
nets that catch secrets (pre-commit hook, CI scan, history scan), how the scanners decide (and
where they're blind), how to accept a known finding without hiding new ones, and what to do first
when a real key leaks. Companion to `day08/LEARNING.md` (trivy). Day 16 continues with where
secrets should live. Written for future me. Walkthrough: [`TUTORIAL.md`](TUTORIAL.md).

---

## 0. The tools

| Tool | How I run it | Job |
|---|---|---|
| **gitleaks 8.21.2** | container `zricethezav/gitleaks:v8.21.2` via a PowerShell function | secrets in git **history** (`detect`), staged changes (`git --pre-commit --staged`), or plain files (`dir` / `detect --no-git`) |
| **trivy 0.76.2** | `trivy.exe` from Day 8 (winget) | `trivy fs --scanners vuln,secret`: secrets + vulnerable deps in the files on disk |
| `secure.ps1` | [`secure.ps1`](secure.ps1) | my PowerShell `build.sh secure`: both scanners, reports in `reports\`, exit 1 on findings |
| `seed-demo.ps1` | [`seed-demo.ps1`](seed-demo.ps1) | throwaway repo with fake keys in history; `-Realistic` = values scanners actually detect |
| pre-commit hook | [`hooks/pre-commit`](hooks/pre-commit) | local gitleaks or the container; refuses if neither (the course one silently skips) |

```powershell
function gitleaks { docker run --rm -v "${PWD}:/repo" -w /repo zricethezav/gitleaks:v8.21.2 @args }
```

---

## 1. Mental model

```
 laptop                       server / CI                           runtime
 pre-commit hook  ──push──▶   secure step: gitleaks (history)  ──▶   secrets come from OUTSIDE:
 (staged changes;             + trivy (files, deps)                  env var or mounted file
  --no-verify skips it)       fails the build, exit 1                (Day 16: OpenBao → K8s Secret)
```

- **Git never forgets** and **image layers never forget.** "Removing" a key in a later commit or
  a later Dockerfile step changes nothing for anyone who already has the earlier one.
- **Rotation is the fix; cleanup is hygiene.** Deactivate the key first (minutes), then
  investigate, then rewrite history.
- Each net catches what the previous one missed: hooks are optional and local, CI is after the
  push, history scans find old sins.

---

## 2. Commands I'll actually reuse

```powershell
gitleaks detect --source . --redact -v                   # history; exit 1 = leaks
gitleaks detect --no-git --source . --redact -v          # files on disk (or: gitleaks dir .)
gitleaks detect --source . --report-path base.json       # findings as JSON
gitleaks detect --source . --baseline-path base.json     # only findings NOT in base.json
(Get-Content -Raw base.json | ConvertFrom-Json) | ForEach-Object { $_.Fingerprint } | Set-Content .gitleaksignore
trivy fs --scanners secret .
.\heyjobs-labs\day14\secure.ps1 -Dir REPO; "exit code: $LASTEXITCODE"
git log -p --all | Select-String 'AKIA'                  # the poor man's history scan
docker history --no-trunc IMAGE | Select-String 'VALUE'  # ENV/ARG values
docker inspect IMAGE --format '{{json .Config.Env}}'
```

Install a hook with LF endings:

```powershell
$h = (Get-Content -Raw C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit) -replace "`r`n", "`n"
[IO.File]::WriteAllText("$PWD\.git\hooks\pre-commit", $h)
```

---

## 3. Accepting findings: narrowest first

| Mechanism | Scope | When |
|---|---|---|
| `.gitleaksignore` | one `commit:file:rule:line` | an old leak that's **already rotated**; works through `build.sh` (no flag needed) |
| `--baseline-path` | all findings in an old report | adopting gitleaks on an old repo |
| `[allowlist] regexes` in `.gitleaks.toml` | one exact value everywhere | a test fixture; write **why** in a comment |
| `[allowlist] paths` | whole folders | generated files only; the course's `docs/.*` is wider than I'd like |

---

## 4. Gotchas (all hit on Day 14)

1. **The course's fake values aren't detected.** gitleaks 8.21.2 (and trivy) skip
   `AKIAIOSFODNN7EXAMPLE` / `...EXAMPLEKEY` (AWS's documented examples, built-in allowlist) and
   anything containing the stopword `demo`. `gitleaks detect` on the seeded repo: `no leaks found`,
   exit 0. The lesson's hook test line `github_token = "demo-..."` commits fine. Test fakes need a
   real shape and no `demo`/`example`/`test` words, e.g. `AKIA` + 16 capitals/digits.
   (Flip side: a real secret someone named `demo-...` would slip through too.)
2. **CRLF breaks the hook.** The course `hooks/pre-commit` has no `.sh` extension, so
   `core.autocrlf=true` checks it out with CRLF → `env: can't execute 'bash\r'` on every commit
   (which *looks* like blocking). Write hooks with LF via `[IO.File]::WriteAllText`.
3. **The course hook lets the commit through if gitleaks isn't on PATH** (exit 0 with a
   warning), and Git for Windows' bash doesn't see my Docker function. Use my hook, or set
   `GITLEAKS_REQUIRED=1`.
4. Git for Windows runs hooks with **its own bash**, even from PowerShell. From that bash, Docker
   needs `pwd -W` (Windows path) and `MSYS_NO_PATHCONV=1`.
5. `gitleaks detect` = **commits only**. An uncommitted file isn't scanned; trivy covers that.
6. `build.sh secure` has no baseline flag → `.gitleaksignore` in the repo root.
7. PowerShell 5.1 shows gitleaks/trivy stderr as red `NativeCommandError` when redirected. Look
   at `$LASTEXITCODE`, not the colour.
8. Looking for a leak in `docker history`: search the **value**, not the variable name.
9. Never `Set-Content -Encoding utf8` a script for Linux in PowerShell 5.1: it adds a BOM, which
   breaks `#!`.

---

## 5. Leak response (the order matters)

1. Deactivate/revoke the key. 2. Issue + deploy a replacement, delete the old one. 3. Investigate
usage (CloudTrail, billing, new IAM users). 4. Find all copies and other secrets (history, forks,
images, CI logs). 5. Rewrite history, add prevention (hook, CI scan, push protection), post-mortem.
Rotation first because the copies already exist; cleanup only removes mine.

---

## 6. Day 14 results

| Exercise | Result |
|---|---|
| Ex1 hook blocks | fake AWS key + password → `leaks found: 2`, commit exit 1 (container run, 2026-12-11). My own capture on the host: ... |
| Ex2 secure | exit 1 → still 1 after the tree fix (history) → 0 with `.gitleaksignore` (2 fingerprints). My run: ... |
| Ex3 false positive | `AKIAIOSFODNN7EXAMPLE` not reported by 8.21.2; fixture key allowlisted by exact value; unrelated key still caught (exit 1) |
| Ex4 image | leaky: found via history, env, file, inspect. Fixed image: only PATH in Env; value only with `-e` at run time |
| Ex5 | `leak-response.md`: ... |
| What broke for me | ... |
