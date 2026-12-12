# Day 14 tutorial: secrets, part 1: never commit them, and catch them when you do

## Purpose

Today is about **secrets that end up where they shouldn't**: in a git commit, or baked into a
container image. You'll see why a committed secret is a *permanent* leak (deleting the line doesn't
remove it from history; deleting a file in a later Dockerfile step doesn't remove it from the
image), and you'll set up the three nets a company uses to catch them: a **pre-commit hook** on the
developer's machine, a **secret scanner in CI** (the `secure` step of `build.sh`, here
[`secure.ps1`](secure.ps1)), and a scan of the **whole git history**. In a real company, leaked
cloud keys are found by bots within minutes of a public push, so knowing how detection works, where
it is blind, and what to do first when it fires (rotate, then clean up) is a core DevOps skill.
Day 16 continues with where secrets *should* live (OpenBao) and how apps get them.

What you'll be able to do:

- recover a secret from an image three ways (`docker history`, `docker run ... env`, the file
  inside a layer), and write a Dockerfile that has no secret in it;
- scan a repository's working tree and its full history with **gitleaks** and **trivy**, and read
  the findings;
- explain why a scanner misses some fakes (allowlists, stopwords, entropy) and allow a known
  false positive *narrowly*;
- install a pre-commit hook that blocks a commit containing a key (and know how it's bypassed);
- accept an old, already-rotated finding with a baseline or `.gitleaksignore`, so CI goes green
  again without hiding new leaks.

Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in
[`LEARNING.md`](LEARNING.md).

Checked on 2026-12-11 on Windows 10 + Docker Desktop, with **gitleaks v8.21.2** (the version pinned
in `tools/versions.env`, run from the `zricethezav/gitleaks:v8.21.2` image; I also looked at v8.30.1)
and **trivy 0.76.2** (installed on Day 8). **Run for real, outputs below are real:** the leaky image
(Step 1) and the fixed one; the course's `seed-demo.sh` and every gitleaks scan, hook, baseline,
`.gitleaksignore` and allowlist case, run *inside* the gitleaks container on a throwaway repository
(Steps 2–5); `secure.ps1` against such a repository (fail → still fail → pass, Step 6); trivy's
secret scan on the same fake values. **Not run:** my `seed-demo.ps1` (parse-checked only; I didn't
create git repositories on the host that day), and the hook going through **Git for Windows** on
the host (I tested the hook's logic in the Linux container and syntax-checked my Docker variant
with Git's bash). Those are marked *expected (not run)*.

**Two things in the course material don't work as the lesson shows** (details in Steps 3 and 4):
gitleaks 8.21.2 finds **nothing** in the course's seeded values, and the course's hook file is
checked out on Windows with CRLF line endings, so it fails with `env: 'bash\r': No such file`.

**All commands are for Windows PowerShell 5.1.** Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else. **Use only fake secrets,
ever**, even in a scratch repo.

**Time:** about 2 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. A secret baked into an image](#step-1-the-leaky-image)
  - [Step 2. A secret in git history](#step-2-seed-the-demo-repository)
  - [Step 3. Scan the history with gitleaks](#step-3-gitleaks)
  - [Step 4. The pre-commit hook](#step-4-the-pre-commit-hook)
  - [Step 5. The project config: allowlists, baselines, ignores](#step-5-config-baseline-ignore)
  - [Step 6. `build.sh secure` → `secure.ps1`](#step-6-secureps1)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop, `git`, and `trivy` (Day 8: `trivy --version` → 0.76.x).
- gitleaks runs from its image; nothing to install. Pull it once:

  ```powershell
  docker pull zricethezav/gitleaks:v8.21.2
  docker run --rm zricethezav/gitleaks:v8.21.2 version          # v8.21.2
  ```

- A **scratch folder outside every other repository** for the demo repos. I use `$HOME\scratch`.
  Never put the demo repo inside `heyjobs-labs` or `hello-labs`: a repo inside a repo confuses git,
  and you don't want fake keys near anything you push.

## A1. The `gitleaks` helper

```powershell
function gitleaks { docker run --rm -v "${PWD}:/repo" -w /repo zricethezav/gitleaks:v8.21.2 @args }
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/repo" -w /repo` | mount the current folder (your repo) at `/repo` and work there, so `--source .` means "this repo". Braces required: `"$PWD:/repo"` is a parse error |
| `zricethezav/gitleaks:v8.21.2` | the official image; it contains `git` and is configured to trust mounted repos (`safe.directory=*`) |
| `@args` | everything after `gitleaks` is passed on |

Run it **from inside the repository** you want to scan.

## A2. PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `$NAME = value`; `$env:NAME = 'x'` for programs | `NAME=value` is Bash |
| 2 | No `&&`; use `A; if ($?) { B }` | Windows PowerShell 5.1 |
| 3 | `grep` → `Select-String`; `cat` → `Get-Content` | no Unix tools in PowerShell |
| 4 | **Don't** redirect gitleaks/trivy's stderr with `2>&1` | they log to stderr; with `2>&1`, PowerShell 5.1 wraps each line in a red `NativeCommandError`, and it looks like a failure. Without redirection it's just text |
| 5 | Bash scripts (`seed-demo.sh`, `build.sh`) → [`seed-demo.ps1`](seed-demo.ps1), [`secure.ps1`](secure.ps1) | `bash` in PowerShell starts WSL's bash, not Git Bash |
| 6 | Files that a **Linux** program will read (hooks, scripts) must have **LF** line endings | Git for Windows (`core.autocrlf=true`) checks text files out with CRLF; `#!/usr/bin/env bash` + CRLF = `bash\r: No such file` (Step 4) |

---

# Part B: The ideas

## B1. Why a committed secret is a permanent leak

```
 commit A          commit B: add config.py          commit C: "remove the key"
 README     ───▶   AWS_KEY = "AKIA..."      ───▶    AWS_KEY = os.environ[...]
                        ▲
                        └── still here: git log -p, every clone, every fork, every CI cache
```

Git never forgets: a new commit doesn't change old ones. Everyone who cloned has the key; a public
repo is scraped by bots within minutes. **The only real fix is to rotate the key** (make the old
one useless). Rewriting history (`git filter-repo`, BFG) comes *after*, and only reduces exposure.

The same is true for images: each Dockerfile step is a **layer**, stored forever; `ENV` and `ARG`
values are recorded in the image's metadata.

## B2. Apps still need secrets

The goal isn't "no secrets", it's **secrets only at run time, from outside the code and the image**:
environment variables or mounted files filled in by the platform (Day 16: OpenBao + Kubernetes).

## B3. Three nets

| Net | When | Tool here | Weakness |
|---|---|---|---|
| **pre-commit hook** | before the commit exists | `.git/hooks/pre-commit` running gitleaks on the staged changes | local, optional, skipped with `--no-verify` |
| **CI secret scan** | every push | `secure.ps1` / `build.sh secure`: gitleaks (history) + trivy (files) | after the push: the secret is already on the server |
| **history scan** | in CI and once when adopting the tool | `gitleaks detect` (all commits) | finds old leaks you then must rotate |

Defense in depth: each net catches what the previous one let through.

## B4. How scanners decide (and why they miss things)

A **rule** is a regex for a known format (`AKIA` + 16 characters = an AWS access key ID; `ghp_`
+ 36 = a GitHub token) plus, for generic rules ("a `password = "..."` with a random-looking value"),
an **entropy** threshold (how random the value looks). To keep false positives down, scanners also
have **allowlists**: documented example values (`...EXAMPLE`) and **stopwords** like `demo`,
`example`, `test`. That's why today's course values aren't found (Step 3), and why a real secret
named `demo-...` could slip through.

---

# Part C: The walkthrough

## Step 1. The leaky image

Work in a scratch folder:

```powershell
New-Item -ItemType Directory -Force $HOME\scratch\leaky | Out-Null
cd $HOME\scratch\leaky
Copy-Item C:\Workspace\aiops-training\day-14-secrets-detection\secrets\leaky-image\Dockerfile .
Set-Content .env 'API_TOKEN=demo-token-not-real'
docker build -t leaky:1 .
```

File: `day-14-secrets-detection/secrets/leaky-image/Dockerfile` (**don't do this**):

```dockerfile
FROM alpine:3.20
ENV DB_PASSWORD=hunter2-demo-only      # 1. ENV: stored in the image config, visible to anyone with the image
ARG API_TOKEN=demo-token-not-real      # 2. ARG: the build argument is recorded in the image history
COPY .env /app/.env                    # 3. a file in a layer: there forever, even if a later step deletes it
CMD ["sh", "-c", "echo the app started; sleep 3600"]
```

`Set-Content .env '...'` writes one line (Bash: `echo ... > .env`). In Windows PowerShell 5.1
`Set-Content` writes ANSI without a byte-order mark, which is fine here.

**Recover the secrets, three ways:**

```powershell
docker history --no-trunc leaky:1 | Select-String 'DB_PASSWORD|API_TOKEN'
docker run --rm leaky:1 env | Select-String DB_PASSWORD
docker run --rm leaky:1 cat /app/.env
docker inspect leaky:1 --format '{{json .Config.Env}}'
```

My output (2026-12-11):

```
<missing>  22 seconds ago  ARG API_TOKEN=demo-token-not-real  0B  buildkit.dockerfile.v0
<missing>  22 seconds ago  ENV DB_PASSWORD=hunter2-demo-only  0B  buildkit.dockerfile.v0
DB_PASSWORD=hunter2-demo-only
API_TOKEN=demo-token-not-real
["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin","DB_PASSWORD=hunter2-demo-only"]
```

| Command | What it shows |
|---|---|
| `docker history --no-trunc IMAGE` | every layer and the instruction that made it, untruncated: `ENV` and `ARG` values in plain text |
| `\| Select-String 'A\|B'` | keep lines matching the regex (Bash: `grep -E "A\|B"`) |
| `docker run --rm IMAGE env` | start a container and print its environment: the `ENV` value is there at run time |
| `docker run --rm IMAGE cat /app/.env` | the copied file is simply in the filesystem |
| `docker inspect IMAGE --format '{{json .Config.Env}}'` | the image's configuration: what `ENV` stored. No inner `"` in the format, so it's safe in PowerShell |

Anyone who can **pull** the image can do all of this. Registries, caches and laptops keep copies.
The fix (homework 4) is a Dockerfile with **no** secret in it: the value arrives when the container
starts (`docker run -e DB_PASSWORD ...`, or a mounted file). Mine: [`fixed-image/Dockerfile`](fixed-image/Dockerfile).

## Step 2. Seed the demo repository

The course's `seed-demo.sh` makes a throwaway git repo with three commits: a README, a `config.py`
with hard-coded fake credentials, then a "fix" that reads them from the environment. The current
files end up clean; the history doesn't. PowerShell version: [`seed-demo.ps1`](seed-demo.ps1).

```powershell
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\seed-demo.ps1                       # creates $HOME\scratch\secrets-demo
cd $HOME\scratch\secrets-demo
git log --oneline
Get-Content app\config.py
git log -p --all | Select-String 'AKIA|Sup3rS3cret'
```

Output, from the course's script in the gitleaks container (your commit IDs differ; `seed-demo.ps1`
writes the same files and commits; *expected (not run)* on the host):

```
Created /tmp/secrets-demo with 3 commits.
The current files are clean, but the secrets are still in the history (git log -p).
69ff974 Read credentials from the environment instead
cafab8a Add application config
70ced6b Add README
-AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE"
-DB_PASSWORD = "Sup3rS3cret-demo-password!"
+AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE"
+DB_PASSWORD = "Sup3rS3cret-demo-password!"
```

| Piece | Meaning |
|---|---|
| `seed-demo.ps1 [-Target DIR] [-Realistic]` | create the repo (default `$HOME\scratch\secrets-demo`; it must not exist). `-Realistic`: generate fake values that scanners **do** detect (Step 3) |
| `git log -p --all` | every commit of every branch, **with its diff** (`-p` = patch) |
| `+` / `-` lines | added in a commit / removed in a later one: the key was added, then "removed", and both are in the history |

What the script does differently from Bash, and why: files are written with
`[IO.File]::WriteAllText` (LF line endings, no byte-order mark, like Bash's heredoc), and it sets
`core.autocrlf false` in the demo repo so git stores them unchanged. If PowerShell refuses to run
it: `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once.

## Step 3. gitleaks

File: `day-14-secrets-detection/secrets/gitleaks.toml`

```toml
title = "course gitleaks config"

[extend]
useDefault = true                 # start from gitleaks' ~150 built-in rules...

[allowlist]                       # ...and never report these:
description = "Documented example values and course documentation"
regexes = [
  '''AKIAIOSFODNN7EXAMPLE''',                        # AWS's documented example key ID
  '''wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY''',    # and its example secret key
]
paths = [
  '''docs/.*''',                  # nothing under docs/ is reported
]
```

`'''...'''` is a TOML "literal string": no escaping, handy for regexes.

Scan the demo repo's **history** (run from inside it; the helper is from Part A):

```powershell
cd $HOME\scratch\secrets-demo
Copy-Item C:\Workspace\aiops-training\day-14-secrets-detection\secrets\gitleaks.toml .
gitleaks detect --source . --config gitleaks.toml --redact; "exit code: $LASTEXITCODE"
```

My output, gitleaks 8.21.2, the course's seeded values:

```
INF 3 commits scanned.
INF scan completed in 140ms
INF no leaks found
exit code: 0
```

**Nothing.** Not with the course config, and not with the defaults either. Every course value is
deliberately ignored by gitleaks itself:

| Value | Why gitleaks 8.21.2 skips it |
|---|---|
| `AKIAIOSFODNN7EXAMPLE`, `wJalr...EXAMPLEKEY` | AWS's documentation examples: on gitleaks' built-in allowlist (and the course's) |
| `Sup3rS3cret-demo-password!`, `k8s-demo-4f9a...` | contain the **stopword** `demo`: the generic rule drops values with words like `demo`, `example`, `test` |

trivy 0.76.2 (`trivy fs --scanners secret`) skips them too. So the lesson's "the scan finds the
history" can't happen with these values. To see real findings, seed with values that look real:

```powershell
cd C:\Workspace\aiops-training
Remove-Item -Recurse -Force $HOME\scratch\secrets-demo
.\heyjobs-labs\day14\seed-demo.ps1 -Realistic
cd $HOME\scratch\secrets-demo
gitleaks detect --source . --redact --no-banner -v; "exit code: $LASTEXITCODE"
```

What a finding looks like. This is real output from my container run, for a fake AWS-shaped key
and password (with `-Realistic` the values are random, so yours differ, and the generated
`AWS_SECRET_ACCESS_KEY` and `api_key` usually show up as well: *expected (not run)*):

```
Finding:     ...WS_ACCESS_KEY_ID = "REDACTED"
Secret:      REDACTED
RuleID:      aws-access-token
Entropy:     4.121928
File:        app/settings.py
Line:        1
Fingerprint: 4469602bc4091668fe32c91e48706e9ae9437046:app/settings.py:aws-access-token:1

Finding:     DB_PASSWORD = "REDACTED"
RuleID:      generic-api-key
Entropy:     4.297080
...
WRN leaks found: 2
exit code: 1
```

| Flag / field | Meaning |
|---|---|
| `detect --source .` | scan **git history**: every commit's diff. Uncommitted files are *not* scanned in this mode |
| `--no-git` (or the newer `gitleaks dir .`) | scan the files on disk instead, ignoring git |
| `--redact` | print `REDACTED` instead of the secret: logs are not a safe place for secrets either |
| `-v` | print each finding (without it you get only the count) |
| `--config FILE` | rules + allowlist. Without it, gitleaks uses `.gitleaks.toml` in the repo root if present, else its defaults |
| exit code | **1 = leaks found**, 0 = clean (choose with `--exit-code`) |
| `RuleID` | which rule fired; `Entropy` = how random the value looks |
| `Fingerprint` | `commit:file:rule:line`: a unique ID for this finding, used to accept it later (Step 5) |

## Step 4. The pre-commit hook

A git **hook** is a script git runs at a certain moment; `.git/hooks/pre-commit` runs before every
commit, and a non-zero exit **aborts the commit**. Git for Windows runs hooks with **its own bundled
bash**, even when you type `git commit` in PowerShell, so the hook stays a Bash script.

File: `day-14-secrets-detection/secrets/hooks/pre-commit`

```bash
#!/usr/bin/env bash
set -euo pipefail                                  # stop on any error / unset variable / failed pipe

if ! command -v gitleaks >/dev/null 2>&1; then     # gitleaks not installed?
  if [ "${GITLEAKS_REQUIRED:-0}" = "1" ]; then     #   only if you set GITLEAKS_REQUIRED=1: refuse
    echo "pre-commit: gitleaks is required but not installed" >&2
    exit 1
  fi
  echo "pre-commit: gitleaks not installed, skipping secret scan (CI will still scan)" >&2
  exit 0                                           #   otherwise: let the commit through!
fi

if gitleaks git --help >/dev/null 2>&1; then       # gitleaks 8.19+ has "gitleaks git"
  gitleaks git --pre-commit --staged --redact --no-banner --verbose     # scan only what's STAGED
else
  gitleaks protect --staged --redact --verbose     # older versions
fi
```

**Two Windows problems with this file:**

1. **CRLF.** On Windows the repo is checked out with `core.autocrlf=true`, and this file (no `.sh`
   extension) gets CRLF line endings. Then the first line is really `#!/usr/bin/env bash\r` and the
   hook dies before doing anything. I saw it on every commit:

   ```
   env: can't execute 'bash
   ': No such file or directory
   ```

   That *also* aborts the commit, so the hook "blocks" everything, for the wrong reason. Copy it
   with LF endings (below).
2. **No gitleaks on PATH → the commit goes through.** You run gitleaks in Docker, so Git's bash
   finds no `gitleaks` and the course hook prints "skipping" and exits 0. Use my variant,
   [`hooks/pre-commit`](hooks/pre-commit): local gitleaks if present, else **the gitleaks
   container**, else it **refuses** the commit.

Install mine in the demo repo, LF endings guaranteed:

```powershell
cd $HOME\scratch\secrets-demo
$h = (Get-Content -Raw C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit) -replace "`r`n", "`n"
[IO.File]::WriteAllText("$PWD\.git\hooks\pre-commit", $h)
```

| Piece | Meaning |
|---|---|
| `Get-Content -Raw FILE` | the whole file as one string |
| ``-replace "`r`n", "`n"`` | CRLF → LF (`` `r`n `` is PowerShell's CR+LF) |
| `[IO.File]::WriteAllText(...)` | write without a byte-order mark. **Not** `Set-Content -Encoding utf8`: in PowerShell 5.1 that adds a BOM, which also breaks the `#!` line |
| no `chmod +x` | Git for Windows runs the hook without an executable bit |

How my variant calls Docker from Git's bash (the part that differs from the course):

```bash
repo="$(pwd -W 2>/dev/null || pwd)"      # pwd -W = C:/Users/.../secrets-demo (Windows form, for Docker Desktop)
export MSYS_NO_PATHCONV=1                # stop Git's bash rewriting "/repo" into C:/Program Files/Git/repo
exec docker run --rm -v "$repo:/repo" -w /repo zricethezav/gitleaks:v8.21.2 \
  git --pre-commit --staged --redact --no-banner --verbose
```

Now try to commit a fake key:

```powershell
Set-Content app\settings.py 'AWS_ACCESS_KEY_ID = "AKIAZ7Q3K5M2X8W4R6TB"'
Add-Content app\settings.py 'DB_PASSWORD = "Tr0ub4dor-x7Qz9kLm2pW"'
git add app\settings.py
git commit -m "Add settings"
"commit exit code: $LASTEXITCODE"
```

My output (the hook's logic, run inside the gitleaks container; through Git for Windows on the
host it should look the same: *expected (not run)*):

```
Finding:     DB_PASSWORD = "REDACTED"
RuleID:      generic-api-key
File:        app/settings.py
Line:        2
Fingerprint: app/settings.py:generic-api-key:2

Finding:     ...WS_ACCESS_KEY_ID = "REDACTED"
RuleID:      aws-access-token
File:        app/settings.py
Line:        1
Fingerprint: app/settings.py:aws-access-token:1

INF 1 commits scanned.
WRN leaks found: 2
commit exit code: 1
```

The commit was **not** made: `git log` doesn't show it, and the file is still staged.

> **The lesson's test line isn't caught.** The lesson appends
> `github_token = "demo-4f9a7c1e2b6d8035a1c4e7f90b2d6a38c7e1"`. With the hook working (LF),
> gitleaks 8.21.2 said `no leaks found` and the commit went through (exit 0): the stopword `demo`
> again, and it doesn't match the GitHub token format (`ghp_...`). A fake with the right shape,
> like the ones above, is caught.

| Piece | Meaning |
|---|---|
| `Set-Content` / `Add-Content` | write / append a line (Bash: `>` / `>>`). The `"` inside **single** quotes are just characters for PowerShell, and they go to a file, not to a program, so nothing is stripped |
| `gitleaks git --pre-commit --staged` | scan only the changes in the index (what this commit would contain) |
| bypass | `git commit --no-verify` skips all hooks. That's why CI scans again (Step 6) |

## Step 5. Config, baseline, ignore

Three ways to tell gitleaks "this one is OK". **Narrowest first.**

| Mechanism | Scope | Use for |
|---|---|---|
| `.gitleaksignore` (in the repo root) | **one finding**: `commit:file:rule:line` | an old leak that is already rotated; or a test fixture |
| `--baseline-path report.json` | every finding in an old report | adopting gitleaks on an old repo: report only *new* leaks |
| `[allowlist]` in `.gitleaks.toml` | a value (regex), path, or commit, **everywhere** | documented example values; generated files |

**A baseline** (what Exercise 2 asks for). Save today's findings, then compare against them:

```powershell
cd $HOME\scratch\secrets-demo
gitleaks detect --source . --redact --report-path gitleaks-baseline.json      # exit 1, writes the report
gitleaks detect --source . --redact --baseline-path gitleaks-baseline.json; "exit code: $LASTEXITCODE"
#  INF 4 commits scanned.
#  INF no leaks found
#  exit code: 0
```

**`.gitleaksignore`**, made in PowerShell from a JSON report:

```powershell
(Get-Content -Raw gitleaks-baseline.json | ConvertFrom-Json) | ForEach-Object { $_.Fingerprint } | Set-Content .gitleaksignore
Get-Content .gitleaksignore
#  4469602bc4091668fe32c91e48706e9ae9437046:app/settings.py:aws-access-token:1
#  4469602bc4091668fe32c91e48706e9ae9437046:app/settings.py:generic-api-key:2
gitleaks detect --source . --redact; "exit code: $LASTEXITCODE"
#  INF no leaks found
#  exit code: 0
```

- `ConvertFrom-Json` turns the report into objects; the parentheses make PowerShell send the
  findings down the pipe one by one (rule from Day 10); `$_.Fingerprint` takes one field each.
  Bash would use `jq -r '.[].Fingerprint'`.
- gitleaks reads `.gitleaksignore` from the scanned folder by itself, so this works through
  `build.sh secure` / `secure.ps1` too, which have no `--baseline-path` option. **Commit it**,
  so CI sees it too.
- A fingerprint includes the **commit**: a *new* commit with the same key is a new finding.
  That's the point: you accept that one old, rotated leak, not the key forever.

**A narrow allowlist** (Exercise 3). Allow one exact fake value, and prove a different one is still
caught. My results, with a test fixture `tests/fixture_keys.py` containing
`FIXTURE_KEY = "AKIATESTFIXTURE00001"`:

```
gitleaks dir tests                                   → aws-access-token, leaks found: 1, exit 1
gitleaks dir tests --config narrow.toml              → exit 0 (allowlisted)
+ add OTHER = "AKIAQ4W7E2R9T5Y1U3IB" to the file
gitleaks dir tests --config narrow.toml              → aws-access-token on line 2, exit 1 (still caught)
```

`narrow.toml` is in HOMEWORK-ANSWERS, Exercise 3.

## Step 6. secure.ps1

`tools/build.sh secure` (Day 13) runs two scanners and fails the build if either finds something:

```bash
step_secure() {
  run gitleaks detect --source . --redact --no-banner --exit-code 1 \
    --report-format json --report-path "$REPORT_DIR/gitleaks.json" || failed=1        # git history
  run trivy fs --scanners vuln,secret --severity "$TRIVY_SEVERITY" --exit-code 1 \
    --format json --output "$REPORT_DIR/trivy-fs.json" . || failed=1                 # files on disk
  [ "$failed" -ne 0 ] && exit 1
}
```

Why both: gitleaks (in `detect` mode) sees **every commit** but not uncommitted files; trivy sees
the **files on disk right now** (secrets and known-vulnerable dependencies) but no history. In CI
the history scan needs a full clone (`fetch-depth: 0`).

[`secure.ps1`](secure.ps1) does the same in PowerShell: gitleaks in its container, trivy from
`trivy.exe` (or its container), same flags, reports in `DIR\reports\`, exit 1 on findings.

```powershell
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\secure.ps1 -Dir day-02-docker-basics\python-hello -DryRun     # print the commands only
.\heyjobs-labs\day14\secure.ps1 -Dir $HOME\scratch\secrets-demo; "exit code: $LASTEXITCODE"
```

My dry run (on a scratch repo):

```
secure.ps1: dir=C:\...\demo reports=reports dry-run=True

==> gitleaks (git history)
+ docker run --rm -v C:\...\demo:/repo zricethezav/gitleaks:v8.21.2 detect --source /repo --redact --no-banner --exit-code 1 --report-format json --report-path /repo/reports/gitleaks.json

==> trivy fs (files on disk)
+ trivy fs --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 --format json --output C:\...\demo\reports\trivy-fs.json C:\...\demo

==> done: secure succeeded
```

(`python-hello` isn't a git repository of its own, so a real run there would fail at gitleaks; the
dry run just shows the commands.)

My real runs, on a scratch repo with the fake key committed with `--no-verify`:

| State of the repo | gitleaks (history) | trivy (files) | `secure.ps1` exit |
|---|---|---|---|
| key in the last commit and in the file | leaks found: 2 | AWS key (CRITICAL secret) | **1** |
| file fixed to `os.environ[...]` and committed | leaks found: 2 (still in history) | 0 secrets | **1** |
| + `.gitleaksignore` with the two fingerprints | no leaks found | 0 secrets | **0** (`==> done: secure succeeded`) |

| Piece | Meaning |
|---|---|
| `-Dir DIR` | the repo to scan (default: the current folder) |
| `-DryRun` | print the commands, run nothing (like `build.sh --dry-run`) |
| `reports\gitleaks.json`, `reports\trivy-fs.json` | the machine-readable results CI keeps as artifacts |
| `$LASTEXITCODE` | the script's exit code: 0 clean, 1 findings, 2 usage error |

Reading the reports in PowerShell:

```powershell
(Get-Content -Raw $HOME\scratch\secrets-demo\reports\gitleaks.json | ConvertFrom-Json) |
  Format-Table RuleID, File, StartLine, @{n='Commit'; e={ $_.Commit.Substring(0,7) }}
#  RuleID           File            StartLine Commit
#  aws-access-token app/settings.py         1 4469602
#  generic-api-key  app/settings.py         2 4469602
```

`@{n='Commit'; e={...}}` is a **calculated column**: a name and a script block that computes it
(here: the short commit ID).

> The red text: when trivy runs, PowerShell may show its `INFO` lines in red with
> `NativeCommandError` around them if you redirect stderr (`2>&1`, `*>`). That's only how
> PowerShell 5.1 displays stderr; the exit code is what counts.

---

# Part D: Clean up

```powershell
docker rmi leaky:1 notleaky:1 2>$null
Remove-Item -Recurse -Force $HOME\scratch\leaky, $HOME\scratch\secrets-demo -ErrorAction SilentlyContinue
```

The demo repo was never pushed anywhere, so deleting the folder deletes the fake keys. (If a fake
key ever reaches a remote, treat it like a real one: Exercise 5.)

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `gitleaks detect` says `no leaks found` on the course's demo repo | the course values contain `EXAMPLE` (allowlisted) or `demo` (stopword) | `seed-demo.ps1 -Realistic`, or fakes with a real shape and no stopwords (Step 3) |
| Every commit fails: `env: can't execute 'bash\r': No such file or directory` | the hook has CRLF line endings | copy it with LF (Step 4) |
| The hook prints `gitleaks not installed, skipping secret scan` and the commit goes through | the course hook, gitleaks only in Docker | use `heyjobs-labs\day14\hooks\pre-commit` (falls back to the container) |
| Hook: `docker: invalid reference format` or a path like `C:/Program Files/Git/repo` | Git's bash rewrote the `/repo` path | `export MSYS_NO_PATHCONV=1` (my hook does) |
| Hook: `Cannot connect to the Docker daemon` | Docker Desktop not running | start it; my hook then works |
| `gitleaks`: `fatal: detected dubious ownership` | git refuses a repo owned by another user | the official image already sets `safe.directory=*`; if you use another image: `git config --global --add safe.directory '*'` inside it |
| gitleaks finds nothing you just changed | `detect` scans **commits**; the change isn't committed | `gitleaks detect --no-git --source .` (or `gitleaks dir .`) for files on disk |
| Red `NativeCommandError` around gitleaks/trivy output | PowerShell 5.1 + stderr redirection | don't redirect; check `$LASTEXITCODE` |
| `seed-demo.ps1: ... already exists; remove it first` | a previous run | `Remove-Item -Recurse -Force $HOME\scratch\secrets-demo` |
| `... cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `Variable reference is not valid` | `"$PWD:/repo"` | `"${PWD}:/repo"` |
| `secure.ps1` exit 1 although the file is fixed | the secret is still in **history** | rotate it, then add `.gitleaksignore` (Step 5); or rewrite history |
| `.gitleaksignore` has no effect | wrong place (must be the scanned repo's root) or fingerprint from a different commit | regenerate from the latest report |
| `docker history ... \| Select-String DB_PASSWORD` matches the *fixed* image | the CMD mentions the variable **name** | search for the **value** (`hunter2`) instead |

---

# Part F: Cheat sheet

```powershell
# gitleaks in a container (run inside the repo)
function gitleaks { docker run --rm -v "${PWD}:/repo" -w /repo zricethezav/gitleaks:v8.21.2 @args }
gitleaks detect --source . --redact -v                        # history; exit 1 = leaks
gitleaks detect --no-git --source . --redact -v               # files on disk
gitleaks detect --source . --config gitleaks.toml --redact     # custom rules/allowlist
gitleaks detect --source . --report-path base.json             # make a baseline
gitleaks detect --source . --baseline-path base.json           # only new findings
(Get-Content -Raw base.json | ConvertFrom-Json) | ForEach-Object { $_.Fingerprint } | Set-Content .gitleaksignore

# trivy (Day 8)
trivy fs --scanners secret .
trivy fs --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 .

# the CI step
.\heyjobs-labs\day14\secure.ps1 -Dir REPO [-DryRun]; "exit code: $LASTEXITCODE"

# hook with LF endings
$h = (Get-Content -Raw C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit) -replace "`r`n", "`n"
[IO.File]::WriteAllText("$PWD\.git\hooks\pre-commit", $h)

# what's in an image
docker history --no-trunc IMAGE | Select-String 'PASSWORD|TOKEN'
docker inspect IMAGE --format '{{json .Config.Env}}'
docker run --rm IMAGE env

# demo repo
.\heyjobs-labs\day14\seed-demo.ps1 [-Realistic]; git log -p --all | Select-String 'AKIA'
```
