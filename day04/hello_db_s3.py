"""Day 4 Exercise 5: write one greeting row to Postgres, then upload a JSON file
describing that row to an S3 bucket (MinIO / SeaweedFS).

Extends day-02-docker-basics/python-hello/hello_db.py. Settings come from the
environment, nothing is hard-coded:

  Postgres (libpq variables, read by psycopg2):  PGHOST PGPORT PGDATABASE PGUSER PGPASSWORD
  S3:  S3_ENDPOINT   default minio.data:9000   (host:port, no scheme)
       S3_BUCKET     default homework
       S3_ACCESS_KEY / S3_SECRET_KEY            (from the minio-credentials Secret)
  NAME                                          default world
"""
import io
import json
import os

import psycopg2
from minio import Minio

name = os.environ.get("NAME", "world")
bucket = os.environ.get("S3_BUCKET", "homework")

with psycopg2.connect() as conn:
    with conn.cursor() as cur:
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS greetings (
                id         SERIAL PRIMARY KEY,
                name       TEXT        NOT NULL,
                message    TEXT        NOT NULL,
                source     TEXT        NOT NULL DEFAULT 'unknown',
                created_at TIMESTAMPTZ NOT NULL DEFAULT now()
            )
            """
        )
        # RETURNING gives us the new row's id and timestamp without a second query.
        cur.execute(
            "INSERT INTO greetings (name, message, source) VALUES (%s, %s, %s) "
            "RETURNING id, created_at",
            (name, f"Hello, {name}!", "python"),
        )
        row_id, created_at = cur.fetchone()
conn.close()

doc = {
    "id": row_id,
    "source": "python",
    "name": name,
    "message": f"Hello, {name}!",
    "created_at": created_at.isoformat(),
}
body = json.dumps(doc, indent=2).encode()

s3 = Minio(
    os.environ.get("S3_ENDPOINT", "minio.data:9000"),
    access_key=os.environ["S3_ACCESS_KEY"],
    secret_key=os.environ["S3_SECRET_KEY"],
    secure=False,  # plain HTTP inside the cluster
)
if not s3.bucket_exists(bucket):
    s3.make_bucket(bucket)

key = f"greetings/{row_id}.json"
s3.put_object(bucket, key, io.BytesIO(body), length=len(body), content_type="application/json")
print(f"row {row_id} written to Postgres and s3://{bucket}/{key}", flush=True)
print(body.decode(), flush=True)
