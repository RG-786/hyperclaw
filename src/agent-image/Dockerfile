FROM python:3.12-slim

LABEL maintainer="HyperClaw" \
      description="NanoClaw isolated agent container — JARVIS Mode" \
      version="7.0"

ARG ENABLE_VOICE=false
ARG ENABLE_TRADING=false

RUN apt-get update -qq && \
    apt-get install -y --no-install-recommends \
      sqlite3 curl ca-certificates openssh-client && \
    if [ "$ENABLE_VOICE" = "true" ]; then \
      apt-get install -y --no-install-recommends alsa-utils ffmpeg; \
    fi && \
    rm -rf /var/lib/apt/lists/*

RUN useradd -m -u 1001 -s /bin/bash agent

WORKDIR /workspace
USER agent

COPY --chown=agent:agent agent_runner.py /workspace/agent_runner.py

RUN if [ "$ENABLE_VOICE" = "true" ]; then \
      pip install --no-cache-dir faster-whisper edge-tts; \
    fi && \
    if [ "$ENABLE_TRADING" = "true" ]; then \
      pip install --no-cache-dir yfinance; \
    fi

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    AGENT_ID="unknown" \
    HC_DB_PATH="/data/queue.db" \
    OLLAMA_BASE_URL="http://172.17.0.1:11434" \
    OLLAMA_MODEL="" \
    MAX_REACT_STEPS="10" \
    WORKSPACE="/workspace/agent" \
    HC_VOICE="auto" \
    HC_VOICE_LANG="auto" \
    HC_WHISPER_MODEL="base" \
    HC_TRADING="auto" \
    HC_BROKER="paper" \
    HC_PAPER_CAPITAL="100000" \
    HC_MAX_POSITION_PCT="5" \
    HC_DAILY_LOSS_CAP="5000" \
    HC_CONFIDENCE_MIN="0.7" \
    HC_MCP_SERVERS="" \
    HC_MCP_CONFIG="" \
    HC_SSH_HOSTS="" \
    HC_SSH_KEY="" \
    HC_TUI="auto" \
    HC_RECORD_TRAJECTORIES="off" \
    HC_TRAJECTORY_DIR=""

ENTRYPOINT ["python", "-u", "/workspace/agent_runner.py"]
