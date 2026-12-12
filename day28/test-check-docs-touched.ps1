# The 7 cases of day-28-write-good-docs/docs-as-code/tests/test-check-docs-touched.sh, against check-docs-touched.ps1,
# in throwaway git repositories under $env:TEMP. No network. Run:  .\test-check-docs-touched.ps1
# Run on 2026-12-11: 7 of 7 ok.
$S = Join-Path $PSScriptRoot 'check-docs-touched.ps1'
$T = Join-Path $env:TEMP 'docs-gate-test'
$env:GIT_AUTHOR_NAME = 't'; $env:GIT_AUTHOR_EMAIL = 't@example.com'; $env:GIT_COMMITTER_NAME = 't'; $env:GIT_COMMITTER_EMAIL = 't@example.com'
$script:pass = 0; $script:fail = 0
$start = Get-Location

function New-Repo {
    Set-Location $env:TEMP
    Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
    New-Item -ItemType Directory -Force "$T\src", "$T\docs" | Out-Null
    Set-Location $T
    git init -q -b main; 'a' | Set-Content src\app.py; 'a' | Set-Content docs\guide.md
    git add -A; git commit -q -m base; git checkout -q -b feature
}
function Test-Gate($Name, $Want, $Ref = 'main') {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $S $Ref *> $null
    if ($LASTEXITCODE -eq $Want) { $script:pass++; "ok   $Name" } else { $script:fail++; "FAIL $Name (exit $LASTEXITCODE, wanted $Want)" }
}

New-Repo; 'b' | Add-Content src\app.py; git commit -qam 'change code only';                       Test-Gate 'code only fails' 1
New-Repo; 'b' | Add-Content src\app.py; 'b' | Add-Content docs\guide.md; git commit -qam 'both';   Test-Gate 'code and docs passes' 0
New-Repo; 'b' | Add-Content docs\guide.md; git commit -qam 'docs only';                           Test-Gate 'docs only passes' 0
New-Repo; 'b' | Add-Content src\app.py; git commit -q -am 'refactor' -m 'Docs: n/a pure refactor, no behaviour change'; Test-Gate 'waiver trailer passes' 0
New-Repo; 'b' | Add-Content src\app.py; git commit -q -am 'mentions docs' -m 'I forgot the docs: n/a is not a trailer here'; Test-Gate 'prose mention is not a waiver' 1
New-Repo; 'x' | Set-Content notes.txt; git add -A; git commit -qm 'non-code file';                Test-Gate 'non-code change passes' 0
Test-Gate 'unknown ref is a usage error' 2 'no-such-ref'

Set-Location $start; Remove-Item -Recurse -Force $T
"passed=$script:pass failed=$script:fail"
if ($script:fail) { exit 1 }
