# Homework Exercise 1: least privilege for another team.
# Read-only access to secret/other-team/* and nothing else: no hello-app, no listing of other paths.
# KV version 2 keeps values under "data/" and versions/metadata under "metadata/".
path "secret/data/other-team/*" {
  capabilities = ["read"]
}

path "secret/metadata/other-team/*" {
  capabilities = ["read", "list"]
}
