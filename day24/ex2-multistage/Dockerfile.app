# Homework Day 24 Ex2: day-02-docker-basics/python-hello/Dockerfile.app as a MULTI-STAGE build.
# Build from the python-hello folder:
#   docker build -f C:\Workspace\aiops-training\heyjobs-labs\day24\ex2-multistage\Dockerfile.app -t hello-py-app:1.2-ms .
# Before: one stage, pip + its cache + wheel build leftovers + root user in the final image.
# After: pip runs in "build"; the final stage gets only the installed packages, runs as non-root.

# ---- stage 1: build. Everything here is thrown away except what we COPY --from it.
FROM python:3.12-slim AS build
WORKDIR /w
COPY requirements.txt .
# --prefix=/install puts packages in a separate tree we can copy as one folder.
# (psycopg2-binary ships wheels, so no compiler is needed; with source-only packages you would
#  apt-get install build-essential HERE, and it would never reach the final image.)
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---- stage 2: run. Same base (same Python ABI), no pip work, no build tools added.
FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1 PYTHONDONTWRITEBYTECODE=1
COPY --from=build /install /usr/local
WORKDIR /app
COPY hello.py hello_db.py appwrite_hello.py greeter.py api.py ./
USER 10001:10001
EXPOSE 8080
CMD ["gunicorn", "--bind", "0.0.0.0:8080", "--access-logfile", "-", "api:app"]
