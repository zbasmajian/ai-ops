package patching.images

import rego.v1

# Course policy (day-23-server-and-application-patching/patching/policies/no-latest.rego) + Homework Day 24 Ex5:
#   - deny hostNetwork: true
#   - deny containers without resources.limits.memory
# Run: docker run --rm -v "${PWD}:/p" openpolicyagent/opa:1.0.0 test /p -v

containers := input.spec.template.spec.containers

# A registry host may contain a colon (the port), so look for a tag only in the last path segment.
last_segment(image) := split(image, "/")[count(split(image, "/")) - 1]

untagged(image) if {
	not contains(image, "@")
	not contains(last_segment(image), ":")
}

deny contains msg if {
	some c in containers
	untagged(c.image)
	msg := sprintf("container %q uses image %q with no tag or digest (implicitly :latest)", [c.name, c.image])
}

deny contains msg if {
	some c in containers
	endswith(c.image, ":latest")
	msg := sprintf("container %q uses the mutable tag :latest (%s)", [c.name, c.image])
}

warn contains msg if {
	some c in containers
	not contains(c.image, "@sha256:")
	msg := sprintf("container %q is not pinned by digest (%s)", [c.name, c.image])
}

deny contains msg if {
	some c in containers
	c.securityContext.privileged == true
	msg := sprintf("container %q is privileged", [c.name])
}

# NEW (Ex5): the pod shares the node's network namespace: it sees every interface, can bind node
# ports, and bypasses NetworkPolicy. Only node agents (CNI, kube-proxy) need that.
deny contains msg if {
	input.spec.template.spec.hostNetwork == true
	msg := "pod uses hostNetwork: true"
}

# NEW (Ex5): without a memory limit one container can eat the node (and get its neighbours OOM-killed).
# object.get walks the path and returns "" when any part is missing, so a missing resources block,
# a missing limits block and a missing memory key all count.
deny contains msg if {
	some c in containers
	object.get(c, ["resources", "limits", "memory"], "") == ""
	msg := sprintf("container %q has no resources.limits.memory", [c.name])
}
