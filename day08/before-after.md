# Day 8 · Exercise 1 — Before and after

Scan the deliberately-vulnerable demo image and its hardened rebuild, HIGH and
CRITICAL only, and read *what changed* — not just the totals.

```bash
docker build -t vuln-demo:1.0 day-08-security-and-supply-chain/security/vulnerable
docker build -t vuln-demo:2.0 day-08-security-and-supply-chain/security/fixed
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:1.0
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:2.0
```

## Totals

| Image | Base image | Base OS | CRITICAL | HIGH | Total | OS-pkg findings | Python-pkg findings |
|---|---|---|---:|---:|---:|---:|---:|
| **vuln-demo:1.0** | `python:3.8-slim-buster` | Debian **10.13** (buster) | **4** | 52 | **56** | 42 | **14** |
| **vuln-demo:2.0** | `python:3.12-slim` | Debian **13.8** (trixie) | **0** | 54 | **54** | 54 | **0** |

> Scanned 2026-11-30 with Trivy 0.76.2 (trivy-db built the same day). Counts are
> point-in-time — they move as the CVE database and the distro's patch state change.

## Don't read the total — read where the findings live

The totals (56 → 54) look almost flat, and that is the trap this exercise exists to
expose. A raw count would score the hardening as a near-wash. It wasn't — look at the
*composition*:

- **Application dependencies: 14 → 0.** Every Python-package CVE is gone. In `1.0`
  these included both CRITICALs (`PyYAML CVE-2020-14343` / `CVE-2020-1747`, arbitrary
  code execution via `yaml.load`), `requests CVE-2018-18074` (leaks the `Authorization`
  header on an HTTPS→HTTP redirect), and a stack of urllib3 / setuptools issues. This is
  the part **we control**, and it went to zero.
- **CRITICALs: 4 → 0.** The two OS CRITICALs (`zlib1g CVE-2023-45853`,
  `libdb5.3 CVE-2019-8457`) cleared with the base-image upgrade; the two PyYAML
  CRITICALs cleared with the dependency upgrade.
- **OS HIGHs went *up*: 42 → 54.** This is the honest wrinkle. `python:3.12-slim` is
  built on **Debian 13 "trixie," a brand-new release**, so it carries a wave of
  freshly-disclosed 2026 CVEs in `util-linux`, `openssl`, `systemd`, `sqlite` — almost
  all marked **`affected`** or **`fix_deferred`** (no upstream patch exists yet). Debian
  10 "buster" is old and settled; its list is smaller and mostly `will_not_fix`.

**The takeaway:** "fewer total findings" is the wrong metric. The fix eliminated
everything that was *both fixable and in our control* (CRITICALs → 0, dependencies → 0).
The residual HIGHs in `2.0` are unpatched OS CVEs we can't fix today; they clear as
trixie matures. You have to read the report, not count it.

## The three changes that mattered most

1. **Base image `python:3.8-slim-buster` → `python:3.12-slim`** (Debian 10 → 13).
   Removed both OS CRITICALs and the entire buster CVE backlog. (It also *introduced*
   the new trixie HIGHs — a real trade-off, net-positive because it killed the
   criticals and the fixable debt.)
2. **Dependency upgrades** — flask `1.1.2→3.0.3`, requests `2.19.0→2.32.3`,
   pyyaml `5.3→6.0.2`, jinja2 `2.11.2→3.1.4` (plus the transitive urllib3 / werkzeug /
   setuptools bumps). Python-package findings **14 → 0**, including both app-side
   CRITICALs. The cleanest, most complete win.
3. **`USER 10001` (drop root).** Doesn't move the `trivy image` CVE count — it's what a
   `trivy config` scan flags — but it shrinks the blast radius: if the app *is*
   compromised, the attacker isn't root inside the container.

## Takeaways

- A vulnerability count is a headline, not a verdict. Sort by **severity**, by
  **fixable-or-not** (`Status: fixed` vs `affected`/`will_not_fix`/`fix_deferred`), and
  by **who owns the fix** (your dependency vs the distro).
- The biggest, most reliable wins are the ones you control: **upgrade your base image
  and your dependencies.** Those moved the criticals and the app-layer CVEs to zero.
- A newer base is safer in the ways that matter (fixable + critical), but the newest
  release can briefly carry the newest *unpatched* CVEs. That's expected, and it's why
  you re-scan on a schedule, not once.
