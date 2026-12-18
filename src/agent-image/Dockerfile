FROM python:3.12-slim

LABEL maintainer="HyperClaw" \
      description="NanoClaw isolated agent container — JARVIS Mode" \
      version="2.0"

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      sqlite3 curl ca-certificates && \
    rm -rf /var/lib/apt/lists/*

RUN useradd -m -u 1001 -s /bin/bash agent

WORKDIR /workspace
USER agent

COPY --chown=agent:agent agent_runner.py /workspace/agent_runner.py

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    AGENT_ID="unknown" \
    HC_DB_PATH="/data/queue.db" \
    OLLAMA_BASE_URL="http://172.17.0.1:11434" \
    OLLAMA_MODEL="qwen3:8b" \
    MAX_REACT_STEPS="10" \
    WORKSPACE="/workspace/agent"

ENTRYPOINT ["python", "-u", "/workspace/agent_runner.py"]
