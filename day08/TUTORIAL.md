# Day 8 tutorial: image security and the supply chain

## Purpose

Secure the software supply chain: find known vulnerabilities in images, list exactly what is inside them, and prove an image is the one you built. Supply-chain attacks and "are we affected by this CVE?" questions are everyday work for platform and security teams.

**By the end of this day you can:**

- scan images, source folders and Kubernetes YAML with Trivy, and read the report by severity, fixability and ownership
- fix what's fixable (newer base image, newer dependencies, non-root user)
- generate SBOMs in CycloneDX and SPDX formats with Syft and query them
- sign an image by digest, attach the SBOM as an attestation, verify, and see tampering fail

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

**Run every command in this tutorial in Git Bash, not PowerShell.** Variables (`REF=...`),
`read -rsp` and `>` redirection all behave differently in PowerShell, and Steps 5–6 break there.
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

An **SBOM** (Software Bill of Materials) is an ingredients list for an image: a JSON file naming
every package inside it (OS packages, Python libraries, their versions and licences). With it you
can answer "do we ship log4j anywhere?" or "which openssl is in this?" **without pulling or running
the image**, and scanners can check it for CVEs.

This step does four things:

1. **5a.** Give the image a fixed, exact identity: its **digest**.
2. **5b.** Generate an SBOM of that digest in both standard formats.
3. **5c.** Ask both SBOMs the same question, to see they hold the same facts in different layouts.
4. **5d.** Scan the SBOM for vulnerabilities instead of the image.

Before you start, check that the Day 6 image still exists:

```bash
docker images hello-py-app            # should list tag 1.1
```

### 5a. Get a digest (why there's a registry here)

A **tag** (`hello-py-app:1.1`) is just a label, and it can be moved to point at other bytes (Step 7
does exactly that on purpose). A **digest** (`sha256:...`) is a hash of the image's contents, so it
always means the same bytes. The SBOM, and later the signature, should describe the digest.

A local image doesn't get a shareable digest until it's pushed to a registry, so run a small
registry on your machine and push to it:

```bash
docker run -d -p 5001:5000 --name day08-registry registry:2
```

| Piece | Meaning |
|---|---|
| `registry:2` | Docker's official registry image (as on Day 2) |
| `-d` | run in the background |
| `-p 5001:5000` | the registry listens on 5000 inside the container; you reach it on **localhost:5001** (5001 avoids clashing with anything already on 5000) |
| `--name day08-registry` | a name to refer to it later; Part D removes it by this name |

```bash
docker tag hello-py-app:1.1 localhost:5001/hello-py-app:1.1
```

Gives the existing image a second name; nothing is copied. The `localhost:5001/` prefix tells
Docker which registry that name belongs to (without it, `docker push` would try Docker Hub).

```bash
docker push localhost:5001/hello-py-app:1.1
#  ...
#  1.1: digest: sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b size: 1993
```

Uploads the image. The **last line** is the one you need: the digest.

Save the full reference in a shell variable so you never retype the hash:

```bash
REF=$(docker inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' localhost:5001/hello-py-app:1.1 | grep '^localhost:5001/')
echo "$REF"
#  localhost:5001/hello-py-app@sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
```

| Piece | Means |
|---|---|
| `REF=$( ... )` | run the command inside and store its output in `REF` (Git Bash syntax) |
| `docker inspect --format '{{range .RepoDigests}}{{println .}}{{end}}'` | print every `name@sha256:...` Docker has recorded for this image, one per line |
| `\| grep '^localhost:5001/'` | keep only the line for **our** registry |

Why the `grep`: an image can have several recorded digests (mine had `hello-py-app@sha256:…`
from an earlier push *and* `localhost:5001/hello-py-app@sha256:…`). Taking just the first one can
give you a reference without `localhost:5001/`, and syft then looks for it on Docker Hub and fails.
Typing it by hand works too: `REF=localhost:5001/hello-py-app@sha256:<your digest>`.

