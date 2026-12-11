# Day 14 homework: answers, in detail

Assignments: `day-14-secrets-detection/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day14/`. **Fake secrets
only**; my demo repos live in `$HOME\scratch\`, outside every real repository.

Commands are **Windows PowerShell 5.1**, with the `gitleaks` helper from tutorial Part A:

```powershell
function gitleaks { docker run --rm -v "${PWD}:/repo" -w /repo zricethezav/gitleaks:v8.21.2 @args }
```

What I ran on 2026-12-11 (gitleaks 8.21.2, trivy 0.76.2): every gitleaks case below, inside the
gitleaks container on throwaway repositories (that day I didn't create git repositories on the
host); `secure.ps1` for real on such a repository; the leaky and the fixed image for real. Not run:
the hook through Git for Windows on the host (*expected (not run)* where marked).

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Seed it, hook blocks it | the blocked commit | ❌ yours to capture; my run below; hook: [`hooks/pre-commit`](hooks/pre-commit) |
| 2 | `secure` fails, then passes | three runs | ❌ yours to capture; my run below; [`secure.ps1`](secure.ps1) |
| 3 | False positive | config + proof | ❌ yours; my run + `narrow.toml` below |
| 4 | Recover and judge | fixed Dockerfile + proof | ✅ [`fixed-image/Dockerfile`](fixed-image/Dockerfile); my run below |
| 5 | Response plan | `leak-response.md` | model answer below |

---

## Exercise 1: Seed it and make the hook block it

> Seed a fake AWS-style key and a fake password into a new file in a scratch repo, install the
> pre-commit hook, and capture the blocked commit.

### Solution

```powershell
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\seed-demo.ps1                  # $HOME\scratch\secrets-demo (3 commits)
cd $HOME\scratch\secrets-demo

# the hook, with LF line endings (the course file is CRLF on Windows; see tutorial Step 4)
$h = (Get-Content -Raw C:\Workspace\aiops-training\heyjobs-labs\day14\hooks\pre-commit) -replace "`r`n", "`n"
[IO.File]::WriteAllText("$PWD\.git\hooks\pre-commit", $h)

# fake values with a REAL shape and no "demo"/"EXAMPLE" in them (else gitleaks ignores them)
Set-Content app\settings.py 'AWS_ACCESS_KEY_ID = "AKIAZ7Q3K5M2X8W4R6TB"'
Add-Content app\settings.py 'DB_PASSWORD = "Tr0ub4dor-x7Qz9kLm2pW"'
git add app\settings.py
git commit -m "Add settings" *> $HOME\scratch\blocked-commit.txt
"commit exit code: $LASTEXITCODE"
Get-Content $HOME\scratch\blocked-commit.txt
git log --oneline -1          # still the old commit: nothing was committed
```

`*> FILE` captures **everything** the hook printed (normal output and errors) as the transcript.

### Proof (my run, the hook logic in the gitleaks container)

```
Finding:     DB_PASSWORD = "REDACTED"
Secret:      REDACTED
RuleID:      generic-api-key
Entropy:     4.297080
File:        app/settings.py
Line:        2
Fingerprint: app/settings.py:generic-api-key:2

Finding:     ...WS_ACCESS_KEY_ID = "REDACTED"
Secret:      REDACTED
RuleID:      aws-access-token
Entropy:     4.121928
File:        app/settings.py
Line:        1
Fingerprint: app/settings.py:aws-access-token:1

INF 1 commits scanned.
INF scan completed in 7.67ms
WRN leaks found: 2
commit exit code: 1
```

### Things to notice

- **Pick the fake values carefully.** My first attempt used the lesson's line
  `github_token = "demo-4f9a7c1e2b6d8035a1c4e7f90b2d6a38c7e1"`: `no leaks found`, commit **exit 0**,
  it went straight in. gitleaks drops values containing stopwords like `demo`, and the course's
  `AKIAIOSFODNN7EXAMPLE` is AWS's documented example, allowlisted by design. A good test fake has
  the real format (`AKIA` + 16 capitals/digits) and no telltale words.
- **The course hook on Windows fails for a different reason:** with CRLF line endings, every commit
  stopped with `env: can't execute 'bash\r': No such file or directory`. A "blocked" commit is only
  proof if the output shows the *findings*.
