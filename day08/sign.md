# Day 8 · Exercise 4 — Signed and attested

Sign one app image **by digest**, attach its SBOM as an **attestation**, then capture a
**passing** verify and a **failing** verify (after altering the image).

## Setup — a key pair, a registry, an image by digest

Signatures and attestations are stored in a registry *next to the image*, addressed by
the image's digest. So: generate a key pair, run a throwaway local registry, push the
image, and work with its digest.

```bash
cosign generate-key-pair                 # -> cosign.key (secret, never committed) + cosign.pub
docker run -d -p 5001:5000 --name day08-registry registry:2
docker tag hello-py-app:1.1 localhost:5001/hello-py-app:1.1
docker push localhost:5001/hello-py-app:1.1
# digest: sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
REF=localhost:5001/hello-py-app@sha256:e666d720baa5722cdacf6b2576a2dcbc51d0269300f95a0083eeab473273199b
```

> **cosign 3.x gotcha (hit here).** cosign 3.0+ defaults to the new bundle format, which
> requires a Sigstore *signing-config* pointing at a Rekor transparency log. For offline,
> key-based signing against a local registry there's no Rekor, so `--tlog-upload=false`
> is rejected with *"not supported with --signing-config / --use-signing-config."* The fix
> cosign itself prints: take the public signing config and strip the transparency/timestamp
> services, then pass it with `--signing-config`:
> ```bash
> curl -sSL https://raw.githubusercontent.com/sigstore/root-signing/refs/heads/main/targets/signing_config.v0.2.json \
>   | jq 'del(.rekorTlogUrls) | del(.rekorTlogConfig) | del(.tsaUrls) | del(.tsaConfig)' > sc-no-tlog.json
> ```
> Two more traps: write that file **without a UTF-8 BOM** (cosign's protobuf-JSON parser
> rejects the BOM: *"proto: syntax error (line 1:1): invalid value"*), and pass
> `--allow-insecure-registry` because the local registry is plain HTTP.

## Sign + attest (by digest)

```bash
export COSIGN_PASSWORD='********'
cosign sign   --key cosign.key --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
cosign attest --key cosign.key --type cyclonedx --predicate sbom.cyclonedx.json \
              --signing-config sc-no-tlog.json --allow-insecure-registry --yes "$REF"
```
```
Signing artifact...
Pushing signature to: localhost:5001/hello-py-app          # sign   -> exit 0
Using payload from: sbom.cyclonedx.json / Signing artifact...  # attest -> exit 0
```

The signature and the SBOM attestation are now OCI artifacts in the registry, tied to the
image's digest.

## Verify — PASS

```bash
cosign verify             --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"
cosign verify-attestation --key cosign.pub --type cyclonedx --insecure-ignore-tlog --allow-insecure-registry "$REF"
```
```
[{"critical":{"identity":{"docker-reference":"localhost:5001/hello-py-app@sha256:e666d720…199b"},
  "image":{"docker-manifest-digest":"sha256:e666d720…199b"},
  "type":"https://sigstore.dev/cosign/sign/v1"},"optional":{}}]
verify             -> exit 0   (PASS)
verify-attestation -> exit 0   (PASS)
```
(`--insecure-ignore-tlog` because we deliberately signed without a transparency log; cosign
warns about it, which is correct — in production you'd keep Rekor.)

## Alter the image → verify FAIL

Repoint the `:1.1` tag at *different bytes* (push an unrelated image to the same tag), then
verify **by tag**:

```bash
docker tag hello-go-api:1.0 localhost:5001/hello-py-app:1.1
docker push localhost:5001/hello-py-app:1.1
# tag now resolves to sha256:f7ed320de14c… (different image)
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry localhost:5001/hello-py-app:1.1
```
```
Error: no signatures found
verify (altered tag) -> exit 10   (FAIL)
```

And the **original digest still verifies**:
```bash
cosign verify --key cosign.pub --insecure-ignore-tlog --allow-insecure-registry "$REF"
# -> exit 0 (PASS)
```

## Why it fails — the whole point

The signature is bound to the **digest** (the exact bytes), not to the tag (the name). When
the tag is moved to `sha256:f7ed320d…`, that new digest has **no signature**, so verify
fails with *"no signatures found."* The original `sha256:e666d720…` is untouched and still
verifies. That's exactly the tamper-detection you want: a consumer that verifies by digest
(or resolves a tag and then verifies) will reject anything that isn't the bytes you signed.

## Takeaways

- **Sign by digest, not by tag.** A tag is mutable; the signature is anchored to immutable
  content. Moving the tag can't forge a valid signature — it just resolves to unsigned bytes.
- An **attestation** is a signed statement *about* an image (here, "this is its SBOM"),
  stored and verified the same way as the signature. `verify` checks the signature;
  `verify-attestation` checks the SBOM claim.
- The **private key never goes in the repo.** Only `cosign.pub` is shareable; verifiers need
  only the public key (no password, nothing secret).
- In production keep the transparency log (Rekor) — it's what makes a signature auditable.
  We stripped it only because this is an offline, local-registry lab.
