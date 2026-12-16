# Day 14 tutorial: secrets, part 1: never commit them, and catch them when you do

## Purpose

Today is about **secrets that end up where they shouldn't**: in a git commit, or baked into a
container image. You'll see why a committed secret is a *permanent* leak (deleting the line doesn't
remove it from history; deleting a file in a later Dockerfile step doesn't remove it from the
image), and you'll set up the three nets a company uses to catch them: a **pre-commit hook** on the
developer's machine, a **secret scanner in CI** (the `secure` step of `build.sh`, here
[`cmd\secure.cmd`](cmd/secure.cmd)), and a scan of the **whole git history**. In a real company,
leaked cloud keys are found by bots within minutes of a public push, so knowing how detection works,
where it is blind, and what to do first when it fires (rotate, then clean up) is a core DevOps skill.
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

**All commands are for the Windows Command Prompt (`cmd.exe`).** No PowerShell, no Git Bash. Open
it with **Start → type `cmd` → Command Prompt**. Run commands from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd` somewhere else. **Use only fake secrets,
ever**, even in a scratch repo.

Checked on 2026-12-16 on Windows 10 + Docker Desktop, in `cmd.exe`, with **gitleaks v8.21.2** (the
version pinned in `tools/versions.env`, run from the `zricethezav/gitleaks:v8.21.2` image) and
**trivy 0.76.2** (installed on Day 8). **Every command in this tutorial was run, and the outputs below
are real:** the leaky image (Step 1), `seed-demo.cmd` with the course's and with realistic values
(Step 2), every gitleaks scan, the baseline and `.gitleaksignore` (Steps 3 and 5), the pre-commit
hook going through **Git for Windows** (Step 4), and `secure.cmd` failing, still failing, then
passing (Step 6). Your commit IDs and random values differ.

**Two things in the course material don't work as the lesson shows** (details in Steps 3 and 4):
gitleaks 8.21.2 finds **nothing** in the course's seeded values, and the course's hook file is
checked out on Windows with CRLF line endings, so it fails with `env: 'bash\r': No such file`.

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
  - [Step 6. `build.sh secure` → `secure.cmd`](#step-6-securecmd)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- Docker Desktop running, `git`, and `trivy` (Day 8: `trivy --version` → 0.76.x).
- gitleaks runs from its image; nothing to install. Pull it once:

  ```bat
  docker pull zricethezav/gitleaks:v8.21.2
  docker run --rm zricethezav/gitleaks:v8.21.2 version
  ```

  The second command prints `v8.21.2`.

- A **scratch folder outside every other repository** for the demo repos. I use
  `%USERPROFILE%\scratch`. Never put the demo repo inside `heyjobs-labs` or `hello-labs`: a repo
  inside a repo confuses git, and you don't want fake keys near anything you push.

  ```bat
  mkdir %USERPROFILE%\scratch
  ```

## A1. The helper scripts and `PATH`

The course's helpers are Bash scripts. This day has Command Prompt versions in
[`heyjobs-labs\day14\cmd`](cmd):

| File | Replaces | What it does |
|---|---|---|
| [`gitleaks.cmd`](cmd/gitleaks.cmd) | an installed `gitleaks` | runs gitleaks in its container on the folder you're in |
| [`seed-demo.cmd`](cmd/seed-demo.cmd) | `seed-demo.sh` | creates the demo repo with fake secrets in its history |
| [`secure.cmd`](cmd/secure.cmd) | `build.sh secure` | the CI secret scan: gitleaks + trivy |

Put that folder on `PATH` **in every new Command Prompt window** you use today:

```bat
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day14\cmd
where gitleaks
```

`where` prints `C:\Workspace\aiops-training\heyjobs-labs\day14\cmd\gitleaks.cmd`.

| Piece | Meaning |
|---|---|
| `set NAME=value` | set a variable for **this window only**. No spaces around `=`: `set A = b` makes a variable called `A ` with the value ` b` |
| `%PATH%` | the variable's value. `%NAME%` is how cmd reads any variable |
| `;C:\...\cmd` | append one more folder; cmd searches `PATH` for `gitleaks.cmd` when you type `gitleaks` |
| `where gitleaks` | show which file `gitleaks` runs (cmd's `which`) |

The one line inside `gitleaks.cmd` that matters:

```bat
docker run --rm -v "%CD%:/repo" -w /repo zricethezav/gitleaks:v8.21.2 %*
```

| Piece | Meaning |
|---|---|
| `%CD%` | the current folder. Read when the script *runs*, so it's always the folder you're in |
| `-v "%CD%:/repo" -w /repo` | mount it at `/repo` and work there, so `--source .` means "this repo". The quotes protect paths with spaces |
| `zricethezav/gitleaks:v8.21.2` | the official image; it contains `git` and trusts mounted repos (`safe.directory=*`) |
| `%*` | every word you typed after `gitleaks` is passed on |

Run `gitleaks` **from inside the repository** you want to scan.

## A2. Command Prompt rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | `set NAME=value`, read it with `%NAME%` | `NAME=value` and `$NAME` are Bash |
| 2 | Check a command's result on the **next line**: `echo exit code: %ERRORLEVEL%` | `%ERRORLEVEL%` is the last exit code. On the *same* line (`cmd & echo %ERRORLEVEL%`) cmd fills it in *before* running, so you'd see the old value |
| 3 | `grep` → `findstr`; `cat` → `type`; `cp` → `copy`; `rm -rf` → `rmdir /s /q` | no Unix tools in cmd |
| 4 | `findstr "A B"` matches lines with **A or B** | space-separated words are alternatives. For a phrase with a space: `findstr /c:"two words"` |
| 5 | **Double** quotes only | cmd doesn't treat `'...'` as quotes: `--format '{{json .Config.Env}}'` would pass the `'` to docker |
| 6 | `echo text> file` writes, `echo text>> file` appends | no space before `>`, or the space ends up in the file |
| 7 | Files that a **Linux** program reads (hooks) need **LF** line endings | Git for Windows (`core.autocrlf=true`) checks text files out with CRLF; `#!/usr/bin/env bash` + CRLF = `bash\r: No such file` (Step 4). `heyjobs-labs\.gitattributes` fixes this for the hook |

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
| **pre-commit hook** | before the commit exists | `.git\hooks\pre-commit` running gitleaks on the staged changes | local, optional, skipped with `--no-verify` |
| **CI secret scan** | every push | `secure.cmd` / `build.sh secure`: gitleaks (history) + trivy (files) | after the push: the secret is already on the server |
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

