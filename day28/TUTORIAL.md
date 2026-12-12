# Day 28 tutorial: writing good docs (and keeping them true)

A step-by-step walkthrough you can do from zero. Every file is explained, every command says what
it does and what you should see. Homework solutions are in [`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md).
My reference notes are in [`LEARNING.md`](LEARNING.md).

## Purpose

Docs go stale for one reason: nothing breaks when they do. Today you treat documentation like code:
Markdown in git, built by a tool (Starlight), checked by CI (a link checker, a spell checker, a
**docs gate** that refuses code changes without doc changes), reviewed in pull requests and
deployed to the cluster like any other app. You also learn *what* to write: the four Diátaxis
types (tutorial, how-to, reference, explanation), runbooks for the person paged at 03:00, and ADRs
that record why a decision was made. Finally, AI agents: how to make them draft and review docs
without inventing flags and versions. In a company this is the difference between "ask Sam, he
knows" and a team that can be on call. Afterwards you can build and link-check a docs site, write
a runbook and ADRs from templates, wire the docs gate into a pull request, deploy the site at
`docs.localhost:8080` and give agents rules they actually follow.

Learning objectives:

- classify a page as tutorial, how-to, reference or explanation, and split mixed pages;
- run a Starlight site locally, add a page, and let the link checker fail the build on purpose;
- write a runbook and ADRs from the course templates, with no secrets in them;
- run and wire the docs gate (`check-docs-touched`) on pull requests;
- build the docs image (Node build, unprivileged nginx), run it on kind, monitor it with Gatus, read its JSON logs;
- use `/doc-page`, `/doc-review` and `/doc-sync` with an agent, and check what it got wrong.

**Checked on 2026-12-11** on Windows 10, Node v26.13.0, Docker Desktop, kind `ai-ops-training`.
**Really run today:** my PowerShell port of the docs gate, [`check-docs-touched.ps1`](check-docs-touched.ps1),
against the course's 7 test cases ([`test-check-docs-touched.ps1`](test-check-docs-touched.ps1):
**7 of 7 ok**); every file in `docs-as-code/` was read. **Not run** (marked *expected (not run)*):
`npm ci` / `npm run build` of the Starlight site, the docs image build, the deployment on the
cluster (the cluster and memory were shared with other work), and the agent commands.

**All commands are for Windows PowerShell 5.1.** Run them from the repo root
(`C:\Workspace\aiops-training`) unless a step says `cd`.

**Time:** about 2.5 hours. **Cost:** nothing (the agent exercises use whatever AI tool you have).

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. The style guide](#step-1-the-style-guide)
  - [Step 2. The Starlight site](#step-2-the-starlight-site)
  - [Step 3. Add a page](#step-3-add-a-page)
  - [Step 4. Build and link-check](#step-4-build-and-link-check)
  - [Step 5. Templates: README, runbook, ADRs](#step-5-templates)
  - [Step 6. The docs gate](#step-6-the-docs-gate)
  - [Step 7. CI for docs](#step-7-ci-for-docs)
  - [Step 8. AI agents that write docs](#step-8-ai-agents)
  - [Step 9. The docs image](#step-9-the-docs-image)
  - [Step 10. Deploy, monitor, read the logs](#step-10-deploy)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

- **Node.js** with npm: `Get-Command node` (I have v26.13.0). The site pins Astro 7 and Starlight
  0.42; the course's `build.sh` asks for Node ≥ 22.
- **git**, **Docker Desktop**, the kind cluster with Traefik on 8080 (Step 10).
- Day 21's **Gatus** for the docs check (optional; it isn't on my cluster right now).

## A1. Memory

Light day. `npm ci` and `astro build` use ~0.5–1 GB of laptop RAM while they run; the docs pods
request **32 Mi** each (limit 128 Mi), two replicas. If Appwrite (Day 26) or extra kind clusters
are running, stop them; the Forgejo runner only needs to be up for Exercise 6
(`kubectl -n platform scale deploy/forgejo-runner --replicas=1`).

## A2. The PowerShell rules for this day

| # | Rule | Why |
|---|---|---|
| 1 | Write files with `Set-Content` / `[IO.File]::WriteAllText`, not `printf ... >` | `>` in Windows PowerShell 5.1 writes **UTF-16**: Astro then reads the front matter as garbage |
| 2 | `` "`n" `` is a newline inside **double** quotes | `"---`ntitle: x"` = two lines; in single quotes it's literal |
| 3 | `.sh` scripts: run them in a Linux container, or use my `.ps1` ports | in PowerShell, `bash` starts **WSL**'s Bash (not Git Bash), which may not exist or may not see your Windows tools |
| 4 | `A; if ($?) { B }` instead of `A && B` | no `&&` in Windows PowerShell 5.1 |
| 5 | `npm` may be blocked as `npm.ps1` | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`, once |
| 6 | `curl.exe`, not `curl` | `curl` is `Invoke-WebRequest` |

---

# Part B: The ideas

## B1. Docs as code

| Code practice | For docs |
|---|---|
| lives in the repo, next to what it describes | `docs/` in the service repo; a change to behaviour updates the docs **in the same PR** |
| reviewed in pull requests | docs diffs are reviewed like code |
| CI fails on errors | link checker, spell checker, the docs gate |
| built and deployed | Starlight → static HTML → nginx image → cluster |
| has an owner | the team that owns the code |

## B2. Diátaxis: four kinds of pages

| Type | Answers | Reader | Example in the course |
|---|---|---|---|
| **Tutorial** | "teach me" | a beginner, learning by doing | my `TUTORIAL.md` files |
| **How-to** | "how do I do X?" | someone who knows the basics and has a task | `how-to/roll-back-a-deploy.md` |
| **Reference** | "what exactly is X?" | someone looking something up | `reference/service-reference.md`, `values.yaml` docs |
| **Explanation** | "why?" | someone building understanding | `start/why-docs-as-code.md`, ADRs |

The style guide rule: **one type per page**, named in the front matter (`diataxis: how-to`).
Mixed pages are the main reason docs are hard to use: the beginner drowns in reference tables, the
on-call engineer scrolls past the backstory.

## B3. The loop

```mermaid
flowchart LR
    A["Change code"] --> B["Change docs in the same PR"]
    B --> C["CI: docs gate"]
    C --> D["CI: build + link check"]
    D --> E["Review"]
    E --> F["Merge"]
    F --> G["Image built, deployed"]
```

Each box is a place a stale page gets caught.

---

# Part C: The walkthrough

## Step 1. The style guide

File: `day-28-write-good-docs/docs-as-code/style-guide.md`: one page that both humans and agents
read before writing. The rules that matter most:

| Section | Rule | Why |
|---|---|---|
| Voice | "you", present tense, active; no "simply", "just", "easy" | hype words make the reader feel stupid when it isn't easy |
| Voice | never claim a command was run when it wasn't; "check the docs" instead of inventing | the #1 failure of AI-written docs |
| Structure | one Diátaxis type per page | B2 |
| Mechanics | commands copy-pasteable, un-run output labelled "example output"; pin and date versions | the page can be trusted, and you know when it was true |
| Never | secrets, terminal screenshots, TODO/TBD on a merged page | name where a secret lives instead |
| Done | it builds, links pass, every command run or labelled, a newcomer can follow it | |

`cspell.json`: the spelling checker's config: `en,en-GB`, ignore code spans and fenced blocks, and
a project word list (`kubectl`, `Traefik`, `Forgejo`, ...).

## Step 2. The Starlight site

```powershell
cd C:\Workspace\aiops-training\day-28-write-good-docs\docs-as-code\starlight-site
npm ci
```

`npm ci` installs **exactly** the versions in `package-lock.json` (CI-style, deletes
`node_modules` first); `npm install` may update the lock file. Expected (not run): `added N packages`
after a minute or two.

The files:

| File | What it does |
|---|---|
| `package.json` | scripts `dev` / `build` / `preview` (all `astro ...`); dependencies Astro 7, Starlight 0.42, `astro-mermaid`, `mermaid`, `sharp` (images); dev dependency `starlight-links-validator` |
| `astro.config.mjs` | the site: `mermaid()` **before** `starlight()` (so ```` ```mermaid ```` blocks become diagrams); title, logo, favicon; `starlightLinksValidator({ errorOnLocalLinks: false })` (pages may show `http://localhost:...` URLs); a sidebar of three groups, each `autogenerate`d from a folder |
| `src/content.config.ts` | tells Astro the `docs` collection uses Starlight's loader and front-matter schema (`title` required, `description` optional ...) |
| `src/content/docs/index.mdx` | the splash home page (MDX = Markdown + components: `<Card>`, `<LinkCard>`) |
| `src/content/docs/start/`, `how-to/`, `reference/` | the pages; **folder = sidebar group**, file name = URL (`how-to/roll-back-a-deploy.md` → `/how-to/roll-back-a-deploy/`) |
| `src/styles/custom.css` | the course's colours |
| `tsconfig.json`, `.gitignore` | TypeScript settings; ignore `node_modules/`, `dist/`, `.astro/` |

