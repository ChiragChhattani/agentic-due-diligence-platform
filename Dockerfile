# syntax=docker/dockerfile:1
#
# Multi-stage build for the Agentic Due Diligence Platform (Render-ready).
#   Stage 1 (frontend): build the Next.js static export -> frontend/out
#   Stage 2 (runtime):  slim Python image that installs the package and serves
#                       both the FastAPI backend AND the built frontend on $PORT.
#
# The final image carries no Node toolchain — only the static `out/` directory.
# The package is installed editable so api/main.py resolves frontend/out and
# knowledge_base/ relative to /app (it reads them via __file__).

# ── Stage 1: build the static frontend ────────────────────────────────────────
FROM node:20-slim AS frontend
WORKDIR /app/frontend

# Install deps from the lockfile first for better layer caching.
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci

# Build a fully static export (output: 'export' -> frontend/out).
COPY frontend/ ./
ENV NEXT_OUTPUT_EXPORT=1
RUN npm run build

# ── Stage 2: Python runtime ───────────────────────────────────────────────────
FROM python:3.11-slim AS runtime
WORKDIR /app

ENV PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    # Persist the sentence-transformers model download across restarts (volume).
    HF_HOME=/app/.cache/huggingface

# Install the package + its web extra. Copy only what the install needs first so
# the (slow) dependency layer is cached independently of source edits.
COPY pyproject.toml README.md mcp_config.json ./
COPY src ./src
COPY api ./api
COPY knowledge_base ./knowledge_base

# Install the CPU-only torch wheel *first* so sentence-transformers reuses it
# instead of pulling the default ~5 GB CUDA build.
RUN pip install --upgrade pip \
 && pip install --index-url https://download.pytorch.org/whl/cpu torch \
 && pip install -e ".[web]" \
 && pip install "xhtml2pdf>=0.2.17" "pydantic-settings>=2.0.0" "mcp>=1.0.0,<2.0.0"

# Bring in the pre-built static frontend from stage 1.
COPY --from=frontend /app/frontend/out ./frontend/out

# Runtime-writable dirs (mount a Render Persistent Disk to /app/data).
RUN mkdir -p /app/data /app/output /app/.cache/huggingface \
 && chmod -R 775 /app/data /app/output /app/.cache/huggingface

EXPOSE 10000
CMD ["/bin/sh", "-c", "ddp-api --host 0.0.0.0 --port ${PORT:-8000}"]