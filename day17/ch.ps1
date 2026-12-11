# ch.ps1: a PowerShell "ch" command that sends SQL to ClickHouse inside the cluster.
# The course uses a Bash alias `ch` (cat file.sql | ch). This is the Windows PowerShell 5.1 version.
#
# Load it once per PowerShell window (dot-source: the leading ". " keeps the function after the script ends):
#   . C:\Workspace\aiops-training\heyjobs-labs\day17\ch.ps1
#
# Use it:
#   ch 'SELECT version()'                                           # a query as an argument (single quotes!)
#   Get-Content day-17-observability\observability\queries\02-recent-logs.sql | ch
#   Get-Content ...\04-logs-for-one-trace.sql | ch -Param @{ trace_id = $TID }
#   ch 'SELECT * FROM otel.otel_logs LIMIT 1' -Format Vertical       # one column per line
#
# Why it works in Windows PowerShell 5.1:
#   - The SQL goes to clickhouse-client on STDIN, never as a program argument, so the double quotes that
#     PowerShell 5.1 strips from native-program arguments can't break it.
#   - The password is never on your machine: `$CLICKHOUSE_PASSWORD` is expanded by the shell INSIDE the
#     ClickHouse pod, where the StatefulSet put it as an environment variable from the Secret.
#   - output_format_pretty_grid_charset=ASCII draws the table with + - | instead of Unicode box lines,
#     which a Windows console would garble.

function ch {
  [CmdletBinding()]
  param(
    [Parameter(Position = 0)][string]$Query,
    [Parameter(ValueFromPipeline = $true)][string]$InputLine,
    [hashtable]$Param = @{},
    [string]$Format = 'PrettyCompactMonoBlock',
    [string]$Namespace = 'observability',
    [string]$Pod = 'clickhouse-0'
  )
  begin { $lines = New-Object System.Collections.Generic.List[string] }
  process { if ($null -ne $InputLine) { $lines.Add($InputLine) } }
  end {
    $sql = if ($Query) { $Query } else { $lines -join "`n" }
    if (-not $sql.Trim()) { Write-Error 'ch: no SQL given (pass a query or pipe a .sql file in)'; return }
    $params = ($Param.GetEnumerator() | ForEach-Object { "--param_$($_.Key)=$($_.Value)" }) -join ' '
    # One string for `sh -c`. The backtick before $CLICKHOUSE_PASSWORD stops PowerShell from expanding it,
    # so the pod's shell does. No double quotes inside, so nothing gets stripped.
    $cmd = "exec clickhouse-client --user otel --password `$CLICKHOUSE_PASSWORD --database otel " +
           "--multiquery --format $Format --output_format_pretty_grid_charset=ASCII $params"
    $sql | kubectl -n $Namespace exec -i $Pod -c clickhouse -- sh -c $cmd
  }
}

Write-Host "ch is ready: ch 'SELECT 1'   or   Get-Content file.sql | ch"