```powershell
npm run dev          # leave running; Ctrl+C stops it
#  astro v7.x ready in 600 ms
#  Local   http://localhost:4321/                 ← the lesson's output
```

Open <http://localhost:4321/>. `dev` rebuilds on every save. It blocks the window: use a second one
for the next commands.

## Step 3. Add a page

```powershell
cd C:\Workspace\aiops-training\day-28-write-good-docs\docs-as-code\starlight-site
Set-Content src\content\docs\reference\my-first-page.md "---`ntitle: My first page`ndescription: A test page.`n---`n`nHello from docs-as-code.`n"
Get-Content src\content\docs\reference\my-first-page.md
```

| Piece | Meaning |
|---|---|
| `Set-Content FILE "text"` | write the file (Bash: `printf '...' > FILE`). Windows PowerShell 5.1 writes it in the system code page, which is fine for plain ASCII; **don't** use `>` (UTF-16, rule 1) |
| `` `n `` | a newline (only inside double quotes) |
| `---` ... `---` | **front matter**: YAML metadata. `title` becomes the H1 and the sidebar label |

It appears under **Reference** at <http://localhost:4321/reference/my-first-page/> without touching
any config (that's `autogenerate`). For non-ASCII text (é, ü, emoji) write UTF-8 without a BOM:
`[IO.File]::WriteAllText("$PWD\src\content\docs\reference\x.md", $text)`.

## Step 4. Build and link-check

```powershell
npm run build
#  ... [build] N page(s) built
#  ✓ All internal links are valid.            ← expected shape (not run)
Get-ChildItem dist -Name | Select-Object -First 10
```

`astro build` writes plain HTML/CSS/JS into `dist/`, and `starlight-links-validator` checks every
internal link **and anchor** (`/page/#heading`) against the pages that exist. Break one to see it
(Exercise 2):

