# Lab 1 (Day 33) in Windows PowerShell 5.1: the course's lab1.sh, step by step.
# Needs: Docker Desktop, and a NATS server with JetStream reachable from containers at $env:NATS_URL.
#   docker run -d --name nats -p 4222:4222 -p 8222:8222 nats:2.11-alpine -js -m 8222
#   .\lab1.ps1
# The nats CLI runs in the natsio/nats-box container, so "localhost" from its point of view is the container itself:
# the server on your laptop is host.docker.internal. Safe to re-run: step 0 deletes the ENG stream.

if (-not $env:NATS_URL) { $env:NATS_URL = 'nats://host.docker.internal:4222' }

function nats { docker run --rm -i -e NATS_URL natsio/nats-box:latest nats @args }
function Step($text) { Write-Host "`n== $text" -ForegroundColor Cyan }
# Keep only the part of "info" output from the "State:" line on (Bash: sed -n '/^State:/,$p').
function From-State { $on = $false; foreach ($l in $input) { if ($l -match '^State:') { $on = $true }; if ($on) { $l } } }

Step "0. clean slate"
nats stream rm ENG -f 2>$null | Out-Null

Step "1. create the stream ENG: it captures everything published to eng.> and infra.>"
nats stream add ENG --subjects "eng.>,infra.>" --storage file --retention limits --max-age 7d --defaults | Out-Null
nats stream ls

Step "2. publish three messages (stored even though nobody is listening yet)"
# Windows PowerShell 5.1 strips unescaped inner double quotes from arguments to native programs (docker here),
# so every " inside the JSON is written as \" . The single quotes keep PowerShell itself away from the text.
nats pub eng.build.completed '{\"repo\":\"orders-api\",\"sha\":\"4f2a9c1\"}' | Out-Null
nats pub eng.build.completed '{\"repo\":\"billing-api\",\"sha\":\"9b1d7e0\"}' | Out-Null
nats pub infra.request.k8s   '{\"name\":\"orders\",\"env\":\"dev\"}' | Out-Null
nats stream info ENG | From-State

Step "3. a durable PULL consumer for build events only"
nats consumer add ENG build-worker --pull --filter "eng.build.completed" --ack explicit --deliver all --replay instant --max-deliver 4 --wait 30s --defaults | Out-Null
nats consumer info ENG build-worker | From-State

Step "4. take one message and ack it"
nats consumer next ENG build-worker --count 1 --ack

Step "5. take the next one but do NOT ack it: it stays pending and is redelivered after 30 s"
nats consumer next ENG build-worker --count 1 --no-ack
nats consumer info ENG build-worker | From-State

Step "6. replay: a brand-new consumer from the beginning sees ALL the history"
nats consumer add ENG auditor --pull --ack none --deliver all --replay instant --defaults | Out-Null
nats consumer next ENG auditor --count 3 --no-ack

Step "7. look at the stream and consumers"
nats stream info ENG | From-State
nats consumer ls ENG

Step "8. duplicate protection: the same Nats-Msg-Id twice inside the 2 minute window is stored once"
nats pub eng.test.once hello -H Nats-Msg-Id:demo-1 | Out-Null
nats pub eng.test.once hello -H Nats-Msg-Id:demo-1 | Out-Null
nats stream info ENG | Select-String 'Messages:'
