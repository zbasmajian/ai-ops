# Day 8 homework: answers, in detail

Assignments: `day-08-security-and-supply-chain/homework.md`. The walkthrough they build on:
[`TUTORIAL.md`](TUTORIAL.md). All files mentioned are in `heyjobs-labs/day08/`. Run every command
from the repo root, in Git Bash.

Tools: Trivy, Syft, cosign, jq (tutorial Part A). Images from Day 6: `hello-py-app:1.1`,
`hello-java-app:1.1`.

All four deliverables exist from my first pass (2026-11-30, Trivy 0.76.2, cosign v3.1.6), with real
output. I re-ran the Exercise 1 scans on 2026-12-08 and got the same totals.

| # | Exercise | Deliverable | In this folder |
|---|---|---|---|
| 1 | Before and after | `before-after.md` | ✅ |
| 2 | Scan your own apps | `scan.md` | ✅ |
| 3 | Two SBOMs | `sbom.md` (+ the SBOM files) | ✅ (`security/sbom.*.json` not committed; see Exercise 3) |
| 4 | Signed and attested | `sign.md` | ✅ (+ `security/cosign.pub`, `security/sc-no-tlog.json`) |

---

## Exercise 1: Before and after

> Scan `vuln-demo:1.0` and `vuln-demo:2.0` (HIGH and CRITICAL). Write `before-after.md` with both
> totals, the base images, and the three changes that mattered most.

### Solution

```bash
docker build -t vuln-demo:1.0 day-08-security-and-supply-chain/security/vulnerable
docker build -t vuln-demo:2.0 day-08-security-and-supply-chain/security/fixed
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:1.0
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:2.0
```

### Proof (re-run 2026-12-08)

```
vuln-demo:1.0 (debian 10.13)      Total: 42 (HIGH: 40, CRITICAL: 2)
Python (python-pkg)               Total: 14 (HIGH: 12, CRITICAL: 2)
vuln-demo:2.0 (debian 13.8)       Total: 54 (HIGH: 54, CRITICAL: 0)
                                  (no Python section: 0 findings)
```

| Image | Base | CRITICAL | HIGH | Total | in OS | in Python deps |
|---|---|---:|---:|---:|---:|---:|
| vuln-demo:1.0 | `python:3.8-slim-buster` (Debian 10.13) | 4 | 52 | 56 | 42 | 14 |
| vuln-demo:2.0 | `python:3.12-slim` (Debian 13.8) | 0 | 54 | 54 | 54 | 0 |

### The three changes that mattered most: model answer (as in my `before-after.md`)

1. **Base image `python:3.8-slim-buster` → `python:3.12-slim`** (Debian 10 → 13): removed both OS
   CRITICALs (`zlib1g CVE-2023-45853`, `libdb5.3 CVE-2019-8457`, both `will_not_fix` on the
   end-of-life buster) and the whole buster backlog.
2. **Dependency upgrades** (flask 1.1.2→3.0.3, requests 2.19.0→2.32.3, pyyaml 5.3→6.0.2,
   jinja2 2.11.2→3.1.4): Python findings 14 → 0, including both PyYAML CRITICALs (arbitrary code
   execution through `yaml.load`).
3. **`USER 10001`**: no effect on the CVE count, but the process no longer runs as root, so an
   exploit gets an unprivileged user. `trivy config` / Kubernetes policies check this, not
   `trivy image`.

**Why 56 → 54 is a success:** the total hides the composition. Everything that was both fixable
and ours is gone (CRITICALs 4 → 0, dependencies 14 → 0). The remaining 54 OS HIGHs are new Debian
13 CVEs with no fix yet (`affected`/`fix_deferred`); they fall on their own with
`docker build --pull` as Debian patches land. Add `--ignore-unfixed` to see only what you can act
on today:

```bash
trivy image --severity HIGH,CRITICAL --scanners vuln --ignore-unfixed vuln-demo:2.0
```

