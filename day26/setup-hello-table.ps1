# Create the database "hello", table "greetings" and varchar column "name" that the write-row function writes to.
# PowerShell version of what setup_tables.py does for the guestbook. Safe to run twice (409 = "already there").
# Needs (in this window):  $env:APPWRITE_PROJECT_ID  and  $env:APPWRITE_API_KEY  (a key with databases/tables/columns write scopes)
# Uses http://127.0.0.1:8080 + a Host header, so it works even without a hosts-file entry for appwrite.localhost.
# NOT run against a live Appwrite when written (2026-12-11): the routes are the ones setup_tables.py uses (Appwrite tablesdb API).
$ErrorActionPreference = 'Stop'
foreach ($v in 'APPWRITE_PROJECT_ID', 'APPWRITE_API_KEY') {
    if (-not (Test-Path "Env:\$v")) { throw "set `$env:$v first" }
}
$base = 'http://127.0.0.1:8080/v1'
$headers = @{
    Host                 = 'appwrite.localhost'
    'X-Appwrite-Project' = $env:APPWRITE_PROJECT_ID
    'X-Appwrite-Key'     = $env:APPWRITE_API_KEY
}

function Invoke-Appwrite($Method, $Path, $Body) {
    $json = if ($Body) { $Body | ConvertTo-Json -Compress } else { $null }
    try {
        Invoke-RestMethod -Method $Method "$base$Path" -Headers $headers -ContentType application/json -Body $json
    } catch {
        $code = [int]$_.Exception.Response.StatusCode
        if ($code -eq 409) { "$Method $Path -> 409 (already there)" ; return }
        throw "$Method $Path -> HTTP $code : $($_.ErrorDetails.Message)"
    }
}

Invoke-Appwrite Post '/tablesdb' @{ databaseId = 'hello'; name = 'Hello' } | Out-Null
Invoke-Appwrite Post '/tablesdb/hello/tables' @{ tableId = 'greetings'; name = 'Greetings' } | Out-Null
Invoke-Appwrite Post '/tablesdb/hello/tables/greetings/columns/varchar' @{ key = 'name'; size = 100; required = $true } | Out-Null

for ($i = 0; $i -lt 30; $i++) {          # columns are created asynchronously: wait for "available"
    $cols = (Invoke-Appwrite Get '/tablesdb/hello/tables/greetings/columns').columns
    if ($cols -and -not ($cols | Where-Object status -ne 'available')) {
        "ready: " + (($cols | ForEach-Object key) -join ', ')
        return
    }
    Start-Sleep -Seconds 1
}
Write-Error 'column not available yet: check the console, then run this again'
