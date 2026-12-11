# PowerShell version of day-10-local-platform/platform/nexus-repos.sh (Windows PowerShell 5.1).
# Creates three hosted repositories in Nexus through its REST API: Docker (port 5000), Maven, PyPI.
# Usage (from the repo root, after Step 7 set the password):
#   $env:NEXUS_PASSWORD = ...        # Step 7 does this
#   .\heyjobs-labs\day10\nexus-repos.ps1
# HTTP 201 = created, HTTP 400 = already exists (fine: safe to run twice). Anything else stops with the error.
param([string]$BaseUrl = 'http://localhost:30081')

$ErrorActionPreference = 'Stop'
if (-not $env:NEXUS_PASSWORD) { throw 'Set $env:NEXUS_PASSWORD first (Step 7).' }

$headers = @{
    Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("admin:$env:NEXUS_PASSWORD"))
}
$storage = @{ blobStoreName = 'default'; strictContentTypeValidation = $true; writePolicy = 'ALLOW' }

# API path -> request body (the same bodies as the .sh script, built as PowerShell objects)
$repos = [ordered]@{
    'docker/hosted' = @{ name = 'docker-hosted';  online = $true; storage = $storage
                         docker = @{ v1Enabled = $false; forceBasicAuth = $true; httpPort = 5000 } }
    'maven/hosted'  = @{ name = 'maven-releases'; online = $true; storage = $storage
                         maven = @{ versionPolicy = 'RELEASE'; layoutPolicy = 'STRICT' } }
    'pypi/hosted'   = @{ name = 'pypi-hosted';    online = $true; storage = $storage }
}

foreach ($path in $repos.Keys) {
    $body = $repos[$path] | ConvertTo-Json -Depth 5        # object -> JSON text
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$BaseUrl/service/rest/v1/repositories/$path" `
                -Headers $headers -ContentType 'application/json' -Body $body
        $code = [int]$r.StatusCode
    } catch {
        if (-not $_.Exception.Response) { throw }          # no HTTP answer at all (Nexus down, wrong port)
        $code = [int]$_.Exception.Response.StatusCode
        if ($code -ne 400) {
            "POST $path -> HTTP $code"
            $_.ErrorDetails.Message
            exit 1
        }
    }
    "POST $path -> HTTP $code"
}