```powershell
$f = 'src\content\docs\reference\service-reference.md'
(Get-Content $f) -replace '/how-to/roll-back-a-deploy/', '/how-to/roll-back-a-deploy-typo/' | Set-Content $f
npm run build
#  ✗ Found 1 invalid link in 1 file.
#  reference/service-reference/
#    - /how-to/roll-back-a-deploy-typo/ - invalid link        ← expected shape (not run)
#  exit code 1
```

Then fix it back (replace the other way round). A docs build that fails on a dead link is what
makes the link check a **gate** instead of a report nobody reads.

```powershell
npm run preview      # serves dist/ like production would (http://localhost:4321/)
```

## Step 5. Templates

`day-28-write-good-docs/docs-as-code/app-docs-template/` (the same files ship in Day 10's
`app-template/docs/`, so every new app from the golden path starts with them):

| File | Type | What to fill in |
|---|---|---|
| `README.md` | reference + quickstart | one sentence of purpose; owner, status, URL, links to runbook/architecture/ADRs; exact run/test commands; config table **without secret values** |
| `docs/runbook.md` | how-to (for incidents) | "Is it up?" (dashboard, alert, health checks, `kubectl` line); a symptom → cause → action → escalate table; routine tasks with exact steps; dependencies; where post-incident notes go |
| `docs/architecture.md` | explanation | context (and what it does *not* do), a Mermaid component diagram, data (what, where, how long, who reads), failure modes |
| `docs/api.md` | reference | auth, endpoints table, an example; generated reference where possible |
| `docs/adr/0000-template.md` | explanation | status, date, deciders; context, decision ("We will ..."), consequences (incl. cost of being wrong), alternatives |
| `docs/adr/0001-record-architecture-decisions.md` | | the ADR that says "we write ADRs": numbered, immutable once accepted, superseded not edited |

The runbook header says it best: *written for the person paged at 03:00 who has never seen this
service.*

Making a new app from the template: the course uses the Bash script
`day-10-local-platform/platform/platform new orders-api --dir ...`. In PowerShell, the same thing
(copy, then replace `__APP__` in text files):

