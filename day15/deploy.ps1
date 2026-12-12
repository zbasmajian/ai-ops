<#
deploy.ps1: the PowerShell version of tools/deploy.sh (Day 15).
Asks the policy engine whether this deploy is allowed, then deploys with kubectl.

  .\heyjobs-labs\day15\deploy.ps1 IMAGE [-Service NAME] [-Namespace NS] [-DryRun]

Inputs it gathers (each can be overridden with an environment variable, for tests):
  coverage         reports\coverage.xml or reports\jacoco.xml        (override: $env:COVERAGE)
  vulnerabilities  reports\trivy-image.json or reports\trivy-fs.json (override: $env:VULN_CRITICAL + $env:VULN_HIGH)
  clock/timezone   now, in $env:TIMEZONE (default UTC)               (override: $env:NOW_NS)
Policy: $env:OPA_URL (an OPA server, e.g. http://localhost:8181), or if unset `opa eval` on
$env:POLICY_DIR (default: the course's day-15 policies). opa.exe is used if installed, else the
openpolicyagent/opa:1.0.0 container.

Exit codes: 0 deployed (or allowed in a dry run), 1 denied or deploy failed, 2 usage or missing input.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Image,
    [string]$Service,
    [string]$Namespace = 'apps',
    [switch]$DryRun
)

function Stop-Usage([string]$msg) { [Console]::Error.WriteLine("deploy.ps1: $msg"); exit 2 }

if (-not $Image) { Stop-Usage 'usage: deploy.ps1 IMAGE [-Service NAME] [-Namespace NS] [-DryRun]' }

$repoRoot  = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path          # C:\Workspace\aiops-training
$policyDir = if ($env:POLICY_DIR) { $env:POLICY_DIR } else { Join-Path $repoRoot 'day-15-guard-rails-and-opa\policies' }
$reportDir = if ($env:REPORT_DIR) { $env:REPORT_DIR } else { 'reports' }
$opaImage  = 'openpolicyagent/opa:1.0.0'

# Service name: last path segment of the image, without the tag or digest
# (registry.example:5000/hello-py-app:abc1234 -> hello-py-app).
if (-not $Service) { $Service = ($Image -split '/')[-1] -replace '[:@].*$', '' }

# --- coverage ---------------------------------------------------------------------------------
$coverage = $env:COVERAGE
if (-not $coverage) {
    foreach ($f in "$reportDir\coverage.xml", "$reportDir\jacoco.xml") {
        if (Test-Path $f) { $coverage = python (Join-Path $repoRoot 'tools\coverage_percent.py') $f; break }
    }
}
if (-not $coverage) { Stop-Usage "no coverage report in $reportDir and COVERAGE is not set" }

# --- vulnerabilities --------------------------------------------------------------------------
$critical = $env:VULN_CRITICAL; $high = $env:VULN_HIGH
if (-not $critical -or -not $high) {
    foreach ($f in "$reportDir\trivy-image.json", "$reportDir\trivy-fs.json") {
        if (Test-Path $f) {
            $report = Get-Content -Raw $f | ConvertFrom-Json
            $vulns  = @($report.Results | ForEach-Object { $_.Vulnerabilities } | Where-Object { $_ })
            $critical = @($vulns | Where-Object Severity -eq 'CRITICAL').Count
            $high     = @($vulns | Where-Object Severity -eq 'HIGH').Count
            break
        }
    }
}
if ("$critical" -eq '' -or "$high" -eq '') { Stop-Usage "no vulnerability report in $reportDir and VULN_CRITICAL/VULN_HIGH are not set" }

# --- clock --------------------------------------------------------------------------------------
$nowNs = if ($env:NOW_NS) { [long]$env:NOW_NS } else { [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() * [long]1000000 }
$zone  = if ($env:TIMEZONE) { $env:TIMEZONE } else { 'UTC' }

# --- the input document (built as an object, so no JSON quoting problems) ----------------------
$inputDoc = [ordered]@{
    service         = $Service
    image           = $Image
    coverage        = [double]$coverage
    vulnerabilities = [ordered]@{ critical = [int]$critical; high = [int]$high }
    timezone        = $zone
    now_ns          = $nowNs
}
$inputJson = $inputDoc | ConvertTo-Json -Depth 5 -Compress
# ConvertTo-Json writes 42.0 as 42, and the policy's sprintf("%.1f") then prints "%!f(int=42)".
# Always send coverage with a decimal point.
$inputJson = $inputJson -replace '"coverage":(-?\d+)([,}])', '"coverage":$1.0$2'
Write-Output "deploy.ps1: asking the policy about: $inputJson"

# --- ask the policy -----------------------------------------------------------------------------
if ($env:OPA_URL) {
    try {
        $body = '{"input": ' + $inputJson + '}'
        $decision = (Invoke-RestMethod -Method Post "$($env:OPA_URL)/v1/data/deploy/decision" `
            -ContentType 'application/json' -Body $body).result
    } catch { Stop-Usage "could not reach the policy server at $($env:OPA_URL): $($_.Exception.Message)" }
} else {
    if (Get-Command opa -ErrorAction SilentlyContinue) {
        $raw = $inputJson | opa eval --format json --ignore 'sample-input-*' -d $policyDir --stdin-input 'data.deploy.decision'
    } else {
        $raw = $inputJson | docker run --rm -i -v "${policyDir}:/policies:ro" $opaImage `
            eval --format json --ignore 'sample-input-*' -d /policies --stdin-input 'data.deploy.decision'
    }
    # --ignore: the course folder also holds sample-input-*.json, which OPA would load as data and fail on (merge error)
    $decision = (($raw | Out-String) | ConvertFrom-Json).result[0].expressions[0].value
}

if ($null -eq $decision) { Stop-Usage 'the policy returned no decision (is the package named deploy?)' }

if ($decision.allow -ne $true) {
    Write-Output 'deploy.ps1: DENIED'
    $decision.reasons | ForEach-Object { Write-Output "  - $_" }
    exit 1
}

Write-Output 'deploy.ps1: ALLOWED'
Write-Output "+ kubectl -n $Namespace set image deploy/$Service $Service=$Image"
if ($DryRun) { Write-Output 'deploy.ps1: dry run, not deploying'; exit 0 }
kubectl -n $Namespace set image "deploy/$Service" "$Service=$Image"
if (-not $?) { exit 1 }
kubectl -n $Namespace rollout status "deploy/$Service" --timeout=180s
if (-not $?) { exit 1 }
exit 0
