<#
.SYNOPSIS
  PowerShell port of day-10-local-platform/platform/platform ("the platform's front door"), plus
  Homework Day 25 Exercise 1: `new -Lang go` and `new -Canary`.

.EXAMPLE
  $P = 'C:\Workspace\aiops-training\heyjobs-labs\day25\platform.ps1'
  & $P help
  & $P new orders-api -Dir $HOME\heyjob-labs\apps -Database           # Python app (the course template)
  & $P new stock-api  -Dir $HOME\heyjob-labs\apps -Lang go -Canary    # Go app, released through Flagger
  & $P db orders-api -DryRun                                          # provision-db.ps1 (with a connection limit)
  & $P inventory                                                      # what data services does the cluster run?

.NOTES
  The course template is read from the course repo (never modified). Extras (Go files, Canary) come
  from template-extras\ next to this script. `bucket` and `request` are not ported: see HOMEWORK-ANSWERS.
#>
param(
  [Parameter(Position = 0)] [string] $Command = 'help',
  [Parameter(Position = 1)] [string] $Name,
  [string] $Dir = '.',
  [ValidateSet('python', 'go')] [string] $Lang = 'python',
  [switch] $Database,          # not "-Db": PowerShell reserves -db as an alias of -Debug
  [switch] $Bucket,
  [switch] $Canary,
  [switch] $DryRun
)

$Here     = $PSScriptRoot
$Course   = 'C:\Workspace\aiops-training\day-10-local-platform\platform'
$Template = Join-Path $Course 'app-template'
$Extras   = Join-Path $Here 'template-extras'

function Show-Usage {
@'
platform: the paved road for hosting an app (PowerShell)

Usage:
  platform.ps1 new <name> [-Dir DIR] [-Lang python|go] [-Canary] [-Database] [-Bucket]
  platform.ps1 db <name> [-DryRun]          provision a database + Secret in the shared Postgres
  platform.ps1 inventory                    list datastores, PVCs and their memory requests
  platform.ps1 help

Rules for <name>: lowercase letters, digits and dashes; starts with a letter; 2 to 31 characters.
'@
}

function Test-AppName([string] $n) { $n -cmatch '^[a-z][a-z0-9-]{1,30}$' }

function New-App {
  if (-not (Test-AppName $Name)) { Write-Error "invalid app name '$Name'. See: platform.ps1 help"; exit 2 }
  $dest = Join-Path $Dir $Name
  if (Test-Path $dest) { Write-Error "$dest already exists; refusing to overwrite"; exit 1 }
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item -Recurse -Force (Join-Path $Template '*') $dest            # '*' skips dot-files...
  Get-ChildItem -Force $Template -Filter '.*' | Copy-Item -Recurse -Force -Destination $dest   # ...so copy .gitignore, .dockerignore, .forgejo too

  if ($Lang -eq 'go') {
    # swap the Python starter for the Go one; docs, k8s, gatus entry and renovate.json stay
    Remove-Item -Recurse -Force (Join-Path $dest 'app.py'), (Join-Path $dest 'requirements.txt'), (Join-Path $dest 'tests'), (Join-Path $dest 'Dockerfile'), (Join-Path $dest '.dockerignore')
    Copy-Item -Recurse -Force (Join-Path $Extras 'lang-go\*') $dest
    Get-ChildItem -Force (Join-Path $Extras 'lang-go') -Filter '.*' | Copy-Item -Recurse -Force -Destination $dest
    # the Go app needs no Postgres egress unless you add a driver; the template's NetworkPolicy still allows it (harmless)
  }
  if ($Canary) {
    Copy-Item -Force (Join-Path $Extras 'canary\k8s\*') (Join-Path $dest 'k8s')     # canary.yaml + the TraefikService IngressRoute
    Remove-Item -Force (Join-Path $dest 'k8s\service.yaml')                          # Flagger owns the Services now
  }

  # replace the placeholder in every text file (Bash: find ... | sed -i "s/__APP__/name/g")
  Get-ChildItem -Recurse -File -Force $dest |
    Where-Object { $_.Extension -in '.md', '.py', '.yaml', '.yml', '.json', '.go', '.mod' -or $_.Name -eq 'Dockerfile' } |
    ForEach-Object {
      $t = [IO.File]::ReadAllText($_.FullName)
      if ($t.Contains('__APP__')) { [IO.File]::WriteAllText($_.FullName, $t.Replace('__APP__', $Name)) }   # no BOM, line endings kept
    }

  if ($Database -or $Bucket) {
    # label the namespace so the shared-services NetworkPolicy lets it in
    $nsFile = Join-Path $dest 'k8s\namespace.yaml'
    $lines = foreach ($l in [IO.File]::ReadAllLines($nsFile)) { $l; if ($l -match 'platform/owner') { '    platform/uses-data: "true"' } }
    [IO.File]::WriteAllText($nsFile, ($lines -join "`n") + "`n")
  }
  "created $dest  (lang: $Lang$(if ($Canary) { ', canary' }))"
  if ($Lang -eq 'go') { "next: cd $dest; docker run --rm -v `"`${PWD}:/src`" -w /src golang:1.23 go test ./..." }
  else { "next: cd $dest; python -m venv .venv; .\.venv\Scripts\Activate.ps1; pip install -r requirements.txt pytest; pytest -q" }
  if ($Database) { "next: platform.ps1 db $Name" }
  if ($Bucket) { "next: provision a bucket (not ported; see HOMEWORK-ANSWERS)" }
}

function Show-Inventory {
  # PowerShell version of inventory.sh (jq + column -> ConvertFrom-Json + Format-Table). Read-only.
  $pattern = 'postgres|mysql|mariadb|mongo|redis|valkey|clickhouse|nats|minio|seaweedfs|rabbitmq|kafka|opensearch|elasticsearch'
  '== StatefulSets and Deployments whose image looks like a datastore'
  $objs = (kubectl get sts,deploy -A -o json | Out-String | ConvertFrom-Json).items
  $objs | ForEach-Object {
    $o = $_
    $o.spec.template.spec.containers | Where-Object { $_.image -match $pattern } |
      ForEach-Object { [pscustomobject]@{ KIND = $o.kind; NAMESPACE = $o.metadata.namespace; NAME = $o.metadata.name; IMAGE = $_.image } }
  } | Sort-Object KIND, NAMESPACE, NAME -Unique | Format-Table -AutoSize
  '== Persistent volume claims'
  kubectl get pvc -A -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,SIZE:.spec.resources.requests.storage,CLASS:.spec.storageClassName
  ''
  '== Memory requested by datastore-looking pods (MiB, rough)'
  $mib = 0
  foreach ($p in (kubectl get pods -A -o json | Out-String | ConvertFrom-Json).items) {
    foreach ($c in $p.spec.containers) {
      if ($c.image -notmatch $pattern) { continue }
      $m = "$($c.resources.requests.memory)"
      if ($m -match '^(\d+)Gi$') { $mib += [int]$Matches[1] * 1024 } elseif ($m -match '^(\d+)Mi$') { $mib += [int]$Matches[1] }
    }
  }
  $mib
}

switch ($Command) {
  'new'       { New-App }
  'db'        { if (-not (Test-AppName $Name)) { Write-Error 'invalid app name'; exit 2 }
                if ($DryRun) { & (Join-Path $Here 'provision-db.ps1') $Name -DryRun } else { & (Join-Path $Here 'provision-db.ps1') $Name } }
  'inventory' { Show-Inventory }
  { $_ -in 'help', '-h', '--help' } { Show-Usage }
  default     { Write-Error "unknown command '$Command'"; Show-Usage; exit 2 }
}
