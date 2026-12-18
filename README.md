# HyperClaw

**Autonomous multi-agent AI orchestration for minimal hardware.**

A self-thinking agent system that runs a full multi-agent AI stack on a 1-core, 1GB RAM VPS. Agents think autonomously using a ReAct reasoning loop, use 52+ tools, persist memory, and delegate to each other — with MCP protocol support, multi-language voice I/O, SSH remote backends, Indian market trading, provider-distributed swarm parallelism, trajectory recording for training, full terminal UI, and zero cloud dependency.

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

### AI Backend — Multi-Provider with Auto-Detection

HyperClaw auto-detects your system (RAM, CPU, GPU) and picks the best LLM provider automatically. Set any API key and it just works.

**Provider fallback chain (tried in order):**

| Priority | Provider | Config | Cost |
|----------|----------|--------|------|
| 1 | **Ollama** (local) | `OLLAMA_BASE_URL` | Free, auto-selects model by RAM |
| 2 | **Groq** | `GROQ_API_KEY` | Free tier, no credit card |
| 3 | **Google Gemini** | `GEMINI_API_KEY` | Free tier, no credit card |
| 4 | **OpenRouter** | `OPENROUTER_API_KEY` | Free models available |
| 5 | **Cohere** | `COHERE_API_KEY` | Free trial, no credit card |
| 6 | **Cerebras** | `CEREBRAS_API_KEY` | Free tier, no credit card |
| 7 | **SambaNova** | `SAMBANOVA_API_KEY` | Free tier |
| 8 | **OVHcloud** | *(no key needed)* | Free, zero config |
| 9 | **OpenAI** | `OPENAI_API_KEY` | Paid |
| 10 | **Anthropic** | `ANTHROPIC_API_KEY` | Paid |

**Auto model selection for Ollama (by RAM):**

| RAM | Model | Quality |
|-----|-------|---------|
| 16GB+ or GPU | `qwen3:8b` | Excellent |
| 8GB+ | `qwen3:4b` | Very good |
| 4GB+ | `qwen3:1.7b` | Good |
| 2GB+ | `qwen3:0.6b` | Basic |
| <2GB | Skip Ollama, use cloud | — |

**Runs anywhere:** Linux, macOS, Windows, Android (Termux). Zero external Python dependencies.

## Autonomous Agent (JARVIS Mode)

Each agent runs an autonomous **ReAct reasoning loop** — it thinks step-by-step, selects tools, executes them, observes results, and iterates until it has an answer. No hardcoded prompts per task type.

### How It Works

```
Boot → Detect system (RAM/CPU/GPU/OS) → Build provider chain → Pick best LLM

Task arrives → Rule engine check → (fast path: direct tool execution)
                                  → (thinking path: ReAct loop via provider chain)
                                  → (offline path: rule engine + retry when LLM available)
```

1. **System auto-detection** — detects RAM, CPU, GPU, OS, picks model and provider automatically
2. **Provider chain** — tries Ollama → free APIs → paid APIs → falls through gracefully
3. **Rule engine** handles direct tasks (shell, file I/O, delegation) without LLM overhead
4. **ReAct loop** thinks autonomously for complex tasks — up to 12 steps of Think → Act → Observe
5. **Proactive monitoring** — rechecks LLM availability every 60s, auto-switches when providers come online

### Built-in Tools (52)

