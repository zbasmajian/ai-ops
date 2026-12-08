# Day 7 · Exercise 4 — Basic auth

Protect the Java API with HTTP basic auth. The password lives **only** in a Secret created from
the command line — it is never written to any file in this repo.

## Create the Secret (not committed)

Traefik's `basicAuth` reads an htpasswd-format file from a Secret key called `users`. Generate a
hash with openssl and create the Secret directly:

```bash
HASH=$(openssl passwd -apr1 'secret123')          # prompt-free; apr1 (Apache MD5) is fine for Traefik
printf 'admin:%s\n' "$HASH" > users.txt           # e.g. admin:$apr1$....
kubectl -n apps create secret generic basic-auth --from-file=users=users.txt
rm -f users.txt                                   # nothing with the password stays on disk
```

Middleware + route (course files, unmodified):
[`traefik/middlewares.yaml`](traefik/middlewares.yaml) defines the `basic-auth` middleware
(`spec.basicAuth.secret: basic-auth`); [`traefik/ingressroute-auth.yaml`](traefik/ingressroute-auth.yaml)
puts it on `secure.localhost` → `hello-java`.

```bash
kubectl apply -f traefik/middlewares.yaml
kubectl apply -f traefik/ingressroute-auth.yaml
```

## The three cases

```bash
# no credentials
curl -s -o /dev/null -w "%{http_code}\n" http://secure.localhost:8080/hello
# wrong credentials
curl -s -o /dev/null -w "%{http_code}\n" -u admin:wrongpass http://secure.localhost:8080/hello
# correct credentials
curl -s -o /dev/null -w "%{http_code}\n" -u admin:secret123 http://secure.localhost:8080/hello
```
```
no creds       -> 401
wrong creds    -> 401
correct creds  -> 200
correct body   -> {"message":"Hello, world!","served_by":"java","pod":"hello-java-..."}
```

- **401 Unauthorized** when no credentials or wrong credentials are sent.
- **200 OK** only with the right username/password (`admin` / `secret123`), and the Java API's
  response comes back.

## Takeaways

- Basic auth is a **middleware** on the route; the app itself needs no auth code.
- The credential source is a **Secret** (htpasswd format under key `users`), created with
  `kubectl` — never commit a password. The middleware references the Secret by name.
- A wrong password is indistinguishable from none to the client: both get `401` + a
  `WWW-Authenticate` challenge.
