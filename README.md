# HyperClaw

**Multi-agent AI orchestration for minimal hardware.**

A deployment system that runs a full multi-agent AI stack on a 1-core, 1GB RAM VPS. Four components, four languages, one install script.

```
 ┌──────────────────────────────────────────────────────────────┐
 │                    HyperClaw Architecture                    │
 │                                                              │
 │  ┌─────────────┐    ┌─────────────┐    ┌─────────────┐      │
 │  │  Agent Alpha │───▶│  Agent Beta  │───▶│ Agent Gamma │      │
 │  │ orchestrator │◀───│  executor   │    │   gateway   │      │
 │  │  (Docker)    │    │  (Docker)   │    │    (Go)     │      │
 │  └──────┬───────┘    └──────┬──────┘    └──────┬──────┘      │
 │         │                   │                  │             │
 │         ▼                   ▼                  ▼             │
 │  ┌────────────────────────────────────────────────────┐      │
 │  │          SQLite Message Queue (WAL mode)           │      │
 │  │     priority queue · heartbeats · handoff log      │      │
 │  └────────────────────────────────────────────────────┘      │
 │         ▲                                                    │
 │         │                                                    │
 │  ┌──────┴───────┐                                            │
 │  │ Rust Listener │  <10ms startup · <5MB idle RAM            │
 │  │  (ZeroClaw)  │  polls queue, dispatches to agents         │
 │  └──────────────┘                                            │
 └──────────────────────────────────────────────────────────────┘
```

## Components

| Component | Language | Role | Footprint |
|-----------|----------|------|-----------|
| **ZeroClaw** | Rust | Core listener — polls SQLite queue, dispatches tasks | <5MB idle RAM, <10ms startup |
| **NanoClaw** | Docker | Agent isolation — each agent in its own container with scoped filesystem | 192MB memory cap per agent |
| **PicoClaw** | Go | HTTP gateway + Telegram/Discord bridge | <64MB idle RAM |
| **TinyClaw** | SQLite | Message queue with priority, heartbeats, and agent-to-agent handoff | WAL mode, zero-config |

## Quick Start

```bash
git clone https://github.com/RG-786/hyperclaw.git
cd hyperclaw
chmod +x hyperclaw.sh
./hyperclaw.sh install
source ~/.bashrc
```

The installer handles everything: Rust, Go, Docker, SQLite, binary compilation, Docker image build, and API key setup.

## Usage

```bash
# Start the system
hcmanager start-all

# Check status
hcmanager status
hcmanager sanity          # memory + container health + queue stats

# Send a task
hcmanager send agent-a agent-b code "Write a Python script that sorts a list"

# Watch it process
hcmanager logs agent-b
hcmanager queue           # see status: pending → processing → done

# Agent-to-agent handoff
hcmanager handoff agent-a agent-b 42 "needs code execution"

# Manage the gateway
hcmanager gateway start   # HTTP API on :8765
hcmanager gateway status
```

## REST API

The PicoClaw gateway exposes a REST API on port `8765`:

| Endpoint | Method | Description |
|----------|--------|-------------|
| `/enqueue` | POST | Add a task to the message queue |
| `/status` | GET | View all agents and their state |
| `/queue` | GET | View recent messages in the queue |
| `/health` | GET | Health check with timestamp |

```bash
# Enqueue a task via API
curl -X POST http://localhost:8765/enqueue \
  -H "Content-Type: application/json" \
  -d '{"from_agent":"api","to_agent":"agent-a","task_type":"summarize","payload":"Explain quantum computing"}'
```

## Agent Configuration

Agents are defined in `config/teams.json`:

```json
{
  "teams": [
    {
      "id": "team-1",
      "agents": [
        {
          "id": "agent-a",
          "role": "orchestrator",
          "model": "claude-sonnet-4-20250514",
          "memory_limit": "192m",
          "capabilities": ["task_decomposition", "planning"],
          "handoff_rules": [
            {
              "condition": "task_type == 'code_execution'",
              "handoff_to": "agent-b"
            }
          ]
        }
      ]
    }
  ]
}
```

### Supported AI Backends

| Backend | Config | Notes |
|---------|--------|-------|
| **Ollama** (local) | `OLLAMA_BASE_URL`, `OLLAMA_MODEL` | Free, runs locally. Default: `qwen3:8b` |
| **Anthropic** | `ANTHROPIC_API_KEY` | Claude models |
| **OpenAI** | `OPENAI_API_KEY` | GPT models |

Ollama is the default — runs entirely on your machine with no API costs.

## Task Types

| Type | What it does |
|------|-------------|
| `code` | Generate clean, working code |
| `summarize` | Condense text into bullet points |
| `analyze` | Provide key insights on a topic |
| `research` | Deep-dive explanation |
| `echo` | Returns the payload (for testing) |
| `generic` | Freeform prompt to the AI model |
| `handoff` | Agent-to-agent task delegation |

## CLI Reference

```
hcmanager start    <agent-id>              Start a specific agent
hcmanager stop     <agent-id>              Stop a specific agent
hcmanager start-all                        Start all agents + gateway
hcmanager stop-all                         Stop all agents + gateway
hcmanager status                           Show agent status table
hcmanager queue                            View message queue
hcmanager send     <from> <to> [type] [msg]  Enqueue a task
hcmanager handoff  <from> <to> [task_id]   Record an agent handoff
hcmanager gateway  [start|stop|status]     Manage Go gateway
hcmanager sanity                           Run system health checks
hcmanager logs     [agent-id|all]          Tail agent logs
hcmanager wizard                           Re-run API key setup
```

## Directory Structure

```
~/hyperclaw/
├── bin/                    # Compiled binaries (hc-listener, hc-gateway)
├── config/
│   ├── .env                # API keys (gitignored)
│   └── teams.json          # Agent configuration
├── agents/
│   ├── agent-a/            # Orchestrator workspace
│   └── agent-b/            # Executor workspace
├── logs/                   # Agent and gateway logs
├── src/
│   ├── listener/           # Rust source (ZeroClaw)
│   ├── gateway/            # Go source (PicoClaw)
│   └── agent-image/        # Docker image (NanoClaw)
├── queue.db                # SQLite message queue (runtime, gitignored)
├── hyperclaw.sh            # One-script installer
├── hcmanager               # CLI manager
└── agent_runner.py         # Python agent logic
```

## Troubleshooting

| Problem | Fix |
|---------|-----|
| `hcmanager` not found | Run `source ~/.bashrc` |
| Docker permission denied | Log out and log back in |
| Agent won't start | Run `hcmanager sanity` to diagnose |
| No AI response | Run `./hyperclaw.sh wizard` to re-enter API keys |
| Ollama connection refused | Ensure Ollama is running: `ollama serve` |
| High memory usage | Run `hcmanager stop-all` then start only needed agents |

## Why This Architecture?

Most multi-agent systems (LangGraph, CrewAI, AutoGen) assume abundant resources. HyperClaw is built for the opposite: a $5/month VPS with 1 core and 1GB RAM.

- **Rust listener** instead of a Python event loop — 100x less idle RAM
- **SQLite WAL** instead of Redis/RabbitMQ — zero additional memory overhead
- **Go gateway** instead of Flask/Express — compiled binary, 64MB ceiling
- **Docker per agent** instead of threads — true isolation, memory caps enforced by the kernel

The result: a full multi-agent system running comfortably on hardware that would choke on a single Node.js process.

## License

MIT
