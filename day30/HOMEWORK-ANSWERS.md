# Day 30 homework: answers, in detail

Assignment: `day-30-ai-agents-and-sandboxes/homework.md`. The walkthrough it builds on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day30/`.

One exercise in five parts: **design a sandbox for your company** in one to two pages with a
Mermaid diagram. It's a design document about *your* company, so the answer below is a **model
answer** using my lab platform (kind + Forgejo + Forgejo Runner from Day 10) as the "company", with
the places where your facts go marked `...`. Every claim is tagged the way the rubric asks:
**[documented]** (a project's docs say so), **[ran it]** (I ran it on 2026-12-11), **[assume]**
(my judgement, not tested). Nothing was applied to the cluster.

| Part | Deliverable | In this folder |
|---|---|---|
| 1–5 | `sandbox-design.md`, 1–2 pages, Mermaid diagram | ❌ none yet. Model answer below; copy, adapt, save as `sandbox-design.md` |

---

## How to do it

1. Write down your three repos for (a), (b), (c) by name, and what data each one touches.
2. Answer the three questions per repo (hostile input? sensitive data? what can we operate?) and
   pick a pattern (TUTORIAL Part B3).
3. For each sandbox, list **every** thing it can reach, and next to each the place where that is
   enforced and the test that proves it.
4. Draw it in Mermaid (renders in Forgejo/GitHub markdown).
5. Be honest about what you can't get (KVM on kind, a CNI that enforces NetworkPolicy...).

---

## Model answer

### 1. A pattern per repo

| Repo | Hostile input? | Sensitive data in reach? | We can operate | Pattern |
|---|---|---|---|---|
| (a) public open-source repo `...` | **yes**: anyone can open an issue or PR the agent reads | no (public code) | containers on our cluster; gVisor maybe **[assume]** | **gVisor container Job**, no secrets except a per-run token that can only push `ai/*` branches; if gVisor isn't available: hosted sandbox (Day 36) |
| (b) internal service repo `...` | low: employees write the issues, but dependencies' READMEs and web pages are still input | internal code, no customer data | containers | **container Job** exactly like `good-job.yaml` + PSA `restricted` |
| (c) repo processing customer data `...` | medium | **yes**: fixtures, logs, DB dumps can contain personal data | we **can't** run microVMs: kind on Docker Desktop has no KVM for Kata/Firecracker **[assume, documented requirement of Kata/Firecracker: KVM]** | **no autonomous agent** until we have microVM isolation or an approved hosted sandbox in our region; until then, agent on a developer laptop with approval per command, on synthetic data only |

Saying "no" for (c) is a valid design: the rubric rewards admitting what you can't get.

### 2. What each sandbox may reach, and how it's enforced

| Reach | (a) public | (b) internal | Enforced by | Tested by |
|---|---|---|---|---|
| Model gateway (port 8080) | yes, allow-listed cheap models only, budget $`...`/run | yes, budget $`...`/run | NetworkPolicy egress rule + gateway key per sandbox with a spend limit | `check_job.py` (egress rule exists) **[ran it]**; a probe pod that curls something else and must fail **[assume]** |
| Git server (Forgejo :3000) | yes | yes | NetworkPolicy egress rule | same |
| DNS (kube-dns :53) | yes | yes | NetworkPolicy rule (missing in the course's example!) | probe pod |
| Internet / package registries | **no** (dependencies are pre-baked into the image) | via our Nexus proxy only (Day 10) | default-deny egress; Nexus as the only allowed destination | probe pod |
| Kubernetes API | no | no | `automountServiceAccountToken: false` on pod + SA; PSA | `check_job.py` **[ran it]** |
| Host (node FS, docker.sock, host network) | no | no | PSA `restricted` rejects hostPath/hostNetwork/privileged **[documented]** | `check_job.py` + `kubectl apply --dry-run=server` in a PSA namespace |
| Secrets | **one per-run token** only | same | Secret created by the orchestrator, mounted via `secretKeyRef` | `check_job.py` flags literal secrets **[ran it]** |
| Repos | only this repo, only push to `ai/<run-id>` | same | token scope + branch protection on `main` (no direct push, PR + review required) | try `git push origin main` from the sandbox: must be rejected |

**The per-run token:** a Forgejo access token created for the run's bot user just before the Job
starts, name `agent-run-<id>`, scope `write:repository` on **one** repository (the bot user is a
collaborator only there), deleted when the Job ends or after `activeDeadlineSeconds` + 5 min,
whichever comes first. Branch protection makes sure it can only push `ai/*` branches and open PRs,
never merge. (Forgejo tokens are per user with scopes, not per repo, **[documented]**; that's why
the bot user's repo membership does the per-repo part.)

### 3. Start, watch, kill

```mermaid
flowchart LR
  A[Alert / issue label 'ai-fix'] --> T[Temporal workflow<br/>one per agent run]
  T -->|activity 1| K1[create bot token<br/>scope: 1 repo]
  T -->|activity 2| J[k8s Job agent-run-ID<br/>ns agents, PSA restricted<br/>deadline 900s, backoff 0]
  J -->|egress allowed| G[LLM gateway<br/>budget per run]
  J -->|egress allowed| F[Forgejo :3000<br/>push ai/* only]
  J -.-x|denied| X[internet, k8s API, host, other namespaces]
  T -->|activity 3: watch| J
  T -->|activity 4| K2[delete token + Job]
  F --> R[PR: other-vendor reviewer] --> H[human merge]
```

- **Start:** a Temporal workflow (Day 27) per run. Activities: create token → create Job → wait →
  collect result → delete token. Temporal gives retries per activity, timeouts and a history.
- **Watch:** the activity polls the Job status and streams the pod log into the run record; the
  gateway reports spend per run key; a workflow timer fires at the deadline.
- **Kill:** three independent stops, so no single failure leaves an agent running:
  1. `activeDeadlineSeconds` (Kubernetes kills the pod, even if everything else is down),
  2. the gateway budget (the run key stops working at $`...`),
  3. the workflow's own timer → `kubectl delete job` and token revoke.
  A manual kill switch: label `agents-paused=true` on the namespace, checked by the workflow, plus
  `kubectl delete jobs -n agents --all` in the runbook.
- **If the orchestrator dies:** the Job still ends at its deadline and is deleted by its TTL; the
  token is still valid until revoked, so a **separate CronJob** revokes every `agent-run-*` token
  older than 30 minutes. When Temporal comes back, the workflow resumes from its history and
  cleans up. **[assume: designed, not built]**

### 4. Five ways it could still fail

| # | Failure | Detection or limit |
|---|---|---|
| 1 | **Exfiltration through an allowed channel**: the agent writes secrets/code into a PR description or a gateway prompt | there are no secrets in reach (by design); the PR is reviewed; secret scanning (Day 14) on every PR and on the gateway's request log |
| 2 | **Container escape** via a kernel bug (shared kernel) | patch nodes (Day 23); gVisor for hostile input; seccomp + no caps reduce the surface. Residual risk: accepted for (b), not for (c) |
| 3 | **NetworkPolicy not enforced** (wrong CNI, a typo in a label) | a probe Job in CI after every cluster change that tries to reach the internet and must fail; alert if it succeeds |
| 4 | **Cost runaway**: loops of model calls, retries | per-run gateway budget, `backoffLimit: 0`, deadline; daily spend alert per team |
| 5 | **A malicious or poisoned skill / base image** | skills CI (`check_skills.py` + more, part 5), human review; images by digest from our registry, signed (Day 8), admission policy rejects unsigned |
| (+) | the agent produces a plausible but wrong fix | tests + coverage measured (Day 32), other-vendor reviewer, human gate; track `reworked` / `escaped_defect` (Day 29) |

Residual risk stated honestly: with containers we accept a shared-kernel risk for internal repos;
we don't have a tested NetworkPolicy setup yet **[assume: check Day 6's CNI]**; none of this was
run end to end.

### 5. Skills registry for the team

- **Where:** one git repo `agent-skills`, one folder per skill, CODEOWNERS per folder.
- **Owners:** every skill has `owner:` (a team, not a person who might leave) and `version:`
  (semver; breaking changes to steps = major).
- **Review:** PR + review by the owner team **and** one security-minded reviewer for anything that
  runs commands; no self-merge.
- **Prune policy:** monthly job runs `check_skills.py --usage <last 90 days from gateway logs>
  --stale-days 90`; prune candidates get an issue assigned to the owner; no answer in 14 days →
  archived. Usage data comes from the harness logging which skill it loaded.
- **Supply chain:** no skills from public marketplaces without copying them into our repo and
  reviewing them; scripts referenced by a skill live in the same repo, pinned; no downloads at run
  time.
- **CI checks beyond `check_skills.py`:**
  1. the Day 14 secret scanner (gitleaks/trufflehog) over the whole repo,
  2. a link checker: referenced templates/scripts exist,
  3. shellcheck on any scripts, and a ban on network commands (`curl`, `wget`, `Invoke-WebRequest`) in them,
  4. a token budget: each SKILL.md under N tokens (counted, not bytes),
  5. a "trigger eval": 10 example tasks per skill, check the harness picks the right skill
     (Day 31's eval harness),
  6. CODEOWNERS present for every new folder.

### Things to notice

- Each control has an **enforcement point** *and* a **test**. A control without a test is a hope.
- The per-run token is the most important single design choice: it makes "what can a hijacked
  agent do" small and short-lived.
- Separate what you ran (the lints), what's documented (PSA, KVM requirement) and what you assume
  (the whole orchestration). The rubric scores exactly that.
