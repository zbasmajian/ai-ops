# Day 8 tutorial: image security and the supply chain

A step-by-step walkthrough you can do from zero. Every file is explained line by line, every
command says what it does and what you should see. Homework solutions are in
[`HOMEWORK-ANSWERS.md`](HOMEWORK-ANSWERS.md). My reference notes are in [`LEARNING.md`](LEARNING.md).

Checked on 2026-12-08 on Windows 10 + Docker Desktop 29.9.3 + Git Bash, with Trivy 0.76.2,
Syft and cosign v3.1.6. The Trivy image/config/fs outputs were captured today; the SBOM and signing
outputs are from my first pass (`sbom.md`, `sign.md`, 2026-11-30). CVE counts change daily as the
vulnerability database and the distros move, so yours will differ a little.

**Time:** about 2.5 hours. **Cost:** nothing.

---

## Contents

- [Part A: Before you start](#part-a-before-you-start)
- [Part B: The ideas](#part-b-the-ideas)
- [Part C: The walkthrough](#part-c-the-walkthrough)
  - [Step 1. Build a deliberately vulnerable image](#step-1-build-a-deliberately-vulnerable-image)
  - [Step 2. Scan it and read the report](#step-2-scan-it-and-read-the-report)
  - [Step 3. Fix what's fixable, rescan](#step-3-fix-whats-fixable-rescan)
  - [Step 4. Scan source folders and Kubernetes YAML](#step-4-scan-source-folders-and-kubernetes-yaml)
  - [Step 5. SBOMs: CycloneDX and SPDX](#step-5-sboms)
  - [Step 6. Sign an image by digest](#step-6-sign-an-image-by-digest)
  - [Step 7. Attest the SBOM, verify, and tamper](#step-7-attest-verify-tamper)
- [Part D: Clean up](#part-d-clean-up)
- [Part E: Troubleshooting](#part-e-troubleshooting)
- [Part F: Cheat sheet](#part-f-cheat-sheet)

---

# Part A: Before you start

| Tool | For | Windows | macOS | Check |
|---|---|---|---|---|
| Trivy | scanning images, folders, YAML | `winget install AquaSecurity.Trivy` | `brew install trivy` | `trivy --version` |
| Syft | generating SBOMs | `winget install Anchore.Syft` | `brew install syft` | `syft version` |
| cosign | signing and verifying | `winget install Sigstore.Cosign` | `brew install cosign` | `cosign version` |
| jq | querying JSON | (Day 1) | | `jq --version` |

Reopen Git Bash after installing. Images from Day 6 (`hello-py-app:1.1`, `hello-java-app:1.1`)
should exist locally.

The first `trivy image` run downloads its vulnerability database (~80 MB); later runs reuse it
(refreshed every 12 h).

---

# Part B: The ideas

## B1. The supply chain

Your image is mostly code you didn't write:

```
 your app.py                         ← you
 flask, requests, pyyaml, jinja2     ← PyPI maintainers   (application dependencies)
 python 3.x                          ← python.org / Docker official image
 openssl, zlib, libc, ...            ← Debian              (OS packages from the base image)
```

Each layer can carry known vulnerabilities (**CVEs**). Supply-chain security asks three questions:

| Question | Tool | Today's step |
|---|---|---|
| What known vulnerabilities are in it? | scanner (Trivy) | 2–4 |
| What exactly is in it? | SBOM (Syft) | 5 |
| Is this really the image we built, unchanged? | signature + attestation (cosign) | 6–7 |

## B2. Vocabulary

| Word | Meaning |
|---|---|
| **CVE** | a public ID for one known vulnerability, e.g. `CVE-2020-14343` |
| **Severity** | LOW / MEDIUM / HIGH / CRITICAL, from the CVSS score |
| **Status** | `fixed` (a patched version exists: you can act), `affected` / `fix_deferred` (no fix yet), `will_not_fix` (the distro won't patch it) |
| **SBOM** | Software Bill of Materials: a machine-readable list of every package + version in an artifact |
| **CycloneDX / SPDX** | the two standard SBOM formats (OWASP / Linux Foundation) |
| **Digest** | `sha256:...` of the image manifest. Same digest = same bytes, guaranteed |
| **Signature** | proof that the holder of a private key vouched for a specific digest |
| **Attestation** | a signed statement *about* a digest ("its SBOM is X", "it was built by CI run Y") |
| **Sigstore / Rekor** | the public signing infrastructure; Rekor is its transparency log |

---

# Part C: The walkthrough

## Step 1. Build a deliberately vulnerable image

File: `day-08-security-and-supply-chain/security/vulnerable/Dockerfile`

```dockerfile
# Deliberately OLD base image and dependencies so the scanner has something to find.
FROM python:3.8-slim-buster          # Python 3.8 (end of life) on Debian 10 "buster" (end of life)
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py .
EXPOSE 8080
CMD ["python", "app.py"]             # runs as root: no USER line
```

`requirements.txt`: `flask==1.1.2`, `requests==2.19.0`, `pyyaml==5.3`, `jinja2==2.11.2`, all
several years old. `app.py` is a 6-line Flask app; the code isn't the problem here.

```bash
docker build -t vuln-demo:1.0 day-08-security-and-supply-chain/security/vulnerable
```

## Step 2. Scan it and read the report

```bash
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:1.0
```

| Flag | Meaning |
|---|---|
| `image` | scan a container image (local Docker image or a registry reference) |
| `--severity HIGH,CRITICAL` | only show these (the default shows all four levels) |
| `--scanners vuln` | only vulnerabilities (the default also looks for secrets, which is slow on big images) |

The report has one section per **target**: the OS packages, then each language ecosystem it
found:

```
Report Summary
vuln-demo:1.0 (debian 10.13)
Total: 42 (HIGH: 40, CRITICAL: 2)
│ Library  │ Vulnerability  │ Severity │ Status       │ Installed Version       │ Fixed Version │ Title
│ libdb5.3 │ CVE-2019-8457  │ CRITICAL │ will_not_fix │ 5.3.28+dfsg1-0.5        │               │ sqlite: heap out-of-bound read ...
│ zlib1g   │ CVE-2023-45853 │ CRITICAL │ will_not_fix │ 1:1.2.11.dfsg-1+deb10u2 │               │ zlib: integer overflow ...
...
Python (python-pkg)
Total: 14 (HIGH: 12, CRITICAL: 2)
│ PyYAML (METADATA) │ CVE-2020-14343 │ CRITICAL │ fixed │ 5.3 │ 5.4 │ PyYAML: incomplete fix for CVE-2020-1747
...
```

How to read a row, column by column:

| Column | Ask |
|---|---|
| Library | is it an OS package (base image) or **my** dependency? |
| Severity | how bad if exploited? |
| Status | **can I fix it now?** `fixed` + a Fixed Version = yes |
| Installed → Fixed Version | what to upgrade to |
| Title | is it even reachable in my app? (a `yaml.load` RCE matters if you parse untrusted YAML) |

The two OS CRITICALs are `will_not_fix`: Debian 10 is out of support, so they'll never be patched
**in buster**. The only fix is a newer base. The PyYAML CRITICAL is `fixed` in 5.4: change one line
of `requirements.txt`.

## Step 3. Fix what's fixable, rescan

```bash
diff day-08-security-and-supply-chain/security/vulnerable/Dockerfile day-08-security-and-supply-chain/security/fixed/Dockerfile
diff day-08-security-and-supply-chain/security/vulnerable/requirements.txt day-08-security-and-supply-chain/security/fixed/requirements.txt
```

File: `day-08-security-and-supply-chain/security/fixed/Dockerfile`

```dockerfile
FROM python:3.12-slim              # current Python on current Debian (13 "trixie")
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py .
EXPOSE 8080
USER 10001                         # run as an unprivileged user ID, not root
CMD ["python", "app.py"]
```

and `requirements.txt` → `flask==3.0.3`, `requests==2.32.3`, `pyyaml==6.0.2`, `jinja2==3.1.4`.

```bash
docker build -t vuln-demo:2.0 day-08-security-and-supply-chain/security/fixed
trivy image --severity HIGH,CRITICAL --scanners vuln vuln-demo:2.0 | grep -E "Total|Report Summary|debian|Python"
#  vuln-demo:2.0 (debian 13.8)
#  Total: 54 (HIGH: 54, CRITICAL: 0)
#                                     ← no "Python (python-pkg)" section: zero findings in the app deps
```

| | vuln-demo:1.0 | vuln-demo:2.0 |
|---|---|---|
| OS (Debian) | 42 (2 CRITICAL) | 54 (0 CRITICAL) |
| Python packages | 14 (2 CRITICAL) | **0** |
| **Total HIGH+CRITICAL** | **56** | **54** |

**The total barely moved, but the image is much safer.** Every CRITICAL and every finding in the
dependencies is gone. The OS HIGHs went *up* because Debian 13 is new: it carries fresh 2026 CVEs
that don't have patches yet (status `affected`/`fix_deferred`). They'll clear as Debian ships
fixes, so a **rebuild with `--pull`** next month lowers the count without any change from you.
Don't judge by the count; judge by severity, fixability and ownership.

`USER 10001` doesn't change the CVE count at all. It limits damage: if the app is exploited, the
attacker isn't root in the container. Step 4's `trivy config` is the scan that notices it.

## Step 4. Scan source folders and Kubernetes YAML

**Before building**, scan the source: dependency files and accidentally committed secrets.

```bash
trivy fs --scanners vuln,secret day-08-security-and-supply-chain/security/vulnerable
#  requirements.txt (pip)
#  Total: 14 (UNKNOWN: 0, LOW: 1, MEDIUM: 9, HIGH: 2, CRITICAL: 2)
```

`fs` reads `requirements.txt`, `pom.xml`, `go.mod`, `package-lock.json` ... and finds the same
Python CVEs as the image scan, without building anything. That's what CI runs on every commit. The
`secret` scanner looks for API keys, private keys, tokens; none here.

**Misconfigurations** in Kubernetes YAML (and Dockerfiles, Terraform, ...):

```bash
trivy config day-03-kind-kubernetes/k8s
#  Tests: 99 (SUCCESSES: 82, FAILURES: 17)
#  Failures: 17 (UNKNOWN: 0, LOW: 11, MEDIUM: 3, HIGH: 3, CRITICAL: 0)
#  KSV-0001 (MEDIUM): Container 'hello-go' ... should set 'securityContext.allowPrivilegeEscalation' to false
#  KSV-0012 (MEDIUM): ... should set 'securityContext.runAsNonRoot' to true
#  KSV-0014 (HIGH):   ... should set 'securityContext.readOnlyRootFilesystem' to true
#  KSV-0011 (LOW):    ... should set 'resources.limits.cpu'
#  KSV-0118 (HIGH):   container hello-go in default namespace is using the default security context
#  ...
```

Most of the Day 3 manifests fail the same checks. Here is a container `securityContext` that passes
almost all of them:

```yaml
      securityContext:                       # pod level
        runAsNonRoot: true
        runAsUser: 10001
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: hello-go
          securityContext:                   # container level
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: ["ALL"]}
          resources:
            requests: {cpu: 10m, memory: 16Mi}
            limits:   {memory: 64Mi}
```

| Setting | Stops |
|---|---|
| `runAsNonRoot` / `runAsUser` | the process running as root |
| `allowPrivilegeEscalation: false` | setuid tricks to gain more privileges |
| `readOnlyRootFilesystem: true` | an attacker writing tools or changing files in the container (mount an `emptyDir` where the app must write) |
| `capabilities.drop: [ALL]` | the special kernel powers containers get by default |
| `seccompProfile: RuntimeDefault` | rarely-needed, dangerous system calls |
| `resources` | one pod eating the node's CPU/memory |

## Step 5. SBOMs

An SBOM answers "what's inside?" without the image: which version of openssl, which licences, does
log4j appear anywhere? Scanners can work from an SBOM too.

Generate both formats from an image. Use the **digest**, so the SBOM describes exact bytes:

```bash
docker run -d -p 5001:5000 --name day08-registry registry:2           # a local registry (Day 2)
docker tag hello-py-app:1.1 localhost:5001/hello-py-app:1.1
docker push localhost:5001/hello-py-app:1.1
#  1.1: digest: sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
REF=localhost:5001/hello-py-app@sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b

syft "$REF" -o cyclonedx-json=sbom.cyclonedx.json
syft "$REF" -o spdx-json=sbom.spdx.json
```

`-o FORMAT=FILE` writes that format to that file (repeat `-o` for several). `IMAGE@sha256:...`
addresses an image by digest instead of a tag.

Ask both files the same question:

```bash
jq -r '.components[] | select(.name=="flask") | .version'     sbom.cyclonedx.json     # 3.0.3
jq -r '.packages[]   | select(.name=="flask") | .versionInfo' sbom.spdx.json          # 3.0.3
```

| | CycloneDX | SPDX |
|---|---|---|
| list of packages | `.components[]` | `.packages[]` |
| version field | `.version` | `.versionInfo` |
| package URL (`pkg:pypi/flask@3.0.3`) | `.purl` | `.externalRefs[] \| select(.referenceType=="purl")` |
| origin | OWASP, security-focused | Linux Foundation, licence-focused, an ISO standard |

`jq` reading: `.components[]` = each element of the array; `select(cond)` keeps those where cond is
true; `.version` picks a field; `-r` prints raw strings without quotes.

Scan the SBOM instead of the image (fast, offline from the image):

```bash
trivy sbom sbom.cyclonedx.json --severity HIGH,CRITICAL
```

> SBOM files are big (my SPDX one is ~1.1 MB). They're build outputs: attach them to releases or to
> the image (Step 7), rather than committing every regeneration to git.

## Step 6. Sign an image by digest

A signature lets anyone with your **public** key check that an image digest is one you vouched
for. Signatures are stored in the registry next to the image.

```bash
cosign generate-key-pair
#  Enter password for private key: ********
#  Private key written to cosign.key          ← SECRET: never commit (add to .gitignore)
#  Public key written to cosign.pub           ← share freely: verifiers need only this
```

**The cosign 3.x trap.** cosign 3 by default signs into the public Sigstore infrastructure (the Rekor
transparency log). A local, plain-HTTP registry with a local key doesn't fit that, and
`--tlog-upload=false` is rejected in v3. The fix cosign suggests: a **signing config** without the
transparency-log and timestamp services:

```bash
curl -sSL https://raw.githubusercontent.com/sigstore/root-signing/refs/heads/main/targets/signing_config.v0.2.json \
  | jq 'del(.rekorTlogUrls) | del(.rekorTlogConfig) | del(.tsaUrls) | del(.tsaConfig)' > sc-no-tlog.json
```

Write it from Git Bash: a UTF-8 **BOM** (what PowerShell adds) makes cosign fail with
`proto: syntax error (line 1:1): invalid value`. My copy: [`security/sc-no-tlog.json`](security/sc-no-tlog.json).

```bash
read -rsp "cosign key password: " COSIGN_PASSWORD; echo; export COSIGN_PASSWORD
cosign sign --key cosign.key --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
#  Signing artifact...
#  Pushing signature to: localhost:5001/hello-py-app
```

| Flag | Why |
|---|---|
| `--key cosign.key` | key-based signing (the default is "keyless" with an OIDC login) |
| `--signing-config sc-no-tlog.json` | don't upload to Rekor / a timestamp authority |
| `--allow-insecure-registry` | the local registry is plain HTTP |
| `--yes` | skip the "this will be public" confirmation |
| `"$REF"` (by **digest**) | sign the bytes, not a movable name |

## Step 7. Attest, verify, tamper

**Attach the SBOM as an attestation** (a signed statement "this digest's CycloneDX SBOM is ..."):

```bash
cosign attest --key cosign.key --type cyclonedx --predicate sbom.cyclonedx.json \
  --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
```

**Verify** (what a deploy pipeline or an admission controller does):

```bash
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"
#  [{"critical":{"identity":{"docker-reference":"localhost:5001/hello-py-app@sha256:e666d720…"},
#    "image":{"docker-manifest-digest":"sha256:e666d720…"},
#    "type":"https://sigstore.dev/cosign/sign/v1"},"optional":{}}]           → exit 0: PASS
cosign verify-attestation --key cosign.pub --type cyclonedx --insecure-ignore-tlog --allow-insecure-registry "$REF"
#  → exit 0: PASS (and prints the attestation, base64-encoded)
```

`--insecure-ignore-tlog`: we deliberately didn't use the transparency log, so don't require it.
cosign warns about it, rightly.

**Tamper:** point the tag at different bytes and verify by tag:

```bash
docker tag hello-go-api:1.0 localhost:5001/hello-py-app:1.1
docker push localhost:5001/hello-py-app:1.1                   # the tag now resolves to sha256:f7ed320d…
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry localhost:5001/hello-py-app:1.1
#  Error: no signatures found                                  → exit 10: FAIL
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"
#  → exit 0: the ORIGINAL digest still verifies
```

The signature is bound to the digest. Moving the tag can't move the signature: the new digest has
none. That's why production systems **deploy by digest** and verify before running.

In production: keep Rekor (signatures become publicly auditable), prefer **keyless** signing from
CI (no long-lived private key to leak), and enforce verification in the cluster with an admission
policy (Kyverno / Sigstore policy-controller; Day 15 covers guard rails).

---

# Part D: Clean up

```bash
docker rm -f day08-registry
docker rmi vuln-demo:1.0 vuln-demo:2.0 localhost:5001/hello-py-app:1.1
rm -f cosign.key                     # or keep it outside any git repo; cosign.pub can stay
```

---

# Part E: Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `python:3.8-slim-buster` not found | old tags get removed | any old `python:3.x-slim` tag works for the demo |
| first `trivy image` takes minutes | downloading the vulnerability DB | wait once; `--skip-db-update` offline |
| `trivy image` very slow | the secret scanner reads every file | `--scanners vuln` |
| counts differ from the lesson | the DB and distros change daily | expected; compare composition, not totals |
| `cosign sign`: `--tlog-upload=false is not supported with --signing-config` | cosign 3 default bundle format | use a signing config without Rekor/TSA (Step 6) |
| `proto: syntax error (line 1:1): invalid value` | the signing-config JSON has a BOM | write it from Git Bash / with `jq ... >` |
| `http: server gave HTTP response to HTTPS client` | plain-HTTP local registry | `--allow-insecure-registry` |
| `verify`: `no signatures found` on the right image | you verified by tag and the tag moved, or signed a different digest | verify by digest; `docker buildx imagetools inspect` / `crane digest` to check |
| `verify`: `tlog entry not found` | signed without Rekor | `--insecure-ignore-tlog` (local lab only) |
| `syft` on a local image fails | it can't reach Docker's image store | `syft docker:hello-py-app:1.1 ...`, or push to a registry and use the digest |

---

# Part F: Cheat sheet

```bash
# Scan
trivy image --severity HIGH,CRITICAL --scanners vuln IMAGE
trivy image --ignore-unfixed IMAGE              # only what you can fix now
trivy fs --scanners vuln,secret DIR
trivy config DIR                                # K8s YAML, Dockerfiles, Terraform
trivy sbom sbom.cyclonedx.json

# SBOM
syft IMAGE@sha256:... -o cyclonedx-json=sbom.cdx.json -o spdx-json=sbom.spdx.json
jq -r '.components[] | select(.name=="X") | .version'  sbom.cdx.json
jq -r '.packages[]   | select(.name=="X") | .versionInfo' sbom.spdx.json

# Sign / attest / verify (local key, no transparency log)
cosign generate-key-pair
cosign sign   --key cosign.key --signing-config sc-no-tlog.json [--allow-insecure-registry] --yes IMG@sha256:...
cosign attest --key cosign.key --type cyclonedx --predicate sbom.cdx.json --signing-config sc-no-tlog.json --yes IMG@sha256:...
cosign verify             --key cosign.pub --insecure-ignore-tlog IMG@sha256:...
cosign verify-attestation --key cosign.pub --type cyclonedx --insecure-ignore-tlog IMG@sha256:...
```
