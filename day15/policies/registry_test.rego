package deploy_test

import rego.v1

import data.deploy

# Same "everything is fine" input as deploy_test.rego, plus an image (rule 4 needs one).
good_with_image := object.union(good, {"image": "nexus.platform.svc.cluster.local:5000/hello-py-app:abc1234"})

test_allowed_from_our_registry if {
	deploy.allow with input as good_with_image
}

test_allowed_from_our_registry_by_digest if {
	deploy.allow with input as object.union(good, {"image": "localhost:30500/hello-py-app@sha256:0123456789abcdef"})
}

test_denied_from_docker_hub if {
	not deploy.allow with input as object.union(good, {"image": "docker.io/library/nginx:1.27"})
}

test_denied_without_a_registry if {
	# "nginx:1.27" means Docker Hub: no registry host at all.
	not deploy.allow with input as object.union(good, {"image": "nginx:1.27"})
}

test_denied_on_latest if {
	reasons := deploy.decision.reasons with input as object.union(good, {"image": "localhost:30500/hello-py-app:latest"})
	count(reasons) == 1
	some r in reasons
	contains(r, "moving tag latest")
}

test_denied_without_a_tag if {
	not deploy.allow with input as object.union(good, {"image": "localhost:30500/hello-py-app"})
}
