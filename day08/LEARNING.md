# LEARNING — Vulnerabilities & the software supply chain (Day 8)

A reference for Day 8: **scan → read → fix → SBOM → sign/attest**. Scan images for known
CVEs (Trivy), read the report by severity and fixability, produce a Software Bill of
Materials (syft, two formats), and sign + attest an image so a consumer can prove it's
yours and unmodified (cosign). Companion to `day06/LEARNING.md` and `day07/LEARNING.md`.
Written for future me.

---

## 0. The tools (all installed via winget on Windows)

| Tool | winget id | Job |
|---|---|---|
| **Trivy** | `AquaSecurity.Trivy` | scan images / filesystems / IaC for CVEs + secrets |
| **syft** | `Anchore.Syft` | generate SBOMs (CycloneDX + SPDX) |
| **cosign** | `Sigstore.Cosign` | sign, attest, and verify images (Sigstore) |

```bash
winget install AquaSecurity.Trivy Anchore.Syft Sigstore.Cosign --accept-source-agreements --accept-package-agreements
```
Gotcha: winget installed cosign's launcher as `cosign-windows-amd64.exe`, not `cosign.exe`.
Copied it to `cosign.exe` in `…\WinGet\Links\` (already on PATH) so `cosign` just works.
A new shell is needed after install to pick up the updated PATH.

---

## 1. Trivy — scanning

```bash
trivy image --severity HIGH,CRITICAL --scanners vuln <image>     # CVEs in OS + language pkgs
trivy image <image>                                              # all severities (find the MEDIUMs)
trivy fs --scanners vuln,secret <dir>                            # deps + leaked secrets in source
trivy config <dir>                                               # IaC misconfig (root user, no limits)
trivy image --format json <image> > out.json                    # machine-readable, query with jq
```

- First run downloads the vuln DB (~140 MB) to a local cache; later scans reuse it. If the
  GCR mirror throttles, the download is slow but one-time.
- **Read the report, don't count it.** Three axes that matter more than the total:
  1. **Severity** — prefer code-execution over DoS.
  2. **Fixability** — `Status: fixed` (a fix exists) vs `affected` / `will_not_fix` /
     `fix_deferred` (nothing to upgrade to yet). A fixable MEDIUM can outrank an unfixable HIGH.
  3. **Ownership** — your dependency (you bump it) vs the distro (you rebuild the base).
- A **newer base can carry *more* unpatched CVEs** briefly: Debian 13 "trixie" showed a wave
  of freshly-disclosed 2026 CVEs with no fix yet, while old Debian 10 "buster" was smaller and
  settled. The newer base still won where it counts (criticals + fixable debt → 0). Re-scan on
  a schedule, not once.

---

## 2. SBOM — syft (two formats)

An **SBOM** (Software Bill of Materials) is a machine-readable inventory of every package +
version in an image. Attach it to a release; diff it between builds; scan it offline.

```bash
syft <ref> -o cyclonedx-json=sbom.cyclonedx.json     # OWASP format
syft <ref> -o spdx-json=sbom.spdx.json               # Linux Foundation format
```

Same facts, different field names — this is why you learn both:

| | CycloneDX | SPDX |
|---|---|---|
| package array | `.components[]` | `.packages[]` |
| version field | `.version` | `.versionInfo` |

```bash
jq -r '.components[] | select(.name=="flask") | .version'     sbom.cyclonedx.json   # 3.0.3
jq -r '.packages[]   | select(.name=="flask") | .versionInfo' sbom.spdx.json        # 3.0.3
```
Generate the SBOM against the image **digest**, not a tag, so it describes exact bytes.

Getting that digest (the bit I was lost on):
- A tag is a movable label; a digest (`sha256:…`) is a hash of the bytes. A local image only gets a
  shareable digest once it's **pushed to a registry**, which is why the lab starts a throwaway one:
  ```bash
  docker run -d -p 5001:5000 --name day08-registry registry:2   # registry on localhost:5001
  docker tag  hello-py-app:1.1 localhost:5001/hello-py-app:1.1  # name it for that registry
  docker push localhost:5001/hello-py-app:1.1                   # last line prints the digest
  REF=$(docker inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' localhost:5001/hello-py-app:1.1 | grep '^localhost:5001/')
  ```
- An image can have several recorded digests (one per registry it was pushed to): `grep` for the
  `localhost:5001/` one, don't just take the first. And this is **Git Bash** syntax: in
  PowerShell `REF=...` is "not recognized".
- My digest is not yours: never paste a hash from the notes. `REF` dies with the terminal, so
  re-run that last line in a new window; `echo "$REF"` to check.
- jq filter = a pipeline: `.components[]` (each item) `| select(.name=="flask")` (keep matches)
  `| .version` (pick a field); `-r` drops the quotes.
- `trivy sbom sbom.cyclonedx.json`: scan the inventory, not the image. Keep each release's
  SBOM and you can rescan old releases against new CVEs without pulling them.

---

## 3. cosign — sign, attest, verify

Signatures/attestations live in the registry next to the image, keyed by its **digest**.

```bash
cosign generate-key-pair                            # cosign.key (SECRET) + cosign.pub (shareable)
REF=localhost:5001/app@sha256:<digest>              # always a digest, never a tag
cosign sign   --key cosign.key --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
cosign attest --key cosign.key --type cyclonedx --predicate sbom.cyclonedx.json \
              --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
cosign verify             --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"
cosign verify-attestation --key cosign.pub --type cyclonedx --insecure-ignore-tlog --allow-insecure-registry "$REF"
```

- **`verify`** checks the image signature; **`verify-attestation`** checks a signed statement
  *about* the image (here, its SBOM).
- **The private key never gets committed.** Verifiers need only `cosign.pub` (no password).
- The password from `generate-key-pair` encrypts `cosign.key` on disk, so a leaked key file is
  useless without it. Feed it to cosign without leaving it in shell history:
  `read -rsp "cosign key password: " COSIGN_PASSWORD; echo; export COSIGN_PASSWORD`
  (`-s` hides typing, `-r` keeps backslashes, `export` lets cosign see it).
- The signature isn't a file I keep: `cosign sign` pushes it into the registry, next to the
  image, keyed by digest. `--key` = key-based signing (without it cosign goes "keyless" via a
  browser OIDC login).
- The signing-config trick in one line: cosign 3 wants to log every signature in the public
  Rekor log + get a public timestamp (TSA). For a `localhost` registry that makes no sense, and
  `--tlog-upload=false` is gone in v3, so I give it a config with those services deleted.

### cosign 3.x gotchas (all hit on Day 8)
1. **New bundle format needs a signing-config.** cosign 3.0+ defaults to it, which wants a
   Rekor transparency log. Offline/local → strip the transparency + timestamp services from
   the public config and pass `--signing-config`:
   ```bash
   curl -sSL https://raw.githubusercontent.com/sigstore/root-signing/refs/heads/main/targets/signing_config.v0.2.json \
     | jq 'del(.rekorTlogUrls)|del(.rekorTlogConfig)|del(.tsaUrls)|del(.tsaConfig)' > sc-no-tlog.json
   ```
2. **No BOM.** Write `sc-no-tlog.json` as UTF-8 **without a BOM** — PowerShell's `>` adds one
   and cosign's protobuf-JSON parser dies on it (`proto: syntax error (line 1:1)`). Use
   `[System.IO.File]::WriteAllText(path, text, (New-Object System.Text.UTF8Encoding $false))`.
3. **HTTP registry** → `--allow-insecure-registry` on every sign/attest/verify.
4. `generate-key-pair` still prompts for a password even with an empty `COSIGN_PASSWORD`;
   set a real (non-empty) value in the env var to run unattended.
5. `--insecure-ignore-tlog` on verify is only because we signed without Rekor; keep Rekor in
   production and drop the flag.

### Why signing by digest catches tampering
The signature binds to the **digest (the bytes)**, not the **tag (the name)**. Proof from the
lab: signed `sha256:e666d720…`, then repointed the `:1.1` tag at different bytes
(`sha256:f7ed320d…`). `cosign verify` **by tag** then failed with *"no signatures found"*
(exit 10) because the new digest is unsigned — while the original digest still verified
(exit 0). Move the tag all you want; you can't forge a valid signature for bytes you didn't sign.

---

## 4. Supply-chain mental model

```
 BUILD                     PUBLISH                         DEPLOY
 scan (trivy) ──► fix ──►  SBOM (syft) + sign/attest  ──►  verify (cosign) before admit
 CVEs, by sev/fix/owner    inventory + provenance          reject unsigned / tampered
```
The two reliable, high-leverage fixes are the cheap ones: **upgrade the base image and the
dependencies** (that drove this lab's criticals and app-layer CVEs to zero), then **slim the
base** (distroless/jlink) so you don't ship packages you can't be vulnerable through.

---

## 5. Day 8 results (point-in-time, scanned 2026-11-30, Trivy 0.76.2)

| Exercise | Result |
|---|---|
| **Ex1** `vuln-demo:1.0`→`2.0` | CRITICAL **4→0**, Python-pkg CVEs **14→0**; total 56→54 flat because the trixie base added fresh unpatched OS HIGHs. Read composition, not total. |
| **Ex2** own apps | `hello-py-app:1.1` 0 CRIT / 54 HIGH (worst: ncurses `CVE-2025-69720`, no fix). `hello-java-app:1.1` 0/0 HIGH, worst is `libexpat1 CVE-2026-118370` MEDIUM (**fixable**). Both fix = rebuild `--pull` + slim base. |
| **Ex3** SBOMs | CycloneDX + SPDX for `hello-py-app:1.1`; both report `flask 3.0.3`, `requests 2.32.3`. |
| **Ex4** sign/attest | signed + SBOM-attested by digest; verify PASS; altered tag → verify FAIL (`no signatures found`); original digest still PASS. |
