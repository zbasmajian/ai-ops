<#
rotate-db-password.ps1: PowerShell version of day-16-secrets-management-openbao/openbao/rotate-db-password.sh.

Rotate the hello-app database password: change it in Postgres, then in OpenBao.
The new value is generated here, printed nowhere, and stored only in those two places.
Real systems avoid the brief window where the two disagree by using two alternating users
or dynamic credentials (see TUTORIAL.md and homework Exercise 5).

  .\heyjobs-labs\day16\rotate-db-password.ps1
#>
$ErrorActionPreference = 'Stop'

# 24 random letters and digits from the OS's cryptographic random generator
# (the Bash version: tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24).
# Only letters and digits, so the value is safe inside SQL quotes and on a command line.
$alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
$bytes = New-Object byte[] 24
[Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
$newPassword = -join ($bytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })

# 1. Postgres first: from now on, logins with the old password fail.
kubectl -n data exec postgres-0 -- psql -U app -d app -v ON_ERROR_STOP=1 `
  -c "ALTER USER app WITH PASSWORD '$newPassword';" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'changing the password in Postgres failed' }

# 2. Then OpenBao: ESO copies it into the db-credentials Secret at its next refresh.
kubectl -n openbao exec openbao-0 -- env BAO_TOKEN=root BAO_ADDR=http://127.0.0.1:8200 `
  bao kv put secret/hello-app/db username=app "password=$newPassword" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'writing the password to OpenBao failed (Postgres already has the new one!)' }

Remove-Variable newPassword, bytes
Write-Output ("rotated at {0:HH:mm:ss}Z: Postgres and OpenBao now hold the new password." -f [DateTime]::UtcNow)
