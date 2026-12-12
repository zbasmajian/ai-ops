<#
.SYNOPSIS
  Homework Day 23, Exercise 2: an SBOM store. For every image the cluster runs, find or generate a
  CycloneDX SBOM in ONE folder, named by the image DIGEST (sha256_<hex>.cdx.json).

.DESCRIPTION
  1. Ask Kubernetes what runs: every container status has .image (the tag you asked for) and
     .imageID (what the node actually runs, with its digest).
  2. Deduplicate by digest: ten pods of the same image = one SBOM.
  3. If <store>\sha256_<hex>.cdx.json exists: "found", nothing to do (an SBOM is per digest, forever).
  4. Otherwise generate it with syft: first from the registry BY DIGEST (exact bytes), and if that
     fails (images loaded with `kind load` exist in no registry), from the local Docker image by tag,
     but only if its digest matches what the cluster runs. If no source has those bytes: "missing".
  5. Write index.csv: digest, image, namespaces, status. That index is what sbom_query.py's
     answers get joined with ("which namespace runs the vulnerable digest?").

  Read-only towards the cluster (kubectl get). Pulls image layers from registries to read them.

.EXAMPLE
  C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1                                   # store in .\sbom-store
  C:\Workspace\aiops-training\heyjobs-labs\day23\sbom-store.ps1 -Store $HOME\sbom-store -Max 3     # try 3 images first
  python ...\patching\sbom\sbom_query.py $HOME\sbom-store --name urllib3 --below 2.0.0             # then ask questions
#>
param(
  [string] $Store = (Join-Path (Get-Location) 'sbom-store'),
  [int] $Max = 0                        # 0 = all images; a small number for a first try
)

if (-not (Get-Command syft -ErrorAction SilentlyContinue)) { Write-Error 'syft is required (winget install Anchore.Syft)'; exit 2 }
New-Item -ItemType Directory -Force $Store | Out-Null

# 1. what runs: one record per container, from the JSON (no jq; ConvertFrom-Json does it)
$pods = (kubectl get pods -A -o json | Out-String | ConvertFrom-Json).items
$rows = foreach ($p in $pods) {
  foreach ($cs in @($p.status.containerStatuses) + @($p.status.initContainerStatuses)) {
    if (-not $cs -or -not $cs.imageID) { continue }
    $digest = ([regex]::Match($cs.imageID, 'sha256:[0-9a-f]{64}')).Value
    if (-not $digest) { continue }
    [pscustomobject]@{ Digest = $digest; Image = $cs.image; ImageID = $cs.imageID; Namespace = $p.metadata.namespace }
  }
}

# 2. one entry per digest
$images = $rows | Group-Object Digest | ForEach-Object {
  [pscustomobject]@{
    Digest     = $_.Name
    Image      = $_.Group[0].Image
    ImageID    = $_.Group[0].ImageID
    Namespaces = (($_.Group.Namespace | Sort-Object -Unique) -join ' ')
  }
}
if ($Max -gt 0) { $images = $images | Select-Object -First $Max }
Write-Host ("{0} distinct digests running" -f @($images).Count)

# 3./4. find or generate
$index = foreach ($i in $images) {
  $file = Join-Path $Store (($i.Digest -replace ':', '_') + '.cdx.json')
  $status = 'found'
  if (-not (Test-Path $file)) {
    $status = 'missing'
    # a) from the registry by digest: repo@sha256:... (imageID usually is exactly that)
    $byDigest = if ($i.ImageID -match '^[^@]+@sha256:') { $i.ImageID -replace '^docker-pullable://', '' } else { $null }
    if ($byDigest) {
      syft "registry:$byDigest" -q -o "cyclonedx-json=$file" 2>$null
      if ($LASTEXITCODE -eq 0 -and (Test-Path $file)) { $status = 'generated (registry)' }
    }
    # b) from the local Docker daemon, only if it holds the same bytes
    if ($status -eq 'missing') {
      $localIds = @(docker image inspect $i.Image --format '{{.Id}} {{join .RepoDigests " "}}' 2>$null)
      if ($localIds -and ($localIds -join ' ') -match [regex]::Escape($i.Digest)) {
        syft "docker:$($i.Image)" -q -o "cyclonedx-json=$file" 2>$null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $file)) { $status = 'generated (local docker)' }
      }
    }
    if ($status -eq 'missing') { Remove-Item $file -ErrorAction SilentlyContinue }
  }
  Write-Host ("{0,-26} {1}  {2}" -f $status, $i.Digest.Substring(0, 19), $i.Image)
  [pscustomobject]@{ digest = $i.Digest; image = $i.Image; namespaces = $i.Namespaces; status = $status }
}

# 5. the index
$index | Export-Csv -NoTypeInformation -Encoding UTF8 (Join-Path $Store 'index.csv')
Write-Host "index: $(Join-Path $Store 'index.csv')"
if (@($index | Where-Object status -eq 'missing').Count -gt 0) { exit 1 }   # a gap in the store is worth failing on
exit 0