---

## Exercise 2: Scan your own apps

> Scan `hello-py-app:1.1` and `hello-java-app:1.1`. Pick the worst finding for each and write what
> you would change. Don't change anything yet.

### Solution

```bash
trivy image --severity HIGH,CRITICAL --scanners vuln hello-py-app:1.1
trivy image --severity HIGH,CRITICAL --scanners vuln hello-java-app:1.1
trivy image --scanners vuln hello-java-app:1.1          # Java is clean at HIGH+: look at all levels
```

### Proof (my `scan.md`)

| Image | Base OS | CRITICAL | HIGH | MEDIUM | LOW |
|---|---|---:|---:|---:|---:|
| hello-py-app:1.1 | Debian 13.8 | 0 | 54 | – | – |
| hello-java-app:1.1 | Ubuntu (eclipse-temurin) | 0 | 0 | 154 | 12 |

### Worst finding and what to change: model answer

**hello-py-app:1.1: `ncurses` CVE-2025-69720, HIGH** ("buffer overflow may lead to arbitrary code
execution"), status `affected`, **no fixed version**. Worst because code execution beats the
denial-of-service class that makes up most of the other HIGHs. What I'd change:
- now: `docker build --pull` (picks up the one HIGH that *is* fixed, `libzstd1`, and every Debian
  patch since) and re-scan on a schedule;
- structurally: a smaller base (`python:3.12-slim` already is; next is a distroless Python or a
  multi-stage build that copies only the venv), so `ncurses`, `util-linux` and friends aren't
  shipped at all. You can't be vulnerable through a package you don't have.

**hello-java-app:1.1: `libexpat1` CVE-2026-118370 (and CVE-2026-113351), MEDIUM**, status
`fixed` in `2.7.4-1ubuntu0.3`. Not the highest severity in the world, but the most actionable: a
fix exists. What I'd change:
- now: rebuild with `--pull` on the current `eclipse-temurin:21-jre`;
- structurally: a JRE built with jlink on a minimal base, or `gcr.io/distroless/java21`, to drop
  most of the 154 MEDIUMs that come with a full Ubuntu userland (Day 2's `hello-java:jlink` was the
  first step).

### Things to notice

- "Worst" = severity × exploitability × fixability. A fixable MEDIUM can outrank an unfixable
  HIGH for *today's* work list; the unfixable HIGH goes on a watch list.
- A clean HIGH/CRITICAL report isn't a clean image: always know what your policy gates on.
- Neither worst finding is in code we wrote. Base images are where most findings come from.

---

## Exercise 3: Two SBOMs

> Generate CycloneDX and SPDX SBOMs for one app and answer, with `jq`, "which version of
> `<package>` is inside?" from each.

### Solution

```bash
docker run -d -p 5001:5000 --name day08-registry registry:2
docker tag hello-py-app:1.1 localhost:5001/hello-py-app:1.1 && docker push localhost:5001/hello-py-app:1.1
REF=localhost:5001/hello-py-app@sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
syft "$REF" -o cyclonedx-json=security/sbom.cyclonedx.json -o spdx-json=security/sbom.spdx.json

jq -r '.components[] | select(.name=="flask") | .version'     security/sbom.cyclonedx.json
jq -r '.packages[]   | select(.name=="flask") | .versionInfo' security/sbom.spdx.json
```

(Without a registry: `syft docker:hello-py-app:1.1 -o ...` reads from the local Docker daemon. The
digest form is better because the SBOM then names exact bytes.)

### Proof (my `sbom.md`)

```
flask     CycloneDX .components[].version     → 3.0.3     SPDX .packages[].versionInfo → 3.0.3
requests  CycloneDX                           → 2.32.3    SPDX                         → 2.32.3
```

### Useful extra queries

```bash
jq '.components | length' security/sbom.cyclonedx.json                         # how many components
jq -r '.components[] | select(.purl|test("^pkg:pypi")) | "\(.name) \(.version)"' security/sbom.cyclonedx.json   # Python only
jq -r '.components[] | select(.name|test("openssl")) | "\(.name) \(.version)"'   security/sbom.cyclonedx.json   # an OS package
jq -r '.packages[] | select(.name=="flask") | .externalRefs[] | select(.referenceType=="purl") | .referenceLocator' security/sbom.spdx.json
#  pkg:pypi/flask@3.0.3
```

### Things to notice

- Same facts, different schema: `.components[].version` vs `.packages[].versionInfo`. Tools ask
  for one or the other; Syft makes both from one scan.
- `security/sbom.cyclonedx.json` (~400 KB) and `security/sbom.spdx.json` (~1.1 MB) are untracked
  in this repo. Either commit them once as evidence, or add `security/sbom.*.json` to `.gitignore`
  and regenerate on demand. They're build outputs, reproducible from the digest.

---

## Exercise 4: Signed and attested

> Sign an app image by digest, attach its SBOM, and capture a successful verify and a failed verify
> (after altering the image).

### Solution

```bash
cosign generate-key-pair                                         # cosign.key stays OUT of git
curl -sSL https://raw.githubusercontent.com/sigstore/root-signing/refs/heads/main/targets/signing_config.v0.2.json \
  | jq 'del(.rekorTlogUrls) | del(.rekorTlogConfig) | del(.tsaUrls) | del(.tsaConfig)' > security/sc-no-tlog.json
read -rsp "key password: " COSIGN_PASSWORD; echo; export COSIGN_PASSWORD

cosign sign   --key cosign.key --signing-config security/sc-no-tlog.json --allow-insecure-registry --yes "$REF"
cosign attest --key cosign.key --type cyclonedx --predicate security/sbom.cyclonedx.json \
              --signing-config security/sc-no-tlog.json --allow-insecure-registry --yes "$REF"

cosign verify             --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"; echo "exit $?"
cosign verify-attestation --key cosign.pub --type cyclonedx --insecure-ignore-tlog --allow-insecure-registry "$REF"; echo "exit $?"

# alter: point the tag at other bytes
docker tag hello-go-api:1.0 localhost:5001/hello-py-app:1.1 && docker push localhost:5001/hello-py-app:1.1
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry localhost:5001/hello-py-app:1.1; echo "exit $?"
```

### Proof (my `sign.md`)

```
verify             (by digest)       → exit 0   [{"critical":{"identity":{"docker-reference":"localhost:5001/hello-py-app@sha256:e666d720…"},
                                                   "image":{"docker-manifest-digest":"sha256:e666d720…"}, ...}]
verify-attestation (by digest)       → exit 0
verify (tag moved to sha256:f7ed320d…) → Error: no signatures found   exit 10
verify (original digest again)       → exit 0
```

### Explanation: model answer

The signature is computed over the image's **digest** and stored in the registry under that
digest. Moving the tag `:1.1` to another image doesn't touch the signature; it just makes the tag
resolve to a digest that has none, so `verify` says "no signatures found". The original digest
still verifies. Changing even one byte of an image changes its digest, so a signature can't be
carried over to altered content. That's why you sign by digest, deploy by digest, and verify before
running.

### Things to notice

- **cosign 3.x** needed a signing config without Rekor/TSA for offline key-based signing (my
  `security/sc-no-tlog.json`), and that file must not have a BOM. Both errors are in my `sign.md`
  and TUTORIAL Part E.
- `--insecure-ignore-tlog` / no Rekor is a lab shortcut. In production: keep the transparency log,
  prefer keyless signing from CI, and enforce verification at admission time.
- Only `cosign.pub` is in the repo. Check that `cosign.key` never gets committed:
  `git log --all -- '*cosign.key'` should print nothing.
- A different way to "alter the image": rebuild with a one-line change and push to the same tag.
  Same result, a new digest with no signature.
