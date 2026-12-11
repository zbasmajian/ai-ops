<#
seed-demo.ps1: PowerShell version of day-14-secrets-detection/secrets/seed-demo.sh.

Creates a throwaway git repository that contains FAKE secrets, so scanners have something to find.
Three commits: README -> config.py with hard-coded credentials -> config.py reading the environment.
The current files end up clean, but the secrets stay in the history.

  .\heyjobs-labs\day14\seed-demo.ps1 [-Target DIR] [-Realistic]

-Target      where to create it (default: $HOME\scratch\secrets-demo). It must not exist yet.
-Realistic   use freshly generated fake values instead of the course's ones. The course's values
             contain "EXAMPLE" and "demo", which gitleaks 8.21.2 and trivy deliberately ignore
             (see TUTORIAL.md Step 3). The generated ones look like real keys, so scanners fire.
None of the values is a real credential.
#>
[CmdletBinding()]
param(
    [string]$Target = (Join-Path $HOME 'scratch\secrets-demo'),
    [switch]$Realistic
)
$ErrorActionPreference = 'Stop'

if (Test-Path $Target) {
    [Console]::Error.WriteLine("seed-demo.ps1: $Target already exists; remove it first")
    exit 2
}

function New-RandomString([string]$alphabet, [int]$length) {
    $bytes = New-Object byte[] $length
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })
}

if ($Realistic) {
    $awsId  = 'AKIA' + (New-RandomString 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567' 16)
    $awsKey = New-RandomString 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789' 40
    $dbPw   = New-RandomString 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789' 20
    $apiKey = New-RandomString '0123456789abcdef' 32
} else {
    $awsId  = 'AKIAIOSFODNN7EXAMPLE'
    $awsKey = 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY'
    $dbPw   = 'Sup3rS3cret-demo-password!'
    $apiKey = 'k8s-demo-4f9a7c1e2b6d8035a1c4e7f90b2d6a38'
}

# Write a file with Linux line endings and no byte-order mark (what the Bash script produces).
function Write-LabFile([string]$path, [string]$text) {
    [IO.File]::WriteAllText($path, $text.Replace("`r`n", "`n"))
}

New-Item -ItemType Directory -Force (Join-Path $Target 'app') | Out-Null
Push-Location $Target
try {
    git init -q -b main
    git config user.email 'student@example.com'
    git config user.name 'Student'
    git config core.autocrlf false          # keep the files byte-for-byte as written

    Write-LabFile "$Target\README.md" "# Secrets demo (fake values only)`n"
    git add README.md; git commit -q -m 'Add README'

    Write-LabFile "$Target\app\config.py" @"
import os

# Oops: credentials pasted straight into the source file.
AWS_ACCESS_KEY_ID = "$awsId"
AWS_SECRET_ACCESS_KEY = "$awsKey"
DB_PASSWORD = "$dbPw"
api_key = "$apiKey"

"@
    git add app/config.py; git commit -q -m 'Add application config'

    Write-LabFile "$Target\app\config.py" @'
import os

AWS_ACCESS_KEY_ID = os.environ["AWS_ACCESS_KEY_ID"]
AWS_SECRET_ACCESS_KEY = os.environ["AWS_SECRET_ACCESS_KEY"]
DB_PASSWORD = os.environ["DB_PASSWORD"]
api_key = os.environ["API_KEY"]

'@
    git add app/config.py; git commit -q -m 'Read credentials from the environment instead'
    if ($LASTEXITCODE -ne 0) { throw 'git commit failed' }
} finally {
    Pop-Location
}

Write-Output "Created $Target with 3 commits."
Write-Output 'The current files are clean, but the secrets are still in the history (git log -p).'
