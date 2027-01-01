# syntax=docker/dockerfile:1
FROM python:3.13-slim

# Non-root user. UID 1000 is what `useradd` gave the previous image: the host's keys/
# directory (mounted read-write, holds the airlines' key pairs) belongs to it.
RUN useradd --uid 1000 --create-home --shell /usr/sbin/nologin appuser

WORKDIR /app

# requirements.lock pins every dependency with its hashes (scripts/lock.sh), so the image
# gets exactly what CI tested. The project itself is not installed: uvicorn imports app/
# from /app. CI checks that the lock satisfies pyproject.toml (server-tests.yml).
COPY requirements.lock ./
RUN pip install --no-cache-dir --require-hashes -r requirements.lock && \
    pip check

COPY app/ ./app/
COPY static/ ./static/
COPY templates/ ./templates/
# From the repo root, outside this folder: docker-compose.yml names it `repo`
COPY --from=repo PRIVACY.md ./

# The container's file system is read-only (docker-compose.yml): no .pyc to write
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

USER appuser

EXPOSE 8000

# No curl in the image: Python does the health check
HEALTHCHECK --interval=30s --timeout=10s --start-period=5s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://localhost:8000/health', timeout=5)"]

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