> ⚠️ **Git Bash, not PowerShell.** If your prompt starts with `PS C:\...>`, you're in PowerShell,
> and `REF=...` fails with `The term 'REF=$(docker inspect ...' is not recognized`. Open Git Bash
> (prompt ends in `$`). PowerShell's equivalent, if you must:
> `$REF = docker inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' localhost:5001/hello-py-app:1.1 | Select-String '^localhost:5001/' | ForEach-Object { $_.Line }`
> but Step 6 needs Git Bash anyway.
- `name@sha256:...` means "**this exact image**"; `name:1.1` means "whatever the tag points to now".

> ⚠️ **Your digest will be different from mine.** It's a hash of *your* build. Never paste the
> `e666d720…` from this page: every later command would fail with `manifest unknown`.
>
> ⚠️ `REF` lives only in **this Git Bash window**. If you open a new terminal for Steps 6–7, run
> the `REF=$(docker inspect ...)` line again. Check it any time with `echo "$REF"`: if it prints an
> empty line, it's not set.

### 5b. Generate the SBOMs

```bash
syft "$REF" -o cyclonedx-json=sbom.cyclonedx.json
syft "$REF" -o spdx-json=sbom.spdx.json
```

- `syft` pulls the image from the registry, opens every layer, and lists every package it
  recognises (Debian `dpkg` packages, Python packages, ...).
- `-o FORMAT=FILE` writes that format to that file. Both in one run also works:
  `syft "$REF" -o cyclonedx-json=sbom.cyclonedx.json -o spdx-json=sbom.spdx.json`.
- The files are written to **the folder you're in** (check with `pwd`). My copies are in
  [`security/`](security/).

**Why two formats?** They're the two industry standards, and tools or customers may require
either:

| | CycloneDX | SPDX |
|---|---|---|
| from | OWASP | Linux Foundation (an ISO standard) |
| focus | security: what scanners like | licences: what legal / compliance asks for |
| list of packages | `.components[]` | `.packages[]` |
| version field | `.version` | `.versionInfo` |
| package URL (`pkg:pypi/flask@3.0.3`) | `.purl` | `.externalRefs[] \| select(.referenceType=="purl")` |

### 5c. Ask both files the same question

"Which version of flask is in this image?"

```bash
jq -r '.components[] | select(.name=="flask") | .version'     sbom.cyclonedx.json     # 3.0.3
jq -r '.packages[]   | select(.name=="flask") | .versionInfo' sbom.spdx.json          # 3.0.3
```

Read the jq filter left to right, like a pipeline:

| Piece | Means |
|---|---|
| `.components[]` | take each item of the `components` array, one at a time |
| `\|` | hand each item to the next filter |
| `select(.name=="flask")` | keep only items whose `name` is `flask` |
| `.version` | print that item's `version` field |
| `-r` | print `3.0.3`, not `"3.0.3"` (raw, no quotes) |

Same answer, different paths: that's the whole difference between the formats in practice. Try
other names (`requests`, `openssl`, `pip`), or count what Syft found:

```bash
jq '.components | length' sbom.cyclonedx.json      # number of packages in the image
```

### 5d. Scan the SBOM instead of the image

```bash
trivy sbom sbom.cyclonedx.json --severity HIGH,CRITICAL
```

Trivy reads the package list from the file and checks it against its CVE database. It never
touches the image, so it's fast and works when the image isn't around. Expect about the same
findings as `trivy image` on `hello-py-app:1.1` (0 CRITICAL, a few dozen OS HIGHs).

**Why this matters:** new CVEs are published every day. Keep the SBOM of every release, and
tomorrow you can rescan old releases ("are we hit by today's CVE?") without pulling any of them.

> SBOM files are big (my SPDX one is ~1.1 MB). They're build outputs: attach them to releases or to
> the image (Step 7), rather than committing every regeneration to git.

