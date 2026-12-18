# FIXED COPY of day-17-observability/observability/shop/Dockerfile (heyjobs-labs, 2026-12-17).
# Build it with the course's shop folder as the context (the course folder stays untouched):
#   docker build -f heyjobs-labs\day17\shop.Dockerfile -t shop-observability:1.0 day-17-observability\observability\shop
#
# One added line. With the course Dockerfile the pods crash at start:
#   ModuleNotFoundError: No module named 'pkg_resources'
# opentelemetry-instrumentation 0.48b0 imports pkg_resources, which comes from setuptools; the
# python:3.12-slim image now brings setuptools 84, which no longer contains pkg_resources.
# Pinning setuptools below 81 brings it back.
FROM python:3.12-slim
ENV PYTHONUNBUFFERED=1
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt "setuptools<81"
COPY app.py telemetry.py gunicorn.conf.py ./
EXPOSE 8080
CMD ["gunicorn", "-c", "gunicorn.conf.py", "app:app"]