```bat
mkdir %USERPROFILE%\scratch\leaky
cd /d %USERPROFILE%\scratch\leaky
copy C:\Workspace\aiops-training\day-14-secrets-detection\secrets\leaky-image\Dockerfile .
echo API_TOKEN=demo-token-not-real> .env
docker build -t leaky:1 .
```

| Piece | Meaning |
|---|---|
| `cd /d DIR` | change folder **and drive** if needed (plain `cd` doesn't switch from `D:` to `C:`) |
| `copy FILE .` | copy into the current folder (`.`) |
| `echo API_TOKEN=...> .env` | write one line to `.env` (Bash: `echo ... > .env`). No space before `>` (rule 6) |

File: `day-14-secrets-detection/secrets/leaky-image/Dockerfile` (**don't do this**):

```dockerfile
FROM alpine:3.20
ENV DB_PASSWORD=hunter2-demo-only      # 1. ENV: stored in the image config, visible to anyone with the image
ARG API_TOKEN=demo-token-not-real      # 2. ARG: the build argument is recorded in the image history
COPY .env /app/.env                    # 3. a file in a layer: there forever, even if a later step deletes it
CMD ["sh", "-c", "echo the app started; sleep 3600"]
```

**Recover the secrets, three ways:**

```bat
docker history --no-trunc leaky:1 | findstr "DB_PASSWORD API_TOKEN"
docker run --rm leaky:1 env | findstr DB_PASSWORD
docker run --rm leaky:1 cat /app/.env
docker inspect leaky:1 --format "{{json .Config.Env}}"
```

My output (2026-12-16, `docker history` lines shortened):

```
<missing>   5 days ago   ARG API_TOKEN=demo-token-not-real   0B   buildkit.dockerfile.v0
<missing>   5 days ago   ENV DB_PASSWORD=hunter2-demo-only   0B   buildkit.dockerfile.v0
DB_PASSWORD=hunter2-demo-only
API_TOKEN=demo-token-not-real
["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin","DB_PASSWORD=hunter2-demo-only"]
```

| Command | What it shows |
|---|---|
| `docker history --no-trunc IMAGE` | every layer and the instruction that made it, untruncated: `ENV` and `ARG` values in plain text |
| `\| findstr "A B"` | keep lines containing A **or** B (Bash: `grep -E "A\|B"`) |
| `docker run --rm IMAGE env` | start a container and print its environment: the `ENV` value is there at run time |
| `docker run --rm IMAGE cat /app/.env` | the copied file is simply in the filesystem. `cat` runs *inside* the Linux container, so it works even though cmd has no `cat` |
| `docker inspect IMAGE --format "{{json .Config.Env}}"` | the image's configuration: what `ENV` stored. Double quotes (rule 5) |

Anyone who can **pull** the image can do all of this. Registries, caches and laptops keep copies.
The fix (homework 4) is a Dockerfile with **no** secret in it: the value arrives when the container
starts (`docker run -e DB_PASSWORD ...`, or a mounted file). Mine: [`fixed-image/Dockerfile`](fixed-image/Dockerfile).

## Step 2. Seed the demo repository

The course's `seed-demo.sh` makes a throwaway git repo with three commits: a README, a `config.py`
with hard-coded fake credentials, then a "fix" that reads them from the environment. The current
files end up clean; the history doesn't. Command Prompt version: [`cmd\seed-demo.cmd`](cmd/seed-demo.cmd).

```bat
seed-demo.cmd
cd /d %USERPROFILE%\scratch\secrets-demo
git log --oneline
type app\config.py
git log -p --all | findstr "AKIA Sup3rS3cret"
```

My output (your commit IDs differ):

```
Created C:\Users\...\scratch\secrets-demo with 3 commits.
The current files are clean, but the secrets are still in the history (git log -p).
cc4ffd9 Read credentials from the environment instead
31e40c7 Add application config
ef6f498 Add README
import os

AWS_ACCESS_KEY_ID = os.environ["AWS_ACCESS_KEY_ID"]
AWS_SECRET_ACCESS_KEY = os.environ["AWS_SECRET_ACCESS_KEY"]
DB_PASSWORD = os.environ["DB_PASSWORD"]
api_key = os.environ["API_KEY"]
-AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE"
-DB_PASSWORD = "Sup3rS3cret-demo-password!"
+AWS_ACCESS_KEY_ID = "AKIAIOSFODNN7EXAMPLE"
+DB_PASSWORD = "Sup3rS3cret-demo-password!"
```

| Piece | Meaning |
|---|---|
| `seed-demo.cmd [--target DIR] [--realistic]` | create the repo (default `%USERPROFILE%\scratch\secrets-demo`; it must not exist). `--realistic`: generate fake values that scanners **do** detect (Step 3) |
| `type FILE` | print a file (Bash: `cat`) |
| `git log -p --all` | every commit of every branch, **with its diff** (`-p` = patch) |
| `+` / `-` lines | added in a commit / removed in a later one: the key was added, then "removed", and both are in the history |

How the script writes files in cmd: `echo` lines appended with `>>`. `echo` writes Windows (CRLF)
line endings, so the script sets `core.autocrlf true` in the demo repo, and git stores the files
with LF, exactly like the Bash version. `echo.` (with the dot) writes an empty line.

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

Scan the demo repo's **history** (run from inside it):

```bat
cd /d %USERPROFILE%\scratch\secrets-demo
copy C:\Workspace\aiops-training\day-14-secrets-detection\secrets\gitleaks.toml .
gitleaks detect --source . --config gitleaks.toml --redact
echo exit code: %ERRORLEVEL%
```

My output, gitleaks 8.21.2, the course's seeded values (the ASCII-art banner trimmed):

```
INF 3 commits scanned.
INF scan completed in 1.71s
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

```bat
cd /d %USERPROFILE%\scratch
rmdir /s /q secrets-demo
seed-demo.cmd --realistic
cd /d %USERPROFILE%\scratch\secrets-demo
gitleaks detect --source . --redact --no-banner -v
echo exit code: %ERRORLEVEL%
```

My output (the values are random, so yours differ; the colour codes are left out):

```
Finding:     ...WS_ACCESS_KEY_ID = "REDACTED"
Secret:      REDACTED
RuleID:      aws-access-token
Entropy:     3.821928
File:        app/config.py
Line:        4
Commit:      31e40c791bf10bf7ba1c4f43ea23b50ebddd87de
Author:      Student
Email:       student@example.com
Date:        2026-12-16T21:55:43Z
Fingerprint: 31e40c791bf10bf7ba1c4f43ea23b50ebddd87de:app/config.py:aws-access-token:4

Finding:     AWS_SECRET_ACCESS_KEY = "REDACTED"
RuleID:      generic-api-key
...
Finding:     DB_PASSWORD = "REDACTED"
RuleID:      generic-api-key
...
Finding:     api_key = "REDACTED"
RuleID:      generic-api-key
...
INF 3 commits scanned.
WRN leaks found: 4
exit code: 1
```

| Flag / field | Meaning |
|---|---|
| `rmdir /s /q DIR` | delete a folder and everything in it, without asking (Bash: `rm -rf`) |
| `detect --source .` | scan **git history**: every commit's diff. Uncommitted files are *not* scanned in this mode |
| `--no-git` (or the newer `gitleaks dir .`) | scan the files on disk instead, ignoring git |
| `--redact` | print `REDACTED` instead of the secret: logs are not a safe place for secrets either |
| `-v` | print each finding (without it you get only the count) |
| `--no-banner` | leave out the ASCII-art logo |
| `--config FILE` | rules + allowlist. Without it, gitleaks uses `.gitleaks.toml` in the repo root if present, else its defaults |
| exit code | **1 = leaks found**, 0 = clean (choose with `--exit-code`) |
| `RuleID` | which rule fired; `Entropy` = how random the value looks |
| `Fingerprint` | `commit:file:rule:line`: a unique ID for this finding, used to accept it later (Step 5) |

## Step 4. The pre-commit hook

A git **hook** is a script git runs at a certain moment; `.git\hooks\pre-commit` runs before every
commit, and a non-zero exit **aborts the commit**. Git for Windows runs hooks with **its own bundled
bash**, even when you type `git commit` in cmd, so the hook stays a Bash script. You don't run any
Bash yourself: git does it.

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
   hook dies before doing anything:

   ```
   env: can't execute 'bash
   ': No such file or directory
   ```

   That *also* aborts the commit, so the hook "blocks" everything, for the wrong reason.
2. **No gitleaks on PATH → the commit goes through.** You run gitleaks in Docker, so Git's bash
   finds no `gitleaks` and the course hook prints "skipping" and exits 0. (`gitleaks.cmd` doesn't
   help here: Git's bash doesn't run `.cmd` files.)

Use my variant, [`hooks/pre-commit`](hooks/pre-commit), instead: a local gitleaks if there is
one, else **the gitleaks container**, else it **refuses** the commit. Its line endings are handled
by [`heyjobs-labs\.gitattributes`](../.gitattributes), which tells git to check this file out with
LF, so a plain `copy` installs a working hook:

```bat
cd /d %USERPROFILE%\scratch\secrets-demo
copy C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit .git\hooks\pre-commit
```

| Piece | Meaning |
|---|---|
| `.gitattributes`: `day14/hooks/* text eol=lf` | "always check these files out with LF", whatever `core.autocrlf` says |
| `copy` | copies bytes unchanged, so the LF endings survive |
| no `chmod +x` | Git for Windows runs the hook without an executable bit |

How my variant calls Docker from Git's bash (the part that differs from the course):

```bash
repo="$(pwd -W 2>/dev/null || pwd)"      # pwd -W = C:/Users/.../secrets-demo (Windows form, for Docker Desktop)
export MSYS_NO_PATHCONV=1                # stop Git's bash rewriting "/repo" into C:/Program Files/Git/repo
exec docker run --rm -v "$repo:/repo" -w /repo zricethezav/gitleaks:v8.21.2 \
  git --pre-commit --staged --redact --no-banner --verbose
```

Now try to commit a fake key:

```bat
echo AWS_ACCESS_KEY_ID = "AKIAZ7Q3K5M2X8W4R6TB"> app\settings.py
echo DB_PASSWORD = "Tr0ub4dor-x7Qz9kLm2pW">> app\settings.py
git add app\settings.py
git commit -m "Add settings"
echo commit exit code: %ERRORLEVEL%
git log --oneline -1
```

My output (through Git for Windows, from cmd):

```
Finding:     ...WS_ACCESS_KEY_ID = "REDACTED"
RuleID:      aws-access-token
File:        app/settings.py
Line:        1
Fingerprint: app/settings.py:aws-access-token:1

Finding:     DB_PASSWORD = "REDACTED"
RuleID:      generic-api-key
File:        app/settings.py
Line:        2
Fingerprint: app/settings.py:generic-api-key:2

INF 1 commits scanned.
WRN leaks found: 2
commit exit code: 1
b52b511 Read credentials from the environment instead
```

The commit was **not** made: `git log` still shows the previous commit, and the file is still
staged.

> **The lesson's test line isn't caught.** The lesson appends
> `github_token = "demo-4f9a7c1e2b6d8035a1c4e7f90b2d6a38c7e1"`. With the hook working (LF),
> gitleaks 8.21.2 said `no leaks found` and the commit went through (exit 0): the stopword `demo`
> again, and it doesn't match the GitHub token format (`ghp_...`). A fake with the right shape,
> like the ones above, is caught.

| Piece | Meaning |
|---|---|
| `echo ...> FILE` / `echo ...>> FILE` | write / append a line (rule 6). The `"` are just characters going into the file |
| `gitleaks git --pre-commit --staged` | scan only the changes in the index (what this commit would contain) |
| bypass | `git commit --no-verify` skips all hooks. That's why CI scans again (Step 6) |

## Step 5. Config, baseline, ignore

Three ways to tell gitleaks "this one is OK". **Narrowest first.**

| Mechanism | Scope | Use for |
|---|---|---|
| `.gitleaksignore` (in the repo root) | **one finding**: `commit:file:rule:line` | an old leak that is already rotated; or a test fixture |
| `--baseline-path report.json` | every finding in an old report | adopting gitleaks on an old repo: report only *new* leaks |
| `[allowlist]` in `.gitleaks.toml` | a value (regex), path, or commit, **everywhere** | documented example values; generated files |

First, unstage the file from Step 4, so it doesn't get committed by accident:

```bat
cd /d %USERPROFILE%\scratch\secrets-demo
git restore --staged app\settings.py
del app\settings.py
```

**A baseline** (what Exercise 2 asks for). Save today's findings, then compare against them:

```bat
gitleaks detect --source . --redact --report-path gitleaks-baseline.json
gitleaks detect --source . --redact --baseline-path gitleaks-baseline.json
echo exit code: %ERRORLEVEL%
```

The first scan reports `leaks found: 4` (exit 1) and writes the report. The second, my output:

```
INF 3 commits scanned.
INF no leaks found
exit code: 0
```

**`.gitleaksignore`**, made from the JSON report:

```bat
for /f "tokens=2 delims=, " %a in ('findstr /c:"Fingerprint" gitleaks-baseline.json') do @echo %~a>> .gitleaksignore
type .gitleaksignore
gitleaks detect --source . --redact
echo exit code: %ERRORLEVEL%
```

My output:

```
31e40c791bf10bf7ba1c4f43ea23b50ebddd87de:app/config.py:aws-access-token:4
31e40c791bf10bf7ba1c4f43ea23b50ebddd87de:app/config.py:generic-api-key:5
31e40c791bf10bf7ba1c4f43ea23b50ebddd87de:app/config.py:generic-api-key:6
31e40c791bf10bf7ba1c4f43ea23b50ebddd87de:app/config.py:generic-api-key:7
INF 3 commits scanned.
INF no leaks found
exit code: 0
```

How the `for /f` line works. In the report, each finding has a line like
`  "Fingerprint": "31e40c...:app/config.py:aws-access-token:4",`

| Piece | Meaning |
|---|---|
| `findstr /c:"Fingerprint" FILE` | keep only the `"Fingerprint": ...` lines |
| `for /f ... in ('command') do ...` | run the command and loop over its output, one line at a time |
| `"tokens=2 delims=, "` | split each line at commas and spaces; take the 2nd piece: `"31e40c...:4"` |
| `%a` / `%~a` | the piece / the piece **without its quotes** |
| `@echo %~a>> .gitleaksignore` | append it to the file. `@` hides the command itself |

- **In a `.cmd` file, write `%%a` and `%%~a`** instead of `%a`: batch files double the `%`. Typed
  at the prompt, it's one `%`. (Bash would use `jq -r '.[].Fingerprint'`.)
- gitleaks reads `.gitleaksignore` from the scanned folder by itself, so this works through
  `build.sh secure` / `secure.cmd` too, which have no `--baseline-path` option. **Commit it**, so CI
  sees it too.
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

## Step 6. secure.cmd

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

[`cmd\secure.cmd`](cmd/secure.cmd) does the same in cmd: gitleaks in its container, trivy from
`trivy.exe` (or its container if trivy isn't installed), same flags, reports in `DIR\reports\`,
exit 1 on findings.

Use a fresh repo for this step, with the fake key **committed** (`--no-verify` skips the hook, as a
careless developer would):

```bat
cd /d %USERPROFILE%\scratch
seed-demo.cmd --target %USERPROFILE%\scratch\secure-demo
cd /d %USERPROFILE%\scratch\secure-demo
echo AWS_ACCESS_KEY_ID = "AKIAZ7Q3K5M2X8W4R6TB"> app\settings.py
echo DB_PASSWORD = "Tr0ub4dor-x7Qz9kLm2pW">> app\settings.py
git add app\settings.py
git commit -q --no-verify -m "Add settings"
secure.cmd --dir . --dry-run
secure.cmd --dir .
echo exit code: %ERRORLEVEL%
```

My dry run (paths shortened):

```
secure.cmd: dir=C:\Users\...\scratch\secure-demo reports=reports dry-run=1

==> gitleaks (git history)
+ docker run --rm -v "C:\Users\...\secure-demo:/repo" zricethezav/gitleaks:v8.21.2 detect --source /repo --redact --no-banner --exit-code 1 --report-format json --report-path /repo/reports/gitleaks.json

==> trivy fs (files on disk)
+ trivy fs --timeout 20m --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 --format json --output "C:\Users\...\secure-demo\reports\trivy-fs.json" "C:\Users\...\secure-demo"

==> done: secure succeeded
```

The real run ends with:

```
WRN leaks found: 2
...
secure.cmd: secure step found problems; see reports\gitleaks.json and reports\trivy-fs.json
exit code: 1
```

The first trivy run downloads its vulnerability database (about 150 MB, a few minutes); that's
why `secure.cmd` passes `--timeout 20m` (Day 11).

Now **fix the file** (read the values from the environment) and commit, then accept the old, rotated
finding:

```bat
echo import os> app\settings.py
echo AWS_ACCESS_KEY_ID = os.environ["AWS_ACCESS_KEY_ID"]>> app\settings.py
echo DB_PASSWORD = os.environ["DB_PASSWORD"]>> app\settings.py
git commit -q -am "Read settings from the environment"
secure.cmd --dir .
echo exit code: %ERRORLEVEL%
for /f "tokens=2 delims=, " %a in ('findstr /c:"Fingerprint" reports\gitleaks.json') do @echo %~a>> .gitleaksignore
secure.cmd --dir .
echo exit code: %ERRORLEVEL%
```

My results:

| State of the repo | gitleaks (history) | trivy (files) | `secure.cmd` exit |
|---|---|---|---|
| key in the last commit and in the file | leaks found: 2 | AWS key (secret) | **1** |
| file fixed to `os.environ[...]` and committed | leaks found: 2 (still in history) | 0 secrets | **1** |
| + `.gitleaksignore` with the two fingerprints | no leaks found | 0 secrets | **0** (`==> done: secure succeeded`) |

(The commit with the fix goes through the hook from Step 4 only if you installed it in this repo;
here there's no hook, so it just commits.)

| Piece | Meaning |
|---|---|
| `--dir DIR` | the repo to scan (default: the current folder) |
| `--dry-run` | print the commands, run nothing (like `build.sh --dry-run`) |
| `--severity LIST` | which trivy severities fail the build (default `HIGH,CRITICAL`) |
| `reports\gitleaks.json`, `reports\trivy-fs.json` | the machine-readable results CI keeps as artifacts |
| `%ERRORLEVEL%` | the script's exit code: 0 clean, 1 findings, 2 usage error |

Reading the gitleaks report in cmd: the useful fields, one per line:

```bat
findstr /c:"RuleID" /c:"\"File\"" /c:"StartLine" reports\gitleaks.json
```

```
  "StartLine": 1,
  "File": "app/settings.py",
  "RuleID": "aws-access-token",
  "StartLine": 2,
  "File": "app/settings.py",
  "RuleID": "generic-api-key",
```

`/c:` can be given several times: a line matching **any** of them is shown. `\"` is how `findstr`
writes a literal `"` inside its quoted search string (here: match `"File"` but not `"Fingerprint"`).

---

# Part D: Clean up

```bat
docker rmi leaky:1 notleaky:1
cd /d %USERPROFILE%
rmdir /s /q %USERPROFILE%\scratch\leaky
rmdir /s /q %USERPROFILE%\scratch\secrets-demo
rmdir /s /q %USERPROFILE%\scratch\secure-demo
```

`docker rmi` complains about `notleaky:1` if you didn't build it (homework 4); that's fine. `cd`
out first: Windows won't delete a folder that a Command Prompt is inside.

The demo repos were never pushed anywhere, so deleting the folders deletes the fake keys. (If a fake
key ever reaches a remote, treat it like a real one: Exercise 5.)

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `'gitleaks' is not recognized as an internal or external command` | the `cmd` folder isn't on `PATH` in this window | `set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day14\cmd` (Part A1), once per window |
| `gitleaks detect` says `no leaks found` on the course's demo repo | the course values contain `EXAMPLE` (allowlisted) or `demo` (stopword) | `seed-demo.cmd --realistic`, or fakes with a real shape and no stopwords (Step 3) |
| `echo exit code: %ERRORLEVEL%` always shows `0` (or the previous value) | written on the **same** line as the command | put it on its own line (rule 2) |
| Every commit fails: `env: can't execute 'bash\r': No such file or directory` | the hook has CRLF line endings (copied from the course folder, or from a checkout made before `.gitattributes` existed) | copy `heyjobs-labs\day14\hooks\pre-commit` (Step 4). If that one is CRLF too: in `heyjobs-labs`, `del day14\hooks\pre-commit` then `git checkout -- day14\hooks\pre-commit` |
| The hook prints `gitleaks not installed, skipping secret scan` and the commit goes through | the course hook, gitleaks only in Docker | use `heyjobs-labs\day14\hooks\pre-commit` (falls back to the container) |
| Hook: `docker: invalid reference format` or a path like `C:/Program Files/Git/repo` | Git's bash rewrote the `/repo` path | `export MSYS_NO_PATHCONV=1` (my hook does) |
| Hook or gitleaks: `Cannot connect to the Docker daemon` / `error during connect` | Docker Desktop not running | start it, wait for "Engine running" |
| `gitleaks`: `fatal: detected dubious ownership` | git refuses a repo owned by another user | the official image already sets `safe.directory=*`; with another image: `git config --global --add safe.directory *` inside it |
| gitleaks finds nothing you just changed | `detect` scans **commits**; the change isn't committed | `gitleaks detect --no-git --source .` (or `gitleaks dir .`) for files on disk |
| `docker inspect ... --format '{{json .Config.Env}}'` prints `'[...]'` or errors | single quotes aren't quotes in cmd | use double quotes (rule 5) |
| `%a was unexpected at this time.` | the `for /f` line is inside a `.cmd` file | use `%%a` / `%%~a` in batch files (Step 5) |
| `seed-demo.cmd: ... already exists; remove it first` | a previous run | `rmdir /s /q %USERPROFILE%\scratch\secrets-demo` |
| `The process cannot access the file because it is being used by another process` on `rmdir` | a Command Prompt (or Explorer) is inside that folder | `cd /d %USERPROFILE%` first |
| `secure.cmd` exit 1 although the file is fixed | the secret is still in **history** | rotate it, then add `.gitleaksignore` (Step 5); or rewrite history |
| `.gitleaksignore` has no effect | wrong place (must be the scanned repo's root) or fingerprint from a different commit | regenerate from the latest report |
| `trivy`: `context deadline exceeded` | the first run's database download took too long | `secure.cmd` already uses `--timeout 20m`; just run it again (the database is cached now) |
| `docker history ... \| findstr DB_PASSWORD` matches the *fixed* image | the CMD mentions the variable **name** | search for the **value** (`hunter2`) instead |

---

# Part F: Cheat sheet

```bat
rem once per Command Prompt window
set PATH=%PATH%;C:\Workspace\aiops-training\heyjobs-labs\day14\cmd

rem gitleaks in a container (run inside the repo)
gitleaks detect --source . --redact -v
gitleaks detect --no-git --source . --redact -v
gitleaks detect --source . --config gitleaks.toml --redact
gitleaks detect --source . --report-path base.json
gitleaks detect --source . --baseline-path base.json
for /f "tokens=2 delims=, " %a in ('findstr /c:"Fingerprint" base.json') do @echo %~a>> .gitleaksignore
echo exit code: %ERRORLEVEL%

rem trivy (Day 8)
trivy fs --scanners secret .
trivy fs --scanners vuln,secret --severity HIGH,CRITICAL --exit-code 1 .

rem the CI step
secure.cmd --dir REPO --dry-run
secure.cmd --dir REPO
echo exit code: %ERRORLEVEL%

rem the hook (LF endings come from heyjobs-labs\.gitattributes)
copy C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit .git\hooks\pre-commit

rem what's in an image
docker history --no-trunc IMAGE | findstr "PASSWORD TOKEN"
docker inspect IMAGE --format "{{json .Config.Env}}"
docker run --rm IMAGE env

rem demo repo
seed-demo.cmd --realistic
git log -p --all | findstr AKIA
```

| Bash | cmd |
|---|---|
| `NAME=value`, `$NAME` | `set NAME=value`, `%NAME%` |
| `$?` | `%ERRORLEVEL%` (on its own line) |
| `grep -E "A\|B"` | `findstr "A B"` |
| `cat FILE` | `type FILE` |
| `cp A B` | `copy A B` |
| `rm FILE` / `rm -rf DIR` | `del FILE` / `rmdir /s /q DIR` |
| `mkdir -p DIR` | `mkdir DIR` (creates parents too) |
| `cd DIR` | `cd /d DIR` |
| `$HOME` | `%USERPROFILE%` |
| `$(pwd)` | `%CD%` |
| `jq -r '.[].Fingerprint'` | `for /f "tokens=2 delims=, " %a in ('findstr /c:"Fingerprint" FILE') do @echo %~a` |

The PowerShell versions from before ([`secure.ps1`](secure.ps1), [`seed-demo.ps1`](seed-demo.ps1))
are still in this folder; the cmd scripts do the same job.
