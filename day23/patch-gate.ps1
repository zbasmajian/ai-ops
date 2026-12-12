<#
.SYNOPSIS
  PowerShell version of day-23-server-and-application-patching/patching/ci/patch-gate.sh.
  Scan the dependency files and the image, write a CycloneDX SBOM, and fail when a FIXABLE
  HIGH/CRITICAL finding exists.

.EXAMPLE
  cd C:\Workspace\aiops-training\day-23-server-and-application-patching\patching
  C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 patch-demo:1.0.0          # expect GATE FAILED
  C:\Workspace\aiops-training\heyjobs-labs\day23\patch-gate.ps1 patch-demo:1.0.1          # expect GATE PASSED (if nothing new was published)

  Exit codes: 0 clean, 1 findings, 2 usage/tooling problem (same as the course script).

.NOTES
  Differences from the course script, on purpose:
  - uses the trivy.exe and syft.exe installed on Day 8 (winget) instead of the pinned containers;
    the course pins aquasec/trivy:0.58.1, which is old by now and has its own CVEs.
  - writes the SBOM to .\out\ under the CURRENT folder (run it from the patching folder, or a copy).
#>
param(
  [Parameter(Position = 0)] [string] $Image,
  [Parameter(Position = 1)] [string] $Src = 'app'
)

if (-not $Image) { Write-Error 'usage: patch-gate.ps1 <image> [source-dir]'; exit 2 }
foreach ($tool in 'trivy', 'syft', 'docker') {
  if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) { Write-Error "$tool is required (winget install AquaSecurity.Trivy / Anchore.Syft)"; exit 2 }
}
if (-not (Test-Path $Src)) { Write-Error "source folder '$Src' not found (run from the patching folder)"; exit 2 }

$out = Join-Path (Get-Location) 'out'
New-Item -ItemType Directory -Force $out | Out-Null

Write-Host '== 1. dependency files (before building anything)'
trivy fs --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 $Src
$fsRc = $LASTEXITCODE

Write-Host '== 2. the image'
trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 $Image
$imgRc = $LASTEXITCODE

Write-Host '== 3. SBOM (CycloneDX)'
$name = $Image -replace '[/:@]', '_'                 # patch-demo:1.0.0 -> patch-demo_1.0.0 (Bash: tr '/:@' '___')
$sbom = Join-Path $out "$name.cdx.json"
syft $Image -q -o "cyclonedx-json=$sbom"
if ($LASTEXITCODE -ne 0) { Write-Error 'syft failed'; exit 2 }
Write-Host "wrote $sbom"

if ($fsRc -ne 0 -or $imgRc -ne 0) {
  Write-Host "GATE FAILED: fixable HIGH/CRITICAL findings (fs=$fsRc image=$imgRc)" -ForegroundColor Red
  exit 1
}
Write-Host 'GATE PASSED' -ForegroundColor Green
exit 0
