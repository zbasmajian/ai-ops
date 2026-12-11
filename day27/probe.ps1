# PowerShell version of day-27-durable-workflows-temporal/temporal/multicluster/probe.sh (Exercise 9, optional part).
# Two extra kind clusters ("common" and "app-foo") on the same Docker network "kind"; app-foo reaches common's Postgres
# through a selector-less Service + EndpointSlice pointing at common's node IP and NodePort 30432.
#   .\probe.ps1 up       create both clusters, Postgres in common, the link in app-foo
#   .\probe.ps1 check    from a pod in app-foo: DNS, pg_isready, a query
#   .\probe.ps1 cleanup  delete both clusters
# Each extra kind cluster is a full control plane (roughly 0.5-1 GB): stop other things first. NOT run when written (2026-12-11).
param([ValidateSet('up', 'check', 'cleanup')] [string]$Action = 'up')
$ErrorActionPreference = 'Stop'
$mc = 'C:\Workspace\aiops-training\day-27-durable-workflows-temporal\temporal\multicluster'

switch ($Action) {
    'up' {
        $clusters = kind get clusters
        if ($clusters -notcontains 'common')  { kind create cluster --config "$mc\kind-common.yaml" }
        if ($clusters -notcontains 'app-foo') { kind create cluster --config "$mc\kind-app-foo.yaml" }
        kubectl --context kind-common apply -f "$mc\common-postgres.yaml"
        kubectl --context kind-common -n shared rollout status deploy/postgres --timeout=180s
        # The node container's IP on Docker's "kind" network. Read the networks as JSON and pick it in PowerShell:
        # a Go template with "kind" in it would lose its inner quotes on the way to docker (Windows PowerShell 5.1).
        $ip = (docker inspect -f '{{json .NetworkSettings.Networks}}' common-control-plane | ConvertFrom-Json).kind.IPAddress
        if (-not $ip) { throw 'could not read the common node IP' }
        "common node IP on the kind network: $ip"
        (Get-Content "$mc\app-foo-link.yaml.tpl") -replace '__COMMON_NODE_IP__', $ip | kubectl --context kind-app-foo apply -f -
        'now run: .\probe.ps1 check'
    }
    'check' {
        # The sh -c script runs in the Linux pod. It uses only single quotes inside (doubled '' in PowerShell): inner double
        # quotes would be stripped by Windows PowerShell 5.1 when it calls kubectl.
        kubectl --context kind-app-foo -n platform-link run probe --rm -i --restart=Never --image=postgres:17-alpine `
            --env=PGPASSWORD=demo-only-not-a-secret --command -- sh -c `
            'getent hosts shared-postgres.platform-link.svc.cluster.local; pg_isready -h shared-postgres.platform-link.svc.cluster.local -p 5432; psql -h shared-postgres.platform-link.svc.cluster.local -U postgres -tAc ''select current_database(), inet_server_addr()'''
    }
    'cleanup' {
        kind delete cluster --name app-foo
        kind delete cluster --name common
    }
}
