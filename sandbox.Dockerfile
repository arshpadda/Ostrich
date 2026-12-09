FROM ghcr.io/astral-sh/uv:python3.12-bookworm-slim

# Flush stdout/stderr so JSON logs appear in real time (no block buffering).
ENV PYTHONUNBUFFERED=1

# Install system dependencies
RUN apt-get update && apt-get install -y git curl && rm -rf /var/lib/apt/lists/*

# Non-root runtime user and its workspace. Never UID 1337: that is the Istio
# sidecar's UID, and Istio deliberately does not redirect that UID's traffic
# through Envoy, so the sandbox would bypass its sidecar.
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin sandbox \
    && mkdir -p /workspace && chown 10001:10001 /workspace

WORKDIR /app

# Install python dependencies using uv
COPY sandbox/pyproject.toml .
COPY sandbox/uv.lock .
COPY sandbox/README.md .
RUN uv sync --frozen --no-dev

# Copy the agent harness and CLI
COPY sandbox/src ./src
COPY sandbox/cli.py .
COPY sandbox/system_prompt.txt .

# Drop root: the agent executes LLM-generated code, so run it unprivileged
# (defense-in-depth alongside gVisor).
USER 10001

# Run the harness directly via the baked virtualenv — NOT `uv run`, which
# re-syncs on every start and adds seconds to warm-pool cold starts.
CMD ["/app/.venv/bin/python", "-m", "src.main"]
