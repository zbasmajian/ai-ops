# LEARNING — Agents and sandboxes (Day 30)

A reference for Day 30: **an agent is a loop that runs commands a model chose → anything it can
reach is at risk → sandbox by default-deny → skills are code → a different model reviews**.
Code lives in the Day 29 working copy (`$HOME\aidevex-work\...\ai-devex`). Written for future me.

---

## 0. Mental model

```
 untrusted text (issue, README, web page) ──▶ model ──▶ tool calls ──▶ SANDBOX
                                                                         │ reach = gateway + one repo, nothing else
                                                                         │ limits = cpu, memory, disk, time, money
                                                                         ▼
                                                 branch push ──▶ PR ──▶ other-vendor reviewer ──▶ human
```

Prompt injection can't be filtered reliably. So: **don't put secrets in reach, don't open the
network, put a ceiling on everything, and keep a human at the end.**

---

## 1. Sandbox Job checklist (`sandbox/good-job.yaml`)

| Setting | Blocks |
|---|---|
| `backoffLimit: 0` | silent paid retries |
| `activeDeadlineSeconds: 900` | an agent looping forever |
| `ttlSecondsAfterFinished: 600` | finished Jobs piling up |
| `automountServiceAccountToken: false` | talking to the Kubernetes API |
| `runAsNonRoot`, `runAsUser: 10001`, `seccompProfile: RuntimeDefault` | root in the container, rare syscalls |
| `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]` | setuid tricks, kernel capabilities |
| `readOnlyRootFilesystem: true` + `emptyDir` `/work` | changing its own tools; only scratch is writable |
| cpu / memory / ephemeral-storage limits | runaway builds, fork bombs, disk fill |
| `image: ...@sha256:` from our registry | moving tags, someone else's image |
| token via `secretKeyRef`, **per run**, one repo | long-lived keys in YAML/git |
| NetworkPolicy, `policyTypes: [Ingress, Egress]`, egress only to gateway + git | exfiltration, downloads |

Gaps the lint doesn't see: **no DNS egress rule** (names won't resolve), `podSelector` in `to:`
matches only the **same namespace** (needs `namespaceSelector` for `platform`), and NetworkPolicy
needs a CNI that enforces it (kindnet doesn't; Calico/Cilium do).

Never: `hostNetwork`, `privileged`, `hostPath`, `docker.sock` (= root on the node), `:latest`,
literal secrets in `env`.

---

## 2. Patterns by risk

container Job (shared kernel) → gVisor (user-space kernel) → microVM (Firecracker/Kata, needs
**KVM**) → hosted sandbox (Day 36). Pick by: hostile input? sensitive data? what can we operate?
On kind/Docker Desktop I can do containers (maybe gVisor), not microVMs.

Enforcement points: CI lint (`check_job.py`) + Pod Security Admission `restricted` + admission
policy (Kyverno/Gatekeeper, Day 15) for digests/signatures + NetworkPolicy + the orchestrator
that creates the per-run token and the Job.

---

## 3. Commands

```powershell
$AI = "$HOME\aidevex-work\day-29-ai-tools-foundations\ai-devex"; cd $AI; .\.venv\Scripts\Activate.ps1
python sandbox\check_job.py sandbox\good-job.yaml sandbox\bad-job.yaml     # bad: 13 ERROR + 4 warn, exit 1
python skills\check_skills.py skills\examples                              # bad-skill: 7 ERROR + 2 warn
python skills\check_skills.py <dir> --usage usage.jsonl --stale-days 90    # prune candidates
python -m pytest tests\test_sandbox.py tests\test_skills.py -q             # 8 passed
# break a manifest on a copy:
$t = (Get-Content sandbox\good-job.yaml -Raw) -replace 'a', 'b'; [IO.File]::WriteAllText("$env:TEMP\try-job.yaml", $t)
```

---

## 4. Skills registry

- `<name>/SKILL.md`, front matter `name` (= folder, lowercase-hyphens), `description` (≥ 40
  chars, says **what + "Use when ..."**), `owner`, `version`. ≤ 20 KB.
- CI rejects: secrets, `curl | sh`, "ignore previous instructions", "do not tell the user",
  `chmod 777`, `rm -rf /`, duplicates. Floor, not guarantee: a human reviews every skill.
- Prune: unused 90+ days (from gateway/agent logs) → candidate.

---

## 5. Gotchas

- **BOM kills front matter.** `Out-File -Encoding utf8` → `EF BB BF` → `ERROR no front matter`.
  `>` → UTF-16 → same or `UnicodeDecodeError`. Use `[IO.File]::WriteAllText` (tested both,
  2026-12-11).
- The course page's expected `bad-job.yaml` output is abbreviated; `captured-output.txt` is complete.
- Reviewer rule: different model **and** vendor (`vendor/` prefix) or `ValueError`.
- Day 10's DinD runner is `privileged`: OK for my own CI code, never for an agent.

---

## 6. Day 30 results

| What | Result |
|---|---|
| `check_job.py` good / bad | no errors / 13 ERROR + 4 warn (2026-12-11) |
| `check_skills.py` examples | bad-skill 7 ERROR + 2 warn, write-runbook ok |
| My own skill | `summarise-incident` ok (WriteAllText); BOM version → no front matter |
| Sandbox design (homework) | ... my company's patterns, diagram |
| Did I try a Job in the cluster? | ... (namespace, PSA label, what happened) |