- **The course hook lets commits through when gitleaks isn't on PATH** (it prints "skipping" and
  exits 0), which is exactly my setup (gitleaks in Docker). My hook uses the container instead,
  and refuses if neither is available.
- `git commit --no-verify` skips the hook. Exercise 2 starts from exactly that: a teammate without
  the hook.

---

## Exercise 2: `build.sh secure` fails, then passes

> Run `build.sh secure` against the seeded repo (it must fail with exit code 1). Fix it for the
> current tree by moving the value to an environment variable, and re-run: the history scan still
> fails, so add a baseline for the existing finding and re-run.

### Solution

`build.sh` is Bash; [`secure.ps1`](secure.ps1) runs the same two scanners with the same flags
(tutorial Step 6). First get the fake key into history, as someone without the hook would:

```powershell
cd $HOME\scratch\secrets-demo
git commit --no-verify -m "Add settings"            # the staged settings.py from Exercise 1

# run 1: must fail
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\secure.ps1 -Dir $HOME\scratch\secrets-demo; "run 1 exit code: $LASTEXITCODE"

# fix the CURRENT TREE: read the values from the environment
cd $HOME\scratch\secrets-demo
Set-Content app\settings.py 'import os'
Add-Content app\settings.py 'AWS_ACCESS_KEY_ID = os.environ["AWS_ACCESS_KEY_ID"]'
Add-Content app\settings.py 'DB_PASSWORD = os.environ["DB_PASSWORD"]'
git commit -am "Read settings from the environment"

# run 2: still fails (history)
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\secure.ps1 -Dir $HOME\scratch\secrets-demo; "run 2 exit code: $LASTEXITCODE"

# baseline: accept exactly the findings that are already there (after rotating them!)
cd $HOME\scratch\secrets-demo
(Get-Content -Raw reports\gitleaks.json | ConvertFrom-Json) | ForEach-Object { $_.Fingerprint } | Set-Content .gitleaksignore
git add .gitleaksignore; git commit -m "Accept the rotated leak in 4469602"

# run 3: passes
cd C:\Workspace\aiops-training
.\heyjobs-labs\day14\secure.ps1 -Dir $HOME\scratch\secrets-demo; "run 3 exit code: $LASTEXITCODE"
```

Why `.gitleaksignore` and not `--baseline-path`: `build.sh secure` (and `secure.ps1`) call gitleaks
with fixed flags; there's no way to pass a baseline. gitleaks reads `.gitleaksignore` from the repo
root by itself, so the same file works locally, in `build.sh` and in CI. A `--baseline-path` run
(by hand) works too:

```powershell
cd $HOME\scratch\secrets-demo
gitleaks detect --source . --redact --report-path gitleaks-baseline.json
gitleaks detect --source . --redact --baseline-path gitleaks-baseline.json; "exit code: $LASTEXITCODE"     # 0
```

### Proof (my run)

| Run | gitleaks (history) | trivy (files on disk) | exit |
|---|---|---|---|
| 1: key committed, file still has it | `leaks found: 2` (aws-access-token, generic-api-key in commit `4469602`) | AWS Access Key ID, CRITICAL (the same file content gave exactly this in my standalone `trivy fs --scanners secret` run) | **1** |
| 2: file fixed and committed | `leaks found: 2` (same commit, history) | 0 secrets | **1** |
| 3: + `.gitleaksignore` | `no leaks found` | 0 secrets | **0**, `==> done: secure succeeded` |

`.gitleaksignore` contained:

```
4469602bc4091668fe32c91e48706e9ae9437046:app/settings.py:aws-access-token:1
4469602bc4091668fe32c91e48706e9ae9437046:app/settings.py:generic-api-key:2
```

And the hand-made baseline: `with baseline exit code: 0`.

### Things to notice

- Run 2 is the lesson: **fixing the file doesn't fix the leak.** The value is in commit `4469602`
  in every clone.
- The ignore entries name **one commit, one file, one rule, one line**. A new commit with the same
  key is a new finding and fails the build again. Accepting the old finding is only honest **after
  rotating** the key (Exercise 5).
