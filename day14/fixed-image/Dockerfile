# Homework Exercise 4: the leaky image, fixed. No secret is known at build time.
# - no ENV DB_PASSWORD=...   (ENV is stored in the image config: docker inspect shows it)
# - no ARG API_TOKEN=...     (build args are recorded in docker history)
# - no COPY .env             (the file would be inside a layer forever, even if a later step deletes it)
# The password arrives at RUN time, from the environment or a mounted file (Day 16: a Kubernetes Secret).
FROM alpine:3.20
CMD ["sh", "-c", "if [ -n \"$DB_PASSWORD\" ] || [ -f /run/secrets/db_password ]; then echo the app started with a password; else echo the app started WITHOUT a password; fi; sleep 3600"]
