# PowerShell port of tools/check-docs-touched.sh (the docs gate), for running it on Windows before you push.
# CI keeps using the Bash original (it runs in a Linux container); this file answers the same question locally.
#   .\check-docs-touched.ps1 [BASE_REF]          default: origin/main, else HEAD~1
# Passes when: no code path changed, OR a docs path changed, OR a commit in BASE..HEAD has a trailer line  Docs: n/a <reason>
# Exit codes: 0 pass, 1 gate failed, 2 usage or git problem.  Same regexes as the original (override with $env:DOCS_CODE_RE / $env:DOCS_DOCS_RE).
param([string]$Base = '')

$codeRe = if ($env:DOCS_CODE_RE) { $env:DOCS_CODE_RE } else { '^(src|app|cmd|internal|pkg|lib|python|java|go|k8s|deploy|charts|helm)/|\.(py|java|go|cs|ts|js|rs)$|(^|/)Dockerfile$' }
$docsRe = if ($env:DOCS_DOCS_RE) { $env:DOCS_DOCS_RE } else { '^docs/|(^|/)README(\.md)?$|(^|/)CHANGELOG(\.md)?$|(^|/)runbook\.md$|^adr/|\.mdx?$' }

git rev-parse --git-dir *> $null
if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine('check-docs-touched: not inside a git repository'); exit 2 }

if (-not $Base) {
    git rev-parse --verify -q origin/main *> $null
    if ($LASTEXITCODE -eq 0) { $Base = 'origin/main' }
    else {
        git rev-parse --verify -q 'HEAD~1' *> $null
        if ($LASTEXITCODE -eq 0) { $Base = 'HEAD~1' }
        else { [Console]::Error.WriteLine('check-docs-touched: no base ref to compare with (pass one as an argument)'); exit 2 }
    }
}
git rev-parse --verify -q $Base *> $null
if ($LASTEXITCODE -ne 0) { [Console]::Error.WriteLine("check-docs-touched: unknown ref $Base"); exit 2 }

# -cmatch: case-sensitive like grep -E. @() keeps a single result a list.
$changed = @(git diff --name-only "$Base...HEAD")
$code = @($changed | Where-Object { $_ -cmatch $codeRe -and $_ -cnotmatch $docsRe })
$docs = @($changed | Where-Object { $_ -cmatch $docsRe })

if ($code.Count -eq 0) { 'docs gate: no code changes, nothing to check'; exit 0 }
if ($docs.Count -gt 0) { "docs gate: code and docs both changed ($($docs.Count) docs file(s))"; exit 0 }

# Trailer lines anywhere in the commit messages; -match is case-insensitive like grep -i.
$waiver = @(git log --format=%B "$Base..HEAD" | Where-Object { $_ -match '^Docs: n/a( .+)?$' })
if ($waiver.Count -gt 0) { "docs gate: waived by trailer: $($waiver[0])"; exit 0 }

[Console]::Error.WriteLine('docs gate FAILED: code changed but no documentation did.')
[Console]::Error.WriteLine('Changed code files:')
$code | ForEach-Object { [Console]::Error.WriteLine("  - $_") }
[Console]::Error.WriteLine('Fix: update the README, runbook, ADR or docs page that describes this change.')
[Console]::Error.WriteLine('If no doc is needed, add a commit trailer with a reason, for example:  Docs: n/a refactor with no behaviour change')
exit 1