- If you seed with the course values instead, run 1 **passes** (exit 0): gitleaks and trivy both
  ignore `...EXAMPLE` and `demo` values. The exercise only "must fail" with realistic fakes.
- trivy's vulnerability part needs its database (downloaded on Day 8); the first run after a while
  updates it.

---

## Exercise 3: False positive

> Add a line to a test file containing `AKIAIOSFODNN7EXAMPLE` (if your gitleaks version reports
> it) and allow it narrowly in a config file with a comment explaining why. Prove an unrelated
> fake key is still caught.

### Solution

**gitleaks 8.21.2 does not report `AKIAIOSFODNN7EXAMPLE`**: it's AWS's documented example, on the
built-in allowlist. Checked:

```
tests/test_keys.py:  assert parse("AKIAIOSFODNN7EXAMPLE")
gitleaks dir tests  → EXAMPLE key exit code: 0
```

So I did the exercise with a test **fixture** that does look real (a fake key a test needs), which
is the real-world version of the problem. `tests/fixture_keys.py`:

```python
FIXTURE_KEY = "AKIATESTFIXTURE00001"
```

`narrow.toml` (for a real repo: name it `.gitleaks.toml` in the root, so gitleaks and `build.sh`
pick it up automatically):

```toml
title = "project gitleaks config"

[extend]
useDefault = true                  # keep ALL built-in rules

[allowlist]
# Why: tests/fixture_keys.py needs an AWS-shaped key to test the key parser. This exact value
# was invented for the test, never issued by AWS, and grants nothing. Allow THIS value only:
# no path wildcard, no rule disabled, so any other key in tests/ is still reported.
description = "the fake key used by tests/fixture_keys.py"
regexes = ['''AKIATESTFIXTURE00001''']
```

```powershell
cd $HOME\scratch\secrets-demo
gitleaks dir tests --redact -v; "exit code: $LASTEXITCODE"                              # 1: reported
gitleaks dir tests --config narrow.toml --redact; "exit code: $LASTEXITCODE"            # 0: allowed
Add-Content tests\fixture_keys.py 'OTHER = "AKIAQ4W7E2R9T5Y1U3IB"'
gitleaks dir tests --config narrow.toml --redact -v; "exit code: $LASTEXITCODE"         # 1: still caught
```

### Proof (my run)

```
gitleaks dir tests                     → RuleID: aws-access-token, File: tests/fixture_keys.py, Line: 1
                                         leaks found: 1, fixture key exit code: 1
gitleaks dir tests --config narrow     → allowlisted exit code: 0
+ OTHER = "AKIAQ4W7E2R9T5Y1U3IB"       → RuleID: aws-access-token, Line: 2
                                         leaks found: 1, unrelated key exit code: 1
```

### Things to notice

