# HyperClaw

**Autonomous multi-agent AI orchestration for minimal hardware.**

A self-thinking agent system that runs a full multi-agent AI stack on a 1-core, 1GB RAM VPS. Agents think autonomously using a ReAct reasoning loop, use tools, persist memory, and delegate to each other — all running locally via Ollama with zero cloud dependency.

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

### AI Backend

| Backend | Config | Notes |
|---------|--------|-------|
| **Ollama** (local) | `OLLAMA_BASE_URL`, `OLLAMA_MODEL` | Free, runs locally. Default: `qwen3:8b` |

Runs entirely on your machine via Ollama with no API costs and no cloud dependency. Any Ollama model works — Qwen, Llama, DeepSeek, Phi, Gemma, Mistral, etc.

## Autonomous Agent (JARVIS Mode)

Each agent runs an autonomous **ReAct reasoning loop** — it thinks step-by-step, selects tools, executes them, observes results, and iterates until it has an answer. No hardcoded prompts per task type.

### How It Works

```
Task arrives → Rule engine check → (fast path: direct tool execution)
                                  → (thinking path: ReAct loop with LLM)
                                  → (offline path: fallback response)
```

1. **Rule engine** handles direct tasks (shell, file I/O, delegation) without LLM overhead
2. **ReAct loop** thinks autonomously for complex tasks — up to 10 steps of Think → Act → Observe
3. **Offline fallback** stores tasks when no LLM is available, retries when it comes back

### Built-in Tools (12)

| Tool | Description |
|------|-------------|
| `shell` | Execute shell commands |
| `read_file` | Read file contents |
| `write_file` | Write to files |
| `python` | Execute Python code |
| `http_get` | Make HTTP requests |
| `remember` | Save to persistent memory |
| `recall` | Recall a memory by key |
| `recall_all` | List all memories |
| `delegate` | Send task to another agent |
| `list_agents` | Show all agents and status |
| `list_queue` | Show recent queue messages |
| `finish` | Return final answer |

### Persistent Memory

Agents remember across tasks and restarts. Memory is SQLite-backed and scoped per agent.

### Proactive Monitoring

Every 60 seconds, agents automatically:
- Recheck LLM availability (auto-switch from offline to autonomous mode)
- Reset stale tasks stuck in "processing" for >5 minutes
- Auto-retry failed tasks (up to 3 retries)

## Task Types

Any task type works — the agent reasons about what to do. These are common conventions:

| Type | What it does |
|------|-------------|
| `code` | Agent reasons about and generates code |
| `summarize` | Agent analyzes and condenses text |
| `analyze` | Agent investigates and provides insights |
| `research` | Agent researches and explains |
| `echo` | Returns the payload (rule engine, no LLM) |
| `shell` | Direct shell execution (rule engine, no LLM) |
| `generic` | Freeform — agent decides approach autonomously |
| `delegate` | Agent-to-agent task delegation |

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
