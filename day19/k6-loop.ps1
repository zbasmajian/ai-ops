# k6-loop.ps1: run the Day 18 loop.js again and again so the dashboards always have fresh data.
# A fixed version of day-19-observability-dashboards\dashboards\k6-in-cluster\loop.ps1, whose path
# ('..\..\monitoring\k6') points to a folder that doesn't exist.
# Uses k6 if it's installed, otherwise the grafana/k6 Docker image. Stop with Ctrl+C.
#
#   .\heyjobs-labs\day19\k6-loop.ps1                 # 5 requests/s, 10-minute rounds
#   .\heyjobs-labs\day19\k6-loop.ps1 -Rate 3 -Minutes 15
param([int]$Rate = 5, [int]$Minutes = 10, [string]$HostName = 'shop.localhost')

$k6dir = Join-Path $PSScriptRoot '..\..\day-18-monitoring-your-kubernetes-cluster\monitoring\k6'
$k6dir = (Resolve-Path $k6dir).Path
$useLocal = [bool](Get-Command k6 -ErrorAction SilentlyContinue)

while ($true) {
  Write-Host ("{0:HH:mm:ss} starting k6 round: {1}/s for {2}m ({3})" -f (Get-Date), $Rate, $Minutes, $(if ($useLocal) { 'local k6' } else { 'docker' }))
  if ($useLocal) {
    Push-Location $k6dir
    k6 run --quiet -e RATE=$Rate -e DURATION="${Minutes}m" -e BASE_URL="http://${HostName}:8080" loop.js
    Pop-Location
  } else {
    # inside a container *.localhost is the container itself: go to the host and send the Host header Traefik routes on
    docker run --rm -i -v "${k6dir}:/scripts" grafana/k6 run --quiet `
      -e RATE=$Rate -e DURATION="${Minutes}m" -e BASE_URL=http://host.docker.internal:8080 -e HOST_HEADER=$HostName `
      /scripts/loop.js
  }
  if ($LASTEXITCODE -ne 0) { Write-Host "k6 exited with $LASTEXITCODE (a threshold failed?); continuing" }
}