### How Step 5 connects to Steps 6–7

Everything here points at `$REF`, the digest. Step 6 **signs** that digest; Step 7 attaches
`sbom.cyclonedx.json` to it as a signed **attestation**, then moves the tag to show the signature
stays with the digest. So before moving on: `echo "$REF"` should print `...@sha256:...`, and
`sbom.cyclonedx.json` should be in your current folder.

## Step 6. Sign an image by digest

Step 5 told you **what's inside** the image. Step 6 answers a different question: **is this
really the image we built?** Anyone can push an image called `hello-py-app` to a registry. A
**signature** is your proof that *you* vouched for one specific digest.

This step does four things:

1. **6a.** Make a key pair: a private key to sign with, a public key for others to check with.
2. **6b.** Work around a cosign 3.x default that doesn't fit a local lab (a "signing config").
3. **6c.** Give cosign the key's password without typing it on the command line.
4. **6d.** Sign the digest from Step 5 and push the signature to the registry.

Check first that `REF` from Step 5 is still set (same terminal window):

```bash
echo "$REF"        # must print localhost:5001/hello-py-app@sha256:...
```

If it's empty, re-run the `REF=$(docker inspect ... | grep ...)` line from Step 5a.

### How signing works (the 30-second version)

```
 private key (cosign.key, SECRET)  ──sign──►  signature of sha256:e666d720…  ──stored in──►  registry
 public key  (cosign.pub, shared)  ──verify─►  "yes, the holder of the private key signed exactly these bytes"
```

- Only the **private** key can create a signature. Keep it secret: whoever has it can sign as you.
- The **public** key can only *check* signatures. Give it to anyone: CI, the cluster, teammates.
- What gets signed is the **digest**, a hash of the image's bytes. Change one byte and the digest
  changes, so the old signature no longer matches. That's what Step 7 proves.
- cosign stores the signature **in the registry, next to the image**, as an extra artifact. You
  don't keep signature files around; verifiers fetch it from the registry.

### 6a. Make a key pair

```bash
cosign generate-key-pair
#  Enter password for private key: ********
#  Enter password for private key again: ********
#  Private key written to cosign.key          ← SECRET: never commit
#  Public key written to cosign.pub           ← share freely: verifiers need only this
```

- It asks for a password and uses it to **encrypt `cosign.key` on disk**. If the file leaks, it's
  useless without the password. Pick one and remember it: you need it in 6c.