| Tool | Description |
|------|-------------|
| `shell` | Execute shell commands (dangerous commands auto-blocked) |
| `read_file` | Read file contents |
| `write_file` | Write to files |
| `python` | Execute Python code (dangerous code auto-blocked) |
| `http_get` | Make HTTP requests |
| `web_search` | Search the web via DuckDuckGo (no API key) |
| `find_files` | Glob-based file search |
| `grep` | Search file contents by pattern |
| `remember` | Save to persistent memory |
| `recall` | Recall a memory by key |
| `recall_all` | List all memories |
| `search_history` | FTS5 full-text search over past tasks |
| `create_skill` | Save a learned skill for reuse |
| `list_skills` | Show all learned skills |
| `schedule` | Schedule a recurring task |
| `list_schedules` | Show scheduled tasks |
| `cancel_schedule` | Cancel a scheduled task |
| `delegate` | Send task to another agent |
| `list_agents` | Show all agents and status |
| `list_queue` | Show recent queue messages |
| `finish` | Return final answer |
| `voice_respond` | Speak text aloud via TTS |
| `set_voice_lang` | Set TTS output language |
| `market_quote` | Get live NSE stock quote |
| `market_history` | Get OHLCV price history |
| `technical_analysis` | Full TA with all indicators |
| `trade_signal` | BUY/SELL/HOLD with confidence score |
| `screener` | Screen Nifty 50 / Bank Nifty stocks |
| `place_order` | Place trade (paper or live broker) |
| `portfolio` | View open positions and P&L |
| `close_position` | Close an open position |
| `trade_history` | View past trades |
| `watchlist` | Manage stock watchlist |
| `set_ta_config` | Change TA parameters at runtime |
| `ta_config` | Show current TA configuration |
| `swarm_parallel` | Run tasks in parallel across providers |
| `swarm_consensus` | Same task on N providers, merge results |
| `swarm_pipeline` | Sequential stages across providers |
| `swarm_map` | Apply task to items in parallel (map-reduce) |
| `swarm_status` | Show swarm providers and status |
| `ssh_exec` | Execute command on remote host via SSH |
| `ssh_upload` | Upload file to remote host via SCP |
| `ssh_download` | Download file from remote host via SCP |
| `ssh_hosts` | List configured SSH remote hosts |
| `mcp_status` | Show MCP servers and available tools |
| `mcp_connect` | Connect to an MCP server at runtime |
| `mcp_*` | *(auto-registered from connected MCP servers)* |
| `traj_record` | Toggle trajectory recording on/off |
| `traj_export` | Export trajectories for training (OpenAI/ShareGPT) |
| `traj_batch` | Load queries from file for batch runs |
| `traj_stats` | Show trajectory recording statistics |

### Voice I/O (Multi-Language)

Talk to HyperClaw like JARVIS — in Tamil, Malayalam, Telugu, Kannada, Hindi, English, and 90+ more languages.

