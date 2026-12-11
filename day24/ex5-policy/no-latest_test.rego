package patching.images_test

import rego.v1

import data.patching.images

# A compliant container: pinned tag, memory limit. The course's tests used containers WITHOUT limits;
# with the new rule those would now get one extra deny each, so the helper adds a limit.
deploy(image) := {"spec": {"template": {"spec": {"containers": [{"name": "app", "image": image, "resources": {"limits": {"memory": "128Mi"}}}]}}}}

test_pinned_tag_is_allowed if {
	count(images.deny) == 0 with input as deploy("registry.local/app:1.2.3")
}

test_digest_only_is_allowed if {
	count(images.deny) == 0 with input as deploy("registry.local/app@sha256:abc")
}

test_latest_is_denied if {
	count(images.deny) == 1 with input as deploy("registry.local/app:latest")
}

test_no_tag_is_denied if {
	count(images.deny) == 1 with input as deploy("registry.local/app")
}

test_registry_port_is_not_mistaken_for_a_tag if {
	count(images.deny) == 1 with input as deploy("localhost:30500/app")
}

test_warn_when_not_digest_pinned if {
	count(images.warn) == 1 with input as deploy("registry.local/app:1.2.3")
}

# ---- NEW (Ex5) ----

test_host_network_is_denied if {
	d := json.patch(deploy("registry.local/app:1.2.3"), [{"op": "add", "path": "/spec/template/spec/hostNetwork", "value": true}])
	images.deny == {"pod uses hostNetwork: true"} with input as d
}

test_host_network_false_is_allowed if {
	d := json.patch(deploy("registry.local/app:1.2.3"), [{"op": "add", "path": "/spec/template/spec/hostNetwork", "value": false}])
	count(images.deny) == 0 with input as d
}

test_missing_memory_limit_is_denied if {
	d := {"spec": {"template": {"spec": {"containers": [{"name": "app", "image": "registry.local/app:1.2.3"}]}}}}
	images.deny == {"container \"app\" has no resources.limits.memory"} with input as d
}

test_cpu_limit_only_is_still_denied if {
	d := {"spec": {"template": {"spec": {"containers": [{"name": "app", "image": "registry.local/app:1.2.3", "resources": {"limits": {"cpu": "500m"}}}]}}}}
	count(images.deny) == 1 with input as d
}

test_every_container_is_checked if {
	d := {"spec": {"template": {"spec": {"containers": [
		{"name": "app", "image": "registry.local/app:1.2.3", "resources": {"limits": {"memory": "128Mi"}}},
		{"name": "sidecar", "image": "registry.local/side:1.0.0"},
	]}}}}
	images.deny == {"container \"sidecar\" has no resources.limits.memory"} with input as d
}
