<#
  new-workcopy.ps1: make a private working copy of the Days 29-32 code (ai-devex) with its own venv.

  Why a copy: you will edit specs, skills, tasks and the pipeline for the homework, and the tests write
  caches and out\ folders. A copy keeps the course repo clean (git status stays empty there).

  It copies TWO folders, keeping their relative position, because incident-to-pr\pipeline.py finds the
  coverage tool at ..\..\..\capstone\measure\measure.py:

    <Dest>\day-29-ai-tools-foundations\ai-devex\   (the code for Days 29-32)
    <Dest>\capstone\measure\                       (measure.py, used by the Day 32 pipeline)

  Then it creates <Dest>\day-29-ai-tools-foundations\ai-devex\.venv and installs pytest, pytest-cov and
  pyyaml. It does NOT install chdb: chdb has no Windows wheel (pip fails with ResolutionImpossible).
  The ClickHouse tests run in a Linux container instead (TUTORIAL Day 29, Step 6).

  Usage (from anywhere):
    C:\Workspace\aiops-training\heyjobs-labs\day29\new-workcopy.ps1
    C:\Workspace\aiops-training\heyjobs-labs\day29\new-workcopy.ps1 -Dest D:\work\aidevex -Force

  -Force deletes an existing <Dest> first (your edits in it are lost).
#>
param(
  [string]$Course = 'C:\Workspace\aiops-training',
  [string]$Dest   = "$HOME\aidevex-work",
  [switch]$Force
)
$ErrorActionPreference = 'Stop'

if (Test-Path $Dest) {
  if (-not $Force) { throw "$Dest already exists. Use it as it is, or run again with -Force to start over (deletes your edits there)." }
  Remove-Item -Recurse -Force $Dest
}

New-Item -ItemType Directory -Force "$Dest\day-29-ai-tools-foundations", "$Dest\capstone" | Out-Null
Copy-Item -Recurse "$Course\day-29-ai-tools-foundations\ai-devex" "$Dest\day-29-ai-tools-foundations\ai-devex"
Copy-Item -Recurse "$Course\capstone\measure" "$Dest\capstone\measure"
# leftovers from earlier runs in the course folder are not worth copying
Get-ChildItem $Dest -Recurse -Directory -Force |
  Where-Object { $_.Name -in '__pycache__', '.pytest_cache', '.venv', 'out', 'reports' } |
  Sort-Object FullName -Descending | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

$app = "$Dest\day-29-ai-tools-foundations\ai-devex"
Write-Host "creating the venv in $app\.venv ..."
python -m venv "$app\.venv"
if ($LASTEXITCODE -ne 0) { throw 'python -m venv failed: is Python 3.12 on PATH? (python --version)' }
& "$app\.venv\Scripts\python.exe" -m pip install -q --disable-pip-version-check pytest pytest-cov pyyaml
if ($LASTEXITCODE -ne 0) { throw 'pip install failed (network? proxy?)' }

Write-Host ''
Write-Host "done. Next:"
Write-Host "  cd $app"
Write-Host "  .\.venv\Scripts\Activate.ps1"
Write-Host "  python -m pytest tests -q"
