<#
secure.ps1: the PowerShell version of the "secure" step of tools/build.sh (Day 14).

  .\secure.ps1 [-Dir DIR] [-ReportDir reports] [-DryRun]

Runs the same two scanners as build.sh's step_secure, with the same flags:
  1. gitleaks detect: secrets in the git HISTORY of DIR (every commit; untracked files are not scanned)
  2. trivy fs --scanners vuln,secret: vulnerable dependencies + secrets in the files on disk now
gitleaks runs in the zricethezav/gitleaks container (no install needed). trivy runs from trivy.exe
if it is installed (Day 8), else in the aquasec/trivy container.

Like build.sh, gitleaks picks up .gitleaks.toml (config) and .gitleaksignore (accepted findings)
from the root of DIR by itself.

Exit codes: 0 both scanners clean, 1 a scanner found something, 2 usage error.
#>
[CmdletBinding()]
param(
    [string]$Dir = '.',
    [string]$ReportDir = 'reports',
    [string]$Severity = 'HIGH,CRITICAL',
    [switch]$DryRun
)

$gitleaksImage = 'zricethezav/gitleaks:v8.21.2'     # the version pinned in tools/versions.env
$trivyImage    = 'aquasec/trivy:0.58.1'             # only used when trivy.exe is not installed

if (-not (Test-Path $Dir)) { [Console]::Error.WriteLine("secure.ps1: cannot enter $Dir"); exit 2 }
$src = (Resolve-Path $Dir).Path
Write-Output "secure.ps1: dir=$src reports=$ReportDir dry-run=$DryRun"
if (-not $DryRun) { New-Item -ItemType Directory -Force (Join-Path $src $ReportDir) | Out-Null }

$failed = $false

# 1. gitleaks: the repository is mounted at /repo; the report lands in DIR\reports\gitleaks.json.
$gl = @('run', '--rm', '-v', "${src}:/repo", $gitleaksImage,
        'detect', '--source', '/repo', '--redact', '--no-banner', '--exit-code', '1',
        '--report-format', 'json', '--report-path', "/repo/$ReportDir/gitleaks.json")
Write-Output "`n==> gitleaks (git history)"
Write-Output "+ docker $($gl -join ' ')"
if (-not $DryRun) {
    docker @gl
    if ($LASTEXITCODE -ne 0) { $failed = $true }
}

# 2. trivy: files on disk now (tracked or not), dependencies + secrets.
Write-Output "`n==> trivy fs (files on disk)"
if (Get-Command trivy -ErrorAction SilentlyContinue) {
    $tv = @('fs', '--scanners', 'vuln,secret', '--severity', $Severity, '--exit-code', '1',
            '--format', 'json', '--output', (Join-Path $src "$ReportDir\trivy-fs.json"), $src)
    Write-Output "+ trivy $($tv -join ' ')"
    if (-not $DryRun) { trivy @tv; if ($LASTEXITCODE -ne 0) { $failed = $true } }
} else {
    $tv = @('run', '--rm', '-v', "${src}:/src", '-v', 'trivy-cache:/root/.cache', $trivyImage,
            'fs', '--scanners', 'vuln,secret', '--severity', $Severity, '--exit-code', '1',
            '--format', 'json', '--output', "/src/$ReportDir/trivy-fs.json", '/src')
    Write-Output "+ docker $($tv -join ' ')"
    if (-not $DryRun) { docker @tv; if ($LASTEXITCODE -ne 0) { $failed = $true } }
}

if ($failed) {
    [Console]::Error.WriteLine("secure.ps1: secure step found problems; see $ReportDir\gitleaks.json and $ReportDir\trivy-fs.json")
    exit 1
}
Write-Output "`n==> done: secure succeeded"
exit 0
