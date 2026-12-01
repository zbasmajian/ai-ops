# Day 8 · Exercise 2 — Scan your own apps

Scan the two app images built back in Day 6 — `hello-py-app:1.1` and
`hello-java-app:1.1` — pick the worst finding for each, and say what I'd change.
**Nothing is changed here; this is triage only.**

```bash
trivy image --severity HIGH,CRITICAL --scanners vuln hello-py-app:1.1
trivy image --severity HIGH,CRITICAL --scanners vuln hello-java-app:1.1
# java had 0 HIGH/CRITICAL, so re-scanned all severities to find its worst:
trivy image --scanners vuln hello-java-app:1.1
```

## Results

| Image | Base OS | CRITICAL | HIGH | MEDIUM | LOW |
|---|---|---:|---:|---:|---:|
| **hello-py-app:1.1** | Debian 13.8 (trixie) | 0 | **54** | — | — |
| **hello-java-app:1.1** | Ubuntu (eclipse-temurin) | 0 | **0** | 154 | 12 |

Two very different shapes, and each teaches something.

## hello-py-app:1.1 — worst finding

**`ncurses` (libncursesw6 / ncurses-base / ncurses-bin) — `CVE-2025-69720`, HIGH** —
"buffer overflow may lead to arbitrary code execution." Installed `6.5+20250216-2`,
**Fixed Version: (none)** — status `affected`.

This is the worst because arbitrary-code-execution beats the DoS-class findings that make
up most of the other 53 HIGHs. But the important observation is that **almost all 54 HIGHs
have no fix available** — they're freshly-disclosed 2026 CVEs in the Debian 13 "trixie"
base (`util-linux`, `openssl`, `systemd`, `sqlite`, `ncurses`), nearly all marked
`affected` / `fix_deferred`. The base is new, so it's carrying the newest unpatched CVEs.

**What I'd change (not yet):**
- The one HIGH that *is* fixable today is `libzstd1 CVE-2026-124851` (fixed in
  `1.5.7+dfsg-1+deb13u1`) — a **rebuild on a current base digest** (`docker build --pull`)
  picks it up, and will also absorb trixie patches as they land. Re-scan weekly; the HIGH
  count will fall on its own as upstream ships fixes.
- Structurally, shrink the attack surface: move to a **slim/distroless Python base** so
  `util-linux`, `ncurses` and friends aren't even in the image — you can't be vulnerable to
  a package you don't ship.

## hello-java-app:1.1 — worst finding

Clean at HIGH/CRITICAL (0/0). Worst overall is **`libexpat1` — `CVE-2026-118370`
(and `CVE-2026-113351`), MEDIUM.** Installed `2.7.4-1ubuntu0.2`, **Fixed Version:
`2.7.4-1ubuntu0.3`** — status `fixed`.

Unlike the py app's worst, this one **has a fix available**, which makes it the most
actionable finding in the whole exercise even though it's only MEDIUM.

**What I'd change (not yet):**
- **Rebuild on the patched base** (`docker build --pull`, or bump the `eclipse-temurin`
  tag) to pull expat `…ubuntu0.3` and clear both expat CVEs plus whatever else apt has
  patched since the image was built.
- The image carries **154 MEDIUMs** because it ships a full Ubuntu userland behind the
  JRE. A **JRE-only / jlink / distroless-java** base (we already built a `hello-java:jlink`
  variant earlier) would cut most of that noise — same lesson as the py app: fewer
  packages, fewer findings.

## Takeaways

- "Worst finding" = **highest severity that is also exploitable in a way that matters**
  (prefer code-execution over DoS), with a tiebreak toward **findings that have a fix** —
  a fixable MEDIUM is more actionable than an unfixable HIGH.
- A clean HIGH/CRITICAL report (the java app) does **not** mean "no findings" — drop the
  severity filter and you'll usually find a pile of MEDIUMs. Scan at the severity your
  policy actually gates on.
- For both apps the single highest-leverage change is the same and costs almost nothing:
  **rebuild with `--pull` on a current base, then slim the base.** Most of these CVEs are
  OS packages you inherited, not code you wrote.
