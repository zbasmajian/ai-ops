# Day 8 · Exercise 3 — Two SBOMs

Generate a Software Bill of Materials for `hello-py-app:1.1` in both standard formats —
**CycloneDX** (OWASP) and **SPDX** (Linux Foundation) — and query a package version out
of each with `jq`.

An **SBOM** is a machine-readable inventory of everything inside the image: every OS and
language package, with versions. It's what a scanner reads, what you attach to a release
so downstream consumers know what they're running, and what you diff after a rebuild.

## Generate both formats

The image was pushed to a local registry and is addressed by digest so the SBOM is
pinned to exact bytes, not a mutable tag:

```bash
REF=localhost:5001/hello-py-app@sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
syft "$REF" -o cyclonedx-json=sbom.cyclonedx.json
syft "$REF" -o spdx-json=sbom.spdx.json
```

Both describe the same image; they differ only in schema. The Python packages syft found
include `flask@3.0.3`, `requests@2.32.3`, `gunicorn@23.0.0`, `jinja2@3.1.6`,
`werkzeug@3.1.9`, `urllib3@2.8.0`, `psycopg2-binary@2.9.9`.

## "Which version of `flask` is inside?" — answered from each

The package list is in a **different place and under different field names** in each
format, which is the whole point of knowing both:

```bash
# CycloneDX: components[] with a .version field
jq -r '.components[] | select(.name=="flask") | .version' sbom.cyclonedx.json
# -> 3.0.3

# SPDX: packages[] with a .versionInfo field
jq -r '.packages[] | select(.name=="flask") | .versionInfo' sbom.spdx.json
# -> 3.0.3
```

Cross-checked with a second package to prove it's not a fluke:

```bash
jq -r '.components[] | select(.name=="requests") | .version'     sbom.cyclonedx.json   # -> 2.32.3
jq -r '.packages[]   | select(.name=="requests") | .versionInfo' sbom.spdx.json        # -> 2.32.3
```

Both formats agree: **flask 3.0.3**, **requests 2.32.3**.

## CycloneDX vs SPDX — the mechanical difference

| | CycloneDX | SPDX |
|---|---|---|
| Package array | `.components[]` | `.packages[]` |
| Name field | `.name` | `.name` |
| Version field | `.version` | `.versionInfo` |
| Package URL | `.purl` | `.externalRefs[]` (`referenceType: purl`) |
| Steward | OWASP | Linux Foundation |

## Takeaways

- An SBOM is just data — once you have it you query it with `jq`, diff it between
  builds, or feed it to a scanner offline (no need to re-pull the image).
- The two formats carry the same facts under different field names
  (`.version` vs `.versionInfo`, `.components` vs `.packages`). Tools in the wild ask for
  one or the other, so generate whichever a given consumer expects — syft emits both from
  the same scan.
- Pin the SBOM to the image **digest**, not a tag: a tag can be re-pointed, and then the
  SBOM would describe something other than what's deployed.
