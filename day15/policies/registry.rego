package deploy

import rego.v1

# Rule 4 (homework Exercise 1): only deploy images from our own registry, and never a moving tag.
# The registry is the part of the image reference before the first "/".
allowed_registries := {
	"nexus.platform.svc.cluster.local:5000", # Nexus, the in-cluster name (Day 10)
	"localhost:30500", # Nexus, the name seen from the laptop
}

image_parts := split(input.image, "/")

# Docker's rule: the first part is a registry host only if it has a "." or ":" or is "localhost";
# otherwise ("nginx:1.27", "library/nginx") the image comes from Docker Hub.
# The "else" matters: without it image_registry would be UNDEFINED for Docker Hub images, and
# "not image_registry in allowed_registries" would silently never fire (a test caught that).
image_registry := image_parts[0] if {
	count(image_parts) > 1
	looks_like_a_host(image_parts[0])
} else := "docker.io"

looks_like_a_host(s) if contains(s, ".")

looks_like_a_host(s) if contains(s, ":")

looks_like_a_host(s) if s == "localhost"

# The last part is "name:tag" or "name@sha256:...".
image_name_and_tag := image_parts[count(image_parts) - 1]

image_tag := split(image_name_and_tag, ":")[1] if {
	contains(image_name_and_tag, ":")
	not contains(image_name_and_tag, "@")
}

deny contains msg if {
	input.image
	not image_registry in allowed_registries
	msg := sprintf("image %s does not come from an allowed registry (%s)", [input.image, concat(", ", sort(allowed_registries))])
}

deny contains msg if {
	input.image
	image_tag == "latest"
	msg := sprintf("image %s uses the moving tag latest; deploy an immutable tag or digest", [input.image])
}

deny contains msg if {
	input.image
	not image_tag
	not contains(image_name_and_tag, "@")
	msg := sprintf("image %s has no tag (Docker reads that as latest); deploy an immutable tag or digest", [input.image])
}
