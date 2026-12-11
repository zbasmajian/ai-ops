# LEARNING: writing good docs, and keeping them true (Day 28)

A reference for Day 28: docs as code (Starlight in git, built and link-checked by CI, deployed as
an nginx image), the four Diátaxis types, runbooks and ADRs from templates, the docs gate, and
rules that keep AI-written docs honest. Written for future me, in PowerShell.

---

## 0. Tools

| Tool | How | Notes |
|---|---|---|
| Node + npm | installed (v26.13.0) | `npm ci` (exact lock file), `npm run dev / build / preview` |
| Starlight (Astro) | in the site's `package.json` | folder = sidebar group, file = page, front matter `title` required |
| `starlight-links-validator` | dev dependency | fails `npm run build` on a dead internal link or anchor |
| cspell | `npx --yes cspell@8 ...` | config `cspell.json`: project words, code ignored |
| docs gate | `tools/check-docs-touched.sh` (CI), my `heyjobs-labs\day28\check-docs-touched.ps1` (local) | 0 pass, 1 fail, 2 usage |
| Docker + kind | | `docs-site:1.0` image, `kind load`, `docs.localhost:8080` |

---

## 1. What to write: Diátaxis

| Type | Question | Signs it's this type |
|---|---|---|
| Tutorial | teach me | numbered steps from zero, explains as it goes, one happy path |
| How-to | how do I X? | goal in the title, assumes basics, steps + troubleshooting |
| Reference | what is X exactly? | tables, complete, dry, no story |
| Explanation | why? | context, trade-offs, history (ADRs live here) |

One type per page (`diataxis:` in front matter). Mixed page → split it and link between the parts.

---

## 2. Templates I'll reuse

- **README**: one sentence of purpose, owner/status/URL/links table, exact run + test commands,
  config table without secret values.
- **Runbook**: "Is it up?", symptom → cause → action → escalate table, routine tasks, dependencies,
  where incident notes go. For the person paged at 03:00. Secrets by **location**, never value.
- **ADR**: status/date/deciders, context (facts), decision ("We will ..."), consequences (incl. how
  to reverse), alternatives table. Immutable once accepted: supersede, don't edit.

---

## 3. Keeping docs true

```
 code change ──▶ docs change in the SAME PR ──▶ docs gate ──▶ build + link check ──▶ review ──▶ merge ──▶ image ──▶ cluster
                                                   │ waiver: commit trailer line "Docs: n/a <reason>"
 weekly: agent doc-sync (read-only) ──▶ an ISSUE, never a push
```

- Gate: code paths changed and no docs paths, no trailer → exit 1.
- The trailer must be **its own line**; "docs: n/a" inside a sentence doesn't count (tested).
- A `paths:` filter on the CI trigger can stop the gate from running on code-only PRs: no filter on
  the gate job.

---

## 4. Key commands (PowerShell 5.1)

```powershell
npm ci; npm run dev                                         # http://localhost:4321/
npm run build                                               # dist\ + link check
Set-Content src\content\docs\reference\x.md "---`ntitle: X`n---`n`nText.`n"       # NOT printf ... > (UTF-16)
.\check-docs-touched.ps1 main
git commit -m "Refactor" -m "Docs: n/a pure refactor"       # second -m = its own paragraph = a trailer line
docker build -f day-28-write-good-docs\docs-as-code\deploy\Dockerfile -t docs-site:1.0 .
kind load docker-image docs-site:1.0 --name ai-ops-training
kubectl -n docs set image deploy/docs nginx=docs-site:1.0
kubectl -n docs logs -l app=docs --tail 3 | ConvertFrom-Json
```

---

## 5. The docs image, why each choice

| Choice | Why |
|---|---|
| multi-stage: Node builds, nginx serves | no Node, npm or sources in the running image |
| link check inside `npm run build` | a broken link fails the image build too |
| `nginx-unprivileged`, UID 101, port 8080 | non-root, can't bind 80 |
| all temp paths + pid in `/tmp`, `emptyDir` there | `readOnlyRootFilesystem: true` works |
| JSON access log on stdout | `ConvertFrom-Json` / a collector parses it, no regex |
| `/_astro/` immutable 1 year, HTML `no-cache` | hashed assets never change; pages must update at once |
| NetworkPolicy egress `[]` | a static site calls nothing |
| `Dockerfile.dockerignore` with `day-*/` + `!day-28.../` | tiny build context from a huge repo |

---

## 6. Agents and docs

- Give the agent the **style guide** + `CLAUDE.md` rules: facts from the repo, "check the docs"
  instead of guessing, label un-run output, no secrets.
- `/doc-page` drafts, `/doc-review` follows it literally (no edits), `/doc-sync` reports drift
  from `git log`. A hook (`docs-lint.sh`) bounces secret-looking strings and TODO/TBD.
- What agents get wrong (Exercise 5): versions from memory, flags that don't exist in my version,
  paths from the wrong OS/shell (Bash on my Windows box), "it works" without running it.

---

## 7. Gotchas

1. `>` in Windows PowerShell 5.1 writes UTF-16: front matter breaks.
2. `bash x.sh` in PowerShell = WSL. Use a Linux container or a `.ps1` port.
3. `kubectl logs deploy/docs` shows ONE pod; `-l app=docs` shows all.
4. Image pinned by digest: the digest goes stale; refresh (Day 24).
5. `localhost:30500` in `docs.yaml` = Nexus, which I don't run: `kind load` + `set image`.

---

## 8. My results

| What | Result |
|---|---|
| PowerShell docs gate vs the course's 7 cases (agent run, 2026-12-11) | 7 of 7 ok |
| Site builds, pages count | ... |
| Broken link report (Exercise 2) | ... |
| Runbook written for (service) / where the reviewer got stuck | ... |
| ADRs written | ... |
| Agent mistakes found (Exercise 5) | 1. ... 2. ... 3. ... |
| Gate PRs: failing # ... / passing # ... | ... |
| Docs on `docs.localhost:8080`, Gatus green, 3 JSON log lines | ... |
| doc-sync findings (Exercise 8) | ... |
| What broke for me | ... |
