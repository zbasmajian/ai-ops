<#
.SYNOPSIS
  PowerShell port of day-10-local-platform/platform/shared-services/bin/provision-db.sh, plus
  Homework Day 25 Exercise 2: a per-app CONNECTION LIMIT.
  Give an app its own database and role in the shared Postgres, and hand it the connection details
  as a Secret.

.EXAMPLE
  .\provision-db.ps1 orders-api -DryRun                  # print the SQL (password masked), change nothing
  .\provision-db.ps1 orders-api                          # sts/postgres in platform-data + Secret orders-api/orders-api-db
  .\provision-db.ps1 alpha -LocalContainer pg            # against a local `docker run postgres` named pg (testing)
  $env:APP_NS = 'temporal'; .\provision-db.ps1 temporal-visibility    # Secret in another namespace

.NOTES
  Idempotent: running it again keeps the existing password (read back from the app's Secret) and
  re-applies grants and the limit. The password goes to psql over stdin, never on a command line.
#>
param(
  [Parameter(Mandatory, Position = 0)] [string] $App,
  [switch] $DryRun,
  # Exercise 2. Why 20: the shared server has max_connections = 100 (Postgres default), 3 of them
  # reserved for superusers -> 97 for apps. An app from the template runs 2 replicas; a small pool of
  # ~5 connections per replica = 10, plus headroom for a rolling update (old + new pods overlap: 20)
  # and nothing for a third. 20 per app lets ~4 apps run at full use before the server is full; past
  # that, raise max_connections or put PgBouncer in front. The point: one leaky app hits ITS limit
  # ("too many connections for role") instead of taking every connection from every other app.
  [ValidateRange(1, 500)] [int] $ConnectionLimit = 20,
  [string] $LocalContainer = ''          # testing only: use `docker exec -i <name> psql` instead of kubectl
)

if ($App -cnotmatch '^[a-z][a-z0-9-]{1,30}$') { Write-Error "usage: provision-db.ps1 <app> [-DryRun]   (app: lowercase letters, digits, dashes)"; exit 2 }
$name   = $App -replace '-', '_'                   # SQL identifier: dashes become underscores
$pgns   = if ($env:PGNS) { $env:PGNS } else { 'platform-data' }
$secret = "$App-db"
$ns     = if ($env:APP_NS) { $env:APP_NS } else { $App }

function New-HexPassword {
  $b = New-Object byte[] 16
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)     # crypto-strength random (Bash: openssl rand -hex 16)
  -join ($b | ForEach-Object { $_.ToString('x2') })
}

$existing = ''
if (-not $DryRun -and -not $LocalContainer) {
  $b64 = kubectl -n $ns get secret $secret -o jsonpath='{.data.PGPASSWORD}' 2>$null
  if ($b64) { $existing = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64)) }
}
$password = if ($existing) { $existing } else { New-HexPassword }
if ($password -notmatch '^[0-9a-f]+$') { Write-Error 'unexpected password format'; exit 1 }

function Get-Sql([string] $shown) {
  # psql variables (:'role') quote safely; format('%I' / '%L') quotes identifiers / literals.
  # A here-string with "@: PowerShell fills in $name, $shown, $ConnectionLimit; backslashes stay as they are.
@"
\set ON_ERROR_STOP on
\set db '$name'
\set role '$name'
\set pw '$shown'
\set connlimit $ConnectionLimit
SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'role', :'pw')
 WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = :'role') \gexec
SELECT format('ALTER ROLE %I PASSWORD %L', :'role', :'pw') \gexec
SELECT format('ALTER ROLE %I CONNECTION LIMIT %s', :'role', :connlimit) \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'role')
 WHERE NOT EXISTS (SELECT FROM pg_database WHERE datname = :'db') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'db') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I', :'db', :'role') \gexec
"@
}

if ($DryRun) {
  "-- would run against sts/postgres in namespace ${pgns}:"
  Get-Sql '***'
  "-- would create Secret $secret in namespace $ns with PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD"
  exit 0
}

if ($LocalContainer) {
  Get-Sql $password | docker exec -i $LocalContainer psql -U postgres -X -q -f -
} else {
  Get-Sql $password | kubectl -n $pgns exec -i sts/postgres -- psql -U postgres -X -q -f -
}
if ($LASTEXITCODE -ne 0) { Write-Error 'psql failed'; exit 1 }

if ($LocalContainer) {
  "database '$name' ready (local container $LocalContainer, connection limit $ConnectionLimit); no Secret in local mode"
  "password (local test only): $password"
  exit 0
}

kubectl get ns $ns 2>$null | Out-Null
if ($LASTEXITCODE -ne 0) { kubectl create namespace $ns | Out-Null }
kubectl -n $ns create secret generic $secret `
  "--from-literal=PGHOST=postgres.$pgns.svc.cluster.local" --from-literal=PGPORT=5432 `
  "--from-literal=PGDATABASE=$name" "--from-literal=PGUSER=$name" "--from-literal=PGPASSWORD=$password" `
  --dry-run=client -o yaml | kubectl apply -f -
"database '$name' ready (connection limit $ConnectionLimit); Secret $ns/$secret created or updated"