- **Narrow = an exact value.** The course's `gitleaks.toml` also allowlists `paths = ['''docs/.*''']`:
  a real key pasted into `docs/` would never be reported. A path allowlist is wide; use it only for
  generated files.
- The comment says **why** and **who it's for**: whoever reviews the config next year needs to know
  that removing it is safe once the test is gone.
- `gitleaks dir` (8.19+) scans files on disk; in git mode the fixture would have to be committed
  first.

---

## Exercise 4: Recover and judge

> Build the leaky image, recover the secret three ways, then write the corrected Dockerfile that
> reads the password at runtime (no ENV, no COPY .env). Prove with `docker history` and
> `docker run ... env` that the secret is gone.

### Solution

The three ways (tutorial Step 1): `docker history --no-trunc`, `docker run ... env` (or
`docker inspect ... .Config.Env`), and `docker run ... cat /app/.env`.

The fix, [`fixed-image/Dockerfile`](fixed-image/Dockerfile):

```dockerfile
FROM alpine:3.20
# no ENV DB_PASSWORD=..., no ARG API_TOKEN=..., no COPY .env
CMD ["sh", "-c", "if [ -n \"$DB_PASSWORD\" ] || [ -f /run/secrets/db_password ]; then echo the app started with a password; else echo the app started WITHOUT a password; fi; sleep 3600"]
```

```powershell
docker build -t notleaky:1 C:\Workspace\aiops-training\heyjobs-labs\day14\fixed-image
docker history --no-trunc notleaky:1 | Select-String 'hunter2|demo-token'          # nothing
docker inspect notleaky:1 --format '{{json .Config.Env}}'                          # only PATH
docker run --rm notleaky:1 env | Select-String DB_PASSWORD                         # nothing
# the value arrives at run time, from this window's environment:
$env:DB_PASSWORD = 'runtime-only-fake'
docker run --rm -e DB_PASSWORD notleaky:1 sh -c 'env | grep -c DB_PASSWORD'        # 1
Remove-Item Env:\DB_PASSWORD
```

`-e DB_PASSWORD` (no `=value`) passes the variable of that name from your environment into the
container, so the value never appears on the command line or in shell history.

### Proof (my run)

```
leaky:1
  history:  ARG API_TOKEN=demo-token-not-real / ENV DB_PASSWORD=hunter2-demo-only
  env:      DB_PASSWORD=hunter2-demo-only
  file:     API_TOKEN=demo-token-not-real
  inspect:  ["PATH=...","DB_PASSWORD=hunter2-demo-only"]
notleaky:1
  inspect:  ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]
  env without -e: 0 matches
  env with -e DB_PASSWORD: 1
```

### Things to notice

- Search the history for the **values** (`hunter2`, `demo-token`), not the name: my fixed image's
  CMD mentions `$DB_PASSWORD`, so `Select-String DB_PASSWORD` gives one harmless match.
- Deleting the file in a later step (`RUN rm /app/.env`) does **not** help: the earlier layer still
  contains it.
- If a **build** needs a secret (a private package index token), use BuildKit secrets
  (`RUN --mount=type=secret,id=token ...` + `docker build --secret id=token,env=TOKEN`): the value is
  available during that one step and never written to a layer.
- In Kubernetes the runtime value comes from a Secret as an env var or a file (Day 16, which also
  shows why the file is better: it can change without a restart).

---

## Exercise 5: Response plan

> Write `leak-response.md`: the exact first five actions if an AWS key is found in a public repo, in
> order, and why rotation comes before history cleanup.

### Model answer

1. **Deactivate the key now** (IAM → the user's access keys → *Deactivate*, or
   `aws iam update-access-key --access-key-id AKIA... --status Inactive`). Minutes count: bots scan
   public GitHub pushes continuously, and a key in a public repo should be assumed copied.
2. **Issue a replacement and deploy it** through the secret store (Day 16: OpenBao/ESO, or the
   cloud's secret manager), so the services the key belonged to keep working. Then **delete** the
   old key.
3. **Investigate what the key did**: CloudTrail for that access key ID from the moment of the push
   (and earlier: when was it first committed?), new IAM users/keys, unusual regions, EC2 instances
   (crypto-mining), S3 reads. Check billing. If anything was done with it, this is a security
   incident: escalate under the company's incident process.
4. **Find every copy and every other secret**: scan the full history of that repo and its forks
   (`gitleaks detect`), CI logs, built images, wikis/tickets where it was pasted. Rotate anything
   else that turns up.
5. **Clean up and prevent**: rewrite history (`git filter-repo`, or BFG), force-push, ask GitHub
   support to purge cached views, tell everyone to re-clone; add the pre-commit hook and CI scan
   (and GitHub push protection) so it can't happen the same way again; record it in a post-mortem.

**Why rotation comes before history cleanup:** the moment the commit was public, the key was
copied: by scanners, by forks, by anyone who cloned. Rewriting history removes *your* copy, not
theirs, and it takes hours (coordination, force-push, re-clones) while the key keeps working.
Deactivating takes one minute and makes every copy worthless. History cleanup only reduces
future exposure and noise. Doing it first wastes the most valuable minutes and can even destroy
evidence you need for step 3.

### Things to notice

- The order is: **stop the bleeding → keep the service running → assess damage → find the rest →
  clean up and prevent.**
- "It was a private repo" changes the urgency, not the order: everyone with read access, every CI
  system and every laptop clone has it.
- The same plan applies to a key baked into a pushed image (Exercise 4): rotate first, then delete
  the image tags and rebuild.