```powershell
$name = 'orders-api'; $dest = "$env:TEMP\apps\$name"
New-Item -ItemType Directory -Force $dest | Out-Null
Copy-Item -Recurse C:\Workspace\aiops-training\day-10-local-platform\platform\app-template\* $dest
Copy-Item -Recurse C:\Workspace\aiops-training\day-10-local-platform\platform\app-template\.forgejo $dest -ErrorAction SilentlyContinue
Get-ChildItem $dest -Recurse -File -Include *.md, *.py, *.yaml, *.yml, *.json, Dockerfile | ForEach-Object {
  $text = [IO.File]::ReadAllText($_.FullName)
  if ($text.Contains('__APP__')) { [IO.File]::WriteAllText($_.FullName, $text.Replace('__APP__', $name)) }
}
"created $dest"; Get-ChildItem $dest\docs, $dest\docs\adr -Name
#  created ...\apps\orders-api
#  adr  api.md  architecture.md  runbook.md  /  0000-template.md  0001-record-architecture-decisions.md    ← expected (not run)
```

| Piece | Meaning |
|---|---|
| `Copy-Item -Recurse SRC\* DEST` | copy the template (`*` skips dot-folders, so `.forgejo` is copied separately) |
| `-Include *.md, ...` | only text files, like the script's `find -name` list |
| `[IO.File]::ReadAllText` / `WriteAllText` | read and write UTF-8 without adding a BOM (the script's `sed -i`) |

## Step 6. The docs gate

File: `tools/check-docs-touched.sh` (the course's, Bash; CI runs it). The logic:

1. Files changed between `BASE...HEAD` (default `origin/main`, else `HEAD~1`).
2. **Code** = paths matching `^(src|app|cmd|...|helm)/`, `\.(py|java|go|cs|ts|js|rs)$` or a
   `Dockerfile`, and not docs. **Docs** = `docs/`, `README`, `CHANGELOG`, `runbook.md`, `adr/`, any `.md`/`.mdx`.
3. Pass if no code changed, or docs changed too, or a commit has a trailer line
   **`Docs: n/a <reason>`** (a line on its own; the phrase inside prose doesn't count).
4. Otherwise exit 1 with the list of code files and how to fix it. Exit 2 = usage/git problem.

The escape hatch matters: a gate without a documented way out gets disabled; a waiver with a
reason is visible in review and in `git log`.

**On Windows:** [`check-docs-touched.ps1`](check-docs-touched.ps1) is my PowerShell port (same
regexes, same exit codes), and [`test-check-docs-touched.ps1`](test-check-docs-touched.ps1) runs
the course's 7 cases against it in throwaway repos under `$env:TEMP`:

```powershell
cd C:\Workspace\aiops-training\heyjobs-labs\day28
.\test-check-docs-touched.ps1
#  ok   code only fails
#  ok   code and docs passes
#  ok   docs only passes
#  ok   waiver trailer passes
#  ok   prose mention is not a waiver
#  ok   non-code change passes
#  ok   unknown ref is a usage error
#  passed=7 failed=0                         ← run on 2026-12-11 (7 of 7)
```

The course's own Bash test, in a throwaway Linux container instead of WSL (rule 3):

```powershell
cd C:\Workspace\aiops-training
docker run --rm -v "${PWD}:/repo:ro" -w /repo alpine:3.20 sh -c "apk add -q bash git && bash day-28-write-good-docs/docs-as-code/tests/test-check-docs-touched.sh"
#  ok   code only fails ... passed=7 failed=0        ← expected (not run)
```

| Piece | Meaning |
|---|---|
| `-v "${PWD}:/repo:ro"` | the repo, read-only (the test makes its repos in the container's `/tmp`) |
| `sh -c "apk add -q bash git && ..."` | install bash and git in the throwaway container, then run the test. `&&` is fine: it's Linux `sh` |

## Step 7. CI for docs

File: `docs-as-code/ci/docs.yaml` (copy to `.forgejo/workflows/docs.yaml`):

```yaml
on:
  pull_request:
    paths: ["docs/**", "**/*.md", "examples/**", ".forgejo/workflows/docs.yaml"]
  push: {branches: [main], paths: ["docs/**"]}
jobs:
  docs:
    runs-on: docker
    container: {image: nexus.platform.svc.cluster.local:5000/builder:1}   # the Day 13 builder image
    steps:
      - uses: actions/checkout@v4
        with: {fetch-depth: 0}                    # full history: the gate needs the base branch
      - name: Docs gate, build and link check
        env:
          DOCS_BASE: ${{ github.event_name == 'pull_request' && format('origin/{0}', github.base_ref) || '' }}
        run: build.sh docs                        # tools/build.sh "docs" step: the gate + the docs build
      - name: Spelling (cspell)
        run: npx --yes cspell@8 --no-progress "docs/src/**/*.{md,mdx}"
        continue-on-error: true                   # advisory first, blocking once the dictionary is tuned
```

Two things to notice: (1) the `paths:` filter on `pull_request` means a **code-only** PR doesn't
even start this workflow, so the gate never runs where it's needed most; for a required check,
run the gate job without a `paths` filter (Exercise 6 does). (2) It needs the `builder:1` image
from Nexus, which my lab doesn't have; Exercise 6 uses `node:20-bookworm` (the runner's default)
and calls the gate script directly.

`docs-freshness.yaml`: weekly (`cron: "0 6 * * 1"`), Claude Code in print mode (`claude -p`) with
**read-only** tools follows `doc-sync.md`, the report becomes an **issue** via the Forgejo API.
Never a push to main: an agent proposes, a human decides.

## Step 8. AI agents

`docs-as-code/ai/` holds the same rules in the formats tools read:

| File | Tool | Role |
|---|---|---|
| `CLAUDE.md` | Claude Code (project memory, read every session) | commands, the docs rules (same PR, `Docs: n/a` trailer, one type per page, label un-run output), boundaries |
| `claude/commands/doc-page.md` | `/doc-page <type> <topic>` | read the style guide + one page of the same type, grep facts from the code, draft, label un-run commands, build, report what was verified |
| `claude/commands/doc-review.md` | `/doc-review <file or branch>` | check type, secrets, runnable commands, plausible "I ran this", links, tone; **follow it literally** and report where it got stuck; no edits |
| `claude/commands/doc-sync.md` | `/doc-sync [path]` | from `git log --since="30 days ago"`, compare changed code with its docs, list each mismatch with evidence, fix only the unambiguous |
| `claude/agents/docs-writer.md` | a subagent | technical-writer persona with the same rules |
| `claude/skills/write-runbook/SKILL.md` | a skill | how to write a runbook from the template |
| `claude/hooks/docs-lint.sh` + `claude/settings.json` | a PostToolUse hook | after an Edit/Write to a `.md`, exit 2 (tell the agent to fix it) on secret-looking strings or TODO/TBD |
| `cursor-rules/docs.mdc` | Cursor | the same rules for files under `docs/` |

To use them in a repo of yours: copy `ai/CLAUDE.md` to the repo root and `ai/claude/*` to
`.claude/` (commands, agents, skills, hooks, settings). The hook is a Bash script: on Windows,
Claude Code runs hooks through a shell, so check how your installation runs `.sh` hooks (Git Bash
or WSL) or replace it with a PowerShell equivalent.

The rules that make agent docs usable: **facts from the repo, not from memory**; "check the docs"
instead of a guessed flag; label what wasn't run; and a human (or `/doc-review`) follows the page
literally before it's merged. Exercise 5 is about what still goes wrong.

## Step 9. The docs image

File: `docs-as-code/deploy/Dockerfile` (build context = the **repo root**):

```dockerfile
FROM node:22-alpine@sha256:... AS build                  # stage 1: build. Pinned by tag AND digest (refresh: Day 24)
WORKDIR /site
COPY day-28-.../starlight-site/package.json day-28-.../starlight-site/package-lock.json ./
RUN npm ci --no-audit --no-fund                           # cached layer until the lock file changes
COPY day-28-.../starlight-site/ .
RUN npm run build                                         # → /site/dist, and the link check: a broken link fails the IMAGE build

FROM nginxinc/nginx-unprivileged:1.30.6-alpine-slim@sha256:...   # stage 2: serve. Runs as UID 101, not root
COPY --chown=101:101 day-28-.../deploy/nginx.conf /etc/nginx/nginx.conf
COPY --from=build --chown=101:101 /site/dist /usr/share/nginx/html   # only the static files: no Node in the final image
EXPOSE 8080
USER 101
```

`Dockerfile.dockerignore` (BuildKit reads `<Dockerfile>.dockerignore` next to it): keep
`node_modules`, `dist`, `.astro`, `.git` and **every** `day-*/` folder out of the context, except
`!day-28-write-good-docs/docs-as-code/`. Without it the whole course repo is sent to the builder.

`deploy/nginx.conf`, the important lines:

```nginx
pid /tmp/nginx.pid;                       # every writable path under /tmp → read-only root filesystem works
log_format json escape=json '{"time":"$time_iso8601", ... "status":$status, ... "request_id":"$request_id"}';
access_log /dev/stdout json;              # one JSON object per request: a log collector parses it without regexes
server_tokens off;                        # don't advertise the nginx version
listen 8080;                              # unprivileged: can't bind 80
add_header X-Content-Type-Options "nosniff" always;     # + X-Frame-Options, Referrer-Policy
location = /healthz { access_log off; return 200 "ok\n"; }               # probes, not logged
location /_astro/ { add_header Cache-Control "public, max-age=31536000, immutable"; }   # hashed assets: cache forever
location / { add_header Cache-Control "no-cache"; try_files $uri $uri/ =404; }           # HTML: always revalidate
error_page 404 /404.html;
```

Build it:

```powershell
cd C:\Workspace\aiops-training
docker build -f day-28-write-good-docs\docs-as-code\deploy\Dockerfile -t docs-site:1.0 .
docker images docs-site:1.0
docker run --rm -d --name docs-test -p 18080:8080 docs-site:1.0
curl.exe -s http://localhost:18080/healthz          # ok
curl.exe -sI http://localhost:18080/ | Select-String 'Cache-Control|X-Content-Type'
docker logs docs-test --tail 2                      # JSON lines
docker rm -f docs-test
```

Expected (not run): the build pulls both base images (if a pinned digest no longer exists, the
pull fails: refresh it with `docker buildx imagetools inspect node:22-alpine`, Day 24), `npm ci`,
`astro build` with the link check, a final image of a few tens of MB.

## Step 10. Deploy

File: `docs-as-code/deploy/k8s/docs.yaml`:

| Object | Key settings |
|---|---|
| Namespace `docs` | `pod-security.kubernetes.io/enforce: restricted` |
| Deployment `docs` | 2 replicas; `runAsNonRoot`, UID/GID 101, `seccompProfile: RuntimeDefault`; image `localhost:30500/docs-site:1.0` (Nexus); readiness + liveness on `/healthz`; 32 Mi / 128 Mi; `readOnlyRootFilesystem`, no privilege escalation, all capabilities dropped; an `emptyDir` (64 Mi) at `/tmp` |
| Service `docs` | port 80 → `http` (8080) |
| IngressRoute `docs` | Traefik, `Host(\`docs.localhost\`)` on entry point `web` (comment: add Day 7's forward-auth for internal docs) |
| NetworkPolicy `docs-ingress-only` | ingress only to 8080; **egress: none** ("a static site calls nothing") |

My Nexus is at 0 and its EULA isn't accepted (Day 10), so I load the image into kind instead and
point the Deployment at it:

```powershell
kind load docker-image docs-site:1.0 --name ai-ops-training
kubectl apply -f day-28-write-good-docs\docs-as-code\deploy\k8s\docs.yaml
kubectl -n docs set image deploy/docs nginx=docs-site:1.0
kubectl -n docs rollout status deploy/docs
curl.exe -s http://docs.localhost:8080/healthz              # ok
Start-Process http://docs.localhost:8080/
```

| Line | What it does |
|---|---|
| `kind load docker-image` | copy the local image into the kind node, so no registry is needed |
| `set image deploy/docs nginx=docs-site:1.0` | change the container named `nginx` to the loaded tag (`IfNotPresent` is the default for a non-`latest` tag, so the kubelet uses the loaded copy) |

Note: with the restricted NetworkPolicy, `kubectl -n docs exec ... curl` to the outside fails by
design. Traefik → pod on 8080 is allowed (from anywhere: the comment says tighten it to the
Traefik namespace).

**Gatus** (Day 21): add `deploy/gatus-endpoint.yaml` under `endpoints:`: GET
`http://docs.docs.svc.cluster.local/healthz` every 30 s, healthy when `[STATUS] == 200` and
`[RESPONSE_TIME] < 300`.

**The JSON logs** (Exercise 7):

```powershell
1..3 | ForEach-Object { curl.exe -s -o NUL http://docs.localhost:8080/ }
kubectl -n docs logs deploy/docs --tail 3 | ConvertFrom-Json | Format-Table time, method, uri, status, bytes, request_time
#  time                      method uri status bytes request_time      ← expected shape (not run)
#  2026-12-..T..:..:..+00:00 GET    /   200    ....  0.000
```

`ConvertFrom-Json` parses each line into an object, which is exactly why the logs are JSON.
`kubectl logs deploy/docs` reads **one** pod of the two: to see both, `kubectl -n docs logs -l app=docs --tail 3`.

---

# Part D: Clean up

```powershell
kubectl delete namespace docs
docker rmi docs-site:1.0
cd C:\Workspace\aiops-training\day-28-write-good-docs\docs-as-code\starlight-site
Remove-Item src\content\docs\reference\my-first-page.md -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force node_modules, dist, .astro -ErrorAction SilentlyContinue
Remove-Item -Recurse -Force $env:TEMP\apps -ErrorAction SilentlyContinue
```

Check the course folder is back to how it was (`git status --short` in the course repo should show
nothing of yours; it isn't your repo).

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `npm.ps1 cannot be loaded because running scripts is disabled` | execution policy | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `npm ci`: `package.json and package-lock.json are not in sync` | the lock file was changed by `npm install` | restore it; use `npm ci` |
| new page missing / `title: Required` error | front matter missing or written as UTF-16 by `>` | `Set-Content` or `[IO.File]::WriteAllText`; `title:` between `---` lines |
| build fails `invalid link` | the link checker (on purpose) | fix the link or the anchor; links are site-relative: `/how-to/page/` |
| `bash: command not found` / WSL prompt when running `.sh` | `bash` in PowerShell = WSL | Linux container (Step 6) or the `.ps1` ports |
| docs gate: `unknown ref origin/main` | no remote ref fetched (CI: shallow clone) | `fetch-depth: 0`, or pass the base: `.\check-docs-touched.ps1 main` |
| gate passes a code-only PR in CI | the workflow's `paths:` filter skipped it | no `paths` filter on the gate job |
| `docker build`: `failed to resolve source metadata ... sha256:...` | pinned digest no longer exists | refresh the digest (Day 24) |
| docker build context huge / slow | `Dockerfile.dockerignore` not used (old builder) | Docker Desktop's BuildKit reads it; build from the repo root with `-f` |
| pods `ErrImagePull` for `localhost:30500/docs-site` | Nexus at 0 / EULA | `kind load` + `kubectl set image` (Step 10) |
| pod `CrashLoopBackOff`, nginx: `Read-only file system` | a write outside `/tmp` | keep the course `nginx.conf` (all temp paths in `/tmp`) and the `emptyDir` |
| `docs.localhost:8080` 404 | IngressRoute missing or Traefik CRDs not installed | `kubectl -n docs get ingressroute`; Day 7 |
| `ConvertFrom-Json` error on log lines | a non-JSON line (nginx error log goes to stderr in the same stream) | `kubectl logs ... \| Where-Object { $_ -like '{*' } \| ConvertFrom-Json` |

---

# Part F: Cheat sheet

```powershell
# site
cd day-28-write-good-docs\docs-as-code\starlight-site
npm ci; npm run dev                      # http://localhost:4321/
npm run build                            # dist\ + link check (fails on a dead link)
npx --yes cspell@8 --no-progress "src/**/*.{md,mdx}"
Set-Content src\content\docs\reference\x.md "---`ntitle: X`n---`n`nText.`n"

# gate (local, PowerShell port)
.\heyjobs-labs\day28\check-docs-touched.ps1 main     # 0 pass, 1 fail, 2 usage
git commit -m "Refactor" -m "Docs: n/a pure refactor, no behaviour change"     # the waiver trailer

# image + cluster
docker build -f day-28-write-good-docs\docs-as-code\deploy\Dockerfile -t docs-site:1.0 .
kind load docker-image docs-site:1.0 --name ai-ops-training
kubectl apply -f day-28-write-good-docs\docs-as-code\deploy\k8s\docs.yaml
kubectl -n docs set image deploy/docs nginx=docs-site:1.0
kubectl -n docs logs -l app=docs --tail 3 | ConvertFrom-Json

# agent drift report, by hand
git log --since="30 days ago" --name-only --format= | Where-Object { $_ } | Group-Object { ($_ -split '/')[0] } | Sort-Object Count -Descending
```