- Both files land in **the folder you're in** (check with `pwd`).
- `cosign.key` must never reach git. This repo's `.gitignore` already has a `*.key` rule; check with
  `git check-ignore cosign.key` (it prints the name if it's ignored). My public key is in
  [`security/cosign.pub`](security/cosign.pub); there is deliberately no `cosign.key` next to it.

### 6b. The cosign 3.x trap: a signing config without the public log

By default cosign 3 does two extra things when it signs, both using **public Sigstore services on
the internet**:

| Service | What it does | Why it doesn't fit here |
|---|---|---|
| **Rekor** (transparency log) | writes a public, permanent record "this key signed this digest at this time" | it would publish a record about `localhost:5001`, an image nobody else can reach |
| **TSA** (timestamp authority) | adds a trusted timestamp to the signature | same: public service, local lab |

Older cosign had `--tlog-upload=false` to switch Rekor off. **cosign 3 rejects that flag.** Its
suggested fix: give it a **signing config** (a JSON file listing which services to use) that
simply doesn't list Rekor or the TSA.

```bash
curl -sSL https://raw.githubusercontent.com/sigstore/root-signing/refs/heads/main/targets/signing_config.v0.2.json \
  | jq 'del(.rekorTlogUrls) | del(.rekorTlogConfig) | del(.tsaUrls) | del(.tsaConfig)' > sc-no-tlog.json
```

Read it as a pipeline:

| Piece | Means |
|---|---|
| `curl -sSL URL` | download Sigstore's official signing config. `-s` silent, `-S` still show errors, `-L` follow redirects |
| `\| jq '...'` | edit the JSON on the way through |
| `del(.rekorTlogUrls) \| del(.rekorTlogConfig)` | delete the Rekor entries |
| `del(.tsaUrls) \| del(.tsaConfig)` | delete the timestamp-authority entries |
| `> sc-no-tlog.json` | save the result: the same config, minus the two public services |

Look at it: `cat sc-no-tlog.json`. It's small (mine: [`security/sc-no-tlog.json`](security/sc-no-tlog.json)).
You'll pass this file to every `cosign sign` and `cosign attest` with `--signing-config`.

> ⚠️ **Create this file from Git Bash, not PowerShell.** PowerShell's `>` writes a hidden UTF-8
> **BOM** (a few invisible bytes) at the start of the file, and cosign then fails with
> `proto: syntax error (line 1:1): invalid value`. If you hit that, re-run the command above in
> Git Bash.

### 6c. Give cosign the password

cosign needs the key's password to unlock `cosign.key`. If the `COSIGN_PASSWORD` environment
variable is set, it uses that instead of prompting:

```bash
read -rsp "cosign key password: " COSIGN_PASSWORD; echo; export COSIGN_PASSWORD
```

| Piece | Means |
|---|---|
| `read COSIGN_PASSWORD` | read what you type into a shell variable called `COSIGN_PASSWORD` |
| `-r` | take backslashes literally (so a `\` in your password stays a `\`) |
| `-s` | **silent**: don't show what you type on screen |
| `-p "..."` | show this prompt first |
| `; echo` | print a newline, because `-s` swallowed the one from your Enter key |
| `export COSIGN_PASSWORD` | make the variable visible to programs you start (cosign), not just the shell |

Why not just `export COSIGN_PASSWORD=mypassword`? Because that would save the password in plain
text in your shell history (`~/.bash_history`). `read -s` keeps it out.

Like `REF`, it lasts only for this terminal window.

### 6d. Sign the digest

```bash
cosign sign --key cosign.key --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
#  Signing artifact...
#  Pushing signature to: localhost:5001/hello-py-app
```

| Flag | Why |
|---|---|
| `--key cosign.key` | sign with your private key. Without it, cosign does "keyless" signing: it opens a browser for an OIDC login (GitHub, Google, ...) and uses a short-lived certificate instead |
| `--signing-config sc-no-tlog.json` | use the config from 6b: no Rekor upload, no timestamp authority |
| `--allow-insecure-registry` | the local registry speaks plain HTTP, not HTTPS. Without it: `http: server gave HTTP response to HTTPS client` |
| `--yes` | skip the "this may be published publicly, continue?" question |
| `"$REF"` (by **digest**) | sign the exact bytes, not the movable tag. Signing `:1.1` works too, but cosign would just resolve the tag to a digest and warn you; using the digest says what you mean |

**"Pushing signature to: localhost:5001/hello-py-app"** means the signature is now stored in the
registry, in the same repository as the image. Optional, to see it listed:

```bash
cosign tree --allow-insecure-registry "$REF"
#  📦 Supply Chain Security Related artifacts for an image: localhost:5001/hello-py-app@sha256:e666d720…
#  └── 🔐 Signatures for an image tag: ...
```

(I didn't capture this output in my run; the exact layout depends on the cosign version.)

### What you have after Step 6

| Thing | Where | Secret? |
|---|---|---|
| `cosign.key` | current folder | **yes**: never commit, never share |
| `cosign.pub` | current folder | no: verifiers need it |
| `sc-no-tlog.json` | current folder | no |
| the signature | registry, attached to `$REF`'s digest | no |

Nothing has been **verified** yet. Signing only creates the proof; Step 7 checks it with
`cosign.pub` and then tries to fool it.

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