**Speech-to-Text:** [faster-whisper](https://github.com/SYSTRAN/faster-whisper) — offline, runs on CPU or GPU, auto-detects language from speech.

**Text-to-Speech:** [edge-tts](https://github.com/rany2/edge-tts) — neural voices, all major Indian languages, free.

| Language | STT | TTS Voice |
|----------|-----|-----------|
| Tamil | ta | ta-IN-PallaviNeural |
| Malayalam | ml | ml-IN-SobhanaNeural |
| Telugu | te | te-IN-ShrutiNeural |
| Kannada | kn | kn-IN-SapnaNeural |
| Hindi | hi | hi-IN-SwaraNeural |
| English | en | en-IN-NeerjaNeural |
| Marathi | mr | mr-IN-AarohiNeural |
| Bengali | bn | bn-IN-TanishaaNeural |
| Gujarati | gu | gu-IN-DhwaniNeural |
| Punjabi | pa | pa-IN-GurpreetNeural |
| Urdu | ur | ur-PK-UzmaNeural |
| + 90 more | auto | — |

```bash
# Install voice support (optional — agent runs text-only without these)
pip install faster-whisper edge-tts

# Environment variables
HC_VOICE=auto          # auto, on, off
HC_VOICE_LANG=auto     # auto-detect, or: ta, ml, te, kn, hi, en
HC_WHISPER_MODEL=base  # tiny, base, small, medium, large

# Docker with voice enabled
docker build --build-arg ENABLE_VOICE=true -t hyperclaw-voice .
```

Voice is fully optional — if `faster-whisper` or `edge-tts` aren't installed, the agent silently runs in text-only mode with zero errors.

### Trading Engine (Indian Markets)

HyperClaw can analyze stocks, generate trade signals, and execute trades on the Indian market (NSE/BSE) — like having a quantitative analyst built into your agent.

**Data sources:**
- Yahoo Finance direct API (zero deps, works out of the box)
- `yfinance` package for enhanced data (`pip install yfinance`)

**Broker support (for live trading):**

| Broker | Package | Config |
|--------|---------|--------|
| **Paper trading** | *(built-in)* | Default — no real money |
| **Dhan** | `pip install dhanhq` | `HC_BROKER=dhan HC_BROKER_KEY=... HC_BROKER_SECRET=...` |
| **Angel One** | `pip install smartapi-python` | `HC_BROKER=angel HC_BROKER_KEY=... HC_BROKER_SECRET=... HC_BROKER_TOTP=...` |
| **Zerodha** | `pip install kiteconnect` | `HC_BROKER=zerodha HC_BROKER_KEY=... HC_BROKER_SECRET=...` |
| **Kotak Neo** | `pip install neo_api_client` | `HC_BROKER=kotak HC_BROKER_KEY=... HC_BROKER_SECRET=...` |

**Technical analysis (pure Python, zero deps):**
- RSI (14) — overbought/oversold detection
- MACD (12/26/9) — momentum and trend direction
- Bollinger Bands (20, 2σ) — volatility and mean reversion
- Supertrend (10, 3x ATR) — trend following with proper direction tracking
- VWAP — institutional price levels
- EMA crossovers (20/50/200) — golden/death cross detection
- ATR — volatility-based stop-loss and position sizing
- Support/Resistance levels — from recent price action
- Volume spike detection — confirmation signal

**Confidence scoring system:**

The agent NEVER recommends a trade unless multiple indicators agree. Each indicator votes with a weight, and the aggregate confidence must exceed the threshold (default 70%):

| Indicator | Weight | Bullish if | Bearish if |
|-----------|--------|-----------|------------|
| RSI | 2.0 | < 30 | > 70 |
| MACD histogram | 2.0 | > 0 | < 0 |
| Supertrend | 2.0 | BUY signal | SELL signal |
| EMA crossover | 1.5 | 20 > 50 | 50 > 20 |
| Bollinger Band | 1.5 | Price ≤ lower | Price ≥ upper |
| VWAP | 1.0 | Price > VWAP | Price < VWAP |
| Volume spike | 0.5 | Confirms direction | Confirms direction |

**Risk management:**
- Maximum position size: 5% of capital per trade (configurable)
- Daily loss cap: ₹5,000 (configurable) — no more trades after hitting limit
- Mandatory stop-loss on every recommendation (2x ATR)
- Automatic stop-loss monitoring — positions closed when SL is hit
- Risk-reward ratio calculated for every signal (target: 3x ATR)

```bash
# Environment variables
HC_TRADING=auto           # auto, on, off
HC_BROKER=paper           # paper, dhan, angel, zerodha, kotak
HC_BROKER_KEY=            # Broker API key
HC_BROKER_SECRET=         # Broker API secret
HC_BROKER_TOTP=           # TOTP secret (some brokers)
HC_PAPER_CAPITAL=100000   # Virtual capital for paper trading (INR)
HC_MAX_POSITION_PCT=5     # Max % of capital per trade
HC_DAILY_LOSS_CAP=5000    # Max daily loss in INR
HC_CONFIDENCE_MIN=0.7     # Min confidence to suggest trades (0.0-1.0)
```

**Example agent workflow:**
```
User: "Analyze RELIANCE and tell me if I should buy"

Agent thinks: "Let me run technical analysis on RELIANCE"
→ Uses technical_analysis tool
→ RSI: 28 (oversold), MACD: bullish, Supertrend: BUY, EMA: golden cross
→ Confidence: 0.85 (above 0.70 threshold)
→ "BUY RELIANCE @ ₹2,450 | SL: ₹2,410 | Target: ₹2,510 | R:R 1.5"

User: "Place the trade"
→ Uses place_order: BUY|RELIANCE|20|2410|2510
→ "✅ PAPER BUY RELIANCE x20 @ ₹2,450.00 | SL: ₹2,410.00 | Target: ₹2,510.00"
```

**All TA parameters are configurable** — via env vars or at runtime with `set_ta_config`:

```bash
# Env vars (set before starting)
HC_RSI_PERIOD=14          HC_RSI_OVERSOLD=30       HC_RSI_OVERBOUGHT=70
HC_MACD_FAST=12           HC_MACD_SLOW=26          HC_MACD_SIGNAL=9
HC_BB_PERIOD=20           HC_BB_STDDEV=2
HC_SUPERTREND_PERIOD=10   HC_SUPERTREND_MULT=3
HC_EMA_SHORT=20           HC_EMA_MID=50            HC_EMA_LONG=200
HC_ATR_PERIOD=14          HC_VWAP_PERIOD=20        HC_VOL_SPIKE_RATIO=1.5
HC_SL_ATR_MULT=2          HC_TP_ATR_MULT=3         HC_SR_WINDOW=20

# Runtime changes via agent tool
set_ta_config RSI_PERIOD=21, SUPERTREND_MULT=2, SL_ATR_MULT=1.5, CONFIDENCE_MIN=0.8
```

**Candle pattern detection (built-in):**
Open=Low, Open=High, Doji, Hammer, Hanging Man, Inverted Hammer, Shooting Star, Bullish/Bearish Engulfing, Morning/Evening Star, Three White Soldiers, Three Black Crows

**Custom strategies** — define your own rules in a JSON file:

```bash
export HC_STRATEGIES_FILE=/path/to/strategies.json
```

```json
[
  {
    "name": "Open=Low RSI Reversal",
    "conditions": [
      {"indicator": "open_eq_low", "op": "==", "value": true},
      {"indicator": "rsi", "op": "<", "value": 35},
      {"indicator": "vol_spike", "op": "==", "value": true}
    ],
    "signal": "BUY"
  },
  {
    "name": "Open=High Breakdown",
    "conditions": [
      {"indicator": "open_eq_high", "op": "==", "value": true},
      {"indicator": "supertrend", "op": "==", "value": "SELL"}
    ],
    "signal": "SELL"
  },
  {
    "name": "Bullish Engulfing at Support",
    "conditions": [
      {"indicator": "candle", "op": "==", "value": "engulfing"},
      {"indicator": "rsi", "op": "<", "value": 40}
    ],
    "signal": "BUY"
  }
]
```

Available indicators for custom strategies: `rsi`, `macd_hist`, `supertrend`, `ema_short`, `ema_mid`, `ema_long`, `vwap`, `bb_upper`, `bb_mid`, `bb_lower`, `atr`, `price`, `volume`, `avg_volume`, `support`, `resistance`, `52w_high`, `52w_low`, `open_eq_low`, `open_eq_high`, `vol_spike`, `candle`

Trading works with zero external deps (uses Yahoo Finance direct API). Install `yfinance` for enhanced reliability.

### Swarm Engine (Provider-Distributed Parallelism)

HyperClaw can run multiple sub-tasks **simultaneously across different LLM providers** — no single provider hits rate limits, all tasks run in parallel, and results are merged automatically.

**How it works:** If you have 5 providers configured (Groq + Cerebras + SambaNova + Gemini + OVHcloud), the swarm assigns each worker to a different provider. Zero extra cost per provider.

**4 coordination patterns:**

| Pattern | Use Case | Example |
|---------|----------|---------|
| **Parallel** | Independent tasks at once | `swarm_parallel` task1\|\|\|task2\|\|\|task3 |
| **Consensus** | Same task × N, vote for accuracy | `swarm_consensus` 3\|Analyze RELIANCE |
| **Pipeline** | Sequential stages, each refines | `swarm_pipeline` research\|\|\|analyze\|\|\|recommend |
| **Map-Reduce** | Same task over many items, merge | `swarm_map` RELIANCE,TCS,INFY\|analyze {item}\|rank |

```bash
# Swarm config
HC_SWARM_WORKERS=5     # max parallel workers
HC_SWARM_STEPS=5       # max ReAct steps per worker
HC_SWARM_TIMEOUT=120   # seconds before timeout
```

**Example — analyze 5 stocks in parallel:**
```
Agent thinks: "User wants to compare Nifty bank stocks. Let me analyze them in parallel."
→ swarm_map HDFCBANK,ICICIBANK,KOTAKBANK,AXISBANK,SBIN|Run technical analysis on {item}|Rank by signal strength

Worker 1 [Groq] → HDFCBANK analysis
Worker 2 [Cerebras] → ICICIBANK analysis
Worker 3 [SambaNova] → KOTAKBANK analysis
Worker 4 [Gemini] → AXISBANK analysis
Worker 5 [OVHcloud] → SBIN analysis

All 5 complete simultaneously → merged ranking returned
```

### Additional LLM Providers

Beyond Ollama and free cloud APIs, HyperClaw supports any OpenAI-compatible LLM:

| Provider | Config | Speed |
|----------|--------|-------|
| **llama.cpp** (local) | `HC_LLAMACPP_URL=http://localhost:8080` | 2-3x Ollama |
| **vLLM** (local, GPU) | `HC_VLLM_URL=http://localhost:8000 HC_VLLM_MODEL=meta-llama/...` | 10-24x Ollama |
| **Any OpenAI-compatible** | `HC_EXTRA_PROVIDERS=name\|url\|key\|model` | Varies |

```bash
# llama.cpp server (run: llama-server -m model.gguf --port 8080)
HC_LLAMACPP_URL=http://localhost:8080

# vLLM server (run: vllm serve meta-llama/Llama-3.1-8B-Instruct)
HC_VLLM_URL=http://localhost:8000
HC_VLLM_MODEL=meta-llama/Llama-3.1-8B-Instruct

# Any custom OpenAI-compatible endpoint (comma-separated for multiple)
HC_EXTRA_PROVIDERS="LocalAI|http://localhost:8080/v1|no-key|my-model,Together|https://api.together.xyz/v1|tok_xxx|meta-llama/Llama-3-70b"
```

All providers work with the swarm — more providers = more parallel workers at zero extra cost.

### MCP Support (Model Context Protocol)

HyperClaw can connect to any MCP server — stdio (subprocess) or SSE (HTTP) — and automatically discover and register tools from them. This means you can plug in thousands of community MCP servers (databases, APIs, file systems, etc.) and the agent can use them as native tools.

**Configuration:**

```bash
# Via JSON config file (same format as Claude Desktop / Cursor)
HC_MCP_CONFIG=/path/to/mcp_servers.json

# Via env var (comma-separated: name|command|arg1|arg2 or name|http://url)
HC_MCP_SERVERS="sqlite|npx|-y|@anthropic-ai/mcp-server-sqlite|db.sqlite,github|npx|-y|@anthropic-ai/mcp-server-github"
```

**mcp_servers.json format:**
```json
{
  "sqlite": {
    "command": "npx",
    "args": ["-y", "@anthropic-ai/mcp-server-sqlite", "db.sqlite"]
  },
  "github": {
    "command": "npx",
    "args": ["-y", "@anthropic-ai/mcp-server-github"],
    "env": {"GITHUB_TOKEN": "ghp_..."}
  },
  "my-api": {
    "url": "http://localhost:3001/mcp"
  }
}
```

MCP tools are auto-registered with the `mcp_` prefix (e.g., `mcp_sqlite_query`, `mcp_github_search`). You can also connect to new MCP servers at runtime via the `mcp_connect` tool.

### SSH Remote Backends

Execute commands on remote hosts, upload/download files — all via system SSH (no Python deps needed). The command approval gate applies to remote commands too.

```bash
# Configure hosts via env var: name:user@host:port (comma-separated)
HC_SSH_HOSTS="prod:deploy@10.0.1.5:22,staging:ubuntu@staging.example.com:22"

# Default SSH key (optional — uses system default if not set)
HC_SSH_KEY=~/.ssh/id_rsa

# Or use a JSON config
HC_SSH_CONFIG=/path/to/ssh_hosts.json
```

**ssh_hosts.json:**
```json
{
  "prod": {"user": "deploy", "host": "10.0.1.5", "port": 22, "key": "~/.ssh/prod_key"},
  "staging": {"user": "ubuntu", "host": "staging.example.com", "port": 22}
}
```

**Agent can now:**
```
ssh_exec prod|df -h                    # Check disk on production
ssh_exec staging|docker ps             # List containers on staging
ssh_upload prod|./app.tar.gz|/opt/app/ # Deploy artifact
ssh_download staging|/var/log/app.log|./staging.log  # Pull logs
```

### Terminal UI (TUI)

HyperClaw includes a rich terminal interface with ANSI colors, panels, spinner animations, and formatted output — works on Linux, macOS, and Windows 10+.

```bash
HC_TUI=auto   # auto (detect terminal), on (force), off (plain text)
```

Features:
- Colored banner with provider/tools info at startup
- Status info display (provider, chain, voice, trading, swarm, SSH, MCP, trajectory)
- Step-by-step display with thought/action/observation formatting
- Animated spinner during LLM calls
- Color-coded messages: user (cyan), agent (green), tools (yellow), errors (red)
- Bordered panels for structured output
- Auto-detects terminal capabilities, gracefully falls back to plain text

### Research & Training (Trajectory Recording)

Record full ReAct traces for LLM fine-tuning and research. Every step (thought, action, input, observation) is captured and can be exported in standard training formats.

```bash
# Enable recording
HC_RECORD_TRAJECTORIES=on
HC_TRAJECTORY_DIR=/path/to/output  # defaults to $WORKSPACE/trajectories

# Or toggle at runtime via agent tool
traj_record on
```

**Export formats:**

| Format | Command | Use Case |
|--------|---------|----------|
| **OpenAI JSONL** | `traj_export openai` | Fine-tuning with OpenAI API |
| **ShareGPT** | `traj_export sharegpt` | Training with Axolotl, LLaMA-Factory, etc. |

**Batch trajectory generation:**
```bash
# Create a queries file (one query per line)
echo "Analyze RELIANCE stock" > queries.txt
echo "Write a Python web scraper" >> queries.txt
echo "Explain kubernetes networking" >> queries.txt

# Agent runs each query and records the full ReAct trace
traj_batch queries.txt
# → "Loaded 3 queries. Use these as tasks to generate training data."
```

**Output format (trajectories.jsonl):**
```json
{
  "id": "traj_1703001234",
  "timestamp": "2026-12-19T10:00:34",
  "task_type": "code",
  "query": "Write a Python web scraper",
  "system_prompt": "You are agent-a...",
  "steps": [
    {"step": 1, "thought": "I need to write a scraper", "action": "python", "action_input": "import urllib...", "observation": "executed, no output"},
    {"step": 2, "thought": "Let me test it", "action": "shell", "action_input": "python scraper.py", "observation": "Scraped 50 items"}
  ],
  "result": "Here is your web scraper...",
  "total_steps": 3,
  "success": true
}
```

This enables training custom models on HyperClaw's own reasoning trajectories — a self-improving feedback loop.

### Self-Improving Skills

Agents **learn from experience**. After completing a complex multi-step task (3+ steps), the agent automatically saves the action sequence as a reusable skill. Next time a similar task arrives, it replays the skill instead of reasoning from scratch — faster and more reliable. Skills track usage count and success rate, improving over time.

### FTS5 Full-Text Search

All task history is indexed with SQLite FTS5. Agents can search their own past work with natural language queries — finding relevant previous tasks, results, and solutions across sessions.

### Command Approval Gate

Dangerous commands are automatically blocked before execution:
- Destructive: `rm -rf /`, `mkfs`, `dd if=`, `DROP TABLE`
- System: `shutdown`, `reboot`, `chmod 777 /`
- Injection: `curl | sh`, `eval(input())`

### Scheduled Tasks (Full Cron Support)

Agents can schedule recurring jobs with any timeframe — simple intervals, cron expressions, time-of-day, or shortcuts:

```bash
# Simple intervals
schedule|health-check|shell|ping google.com|5m
schedule|backup|shell|tar czf backup.tar.gz /data|1d
schedule|cleanup|shell|find /tmp -mtime +7 -delete|every 6 hours

# Cron expressions (minute hour dom month dow)
schedule|morning-report|summarize|Generate status report|0 9 * * *
schedule|weekday-sync|shell|rsync -a /data /backup|0 8 * * MON-FRI
schedule|monthly-audit|analyze|Run security audit|0 0 1 * *

# Time-of-day
schedule|standup|summarize|Daily standup summary|9:00
schedule|weekday-alert|shell|check-services.sh|14:30/MON-FRI

# Shortcuts
schedule|hourly-ping|shell|curl http://mysite.com/health|@hourly
schedule|daily-backup|shell|backup.sh|@daily
schedule|weekly-report|analyze|Weekly metrics|@weekly
```

### Context Compression

When the ReAct reasoning history gets too long, the agent automatically compresses it using the LLM — summarizing old steps while keeping key facts and results. This prevents context overflow during complex multi-step tasks.

### Proactive Monitoring

Every 60 seconds, agents automatically:
- Recheck LLM availability (auto-switch from offline to autonomous mode)
- Reset stale tasks stuck in "processing" for >5 minutes
- Auto-retry failed tasks (up to 3 retries)
- Run scheduled tasks that are due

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
