# syntax=docker/dockerfile:1.7
# Build context is the repo root: docker build -f app/Dockerfile .

# Stage 1: install deps and train the model. The quality gate runs here,
# so an image with a weak model never gets built.
# Base pinned by digest. Dependabot opens a PR when a patched image ships.
FROM python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS builder
ENV PIP_NO_CACHE_DIR=1 PIP_DISABLE_PIP_VERSION_CHECK=1
WORKDIR /build
COPY app/requirements.txt .
RUN python -m venv /venv && /venv/bin/pip install -r requirements.txt
COPY app/src ./src
COPY data/raw/housing.csv ./data/housing.csv
RUN PYTHONPATH=src /venv/bin/python -m housing.train --data data/housing.csv --out /model \
 && /venv/bin/python -m pip uninstall -y -q pip

# Stage 2: slim runtime, non-root, no compilers, no training data.
FROM python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016 AS runtime
LABEL org.opencontainers.image.source="https://github.com/akinpelumiajayi/devops-homelab" \
      org.opencontainers.image.description="California housing price API" \
      org.opencontainers.image.licenses="MIT"
ENV PATH=/venv/bin:$PATH PYTHONPATH=/app/src PYTHONUNBUFFERED=1 MODEL_DIR=/app/model
# Pick up Debian security fixes newer than the pinned base, and drop pip: nothing
# installs packages at runtime, so pip is only attack surface.
# CI passes today's date here. Without it the build cache would keep replaying an old
# upgrade layer, so Debian fixes released after it was cached never reach the image.
ARG SECURITY_UPDATES_DATE=unset
RUN echo "security updates as of ${SECURITY_UPDATES_DATE}" \
 && apt-get update \
 && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && python -m pip uninstall -y -q pip \
 && groupadd --system --gid 10001 app && useradd --system --uid 10001 --gid app app
WORKDIR /app
COPY --from=builder /venv /venv
COPY --from=builder /model ./model
COPY app/src ./src
USER 10001
EXPOSE 8000
HEALTHCHECK --interval=30s --timeout=3s --start-period=10s \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health/live', timeout=2)"
# One worker per pod: prometheus_client keeps metrics per process, so several workers
# would each answer scrapes with their own counters. Scale out with replicas (HPA).
# The app writes its own JSON request log with trace IDs, so uvicorn's is off.
CMD ["uvicorn", "housing.api:app", "--host", "0.0.0.0", "--port", "8000", "--no-access-log"]
