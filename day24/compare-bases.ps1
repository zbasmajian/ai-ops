<#
.SYNOPSIS
  PowerShell version of day-23-server-and-application-patching/patching/containers/compare-bases.sh:
  build the patch-demo app on several bases and print size and HIGH/CRITICAL counts side by side.

.EXAMPLE
  cd C:\Workspace\aiops-training\day-23-server-and-application-patching\patching
  C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1
  C:\Workspace\aiops-training\heyjobs-labs\day24\compare-bases.ps1 -Variants slim, slim-hardened     # fewer builds, less memory

.NOTES
  Uses the trivy.exe from Day 8 instead of the course's pinned Trivy container, and ConvertFrom-Json
  instead of jq. Counts change daily (new advisories, new base digests): always write the date next to them.
  Builds run one after another; each build + scan is the memory-heavy part.
#>
param([string[]] $Variants = @('full', 'slim', 'alpine', 'slim-hardened'))

if (-not (Test-Path containers\Dockerfile.slim)) { Write-Error 'run me from the patching folder'; exit 2 }
"{0}  (trivy {1})" -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), ((trivy --version | Select-Object -First 1) -replace 'Version: ', '')
'{0,-16} {1,8} {2,6} {3,9}' -f 'VARIANT', 'SIZE_MB', 'HIGH', 'CRITICAL'
foreach ($v in $Variants) {
  $tag = "patch-demo:base-$v"
  docker build -q -f "containers\Dockerfile.$v" -t $tag app | Out-Null
  if ($LASTEXITCODE -ne 0) { '{0,-16} build failed' -f $v; continue }
  $size = [int64](docker image inspect $tag --format '{{.Size}}')
  $vulns = (trivy image -q -f json $tag | Out-String | ConvertFrom-Json).Results |
    ForEach-Object { $_.Vulnerabilities } | Where-Object { $_ }
  $high = @($vulns | Where-Object Severity -eq 'HIGH').Count
  $crit = @($vulns | Where-Object Severity -eq 'CRITICAL').Count
  '{0,-16} {1,8} {2,6} {3,9}' -f $v, [math]::Round($size / 1MB), $high, $crit
}
